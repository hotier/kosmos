import Foundation

// MARK: - 云端 OpenAI 兼容端点配置（云端识图与云端对话共用）
//
// Base URL 由用户在设置里填写（例如 https://open.bigmodel.cn/api/paas/v4）。
// 这里统一负责校验与拼接 `/chat/completions`，任何一步不合法都返回 nil，
// 由调用方给出可读错误，绝不强行解包。

struct CloudChatEndpoint: Equatable, Sendable {
    let chatCompletionsURL: URL
    let apiKey: String
    let model: String

    static func make(baseURL rawBase: String, apiKey rawKey: String, model rawModel: String) -> CloudChatEndpoint? {
        let base = rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !key.isEmpty, !name.isEmpty else { return nil }
        guard var components = URLComponents(string: base),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }

        var path = components.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path.hasSuffix("/chat/completions") {
            components.path = path
        } else {
            components.path = (path == "/" ? "" : path) + "/chat/completions"
        }
        guard let url = components.url else { return nil }
        return CloudChatEndpoint(chatCompletionsURL: url, apiKey: key, model: name)
    }

    static func make(from settings: AISettings) -> CloudChatEndpoint? {
        make(
            baseURL: settings.cloudBaseURL,
            apiKey: settings.cloudAPIKey,
            model: settings.cloudModel
        )
    }
}

// MARK: - 云端请求体构造（纯 Foundation，Linux harness 可直接测试）

/// OpenAI 兼容 `/chat/completions` 请求体。
/// 结构化输出（意图解析等）默认附带 `response_format: {"type":"json_object"}`；
/// 部分兼容服务不识别该字段时由调用方去掉后重试。
enum CloudChatRequestPayload {
    static func make(
        model: String,
        prompt: String,
        structured: Bool,
        maxTokens: Int,
        includeResponseFormat: Bool = true
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "stream": true,
            "temperature": structured ? 0.1 : 0.4,
            "max_tokens": maxTokens,
            "messages": [
                ["role": "user", "content": prompt],
            ],
        ]
        if structured, includeResponseFormat {
            body["response_format"] = ["type": "json_object"]
        }
        return body
    }
}

// MARK: - 云端流式响应解析（纯 Foundation，Linux harness 可直接测试）

/// OpenAI 兼容 `/chat/completions` 响应中的一条增量数据。
/// `reasoningDelta` 对应 GLM / DeepSeek 等服务的 `reasoning_content`（或 `reasoning`）通道。
struct CloudChatStreamChunk: Equatable, Sendable {
    var contentDelta: String?
    var reasoningDelta: String?
    var finishReason: String?
    var promptTokens: Int?
    var completionTokens: Int?
    var reasoningTokens: Int?
}

enum CloudChatStreamLine: Equatable, Sendable {
    case chunk(CloudChatStreamChunk)
    case done
    case ignore
}

enum CloudChatStreamDecoder {
    /// 解析一行 SSE 文本（`data: {...}` / `data: [DONE]`，其余行忽略）。
    static func decode(line rawLine: String) -> CloudChatStreamLine {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix(":") else { return .ignore }
        guard line.hasPrefix("data:") else { return .ignore }
        line = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        // 少数兼容服务会重复写 data: 前缀。
        if line.hasPrefix("data:") {
            line = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        }
        guard !line.isEmpty else { return .ignore }
        if line == "[DONE]" { return .done }
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data),
              let object = json as? [String: Any] else {
            return .ignore
        }
        guard let chunk = parse(object: object) else { return .ignore }
        return .chunk(chunk)
    }

    /// 服务端忽略 `stream: true` 直接返回整段 JSON 时的解析。
    static func decodeFull(body: Data) -> CloudChatStreamChunk? {
        guard let json = try? JSONSerialization.jsonObject(with: body),
              let object = json as? [String: Any] else {
            return nil
        }
        return parse(object: object)
    }

    private static func parse(object: [String: Any]) -> CloudChatStreamChunk? {
        var chunk = CloudChatStreamChunk()
        if let choices = object["choices"] as? [[String: Any]], let first = choices.first {
            if let delta = first["delta"] as? [String: Any] {
                chunk.contentDelta = nonEmptyString(delta["content"])
                chunk.reasoningDelta = nonEmptyString(delta["reasoning_content"])
                    ?? nonEmptyString(delta["reasoning"])
            }
            if chunk.contentDelta == nil, chunk.reasoningDelta == nil,
               let message = first["message"] as? [String: Any] {
                chunk.contentDelta = nonEmptyString(message["content"])
                chunk.reasoningDelta = nonEmptyString(message["reasoning_content"])
                    ?? nonEmptyString(message["reasoning"])
            }
            if let reason = first["finish_reason"] as? String, !reason.isEmpty {
                chunk.finishReason = reason
            }
        }
        if let usage = object["usage"] as? [String: Any] {
            chunk.promptTokens = intValue(usage["prompt_tokens"])
            chunk.completionTokens = intValue(usage["completion_tokens"])
            if let details = usage["completion_tokens_details"] as? [String: Any] {
                chunk.reasoningTokens = intValue(details["reasoning_tokens"])
            }
        }
        let hasContent = chunk.contentDelta != nil
            || chunk.reasoningDelta != nil
            || chunk.finishReason != nil
        let hasUsage = chunk.promptTokens != nil
            || chunk.completionTokens != nil
            || chunk.reasoningTokens != nil
        guard hasContent || hasUsage else { return nil }
        return chunk
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        return nil
    }
}
