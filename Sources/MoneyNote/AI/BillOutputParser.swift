import Foundation

/// 从本地小模型的长输出中提取账单 JSON。
///
/// 小模型经常在 JSON 前后夹带说明、示例、Markdown 围栏或未闭合的 think 标签。
/// 这里只负责把“可能的账单对象”稳定提取出来，字段归一仍交给 `BillInfo.from(json:)`。
enum BillOutputParser {
    static func parse(_ content: String) -> [BillInfo] {
        extractJSONObjects(from: content).objects
    }

    /// 返回候选 JSON 对象供诊断或测试使用，不直接暴露给 UI。
    struct Extraction {
        let objects: [BillInfo]
        let usedTruncatedRecovery: Bool
        let ignoredExamples: Int
    }

    static func extractJSONObjects(from content: String) -> Extraction {
        let cleaned = visibleContent(from: content)
        let unclosedThinking = cleaned.unclosedThinking
        let scanned = scanBalancedCandidates(in: cleaned.text)
        let recovered = recoverTruncatedCandidates(from: cleaned.text)
        let balancedNonExamples = parseCandidates(scanned, preferExamples: false)
        let recoveredNonExamples = parseCandidates(recovered, preferExamples: false)
        let balancedExamples = parseCandidates(scanned, preferExamples: true)
        let recoveredExamples = parseCandidates(recovered, preferExamples: true)
        let allScanned = scanned + recovered
        let exampleCount = allScanned.filter(\.isExample).count

        var chosen: [ParsedCandidate] = []
        var usedTruncatedRecovery = false
        let lastBalancedPosition = balancedNonExamples.candidates.map(\.position).max()
        let enclosingRecovered = recoveredNonExamples.candidates
            .filter { $0.position <= (lastBalancedPosition ?? -1) }
            .max {
                $0.bills.count == $1.bills.count
                    ? $0.position > $1.position
                    : $0.bills.count < $1.bills.count
            }
        let recoveredAfterBalanced = recoveredNonExamples.candidates
            .filter { $0.position > (lastBalancedPosition ?? -1) }
        if let enclosingRecovered {
            // 未闭合数组/包装对象从更早的位置覆盖尾部截断项，恢复结果已包含内部完整账单。
            chosen = [enclosingRecovered]
            usedTruncatedRecovery = true
        } else if let trailingRecovered = recoveredAfterBalanced.max(by: { $0.position < $1.position }) {
            // 模型在先给出草稿/示例后又输出了真实结果，但最终对象被截断：
            // 草稿/示例已由上下文过滤；其余并列对象与末尾截断对象同属本次多笔结果。
            let preceding = balancedNonExamples.candidates
                .filter { $0.position < trailingRecovered.position }
            chosen = preceding + [trailingRecovered]
            usedTruncatedRecovery = true
        } else if !balancedNonExamples.candidates.isEmpty {
            chosen = balancedNonExamples.candidates
        } else if let recovered = recoveredNonExamples.candidates.max(by: { $0.position < $1.position }) {
            chosen = [recovered]
            usedTruncatedRecovery = true
        } else {
            let examples = (balancedExamples.candidates + recoveredExamples.candidates)
                .sorted { $0.position < $1.position }
            if let lastExample = examples.last {
                chosen = [lastExample]
                usedTruncatedRecovery = recoveredExamples.candidates.contains {
                    $0.position == lastExample.position
                }
            }
        }

        if unclosedThinking, chosen.count > 1 {
            chosen = Array(chosen.suffix(1))
        }

        let bills = chosen.flatMap(\.bills)
        return Extraction(
            objects: bills,
            usedTruncatedRecovery: usedTruncatedRecovery,
            ignoredExamples: max(0, exampleCount - (chosen.first?.isExample == true ? 1 : 0))
        )
    }

    /// 去掉模型思考区，只保留对用户可见的回答正文。
    static func visibleContent(from content: String) -> (text: String, unclosedThinking: Bool) {
        ModelOutputChannelDecoder.compatibilityVisibleContent(content)
    }

    private struct ParsedCandidate {
        let bills: [BillInfo]
        let position: Int
        let isExample: Bool
    }

    private struct ParseSelection {
        let candidates: [ParsedCandidate]
        let nonEmptyObjects: [BillInfo]
        let ignoredExamples: Int
    }

    private static func parseCandidates(
        _ scanned: [ScannedCandidate],
        preferExamples: Bool
    ) -> ParseSelection {
        let usable = scanned.filter { !preferExamples ? !$0.isExample : true }
        let excludedExamples = scanned.count - usable.count
        var results: [ParsedCandidate] = []
        for candidate in usable {
            let parsed = parseJSONFragment(candidate.fragment)
            guard !parsed.isEmpty else { continue }
            results.append(ParsedCandidate(
                bills: parsed,
                position: candidate.position,
                isExample: candidate.isExample
            ))
        }
        let nonEmpty = results.flatMap(\.bills)
        return ParseSelection(
            candidates: results,
            nonEmptyObjects: nonEmpty,
            ignoredExamples: excludedExamples
        )
    }

    private struct ScannedCandidate {
        let fragment: String
        let isExample: Bool
        let position: Int
    }

    /// 从长文本里按字符扫描平衡的花括号/方括号，并跳过字符串字面量中的括号。
    /// 每个成功闭合的顶层片段都会成为一个候选；遇到未闭合的杂散括号只前进一步，不吞掉后面的真实 JSON。
    private static func scanBalancedCandidates(in text: String) -> [ScannedCandidate] {
        let chars = Array(text)
        var candidates: [ScannedCandidate] = []
        var index = 0
        while index < chars.count {
            guard chars[index] == "{" || chars[index] == "[" else {
                index += 1
                continue
            }
            guard let end = matchingClose(in: chars, from: index) else {
                index += 1
                continue
            }
            let fragment = String(chars[index...end])
            let context = candidateContext(in: chars, before: index)
            let isExample = isDiscardableContext(context)
            candidates.append(ScannedCandidate(
                fragment: fragment,
                isExample: isExample,
                position: index
            ))
            index = end + 1
        }
        return candidates
    }

    private static func matchingClose(in chars: [Character], from start: Int) -> Int? {
        var stack: [Character] = []
        var index = start
        var inString = false
        var escaped = false
        while index < chars.count {
            let char = chars[index]
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
                index += 1
                continue
            }
            if char == "\"" {
                inString = true
            } else if char == "{" {
                stack.append("}")
            } else if char == "[" {
                stack.append("]")
            } else if char == "}" || char == "]" {
                guard stack.last == char else { return nil }
                stack.removeLast()
                if stack.isEmpty { return index }
            }
            index += 1
        }
        return nil
    }

    private static func recoverTruncatedCandidates(from text: String) -> [ScannedCandidate] {
        let chars = Array(text)
        var starts: [Int] = []
        for (index, char) in chars.enumerated() where char == "{" || char == "[" {
            starts.append(index)
        }
        var results: [ScannedCandidate] = []
        for start in starts.reversed().prefix(24) {
            // 只恢复未闭合片段。完整对象已经由平衡扫描处理，若在这里再次纳入，
            // 未闭合数组与其内部对象会重复产出同一笔账单。
            guard matchingClose(in: chars, from: start) == nil,
                  let closed = closeTruncatedFragment(in: chars, from: start) else {
                continue
            }
            let fragment = String(closed)
            let context = candidateContext(in: chars, before: start)
            let isExample = isDiscardableContext(context)
            results.append(ScannedCandidate(
                fragment: fragment,
                isExample: isExample,
                position: start
            ))
            if results.count >= 8 { break }
        }
        return results.sorted { $0.position < $1.position }
    }

    private static func isDiscardableContext(_ context: String) -> Bool {
        context.contains("示例")
            || context.contains("例如")
            || context.contains("草稿")
            || context.contains("example")
            || context.contains("draft")
            || context.contains("format")
            || context.contains("格式")
    }

    private static func candidateContext(in chars: [Character], before index: Int) -> String {
        guard index > 0 else { return "" }
        func lineBefore(_ end: Int) -> String {
            var cursor = end
            while cursor > 0, chars[cursor - 1].isNewline {
                cursor -= 1
            }
            let lineEnd = cursor
            while cursor > 0, !chars[cursor - 1].isNewline {
                cursor -= 1
            }
            return String(chars[cursor..<lineEnd]).trimmingCharacters(in: .whitespaces)
        }
        let current = lineBefore(index)
        let trimmedCurrent = current
            .replacingOccurrences(of: "```json", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespaces)
        if !trimmedCurrent.isEmpty {
            return String(current.suffix(48)).lowercased()
        }
        let firstLineStart: Int = {
            var cursor = index
            while cursor > 0, chars[cursor - 1].isNewline { cursor -= 1 }
            while cursor > 0, !chars[cursor - 1].isNewline { cursor -= 1 }
            return cursor
        }()
        return lineBefore(firstLineStart).suffix(48).lowercased()
    }

    private static func closeTruncatedFragment(
        in chars: [Character],
        from start: Int
    ) -> [Character]? {
        var stack: [Character] = []
        var result: [Character] = []
        var index = start
        var inString = false
        var escaped = false
        while index < chars.count {
            let char = chars[index]
            result.append(char)
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
                index += 1
                continue
            }
            if char == "\"" {
                inString = true
            } else if char == "{" {
                stack.append("}")
            } else if char == "[" {
                stack.append("]")
            } else if char == "}" || char == "]" {
                guard stack.last == char else { return nil }
                stack.removeLast()
                if stack.isEmpty { return result }
            }
            index += 1
        }
        guard !stack.isEmpty else { return nil }
        if inString { result.append("\"") }
        while let last = result.last, last.isWhitespace { result.removeLast() }
        if result.last == "," {
            result.removeLast()
        } else if result.last == ":" {
            result.append(contentsOf: "null")
        }
        for closing in stack.reversed() {
            result.append(closing)
        }
        return result
    }

    private static func parseJSONFragment(_ fragment: String) -> [BillInfo] {
        if let parsed = decodeObjects(fragment) {
            return materializeBills(from: parsed)
        }
        let repaired = repairLooseJSON(fragment)
        if repaired != fragment, let parsed = decodeObjects(repaired) {
            return materializeBills(from: parsed)
        }
        return []
    }

    private static func decodeObjects(_ fragment: String) -> [Any]? {
        guard let data = fragment.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        if let array = value as? [Any] {
            return array
        }
        if let object = value as? [String: Any] {
            return [object]
        }
        return nil
    }

    private static func materializeBills(from decoded: [Any]) -> [BillInfo] {
        var dictionaries: [[String: Any]] = []
        for value in decoded {
            appendBillDictionaries(value, to: &dictionaries)
        }
        return dictionaries.compactMap { dictionary in
            guard looksLikeBill(dictionary) else { return nil }
            return BillInfo.from(json: dictionary)
        }
    }

    private static func appendBillDictionaries(
        _ value: Any,
        to output: inout [[String: Any]]
    ) {
        if let array = value as? [Any] {
            for item in array {
                appendBillDictionaries(item, to: &output)
            }
            return
        }
        guard let object = value as? [String: Any] else { return }
        if let nested = wrapperValue(in: object) {
            if let array = nested as? [Any] {
                for item in array { appendBillDictionaries(item, to: &output) }
                return
            }
            appendBillDictionaries(nested, to: &output)
            return
        }
        output.append(object)
    }

    private static func wrapperValue(in object: [String: Any]) -> Any? {
        let wrapperKeys = [
            "bill", "bills", "transaction", "transactions", "transactionlist",
            "order", "orders", "result", "results", "entry", "entries",
            "data", "items", "收支明细", "账单", "交易", "交易列表",
        ]
        let normalized = Dictionary(uniqueKeysWithValues: object.map {
            (normalizeKey($0.key), $0.value)
        })
        for key in wrapperKeys {
            guard let value = normalized[normalizeKey(key)],
                  value is [String: Any] || value is [Any] else {
                continue
            }
            if !hasDirectBillKey(object) {
                return value
            }
        }
        return nil
    }

    private static func hasDirectBillKey(_ object: [String: Any]) -> Bool {
        let keys = Set(object.keys.map(normalizeKey))
        let known: Set<String> = [
            "amount", "time", "merchant", "productname", "product", "note",
            "category", "type", "account", "fromaccount", "toaccount",
            "tags", "tag", "currency", "confidence",
            "totalamount", "paidamount", "actualamount",
            "金额", "实付", "实付金额", "实付款", "时间", "商户", "商家", "交易方",
            "商品名", "商品名称", "分类", "类型", "账户",
        ]
        return !keys.isDisjoint(with: known)
    }

    private static func looksLikeBill(_ object: [String: Any]) -> Bool {
        let keys = Set(object.keys.map(normalizeKey))
        let amountKeys: Set<String> = [
            "amount", "total", "totalamount", "paid", "paidamount", "actualamount",
            "金额", "实付", "实付款", "实付金额",
        ]
        let identityKeys: Set<String> = [
            "merchant", "shop", "store", "商户", "商家", "交易方", "收款方",
            "店铺", "店铺名", "product", "productname", "商品", "商品名称", "商品名",
            "category", "分类", "type", "类型",
        ]
        let hasAmount = !keys.isDisjoint(with: amountKeys)
        let hasIdentity = !keys.isDisjoint(with: identityKeys)
        return hasAmount || hasIdentity && !keys.isDisjoint(with: ["note", "备注", "time", "时间"])
    }

    static func repairLooseJSON(_ source: String) -> String {
        var text = normalizeQuotesAndStrings(source)
        text = quoteBareKeys(text)
        text = quoteBareValues(text)
        // 去掉尾逗号，修复小模型最常见的最后一处语法错误。
        return replacing(pattern: #",\s*([}\]])"#, in: text, with: #"$1"#)
    }

    private static func quoteBareKeys(_ source: String) -> String {
        let chars = Array(source)
        var output = ""
        output.reserveCapacity(source.count + 16)
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if char == "\"" {
                copyQuotedString(from: chars, index: &index, to: &output)
                continue
            }
            guard char == "{" || char == "," else {
                output.append(char)
                index += 1
                continue
            }
            output.append(char)
            var cursor = index + 1
            while cursor < chars.count, chars[cursor].isWhitespace { cursor += 1 }
            let keyStart = cursor
            if cursor < chars.count, isBareKeyCharacter(chars[cursor], first: true) {
                cursor += 1
                while cursor < chars.count, isBareKeyCharacter(chars[cursor], first: false) {
                    cursor += 1
                }
                let keyEnd = cursor
                var afterKey = cursor
                while afterKey < chars.count, chars[afterKey].isWhitespace { afterKey += 1 }
                if afterKey < chars.count, chars[afterKey] == ":" {
                    output.append(contentsOf: chars[(index + 1)..<keyStart])
                    output.append("\"")
                    output.append(contentsOf: chars[keyStart..<keyEnd])
                    output.append("\"")
                    output.append(contentsOf: chars[keyEnd..<afterKey])
                    output.append(":")
                    index = afterKey + 1
                    continue
                }
            }
            index += 1
        }
        return output
    }

    private static func quoteBareValues(_ source: String) -> String {
        let chars = Array(source)
        var output = ""
        output.reserveCapacity(source.count + 16)
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if char == "\"" {
                copyQuotedString(from: chars, index: &index, to: &output)
                continue
            }
            output.append(char)
            index += 1
            guard char == ":" else { continue }
            while index < chars.count, chars[index].isWhitespace {
                output.append(chars[index])
                index += 1
            }
            guard index < chars.count else { break }
            let first = chars[index]
            if first == "\"" || first == "{" || first == "[" || first == "]" {
                continue
            }
            let valueStart = index
            while index < chars.count,
                  chars[index] != ",",
                  chars[index] != "}",
                  chars[index] != "]",
                  !chars[index].isNewline {
                index += 1
            }
            let rawValue = String(chars[valueStart..<index])
                .trimmingCharacters(in: .whitespaces)
            if rawValue.isEmpty { continue }
            let lower = rawValue.lowercased()
            if lower == "true" || lower == "false" || lower == "null" || Double(rawValue) != nil {
                output.append(contentsOf: chars[valueStart..<index])
                continue
            }
            // 退回冒号后的空白位置，写入引用后的值，保证原空格布局不变。
            let trimmedEnd = chars[valueStart..<index].lastIndex(where: { !$0.isWhitespace }) ?? valueStart
            let trailingWhitespaceStart = min(index, trimmedEnd + 1)
            output.append("\"")
            output.append(escapeJSONString(rawValue))
            output.append("\"")
            if trailingWhitespaceStart < index {
                output.append(contentsOf: chars[trailingWhitespaceStart..<index])
            }
        }
        return output
    }

    private static func copyQuotedString(
        from chars: [Character],
        index: inout Int,
        to output: inout String
    ) {
        output.append(chars[index])
        index += 1
        var escaped = false
        while index < chars.count {
            let current = chars[index]
            output.append(current)
            index += 1
            if escaped {
                escaped = false
            } else if current == "\\" {
                escaped = true
            } else if current == "\"" {
                return
            }
        }
    }

    private static func isBareKeyCharacter(_ char: Character, first: Bool) -> Bool {
        if char == "_" || char.isLetter { return true }
        return !first && (char.isNumber || char == "-")
    }

    private static func normalizeQuotesAndStrings(_ source: String) -> String {
        let chars = Array(source)
        var output = ""
        output.reserveCapacity(source.count + 16)
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if char == "\"" {
                output.append(char)
                index += 1
                var escaped = false
                while index < chars.count {
                    let current = chars[index]
                    output.append(current)
                    index += 1
                    if escaped {
                        escaped = false
                    } else if current == "\\" {
                        escaped = true
                    } else if current == "\"" {
                        break
                    }
                }
                continue
            }
            if char == "'" {
                // 将单引号字符串整体转为 JSON 双引号字符串。
                var value = ""
                index += 1
                var escaped = false
                while index < chars.count {
                    let current = chars[index]
                    if escaped {
                        value.append(current)
                        escaped = false
                    } else if current == "\\" {
                        escaped = true
                    } else if current == "'" {
                        index += 1
                        break
                    } else {
                        value.append(current)
                    }
                    index += 1
                }
                output.append("\"")
                output.append(escapeJSONString(value))
                output.append("\"")
                continue
            }
            if char == "“" || char == "”" {
                output.append("\"")
            } else if char == "‘" || char == "’" {
                output.append("\"")
            } else {
                output.append(char)
            }
            index += 1
        }
        return output
    }

    private static func escapeJSONString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
    }

    private static func replacing(
        pattern: String,
        in text: String,
        with template: String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func normalizeKey(_ key: String) -> String {
        key
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
    }
}
