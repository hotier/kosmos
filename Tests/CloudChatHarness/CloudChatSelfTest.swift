import Foundation

enum CloudChatSelfTest {
    struct Result {
        var passed = 0
        var failed = 0

        mutating func check(_ condition: Bool, _ message: String) {
            if condition {
                passed += 1
            } else {
                failed += 1
                print("FAIL: \(message)")
            }
        }
    }

    static func run() -> Result {
        var result = Result()
        checkEndpoint(&result)
        checkRequestPayload(&result)
        checkStreamLines(&result)
        checkFullBody(&result)
        return result
    }

    private static func checkRequestPayload(_ result: inout Result) {
        let structured = CloudChatRequestPayload.make(
            model: "glm-4-flash",
            prompt: "{\"operations\":[]}",
            structured: true,
            maxTokens: 512
        )
        result.check(
            (structured["response_format"] as? [String: String]) == ["type": "json_object"],
            "结构化请求附带 response_format json_object"
        )
        result.check(
            (structured["temperature"] as? Double) == 0.1,
            "结构化请求使用低温采样"
        )
        result.check(
            (structured["stream"] as? Bool) == true
                && (structured["model"] as? String) == "glm-4-flash"
                && (structured["max_tokens"] as? Int) == 512,
            "结构化请求保留流式/模型/长度字段"
        )

        let withoutFormat = CloudChatRequestPayload.make(
            model: "glm-4-flash",
            prompt: "p",
            structured: true,
            maxTokens: 512,
            includeResponseFormat: false
        )
        result.check(
            withoutFormat["response_format"] == nil,
            "兼容重试请求不携带 response_format"
        )

        let plain = CloudChatRequestPayload.make(
            model: "glm-4-flash",
            prompt: "你好",
            structured: false,
            maxTokens: 1024
        )
        result.check(
            plain["response_format"] == nil && (plain["temperature"] as? Double) == 0.4,
            "普通对话请求不带 response_format 且使用常规温度"
        )
    }

    private static func checkEndpoint(_ result: inout Result) {
        let ok = CloudChatEndpoint.make(
            baseURL: "https://open.bigmodel.cn/api/paas/v4/",
            apiKey: "  sk-test  ",
            model: "glm-4v-flash"
        )
        result.check(ok != nil, "合法 Base URL 应生成端点")
        result.check(
            ok?.chatCompletionsURL.absoluteString == "https://open.bigmodel.cn/api/paas/v4/chat/completions",
            "去掉尾部斜杠后拼接 /chat/completions"
        )
        result.check(ok?.apiKey == "sk-test", "API Key 去除首尾空白")
        result.check(ok?.model == "glm-4v-flash", "模型名保留")

        let already = CloudChatEndpoint.make(
            baseURL: "https://api.example.com/v1/chat/completions",
            apiKey: "k",
            model: "m"
        )
        result.check(
            already?.chatCompletionsURL.absoluteString == "https://api.example.com/v1/chat/completions",
            "已含 /chat/completions 时不重复拼接"
        )

        let rootOnly = CloudChatEndpoint.make(
            baseURL: "https://api.example.com/",
            apiKey: "k",
            model: "m"
        )
        result.check(
            rootOnly?.chatCompletionsURL.absoluteString == "https://api.example.com/chat/completions",
            "根路径 Base URL 生成 /chat/completions"
        )

        result.check(
            CloudChatEndpoint.make(baseURL: "not a url", apiKey: "k", model: "m") == nil,
            "非法 Base URL 返回 nil 而不是崩溃"
        )
        result.check(
            CloudChatEndpoint.make(baseURL: "ftp://api.example.com", apiKey: "k", model: "m") == nil,
            "非 http/https 协议返回 nil"
        )
        result.check(
            CloudChatEndpoint.make(baseURL: "https://api.example.com", apiKey: "   ", model: "m") == nil,
            "空 API Key 返回 nil"
        )
        result.check(
            CloudChatEndpoint.make(baseURL: "https://api.example.com", apiKey: "k", model: "") == nil,
            "空模型名返回 nil"
        )
    }

    private static func checkStreamLines(_ result: inout Result) {
        let content = CloudChatStreamDecoder.decode(
            line: #"data: {"choices":[{"delta":{"content":"你好"},"finish_reason":null}]}"#
        )
        result.check(
            content == .chunk(CloudChatStreamChunk(contentDelta: "你好")),
            "解析正文增量"
        )

        let reasoning = CloudChatStreamDecoder.decode(
            line: #"data: {"choices":[{"delta":{"reasoning_content":"思考中"}}]}"#
        )
        result.check(
            reasoning == .chunk(CloudChatStreamChunk(reasoningDelta: "思考中")),
            "解析 reasoning_content 通道"
        )

        let reasoningAlt = CloudChatStreamDecoder.decode(
            line: #"data: {"choices":[{"delta":{"reasoning":"推理"}}]}"#
        )
        result.check(
            reasoningAlt == .chunk(CloudChatStreamChunk(reasoningDelta: "推理")),
            "解析 reasoning 别名"
        )

        let finish = CloudChatStreamDecoder.decode(
            line: #"data: {"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":34,"completion_tokens_details":{"reasoning_tokens":5}}}"#
        )
        result.check(
            finish == .chunk(CloudChatStreamChunk(
                finishReason: "stop",
                promptTokens: 12,
                completionTokens: 34,
                reasoningTokens: 5
            )),
            "解析 finish_reason 与 usage"
        )

        result.check(CloudChatStreamDecoder.decode(line: "data: [DONE]") == .done, "识别 [DONE]")
        result.check(CloudChatStreamDecoder.decode(line: "") == .ignore, "空行忽略")
        result.check(CloudChatStreamDecoder.decode(line: ": keep-alive") == .ignore, "SSE 注释忽略")
        result.check(CloudChatStreamDecoder.decode(line: "event: message") == .ignore, "event 行忽略")
        result.check(
            CloudChatStreamDecoder.decode(line: "data: {not json") == .ignore,
            "损坏 JSON 行安全忽略"
        )
        result.check(
            CloudChatStreamDecoder.decode(line: #"data: {"choices":[]}"#) == .ignore,
            "无有效字段的数据行忽略"
        )
        result.check(
            CloudChatStreamDecoder.decode(
                line: #"data: data: {"choices":[{"delta":{"content":"双前缀"}}]}"#
            ) == .chunk(CloudChatStreamChunk(contentDelta: "双前缀")),
            "容错重复 data: 前缀"
        )
    }

    private static func checkFullBody(_ result: inout Result) {
        let body = Data(#"""
        {"choices":[{"message":{"content":"整段回答","reasoning_content":"整段思考"},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":8}}
        """#.utf8)
        let chunk = CloudChatStreamDecoder.decodeFull(body: body)
        result.check(chunk?.contentDelta == "整段回答", "非流式响应解析正文")
        result.check(chunk?.reasoningDelta == "整段思考", "非流式响应解析思考")
        result.check(chunk?.finishReason == "stop", "非流式响应解析结束原因")
        result.check(chunk?.promptTokens == 3 && chunk?.completionTokens == 8, "非流式响应解析 usage")
        result.check(
            CloudChatStreamDecoder.decodeFull(body: Data("<html>bad gateway</html>".utf8)) == nil,
            "非 JSON 响应体返回 nil"
        )
    }
}
