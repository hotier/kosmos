import Foundation

/// 综合回答的确定性事实一致性守卫。
/// 模型生成的回答里出现的金额、占比、汇总笔数必须能在账本事实中找到对应数值；
/// 一旦发现编造或自算错误的数字，调用方应回退到确定性查询结果。
enum AssistantAnswerConsistencyGuard {
    private struct AllowedFacts {
        var amounts: [Double] = []
        var percents: [Double] = []
        var counts: [Int] = []
    }

    /// 返回 nil 表示未发现不一致；返回非 nil 为可读的问题说明（用于日志/提示）。
    static func check(answer: String, factsJSON: String) -> String? {
        guard let data = factsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        var allowed = AllowedFacts()
        collect(object, allowed: &allowed)
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        let amountValues = matches(
            in: text,
            pattern: #"(?:[¥￥]\s*(\d+(?:\.\d+)?))|(?:(\d+(?:\.\d+)?)\s*元)"#
        ).compactMap { Double($0) }
        for value in amountValues {
            if !allowed.amounts.contains(where: { abs($0 - value) < 0.011 }) {
                return String(format: "回答中的金额 %.2f 元未出现在账本事实中", value)
            }
        }

        // 只有在事实里确实给出占比（分类统计）时才逐项校验百分比。
        if !allowed.percents.isEmpty {
            let percentValues = matches(
                in: text,
                pattern: #"(\d+(?:\.\d+)?)\s*[%％]"#
            ).compactMap { Double($0) }
            for value in percentValues {
                if !allowed.percents.contains(where: { abs($0 - value) < 0.15 }) {
                    return String(format: "回答中的占比 %.1f%% 与账本事实不一致", value)
                }
            }
        }

        // 汇总笔数：只校验“共/合计/总计/发生 N 笔”这类明确断言。
        if !allowed.counts.isEmpty {
            let countValues = matches(
                in: text,
                pattern: #"(?:共发生|一共发生|共|一共|合计|总计|总共|发生)\s*(\d+)\s*笔"#
            ).compactMap { Int($0) }
            for value in countValues {
                if !allowed.counts.contains(value) {
                    return "回答中的汇总笔数 \(value) 笔未出现在账本事实中"
                }
            }
        }
        return nil
    }

    private static func collect(_ value: Any, allowed: inout AllowedFacts) {
        if let dictionary = value as? [String: Any] {
            for (key, child) in dictionary {
                if let number = numeric(child) {
                    let lowered = key.lowercased()
                    if lowered.hasSuffix("cents") {
                        allowed.amounts.append(number / 100)
                    } else if lowered == "sharepercent" {
                        allowed.percents.append(number)
                    } else if lowered.hasSuffix("count") || lowered == "count" {
                        allowed.counts.append(Int(number))
                    }
                    continue
                }
                collect(child, allowed: &allowed)
            }
        } else if let array = value as? [Any] {
            for child in array {
                collect(child, allowed: &allowed)
            }
        }
    }

    private static func numeric(_ value: Any) -> Double? {
        if value is Bool { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    private static func matches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            for group in 1..<match.numberOfRanges {
                if let range = Range(match.range(at: group), in: text) {
                    return String(text[range])
                }
            }
            return nil
        }
    }
}
