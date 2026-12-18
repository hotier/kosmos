import Foundation
import UIKit

// MARK: - 离线小模型引擎（llama.cpp 多模态 / 文本）
//
// 支持两类模型（由 ModelCatalog 中 ModelDescriptor.capability 决定）：
//   - vision：MiniCPM-V 4.6 / 2.6 —— 可喂图（截图理解记账）+ 文字
//   - text  ：Qwen2.5-1.5B / 0.5B —— 仅文字理解记账
//
// 运行时流程：
//   1. isAvailable：模型组已完整下载 + 内存达标 + LlamaBridge 符号已加载
//   2. parseImage：视觉模型 → 图片预处理 → LlamaBridge 图文推理 → JSON → BillInfo
//   3. parseText ：任一模型 → 文本 prompt → LlamaBridge 文本推理 → JSON → BillInfo
//   任一环节不可用 → 抛错；显式选择本引擎时不静默降级，自动模式才由 Router 切换候选。
struct MiniCPMVEngine: LocalAIEngine {
    let modelId: String?

    var kind: LocalEngineUsed { .miniCPMV }
    var supportsAnswering: Bool { true }

    private var model: ModelDescriptor? { ModelCatalog.model(modelId) }

    func isAvailable() async -> Bool {
        guard let model = model else { return false }
        guard ModelCatalog.isCompatibleWithThisDevice(model) else { return false }
        let ready = await MainActor.run { ModelDownloadManager.shared.isReady(model) }
        // framework 已链接即可用；模型加载在首次 parse 时按需完成（mn_load）。
        return ready && LlamaBridge.shared.isLinked
    }

    // MARK: - 文本
    /// 「查账问答」：把 prompt 直接喂给文本模型，返回自然语言答案（不是 JSON）。
    func answer(_ prompt: String) async -> String? {
        guard !Task.isCancelled else { return nil }
        guard model != nil, await isAvailable() else { return nil }
        guard let model else { return nil }
        let path = await MainActor.run { self.modelPath(model) }
        let configuration = LlamaModelConfiguration(model: model)
        guard !Task.isCancelled else { return nil }
#if DEBUG
        let trace = DebugAITraceStore.shared.begin(
            kind: .assistantAnswer,
            modelID: model.id,
            stage: .inference
        )
#endif
        let result = await LlamaBridge.shared.generateCancellable(
            prompt: prompt,
            modelPath: path,
            mmprojPath: nil,
            configuration: configuration
        )
        guard !Task.isCancelled else {
#if DEBUG
            DebugAITraceStore.shared.finish(
                trace,
                status: .cancelled,
                stage: .cancelled
            )
#endif
            return nil
        }
        guard let raw = result?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
#if DEBUG
            DebugAITraceStore.shared.finish(
                trace,
                status: .failed,
                stage: .failed,
                error: "模型未返回内容"
            )
#endif
            return nil
        }
        let visible = ModelOutputChannelDecoder.decodeComplete(
            raw,
            initialChannel: .answer
        ).answer
        guard !visible.isEmpty else {
#if DEBUG
            DebugAITraceStore.shared.finish(
                trace,
                status: .failed,
                stage: .failed,
                rawOutput: raw,
                error: "模型只返回了思考内容"
            )
#endif
            return nil
        }
#if DEBUG
        DebugAITraceStore.shared.finish(
            trace,
            status: .succeeded,
            stage: .completed,
            rawOutput: raw
        )
#endif
        return visible
    }

    /// 流式问答：思考/回答通道由统一解码器产生，最终附带真实停止原因。
    func answerEvents(
        _ prompt: String,
        thinking: Bool = false,
        grammar: String? = nil,
        budget: ModelGenerationBudget = .fastAnswer
    ) -> AsyncStream<ModelStreamEvent> {
        guard let model else {
            diagLog("MiniCPMVEngine", "answerEvents: model 为 nil (selectedModelId 无匹配)", category: .ai, level: .warn)
            return AsyncStream { continuation in
                continuation.yield(.completed(ModelGenerationCompletion(
                    finishReason: .failed,
                    usage: .zero
                )))
                continuation.finish()
            }
        }
        diagLog("MiniCPMVEngine", "answerEvents 进入 prompt=\(prompt.count)字", category: .ai); DiagnosticLog.shared.flushNow()
        let configuration = LlamaModelConfiguration(model: model)
        let effectiveThinking = configuration.effectiveThinking(requested: thinking)
        let resolvedBudget = budget.resolved(effectiveThinking: effectiveThinking)
        return AsyncStream { continuation in
            let worker = Task {
                diagLog("MiniCPMVEngine", "answerEvents Task 启动", category: .ai); DiagnosticLog.shared.flushNow()
#if DEBUG
                let trace = DebugAITraceStore.shared.begin(
                    kind: .assistantStream,
                    modelID: model.id,
                    stage: .loadingModel
                )
                var traceStatus: DebugAITraceStatus = .cancelled
                var traceError: String?
                var traceOutput = ""
                var traceThinking = ""
                defer {
                    let finalStage: DebugAITraceStage
                    switch traceStatus {
                    case .succeeded: finalStage = .completed
                    case .cancelled: finalStage = .cancelled
                    case .unavailable, .failed: finalStage = .failed
                    case .running: finalStage = .failed
                    }
                    DebugAITraceStore.shared.finish(
                        trace,
                        status: traceStatus,
                        stage: finalStage,
                        rawOutput: traceOutput.isEmpty ? nil : traceOutput,
                        thinking: traceThinking.isEmpty ? nil : traceThinking,
                        error: traceError
                    )
                }
#endif
                guard !Task.isCancelled else {
                    continuation.yield(.completed(ModelGenerationCompletion(
                        finishReason: .cancelled,
                        usage: .zero
                    )))
                    continuation.finish()
                    return
                }
                let av = await isAvailable()
                guard !Task.isCancelled else {
                    continuation.yield(.completed(ModelGenerationCompletion(
                        finishReason: .cancelled,
                        usage: .zero
                    )))
                    continuation.finish()
                    return
                }
                diagLog(
                    "MiniCPMVEngine",
                    "answerEvents: isAvailable=\(av) model=\(model.id) thinking=\(effectiveThinking) "
                        + "requested=\(thinking) budget=\(resolvedBudget.maxOutputTokens)",
                    category: .ai
                )
                DiagnosticLog.shared.flushNow()
                guard av else {
#if DEBUG
                    traceStatus = .unavailable
                    traceError = "离线模型当前不可用"
#endif
                    continuation.yield(.completed(ModelGenerationCompletion(
                        finishReason: .failed,
                        usage: .zero
                    )))
                    continuation.finish()
                    return
                }
                let path = await MainActor.run { self.modelPath(model) }
                guard !Task.isCancelled else {
                    continuation.yield(.completed(ModelGenerationCompletion(
                        finishReason: .cancelled,
                        usage: .zero
                    )))
                    continuation.finish()
                    return
                }
                diagLog("MiniCPMVEngine", "answerEvents 将调 generateStream path=\(path.suffix(40))", category: .ai); DiagnosticLog.shared.flushNow()
#if DEBUG
                DebugAITraceStore.shared.transition(trace, to: .inference)
#endif
                let stream = LlamaBridge.shared.generateStream(
                    prompt: prompt,
                    modelPath: path,
                    mmprojPath: nil,
                    configuration: configuration,
                    budget: resolvedBudget,
                    thinking: effectiveThinking,
                    grammar: grammar
                )
                var completion: ModelGenerationCompletion?
                var answerText = ""
                for await event in stream {
                    guard !Task.isCancelled else { break }
                    let previousAnswerCount = answerText.count
#if DEBUG
                    switch event {
                    case .reasoningDelta(let text):
                        traceThinking += text
                        traceOutput += text
                    case .answerDelta(let text):
                        traceOutput += text
                    case .resetAnswer:
                        if previousAnswerCount > 0 {
                            traceOutput.removeLast(previousAnswerCount)
                        }
                    case .completed:
                        break
                    }
                    if !traceOutput.isEmpty {
                        DebugAITraceStore.shared.recordStreamProgress(
                            trace,
                            rawOutput: traceOutput,
                            phase: .streaming
                        )
                    }
#endif
                    switch event {
                    case .answerDelta(let text):
                        answerText += text
                    case .resetAnswer:
                        answerText = ""
                    case .completed(let value):
                        completion = value
                    default:
                        break
                    }
                    if case .terminated = continuation.yield(event) { break }
                }
                if completion == nil {
                    completion = ModelGenerationCompletion(
                        finishReason: Task.isCancelled ? .cancelled : .failed,
                        usage: .zero
                    )
                    continuation.yield(.completed(completion!))
                }
                diagLog(
                    "MiniCPMVEngine",
                    "answerEvents 结束 reason=\(completion?.finishReason.rawValue ?? "nil") "
                        + "answerChars=\(answerText.count)",
                    category: .ai
                )
#if DEBUG
                if Task.isCancelled {
                    traceStatus = .cancelled
                } else if completion?.finishReason == .cancelled {
                    traceStatus = .cancelled
                } else if completion?.finishReason == .failed
                            || (answerText.isEmpty && completion?.finishReason != .endOfGeneration) {
                    traceStatus = .failed
                    traceError = "模型未形成可用回答"
                } else if !answerText.isEmpty {
                    traceStatus = .succeeded
                } else {
                    traceStatus = .failed
                    traceError = "模型未返回任何内容"
                }
#endif
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in
                worker.cancel()
            }
        }
    }

    func parseText(_ text: String, context: LocalAIContext) async throws -> [BillInfo] {
        try Task.checkCancellation()
        guard model != nil, await isAvailable() else { throw AIError.localEngineUnavailable }
        try Task.checkCancellation()
        guard let model else { throw AIError.localEngineUnavailable }
#if DEBUG
        let trace = DebugAITraceStore.shared.begin(
            kind: .textBill,
            modelID: model.id,
            stage: .preparing
        )
#endif
        do {
        let prompt = PromptBuilder.localText(text: text, categories: context.categoryNames)
        let path = await MainActor.run { self.modelPath(model) }
        let configuration = LlamaModelConfiguration(model: model)
        try Task.checkCancellation()
#if DEBUG
        DebugAITraceStore.shared.transition(trace, to: .inference)
#endif
        let result = await LlamaBridge.shared.generateCancellable(
            prompt: prompt,
            modelPath: path,
            mmprojPath: nil,
            configuration: configuration
        )
        try Task.checkCancellation()
        guard let raw = result else { throw AIError.localEngineUnavailable }
#if DEBUG
        DebugAITraceStore.shared.transition(trace, to: .parsing)
#endif
        let bills = AIExtractor.parseBills(raw, captureSource: .text)
#if DEBUG
        DebugAITraceStore.shared.finish(
            trace,
            status: .succeeded,
            stage: .completed,
            rawOutput: raw,
            parsedCount: bills.count
        )
#endif
        return bills
        } catch {
#if DEBUG
            DebugAITraceStore.shared.finish(trace, error: error)
#endif
            throw error
        }
    }

    // MARK: - 图片（仅视觉模型）
    func parseImage(_ image: UIImage, context: LocalAIContext) async throws -> [BillInfo] {
        try await parseImage(image, context: context, onProgress: nil)
    }

    func parseImage(
        _ image: UIImage,
        context: LocalAIContext,
        onProgress: VisionRecognitionProgressHandler?
    ) async throws -> [BillInfo] {
        #if DEBUG
        let trace = DebugAITraceStore.shared.begin(
            kind: .imageBill,
            modelID: model?.id,
            stage: .preparing
        )
        #endif
        do {
            try Task.checkCancellation()
            await onProgress?(.loadingModel)
#if DEBUG
            DebugAITraceStore.shared.transition(trace, to: .loadingModel)
#endif
            guard let model, model.isVision else {
                throw AIError.visionRecognitionFailed("当前选择的模型不支持图片识别，请改用视觉模型")
            }
            guard await isAvailable() else { throw AIError.localEngineUnavailable }
            try Task.checkCancellation()
            let mmproj = await MainActor.run { self.mmprojPath(model) }
            guard let mmproj else {
                throw AIError.visionRecognitionFailed("视觉模型文件不完整（缺少视觉投影文件），请重新下载模型")
            }
#if DEBUG
            DebugAITraceStore.shared.transition(trace, to: .preprocessing)
#endif
            let prepared = ImagePreprocess.normalized(image)
            let retryImage = ImagePreprocess.normalized(image, maxEdge: 1_536)
            try Task.checkCancellation()
            let categories = context.categoryNames
            let detailedPrompt = PromptBuilder.localVision(categories: categories, model: model)
            let compactPrompt = PromptBuilder.localVisionCompact(categories: categories)
            let path = await MainActor.run { self.modelPath(model) }
            let configuration = LlamaModelConfiguration(model: model)
            try Task.checkCancellation()

            func generate(_ prompt: String, _ input: UIImage) async -> LlamaImageOutcome {
                await LlamaBridge.shared.generateDetailedCancellable(
                    prompt: prompt,
                    image: input,
                    modelPath: path,
                    mmprojPath: mmproj,
                    configuration: configuration
                )
            }
            func visibleText(_ outcome: LlamaImageOutcome) -> String? {
                guard let text = outcome.text?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !text.isEmpty else {
                    return nil
                }
                return text
            }

            await onProgress?(.understandingImage)
#if DEBUG
            DebugAITraceStore.shared.transition(trace, to: .inference)
#endif
            var outcome = await generate(detailedPrompt, prepared)
            try Task.checkCancellation()
            var rawText = visibleText(outcome)
            var usedCompactPrompt = false
            var compactRetryFailure: String?

            if rawText == nil {
                let failure = outcome.failure ?? .emptyOutput
                if failure == .cancelled { throw CancellationError() }
                diagLog(
                    "MiniCPMVEngine",
                    "首次识图推理未返回可用内容：\(failure.message) model=\(model.id)",
                    category: .ai,
                    level: .warn
                )
                guard Self.isRetryableVisionFailure(failure) else {
                    throw AIError.visionRecognitionFailed(failure.message)
                }
                usedCompactPrompt = true
                outcome = await generate(compactPrompt, retryImage)
                try Task.checkCancellation()
                rawText = visibleText(outcome)
                if rawText == nil {
                    let retryFailure = outcome.failure ?? .emptyOutput
                    if retryFailure == .cancelled { throw CancellationError() }
                    diagLog(
                        "MiniCPMVEngine",
                        "缩小图片并使用精简提示词重试后仍失败：\(retryFailure.message) model=\(model.id)",
                        category: .ai,
                        level: .error
                    )
                    throw AIError.visionRecognitionFailed(retryFailure.message)
                }
                diagLog(
                    "MiniCPMVEngine",
                    "缩小图片并使用精简提示词后识别成功 model=\(model.id)",
                    category: .ai
                )
            }

            guard let firstRaw = rawText else {
                throw AIError.visionRecognitionFailed(LlamaImageFailure.emptyOutput.message)
            }
            var rawForParse = firstRaw
            diagLog(
                "MiniCPMVEngine",
                "原始输出(\(model.id), \(rawForParse.count)字): \(rawForParse.prefix(800))",
                category: .ai
            )
            await onProgress?(.parsingOutput)
#if DEBUG
            DebugAITraceStore.shared.transition(trace, to: .parsing)
#endif
            var parsed = AIExtractor.parseBills(rawForParse, captureSource: .vision)
            diagLog("MiniCPMVEngine", "首次解析出 \(parsed.count) 笔", category: .ai)

            if parsed.isEmpty, !usedCompactPrompt {
                diagLog(
                    "MiniCPMVEngine",
                    "模型有输出但未解析出账单，改用精简提示词并缩小图片重试一次",
                    category: .ai,
                    level: .warn
                )
                outcome = await generate(compactPrompt, retryImage)
                try Task.checkCancellation()
                if let retryText = visibleText(outcome) {
                    diagLog(
                        "MiniCPMVEngine",
                        "精简重试原始输出(\(model.id), \(retryText.count)字): \(retryText.prefix(800))",
                        category: .ai
                    )
                    rawForParse = retryText
                    parsed = AIExtractor.parseBills(retryText, captureSource: .vision)
                    diagLog("MiniCPMVEngine", "精简重试解析出 \(parsed.count) 笔", category: .ai)
                } else {
                    let retryFailure = outcome.failure ?? .emptyOutput
                    if retryFailure == .cancelled { throw CancellationError() }
                    compactRetryFailure = retryFailure.message
                    diagLog(
                        "MiniCPMVEngine",
                        "精简重试推理失败：\(retryFailure.message) model=\(model.id)",
                        category: .ai,
                        level: .error
                    )
                }
            }

            guard !parsed.isEmpty else {
                throw AIError.visionRecognitionFailed(
                    compactRetryFailure
                        ?? "本地视觉模型有输出，但没有生成可入账的完整账单"
                )
            }
#if DEBUG
            DebugAITraceStore.shared.finish(
                trace,
                status: .succeeded,
                stage: .completed,
                rawOutput: rawForParse,
                parsedCount: parsed.count
            )
#endif
            return parsed
        } catch {
#if DEBUG
            DebugAITraceStore.shared.finish(trace, error: error)
#endif
            throw error
        }
    }

    private static func isRetryableVisionFailure(_ failure: LlamaImageFailure) -> Bool {
        switch failure {
        case .renderFailed, .tokenizeFailed, .contextExceeded,
             .evaluationFailed, .emptyOutput:
            return true
        case .cancelled, .modelLoadFailed, .visionUnavailable,
             .decodeFailed, .generationFailed(_):
            return false
        }
    }

    // MARK: - 路径（@MainActor：依赖 ModelDownloadManager 的主线程状态）
    @MainActor
    private func modelPath(_ model: ModelDescriptor) -> String {
        let llm = model.files.first { $0.role == .llm } ?? model.files[0]
        return ModelDownloadManager.shared.localPath(model, file: llm).path
    }

    @MainActor
    private func mmprojPath(_ model: ModelDescriptor) -> String? {
        guard let f = model.files.first(where: { $0.role == .mmproj }) else { return nil }
        return ModelDownloadManager.shared.localPath(model, file: f).path
    }

}
