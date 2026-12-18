import Foundation

/// 一轮工具规划的结构化结果：调用若干账本工具，或只返回澄清文本。
enum AssistantToolResponse: Equatable, Sendable {
    case calls([AssistantOperationDTO])
    case reply(String)

    var operations: [AssistantOperationDTO] {
        switch self {
        case .calls(let operations): return operations
        case .reply(let text): return [AssistantOperationDTO(type: "reply", text: text)]
        }
    }
}

/// 工具执行后回灌给下一轮规划的精简观察记录，不包含数据库 ID 或大段明细。
struct AssistantToolObservation: Equatable, Sendable {
    let tool: String
    let summary: String

    init(tool: String, summary: String, maxCharacters: Int = 240) {
        self.tool = tool
        let compact = summary
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.summary = compact.count <= maxCharacters
            ? compact
            : String(compact.prefix(max(0, maxCharacters - 1))) + "…"
    }
}

/// 工具调用 JSON 的 GBNF 语法。名称集合直接来自 `AssistantToolCatalog`，
/// 让本地模型在解码层只能输出合法 JSON、已知工具名与结构化 arguments。
enum AssistantToolGrammar {
    static var response: String {
        response(for: AssistantToolCatalog.all.map(\.name))
    }

    static func response(for toolNames: [String]) -> String {
        let names = toolNames.isEmpty ? AssistantToolCatalog.all.map(\.name) : toolNames
        let nameRule = names
            .map { "\"\\\"\($0)\\\"\"" }
            .joined(separator: " | ")
        return #"""
        root ::= ws "{" ws (toolCalls | replyValue) ws "}" ws
        toolCalls ::= "\"tool_calls\"" ws ":" ws callsArray
        callsArray ::= "[" ws (call (ws "," ws call)*)? ws "]"
        call ::= "{" ws "\"name\"" ws ":" ws toolName ws "," ws "\"arguments\"" ws ":" ws argumentsObject ws "}"
        toolName ::= \#(nameRule)
        argumentsObject ::= "{" ws (argumentPair (ws "," ws argumentPair)*)? ws "}"
        argumentPair ::= string ws ":" ws value
        replyValue ::= "\"reply\"" ws ":" ws string
        value ::= argumentsObject | array | string | number | boolValue | "null"
        array ::= "[" ws (value (ws "," ws value)*)? ws "]"
        string ::= "\"" ( [^"\\\x7F\x00-\x1F] | "\\" ( ["\\/bfnrt] | "u" [0-9a-fA-F]{4} ) )* "\""
        number ::= "-"? ("0" | [1-9] [0-9]*) ("." [0-9]+)? ([eE] [+-]? [0-9]+)?
        boolValue ::= "true" | "false"
        ws ::= [ \t\n\r]*
        """#
    }

    static let retryInstruction = """
    上一次输出不是合法的工具调用 JSON，无法解析。请只输出一个完整、合法的 JSON 对象：要么是 {"tool_calls":[{"name":"工具名","arguments":{...}}]}，要么是 {"reply":"需要用户补充的信息"}。不要 Markdown 代码块、解释或思考；工具名只能取上方列出的名称，无法确定的可选参数直接省略。
    """
}

enum AssistantToolResponseParser {
    static let maxOperations = 6
    static let maxOutputCharacters = 12_000

    static func parse(_ rawOutput: String) -> Result<AssistantToolResponse, AssistantIntentParseError> {
        guard rawOutput.count <= maxOutputCharacters else {
            return .failure(.outputTooLong(maxCharacters: maxOutputCharacters))
        }
        let answer = AssistantIntentParser.splitThink(rawOutput).answer
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return .failure(.outputEmpty) }

        let candidates = extractJSONCandidates(from: answer)
        guard !candidates.isEmpty else { return .failure(.jsonNotFound) }

        var lastError: AssistantIntentParseError = .invalidJSON
        for candidate in candidates {
            switch decodeCandidate(candidate) {
            case .success(let response):
                return .success(response)
            case .failure(let error):
                lastError = error
            }
        }
        return .failure(lastError)
    }

    private static func decodeCandidate(
        _ candidate: String
    ) -> Result<AssistantToolResponse, AssistantIntentParseError> {
        let normalized = AssistantIntentParser.normalizeLooseJSON(candidate)
        var variants = [candidate]
        if normalized != candidate { variants.append(normalized) }
        var lastError: AssistantIntentParseError?
        for variant in variants {
            guard let data = variant.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) else {
                continue
            }
            switch decodeObject(object, raw: variant) {
            case .success(let response):
                return .success(response)
            case .failure(let error):
                lastError = error
            }
        }
        if let lastError {
            return .failure(lastError)
        }
        return fallbackLegacy(candidate)
    }

    private static func decodeObject(
        _ object: Any,
        raw: String
    ) -> Result<AssistantToolResponse, AssistantIntentParseError> {
        guard let dictionary = object as? [String: Any] else {
            return fallbackLegacy(raw)
        }

        if dictionary["tool_calls"] != nil {
            guard let rawCalls = dictionary["tool_calls"] as? [Any] else {
                return .failure(.unsupportedRoot)
            }
            var operations: [AssistantOperationDTO] = []
            guard rawCalls.count <= maxOperations else {
                return .failure(.tooManyOperations(count: rawCalls.count, max: maxOperations))
            }
            for (index, rawCall) in rawCalls.enumerated() {
                guard let call = rawCall as? [String: Any] else {
                    return .failure(.invalidJSON)
                }
                switch decodeCall(call, index: index) {
                case .success(let operation):
                    operations.append(operation)
                case .failure(let error):
                    return .failure(error)
                }
            }
            return .success(.calls(operations))
        }

        if let reply = dictionary["reply"] {
            guard let text = reply as? String else {
                return .failure(.unsupportedRoot)
            }
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                return .failure(.unsupportedRoot)
            }
            return .success(.reply(clean))
        }

        // 兼容旧格式 {"operations":[...]} 与单个 operation。
        return fallbackLegacy(raw)
    }

    private static func fallbackLegacy(
        _ candidate: String
    ) -> Result<AssistantToolResponse, AssistantIntentParseError> {
        switch AssistantIntentParser.parse(candidate) {
        case .success(let envelope):
            return .success(.calls(envelope.operations))
        case .failure(let error):
            return .failure(error)
        }
    }

    private static func decodeCall(
        _ call: [String: Any],
        index: Int
    ) -> Result<AssistantOperationDTO, AssistantIntentParseError> {
        let rawName = (call["name"] as? String)
            ?? (call["tool"] as? String)
            ?? (call["type"] as? String)
        guard let rawName else {
            return .failure(.missingOperationType(index: index))
        }
        let canonicalName = AssistantIntentValidator.canonicalOperationType(rawName)
        guard !canonicalName.isEmpty else {
            return .failure(.missingOperationType(index: index))
        }

        var arguments: [String: Any] = [:]
        if let rawArguments = call["arguments"] {
            if let dictionary = rawArguments as? [String: Any] {
                arguments = dictionary
            } else if let text = rawArguments as? String,
                      let data = text.data(using: .utf8),
                      let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                arguments = decoded
            } else if !(rawArguments is NSNull) {
                return .failure(.invalidJSON)
            }
        } else {
            // 容错：部分模型把参数直接平铺在调用对象上，而不是放进 arguments。
            arguments = call
            for key in ["name", "tool", "type", "arguments"] {
                arguments.removeValue(forKey: key)
            }
        }

        arguments["type"] = canonicalName
        guard JSONSerialization.isValidJSONObject(arguments),
              let data = try? JSONSerialization.data(withJSONObject: arguments),
              let operation = try? JSONDecoder().decode(AssistantOperationDTO.self, from: data) else {
            return .failure(.invalidJSON)
        }
        return .success(operation)
    }

    private static func extractJSONCandidates(from text: String) -> [String] {
        let characters = Array(text)
        var candidates: [String] = []
        var depth = 0
        var startIndex: Int?
        var quote: Character?
        var escaped = false

        for (index, character) in characters.enumerated() {
            if depth == 0 {
                guard character == "{" || character == "[" else { continue }
                depth = 1
                startIndex = index
                quote = nil
                escaped = false
                continue
            }

            if let activeQuote = quote {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == activeQuote {
                    quote = nil
                }
                continue
            }

            if character == "\"" || character == "'" {
                quote = character
            } else if character == "{" || character == "[" {
                depth += 1
            } else if character == "}" || character == "]" {
                depth -= 1
                if depth == 0, let start = startIndex {
                    candidates.append(String(characters[start...index]))
                    startIndex = nil
                }
            }
        }
        return candidates
    }
}
