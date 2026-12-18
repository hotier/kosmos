import Foundation

/// 清除模型偶尔复述的内部查询名、字段名和来源说明，同时保留正常中文与 Markdown。
enum AssistantAnswerOutputSanitizer {
    private static let regexCache = RegexCache()

    static func sanitize(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        text = replace(
            text,
            pattern: #"(?is)<think\b[^>]*>.*?(?:</think>|$)"#,
            with: ""
        )
        text = replace(text, pattern: #"(?i)</?think\b[^>]*>"#, with: "")

        // 模型若直接吐出含内部字段的 JSON 代码块，整块隐藏，避免把机器结构当答案。
        text = replace(
            text,
            pattern: #"(?is)```(?:json)?\s*[\[{].*?(?:Cents|sharePercent|query_|matchingCount|operationType|payloadJSON).*?[\]}]\s*```"#,
            with: ""
        )
        text = replace(
            text,
            pattern: #"(?m)^\s*(?:operationType|payloadJSON|facts|incomeCents|expenseCents|balanceCents|amountCents|totalCents|sharePercent|matchingCount|totalMatchingCount|rows)\s*[:：].*$"#,
            with: ""
        )

        // 「来自 query_summary 的 incomeCents」这类来源注记整段移除；真正的中文来源句不受影响。
        let internalID = #"(?:[A-Za-z_]+Cents|query_[A-Za-z0-9_]+|list_[A-Za-z0-9_]+|search_transactions|sharePercent|matchingCount|totalMatchingCount|totalRowCount|shownRowCount|shownTransactionCount|truncated|payloadJSON|operationType)"#
        text = replace(
            text,
            pattern: "[（(][^（）()\\n]*\(internalID)[^（）()\\n]*[）)]",
            with: ""
        )
        // 流式阶段先隐藏尚未闭合的来源括号，最终文本到达后自然恢复普通内容。
        text = replace(
            text,
            pattern: "[（(][^（）()\\n]*\(internalID)[^）)\\n]*$",
            with: ""
        )
        text = replace(
            text,
            pattern: #"(?:\s*[，,；;]\s*)?(?:数据)?来自\s*`?(?:query_|list_|search_)[A-Za-z0-9_]+`?(?:\s*(?:的|中的|里的)\s*`?[A-Za-z_]+Cents`?)?"#,
            with: ""
        )

        let fieldMappings: [(String, String)] = [
            ("incomeCents", "收入"),
            ("expenseCents", "支出"),
            ("balanceCents", "结余"),
            ("transferCents", "转账金额"),
            ("amountCents", "金额"),
            ("totalCents", "合计"),
            ("spentCents", "已用金额"),
            ("remainingCents", "剩余金额"),
            ("totalBudgetCents", "总预算"),
            ("totalBalanceCents", "总余额"),
            ("sharePercent", "占比"),
            ("totalMatchingCount", "匹配笔数"),
            ("matchingCount", "匹配笔数"),
            ("totalRowCount", "总条数"),
            ("shownRowCount", "展示条数"),
            ("shownTransactionCount", "展示笔数"),
            ("shownMonthCount", "展示月份数"),
            ("transferCount", "转账笔数"),
            ("incomeCount", "收入笔数"),
            ("expenseCount", "支出笔数"),
            ("accountCount", "账户数"),
            ("budgetCategoryCount", "预算分类数"),
            ("operationType", ""),
            ("payloadJSON", ""),
        ]
        for (field, label) in fieldMappings {
            text = replace(
                text,
                pattern: "`?\\b\(NSRegularExpression.escapedPattern(for: field))\\b`?",
                with: label,
                options: [.caseInsensitive]
            )
        }
        text = replace(
            text,
            pattern: #"\b([A-Za-z]+)Cents\b"#,
            with: "金额",
            options: [.caseInsensitive]
        )

        let queryNames = [
            "query_summary", "query_categories", "query_top", "query_transactions",
            "query_monthly_trend", "search_transactions", "list_recent",
            "list_categories", "list_accounts", "query_budget",
        ]
        for queryName in queryNames {
            text = replace(
                text,
                pattern: "`?\\b\(NSRegularExpression.escapedPattern(for: queryName))\\b`?\\s*(?:的|中的|里的)?\\s*",
                with: "",
                options: [.caseInsensitive]
            )
        }

        let enumMappings: [(String, String)] = [
            ("income", "收入"),
            ("expense", "支出"),
            ("transfer", "转账"),
            ("balance", "结余"),
            ("both", "收支"),
        ]
        for (token, label) in enumMappings {
            text = replace(
                text,
                pattern: #"(?<![A-Za-z0-9_])\b\#(token)\b(?![A-Za-z0-9_])"#,
                with: label,
                options: [.caseInsensitive]
            )
        }

        // Prompt 固定标题若被模型回显，删除整行。
        text = replace(
            text,
            pattern: #"(?m)^\s*(?:当前账本|查询范围|用户问题|最近会话（仅作上下文）|事实\s*(?:JSON|数据)|账本事实)\s*[:：].*$"#,
            with: "",
            options: [.caseInsensitive]
        )

        text = replace(text, pattern: #"[ \t]+(?=[，。；：,.;:!?！？])"#, with: "")
        text = replace(text, pattern: #"(?:（\s*）|\(\s*\)|``)"#, with: "")
        text = replace(text, pattern: #"[，,]\s*([。；;，,])"#, with: "$1")
        text = replace(text, pattern: #"[：:]\s*([。；;，,])"#, with: "$1")
        text = replace(text, pattern: #"[ \t]+\n"#, with: "\n")
        text = replace(text, pattern: #"\n[ \t]+\n"#, with: "\n\n")
        text = replace(text, pattern: #"\n{3,}"#, with: "\n\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replace(
        _ text: String,
        pattern: String,
        with replacement: String,
        options: NSRegularExpression.Options = []
    ) -> String {
        guard let regex = regexCache.regex(pattern: pattern, options: options) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(
            in: text,
            options: [],
            range: range,
            withTemplate: replacement
        )
    }

    private final class RegexCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: NSRegularExpression] = [:]

        func regex(
            pattern: String,
            options: NSRegularExpression.Options
        ) -> NSRegularExpression? {
            let key = "\(options.rawValue)|\(pattern)"
            lock.lock()
            if let cached = storage[key] {
                lock.unlock()
                return cached
            }
            lock.unlock()
            guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            lock.lock()
            storage[key] = compiled
            lock.unlock()
            return compiled
        }
    }
}

/// 把稳定的事实快照转换成模型可直接阅读的中文事实，避免把内部字段名喂给模型后被复述。
enum AssistantModelFacingFactFormatter {
    static func format(_ factsJSON: String) -> String? {
        guard let data = factsJSON.data(using: .utf8),
              let snapshots = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !snapshots.isEmpty else {
            return nil
        }

        var sections: [String] = []
        for snapshot in snapshots {
            guard let facts = snapshot["facts"] as? [String: Any] else { continue }
            let operation = snapshot["operationType"] as? String ?? ""
            let title = operationTitles[operation] ?? "账本结果"
            var lines = ["【\(title)】"]
            appendObjectLines(facts, operation: operation, indent: "", to: &lines)
            sections.append(lines.joined(separator: "\n"))
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    private static let operationTitles: [String: String] = [
        "query_summary": "收支汇总",
        "query_categories": "分类统计",
        "query_top": "大额排行",
        "query_transactions": "明细查询",
        "query_monthly_trend": "月度趋势",
        "search_transactions": "明细搜索",
        "list_recent": "最近记录",
        "list_categories": "分类列表",
        "list_accounts": "账户列表",
        "query_budget": "预算查询",
    ]

    private static let keyOrder = [
        "title", "name", "bookName", "book", "category", "account", "merchant",
        "productName", "note", "tags", "kind", "type", "month", "date", "time",
        "start", "end", "range", "timeScope", "filters", "query",
        "matchingCount", "totalMatchingCount", "totalRowCount", "shownRowCount",
        "shownTransactionCount", "shownMonthCount", "count", "truncated", "limit",
        "incomeCents", "income", "incomeCount",
        "expenseCents", "expense", "expenseCount",
        "balanceCents", "transferCents", "transferCount",
        "totalCents", "amountCents", "sharePercent",
        "totalBudgetCents", "spentCents", "remainingCents",
        "totalBalanceCents", "accountCount", "budgetCategoryCount",
        "rows", "transactions", "accounts", "categoryBudgets",
    ]

    private static let labels: [String: String] = [
        "title": "标题",
        "name": "名称",
        "book": "账本",
        "bookName": "账本",
        "category": "分类",
        "account": "账户",
        "merchant": "交易商户",
        "productName": "商品名",
        "note": "备注",
        "tags": "标签",
        "kind": "收支方向",
        "type": "交易类型",
        "month": "月份",
        "date": "日期",
        "time": "时间",
        "start": "开始日期",
        "end": "结束日期",
        "range": "时间范围",
        "timeScope": "时间范围",
        "filters": "筛选条件",
        "query": "查询内容",
        "matchingCount": "匹配笔数",
        "totalMatchingCount": "匹配笔数",
        "totalRowCount": "总条数",
        "shownRowCount": "展示条数",
        "shownTransactionCount": "展示笔数",
        "shownMonthCount": "展示月份数",
        "count": "笔数",
        "truncated": "结果已截断",
        "limit": "数量上限",
        "incomeCents": "收入",
        "income": "收入分类",
        "incomeCount": "收入笔数",
        "expenseCents": "支出",
        "expense": "支出分类",
        "expenseCount": "支出笔数",
        "balanceCents": "结余",
        "transferCents": "转账金额",
        "transferCount": "转账笔数",
        "totalCents": "合计",
        "amountCents": "金额",
        "sharePercent": "占比",
        "totalBudgetCents": "总预算",
        "spentCents": "已用金额",
        "remainingCents": "剩余金额",
        "totalBalanceCents": "总余额",
        "accountCount": "账户数",
        "budgetCategoryCount": "预算分类数",
        "rows": "分类明细",
        "transactions": "交易明细",
        "accounts": "账户明细",
        "categoryBudgets": "分类预算",
    ]

    private static let skippedKeys: Set<String> = [
        "id", "accountId", "categoryId", "bookId",
    ]

    private static func appendObjectLines(
        _ object: [String: Any],
        operation: String,
        indent: String,
        to lines: inout [String]
    ) {
        let keys = orderedKeys(in: object)
        for key in keys where !skippedKeys.contains(key) {
            guard let value = object[key], !(value is NSNull) else { continue }
            if let array = value as? [[String: Any]] {
                let sectionLabel: String
                switch key {
                case "rows":
                    sectionLabel = operation == "query_monthly_trend" ? "月度明细" : "分类明细"
                case "transactions":
                    sectionLabel = "交易明细"
                case "accounts":
                    sectionLabel = "账户明细"
                case "categoryBudgets":
                    sectionLabel = "分类预算"
                default:
                    sectionLabel = labels[key] ?? key
                }
                guard !array.isEmpty else { continue }
                lines.append("\(indent)\(sectionLabel)：")
                for (index, item) in array.enumerated() {
                    var parts: [String] = []
                    for itemKey in orderedKeys(in: item) where !skippedKeys.contains(itemKey) {
                        if let raw = item[itemKey], let rendered = renderScalar(key: itemKey, value: raw) {
                            let label = labels[itemKey] ?? itemKey
                            parts.append("\(label)：\(rendered)")
                        }
                    }
                    guard !parts.isEmpty else { continue }
                    lines.append("\(indent)  \(index + 1). \(parts.joined(separator: "；"))")
                }
            } else if let nested = value as? [String: Any] {
                var parts: [String] = []
                for nestedKey in orderedKeys(in: nested) where !skippedKeys.contains(nestedKey) {
                    if let raw = nested[nestedKey],
                       let rendered = renderScalar(key: nestedKey, value: raw) {
                        let label = labels[nestedKey] ?? nestedKey
                        parts.append("\(label)：\(rendered)")
                    }
                }
                guard !parts.isEmpty else { continue }
                lines.append("\(indent)\((labels[key] ?? key))：\(parts.joined(separator: "；"))")
            } else if let array = value as? [String] {
                guard !array.isEmpty else { continue }
                lines.append("\(indent)\((labels[key] ?? key))：\(array.joined(separator: "、"))")
            } else if let rendered = renderScalar(key: key, value: value) {
                lines.append("\(indent)\((labels[key] ?? key))：\(rendered)")
            }
        }
    }

    private static func orderedKeys(in object: [String: Any]) -> [String] {
        let rank = Dictionary(uniqueKeysWithValues: keyOrder.enumerated().map { ($1, $0) })
        return object.keys.sorted {
            let left = rank[$0] ?? Int.max
            let right = rank[$1] ?? Int.max
            return left == right ? $0 < $1 : left < right
        }
    }

    private static func renderScalar(key: String, value: Any) -> String? {
        if key == "truncated" {
            if let flag = value as? Bool {
                return flag ? "是" : "否"
            }
            if let number = value as? NSNumber {
                return number.intValue == 0 ? "否" : "是"
            }
        }
        if key.hasSuffix("Cents"), let number = numericValue(value) {
            return String(
                format: "%.2f 元",
                locale: Locale(identifier: "en_US_POSIX"),
                number / 100
            )
        }
        if key == "sharePercent", let number = numericValue(value) {
            return String(
                format: "%.1f%%",
                locale: Locale(identifier: "en_US_POSIX"),
                number
            )
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return displayString(for: key, value: trimmed)
        }
        if let number = value as? NSNumber {
            if value is Bool { return number.boolValue ? "是" : "否" }
            return number.stringValue
        }
        if let numbers = value as? [NSNumber] {
            return numbers.map(\.stringValue).joined(separator: "、")
        }
        return String(describing: value)
    }

    private static func numericValue(_ value: Any) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private static func displayString(for key: String, value: String) -> String {
        if key == "kind" || key == "type" {
            switch value.lowercased() {
            case "income", "收入": return "收入"
            case "expense", "支出": return "支出"
            case "transfer", "转账": return "转账"
            case "both", "all", "全部", "全部收支": return "全部收支"
            case "balance", "结余": return "结余"
            default: return value
            }
        }
        if key == "timeScope", value.lowercased() == "all_time" {
            return "全部时间"
        }
        if key == "tags" {
            return value.replacingOccurrences(of: ",", with: "、")
        }
        return value
    }
}
