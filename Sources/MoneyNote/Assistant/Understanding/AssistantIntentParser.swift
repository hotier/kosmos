import Foundation

enum AssistantIntentParseError: Error, Equatable, LocalizedError, Sendable {
    case outputEmpty
    case outputTooLong(maxCharacters: Int)
    case jsonNotFound
    case invalidJSON
    case unsupportedRoot
    case emptyOperations
    case tooManyOperations(count: Int, max: Int)
    case missingOperationType(index: Int)

    var errorDescription: String? {
        switch self {
        case .outputEmpty:
            return "模型没有输出可用的意图 JSON"
        case .outputTooLong(let maxCharacters):
            return "模型输出超过 \(maxCharacters) 字符上限"
        case .jsonNotFound, .invalidJSON:
            return "模型输出不是完整、合法的 JSON"
        case .unsupportedRoot:
            return "模型输出的 JSON 结构不受支持"
        case .emptyOperations:
            return "模型没有给出任何操作"
        case .tooManyOperations(let count, let max):
            return "模型一次给出了 \(count) 个操作，超过上限 \(max)"
        case .missingOperationType(let index):
            return "第 \(index + 1) 个操作缺少 type"
        }
    }
}

/// 只负责把模型文本安全解码为意图契约，不执行任何账本操作。
enum AssistantIntentParser {
    static let maxOperations = 6
    static let maxOutputCharacters = 12_000

    static func parse(_ rawOutput: String) -> Result<AssistantIntentEnvelope, AssistantIntentParseError> {
        guard rawOutput.count <= maxOutputCharacters else {
            return .failure(.outputTooLong(maxCharacters: maxOutputCharacters))
        }

        let answer = splitThink(rawOutput).answer
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return .failure(.outputEmpty) }

        let candidates = extractJSONCandidates(from: answer)
        guard !candidates.isEmpty else { return .failure(.jsonNotFound) }

        var lastError: AssistantIntentParseError = .invalidJSON
        for candidate in candidates {
            switch decodeCandidate(candidate) {
            case .success(let envelope):
                return .success(envelope)
            case .failure(let error):
                lastError = error
            }
        }
        return .failure(lastError)
    }

    static func parseThrowing(_ rawOutput: String) throws -> AssistantIntentEnvelope {
        switch parse(rawOutput) {
        case .success(let envelope):
            return envelope
        case .failure(let error):
            throw error
        }
    }

    /// 仅对明确的通用建议/寒暄问题接受纯文本兜底，避免把账本问题中的自然语言数字当成事实。
    static func plainTextReplyFallback(rawOutput: String,
                                       question: String,
                                       categories: [Category] = []) -> AssistantIntentEnvelope? {
        let output = splitThink(rawOutput).answer
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !output.isEmpty, output.count <= 600,
              !output.contains("{"), !output.contains("}") else {
            return nil
        }
        guard AssistantRequestRouter.route(
            question,
            categories: categories
        ) == .general else {
            return nil
        }

        let advisory = ["怎么", "如何", "建议", "省钱", "理财", "技巧", "方法", "你好", "谢谢"]
        let ledgerOrAction = [
            "记账", "记一笔", "记一下", "删除", "删掉", "修改", "设置", "预算",
            "上个月", "上上个月", "本月", "这个月", "今天", "昨天", "今年", "去年",
            "查", "多少", "几笔", "流水", "交易", "余额", "收入", "支出", "开销",
            "花费", "分类", "账户",
        ]
        guard advisory.contains(where: question.contains),
              !ledgerOrAction.contains(where: question.contains) else {
            return nil
        }
        return AssistantIntentEnvelope(operations: [
            AssistantOperationDTO(type: "reply", text: String(output.prefix(600))),
        ])
    }

    /// 账本路由下的 `reply` 只能是请求补充槽位，不能替代事实查询直接给出财务结论。
    static func isSafeLedgerClarification(_ raw: String) -> Bool {
        let text = splitThink(raw).answer
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 240 else { return false }
        guard text.range(
            of: #"[¥￥]|\d+(?:\.\d+)?\s*(?:元|块|%|％)"#,
            options: .regularExpression
        ) == nil else {
            return false
        }
        let declarativeCues = [
            "建议", "推荐", "据统计", "数据显示", "统计显示", "合计为", "总共为",
            "支出为", "收入为", "余额为", "最高的是", "最多的是",
        ]
        if declarativeCues.contains(where: text.contains) { return false }
        let conclusionOrAdviceCues = [
            "多少钱", "多少", "几笔", "几个", "最高", "最低", "最多", "最少",
            "总额", "排行", "排名", "怎么样", "怎么",
            "如何", "为什么", "建议", "推荐", "省钱", "节省", "分析", "预测",
            "优化", "方案", "合理", "是否", "能否", "可否", "该不该", "值不值",
            "对吗", "占多数", "居首", "占比", "总计", "一共", "共计", "达到",
        ]
        if conclusionOrAdviceCues.contains(where: text.contains) { return false }

        let requestCues = [
            "请补充", "请说明", "请告诉", "请明确", "请问", "需要先说明",
            "需要你补充", "缺少", "无法确定", "不确定", "你是指", "你想查",
            "你要查", "想查哪", "想看哪", "请先说明",
        ]
        let slotCues = [
            "哪个月", "哪一天", "哪一周", "哪一年", "哪一类", "哪一种",
            "哪笔", "哪个账户", "哪个分类", "什么时间", "什么日期", "什么范围",
            "月份", "时间范围", "日期", "分类", "类别", "账户", "金额", "交易",
            "时间", "范围", "查询范围", "预算月份",
        ]
        return requestCues.contains(where: text.contains)
            && slotCues.contains(where: text.contains)
    }

    /// 账本路由不把模型生成的澄清原文透传给用户，只据其槽位选择一个固定文案。
    static func safeLedgerClarification(for raw: String) -> String? {
        guard isSafeLedgerClarification(raw) else { return nil }
        let text = splitThink(raw).answer
        if ["月份", "哪个月", "时间", "日期", "范围"].contains(where: text.contains) {
            return "请补充要查询的时间范围，例如“上个月”或“12月10日”。"
        }
        if ["分类", "类别", "哪一类", "哪种"].contains(where: text.contains) {
            return "请补充要查询的分类或交易用途。"
        }
        if ["账户", "付款方式"].contains(where: text.contains) {
            return "请补充要查询的账户名称。"
        }
        return "请补充本次查询所需的条件，例如时间、分类、账户或交易范围。"
    }

    /// 兼容整段原始文本的拆段入口；真实模型流使用统一通道解码器。
    static func splitThink(_ raw: String) -> (thinking: String, answer: String) {
        ModelOutputChannelDecoder.compatibilitySplit(raw)
    }

    /// 只提取字符串和嵌套层级都闭合的顶层 JSON 容器，避免误截半个对象，
    /// 也避免把顶层数组拆成多个对象后只执行第一项。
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

    private static func decodeCandidate(
        _ candidate: String
    ) -> Result<AssistantIntentEnvelope, AssistantIntentParseError> {
        let normalized = normalizeLooseJSON(candidate)
        var variants = [candidate]
        if normalized != candidate { variants.append(normalized) }

        var lastError: AssistantIntentParseError = .invalidJSON
        for variant in variants {
            switch decodeVariant(variant) {
            case .success(let envelope):
                return .success(envelope)
            case .failure(let error):
                lastError = error
            }
        }
        return .failure(lastError)
    }

    private static func decodeVariant(
        _ json: String
    ) -> Result<AssistantIntentEnvelope, AssistantIntentParseError> {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return .failure(.invalidJSON)
        }

        let decoder = JSONDecoder()
        do {
            let envelope: AssistantIntentEnvelope
            if let dictionary = object as? [String: Any] {
                if dictionary["operations"] != nil {
                    envelope = try decoder.decode(AssistantIntentEnvelope.self, from: data)
                } else if dictionary["type"] is String {
                    // 容错：小模型偶尔直接给单个 operation，补一层 envelope。
                    let operation = try decoder.decode(AssistantOperationDTO.self, from: data)
                    envelope = AssistantIntentEnvelope(operations: [operation])
                } else {
                    return .failure(.unsupportedRoot)
                }
            } else if object is [Any] {
                let operations = try decoder.decode([AssistantOperationDTO].self, from: data)
                envelope = AssistantIntentEnvelope(operations: operations)
            } else {
                return .failure(.unsupportedRoot)
            }

            var normalized = envelope
            for index in normalized.operations.indices {
                normalized.operations[index].type = normalized.operations[index].type
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return validateStructure(normalized)
        } catch {
            return .failure(.invalidJSON)
        }
    }

    private static func validateStructure(
        _ envelope: AssistantIntentEnvelope
    ) -> Result<AssistantIntentEnvelope, AssistantIntentParseError> {
        guard !envelope.operations.isEmpty else { return .failure(.emptyOperations) }
        guard envelope.operations.count <= maxOperations else {
            return .failure(.tooManyOperations(count: envelope.operations.count, max: maxOperations))
        }
        for (index, operation) in envelope.operations.enumerated() where operation.type.isEmpty {
            return .failure(.missingOperationType(index: index))
        }
        return .success(envelope)
    }

    /// 小模型常见 Python dict 写法：单引号、None/True/False 和尾随逗号。
    /// 供工具调用解析器复用的宽松 JSON 归一化（单引号、None/True/False、尾随逗号）。
    static func normalizeLooseJSON(_ source: String) -> String {
        let characters = Array(source)
        var output = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        var index = 0

        while index < characters.count {
            let character = characters[index]

            if inSingle {
                if escaped {
                    switch character {
                    case "'": output.append("'")
                    case "\"": output.append("\\\"")
                    case "\\": output.append("\\\\")
                    case "n": output.append("\\n")
                    case "r": output.append("\\r")
                    case "t": output.append("\\t")
                    case "u": output.append("\\u")
                    default: output.append(character)
                    }
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "'" {
                    output.append("\"")
                    inSingle = false
                } else if character == "\"" {
                    output.append("\\\"")
                } else {
                    appendEscapedNewlineIfNeeded(character, to: &output)
                }
                index += 1
                continue
            }

            if inDouble {
                output.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inDouble = false
                }
                index += 1
                continue
            }

            switch character {
            case "'":
                inSingle = true
                output.append("\"")
            case "\"":
                inDouble = true
                output.append(character)
            case "}", "]":
                removeTrailingComma(from: &output)
                output.append(character)
            default:
                if character.isLetter || character == "_" {
                    var end = index
                    while end < characters.count,
                          characters[end].isLetter || characters[end] == "_" {
                        end += 1
                    }
                    let token = String(characters[index..<end])
                    switch token {
                    case "None": output.append("null")
                    case "True": output.append("true")
                    case "False": output.append("false")
                    default: output.append(token)
                    }
                    index = end
                    continue
                }
                output.append(character)
            }
            index += 1
        }
        return output
    }

    private static func appendEscapedNewlineIfNeeded(_ character: Character, to output: inout String) {
        switch character {
        case "\n": output.append("\\n")
        case "\r": output.append("\\r")
        case "\t": output.append("\\t")
        default: output.append(character)
        }
    }

    private static func removeTrailingComma(from output: inout String) {
        var cursor = output.endIndex
        while cursor > output.startIndex {
            let previous = output.index(before: cursor)
            let character = output[previous]
            if character == " " || character == "\n" || character == "\r" || character == "\t" {
                cursor = previous
                continue
            }
            if character == "," {
                output.remove(at: previous)
            }
            return
        }
    }
}
