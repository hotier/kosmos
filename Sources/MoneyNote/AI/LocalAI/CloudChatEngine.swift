import Foundation
import UIKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 云端 OpenAI 兼容对话引擎。
///
/// 把 `/chat/completions` 的流式（SSE）或整段 JSON 响应适配成统一的
/// `LocalAIEngine.answerEvents` 事件流，让 `AgentModelProvider` 的候选链、
/// 空输出降级、超长恢复与取消逻辑对本地模型和云端模型完全一致。
///
/// 注意：只负责通用问答 / 意图理解 / 事实综合分析；图片识别仍由
/// `AIExtractor.extractCloud` 负责（它需要多模态 image_url 载荷）。
struct CloudChatEngine: LocalAIEngine {
    let settings: AISettings

    var kind: LocalEngineUsed { .cloud }
    var supportsAnswering: Bool { true }
    var supportsImageParsing: Bool { false }

    var endpoint: CloudChatEndpoint? { CloudChatEndpoint.make(from: settings) }
    var isConfigured: Bool { endpoint != nil }

    func isAvailable() async -> Bool { isConfigured }

    func parseText(_ text: String, context: LocalAIContext) async throws -> [BillInfo] {
        throw AIError.localEngineUnavailable
    }

    func parseImage(_ image: UIImage, context: LocalAIContext) async throws -> [BillInfo] {
        throw AIError.localEngineUnavailable
    }

    func answerEvents(
        _ prompt: String,
        thinking: Bool,
        grammar: String?,
        budget: ModelGenerationBudget
    ) -> AsyncStream<ModelStreamEvent> {
        guard let endpoint else {
            return AsyncStream { continuation in
                continuation.yield(.completed(ModelGenerationCompletion(
                    finishReason: .failed,
                    usage: .zero
                )))
                continuation.finish()
            }
        }
        let structured = grammar != nil || budget == .structured
        return AsyncStream { continuation in
            let worker = Task {
                await Self.runStream(
                    endpoint: endpoint,
                    prompt: prompt,
                    structured: structured,
                    budget: budget,
                    continuation: continuation
                )
            }
            continuation.onTermination = { @Sendable _ in
                worker.cancel()
            }
        }
    }

    private static func runStream(
        endpoint: CloudChatEndpoint,
        prompt: String,
        structured: Bool,
        budget: ModelGenerationBudget,
        continuation: AsyncStream<ModelStreamEvent>.Continuation
    ) async {
        let maxTokens = structured
            ? max(64, budget.maxOutputTokens)
            : max(1_024, budget.maxOutputTokens)
        var usage = ModelGenerationUsage()
        usage.effectiveMaxTokens = maxTokens

        let attemptFormats: [Bool] = structured ? [true, false] : [false]
        diagLog(
            "CloudChatEngine",
            "请求云端对话 模型=\(endpoint.model) prompt=\(prompt.count)字 maxTokens=\(maxTokens) structured=\(structured)",
            category: .ai
        )

        do {
            for includeResponseFormat in attemptFormats {
                var request = URLRequest(url: endpoint.chatCompletionsURL)
                request.httpMethod = "POST"
                request.timeoutInterval = 90
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                let body = CloudChatRequestPayload.make(
                    model: endpoint.model,
                    prompt: prompt,
                    structured: structured,
                    maxTokens: maxTokens,
                    includeResponseFormat: includeResponseFormat
                )
                request.httpBody = try JSONSerialization.data(withJSONObject: body)

                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard let http = response as? HTTPURLResponse else {
                    continuation.yield(.completed(ModelGenerationCompletion(finishReason: .failed, usage: usage)))
                    continuation.finish()
                    return
                }
                guard (200..<300).contains(http.statusCode) else {
                    let snippet = await readSnippet(from: bytes, maxBytes: 600)
                    diagLog(
                        "CloudChatEngine",
                        "云端返回 HTTP \(http.statusCode): \(snippet)",
                        category: .ai,
                        level: .error
                    )
                    if includeResponseFormat, http.statusCode == 400 || http.statusCode == 422 {
                        // 兼容服务不识别 response_format 时去掉该字段重试一次。
                        diagLog(
                            "CloudChatEngine",
                            "去掉 response_format 后重试结构化请求",
                            category: .ai,
                            level: .warn
                        )
                        continue
                    }
                    continuation.yield(.completed(ModelGenerationCompletion(finishReason: .failed, usage: usage)))
                    continuation.finish()
                    return
                }

                let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                let finishReason: ModelGenerationFinishReason
                if contentType.contains("text/event-stream") {
                    finishReason = try await consumeEventStream(
                        bytes: bytes,
                        usage: &usage,
                        continuation: continuation
                    )
                } else {
                    finishReason = try await consumeFullBody(
                        bytes: bytes,
                        usage: &usage,
                        continuation: continuation
                    )
                }
                if Task.isCancelled {
                    continuation.yield(.completed(ModelGenerationCompletion(finishReason: .cancelled, usage: usage)))
                } else {
                    diagLog(
                        "CloudChatEngine",
                        "云端对话结束 reason=\(finishReason.rawValue) generatedTok=\(usage.generatedTokens)",
                        category: .ai
                    )
                    continuation.yield(.completed(ModelGenerationCompletion(finishReason: finishReason, usage: usage)))
                }
                continuation.finish()
                return
            }
            continuation.yield(.completed(ModelGenerationCompletion(finishReason: .failed, usage: usage)))
            continuation.finish()
        } catch is CancellationError {
            continuation.yield(.completed(ModelGenerationCompletion(finishReason: .cancelled, usage: usage)))
            continuation.finish()
        } catch {
            if Task.isCancelled {
                continuation.yield(.completed(ModelGenerationCompletion(finishReason: .cancelled, usage: usage)))
            } else {
                diagLog("CloudChatEngine", "云端请求失败: \(error.localizedDescription)", category: .ai, level: .error)
                continuation.yield(.completed(ModelGenerationCompletion(finishReason: .failed, usage: usage)))
            }
            continuation.finish()
        }
    }

    private static func consumeEventStream(
        bytes: URLSession.AsyncBytes,
        usage: inout ModelGenerationUsage,
        continuation: AsyncStream<ModelStreamEvent>.Continuation
    ) async throws -> ModelGenerationFinishReason {
        var finishReason: String?
        var sawDone = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            switch CloudChatStreamDecoder.decode(line: line) {
            case .ignore:
                continue
            case .done:
                sawDone = true
            case .chunk(let chunk):
                if let reasoning = chunk.reasoningDelta {
                    continuation.yield(.reasoningDelta(reasoning))
                }
                if let content = chunk.contentDelta {
                    continuation.yield(.answerDelta(content))
                }
                if let reason = chunk.finishReason { finishReason = reason }
                applyUsage(chunk, to: &usage)
            }
            if sawDone { break }
        }
        try Task.checkCancellation()
        if let finishReason { return mapFinishReason(finishReason) }
        return sawDone ? .endOfGeneration : .failed
    }

    private static func consumeFullBody(
        bytes: URLSession.AsyncBytes,
        usage: inout ModelGenerationUsage,
        continuation: AsyncStream<ModelStreamEvent>.Continuation
    ) async throws -> ModelGenerationFinishReason {
        var data = Data()
        let cap = 4 * 1024 * 1024
        for try await byte in bytes {
            try Task.checkCancellation()
            data.append(byte)
            if data.count >= cap { break }
        }
        guard let chunk = CloudChatStreamDecoder.decodeFull(body: data) else {
            return .failed
        }
        if let reasoning = chunk.reasoningDelta {
            continuation.yield(.reasoningDelta(reasoning))
        }
        if let content = chunk.contentDelta {
            continuation.yield(.answerDelta(content))
        }
        applyUsage(chunk, to: &usage)
        if let reason = chunk.finishReason { return mapFinishReason(reason) }
        return chunk.contentDelta != nil ? .endOfGeneration : .failed
    }

    private static func applyUsage(_ chunk: CloudChatStreamChunk, to usage: inout ModelGenerationUsage) {
        if let prompt = chunk.promptTokens { usage.promptTokens = prompt }
        if let generated = chunk.completionTokens { usage.generatedTokens = generated }
        if let reasoning = chunk.reasoningTokens { usage.reasoningTokens = reasoning }
    }

    private static func mapFinishReason(_ raw: String) -> ModelGenerationFinishReason {
        switch raw.lowercased() {
        case "stop", "end_turn", "stop_sequence", "eos":
            return .endOfGeneration
        case "length", "max_tokens":
            return .maxTokens
        default:
            return .failed
        }
    }

    private static func readSnippet(
        from bytes: URLSession.AsyncBytes,
        maxBytes: Int
    ) async -> String {
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxBytes { break }
            }
        } catch {
            // 读取错误正文失败时保留已读到的部分即可。
        }
        let raw = String(data: data, encoding: .utf8) ?? ""
        return raw.replacingOccurrences(of: "\n", with: " ")
    }
}
