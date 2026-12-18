import Foundation

struct AssistantIntentValidationError: Error, Equatable, LocalizedError, Sendable {
    let code: String
    let message: String

    var errorDescription: String? { message }

    static func issue(_ code: String, _ message: String) -> AssistantIntentValidationError {
        AssistantIntentValidationError(code: code, message: message)
    }
}

/// 在执行任何账本操作前规范化并校验模型/规则层产出的意图。
/// 这里只做确定性的语义校验，不读取 `Date()`、账本数据或分类/账户清单。
enum AssistantIntentValidator {
    static let maxOperations = 6
    static let maxAmount = 100_000_000.0
    static let maxReplyLength = 4_000

    private static let readOperations: Set<String> = [
        "query_summary", "query_categories", "query_top",
        "search_transactions", "list_recent", "list_categories",
        "list_accounts", "query_budget", "query_transactions",
        "query_monthly_trend",
    ]
    private static let writeOperations: Set<String> = [
        "add_transaction", "update_transaction", "delete_transaction", "set_budget",
    ]

    static func validate(_ envelope: AssistantIntentEnvelope) throws(AssistantIntentValidationError) -> AssistantIntentEnvelope {
        guard !envelope.operations.isEmpty else {
            throw .issue("empty_intent", "没有识别出要执行的查账或记账操作。")
        }
        guard envelope.operations.count <= maxOperations else {
            throw .issue("too_many_operations", "一次最多执行 \(maxOperations) 个查账操作。")
        }

        var operations: [AssistantOperationDTO] = []
        operations.reserveCapacity(envelope.operations.count)
        for (index, operation) in envelope.operations.enumerated() {
            operations.append(try normalize(operation, index: index + 1))
        }

        let replyCount = operations.filter { $0.type == "reply" }.count
        if replyCount > 1 || (replyCount == 1 && operations.count > 1) {
            throw .issue("reply_must_be_standalone", "普通回复不能和其他操作混在一起。")
        }

        let writeCount = operations.filter { writeOperations.contains($0.type) }.count
        guard writeCount <= 1 else {
            throw .issue("too_many_writes", "一次只能准备一个写入操作。")
        }
        if writeCount == 1 && operations.count != 1 {
            throw .issue("write_must_be_standalone", "修改账本的操作需要单独确认，不能和查询混在一起。")
        }

        let knownCount = operations.filter {
            readOperations.contains($0.type) || writeOperations.contains($0.type) || $0.type == "reply"
        }.count
        guard knownCount == operations.count else {
            throw .issue("unsupported_operation", "包含暂不支持的助手操作。")
        }

        return AssistantIntentEnvelope(operations: operations)
    }

    private static func normalize(_ original: AssistantOperationDTO,
                                   index: Int) throws(AssistantIntentValidationError) -> AssistantOperationDTO {
        var op = original
        let type = canonicalOperationType(original.type)
        guard !type.isEmpty else {
            throw .issue("missing_operation", "第 \(index) 个操作缺少类型。")
        }
        op.type = type

        switch type {
        case "query_summary":
            try normalizeRange(&op, required: true, context: "汇总查询")
            op.kind = try normalizeKind(op.kind, allowed: [nil, "expense", "income", "transfer", "both", "balance"])
        case "query_categories":
            try normalizeRangeIfPresent(&op)
            op.kind = try normalizeKind(op.kind, allowed: [nil, "expense", "income"])
            try normalizeOptionalQueryFilters(&op)
            if let limit = op.limit {
                guard (1...10).contains(limit) else {
                    throw .issue("invalid_limit", "分类查询数量需要在 1 到 10 之间。")
                }
            }
        case "query_top":
            try normalizeRange(&op, required: true, context: "大额交易查询")
            op.kind = try normalizeKind(op.kind, allowed: [nil, "expense", "income"])
            if let limit = op.limit {
                guard (1...10).contains(limit) else {
                    throw .issue("invalid_limit", "大额交易数量需要在 1 到 10 之间。")
                }
            }
        case "search_transactions":
            op.query = nonEmptyText(op.query)
            guard op.query != nil else {
                throw .issue("missing_query", "搜索缺少关键词。")
            }
            if let limit = op.limit {
                guard (1...20).contains(limit) else {
                    throw .issue("invalid_limit", "搜索结果数量需要在 1 到 20 之间。")
                }
            }
            try normalizeRangeIfPresent(&op)
        case "list_recent":
            if let limit = op.limit {
                guard (1...30).contains(limit) else {
                    throw .issue("invalid_limit", "最近交易数量需要在 1 到 30 之间。")
                }
            }
        case "list_categories", "list_accounts":
            break
        case "query_budget":
            try normalizeBudgetMonth(&op)
        case "query_transactions":
            try normalizeTransactionQuery(&op)
        case "query_monthly_trend":
            try normalizeMonthlyTrend(&op)
        case "add_transaction":
            try normalizeAdd(&op)
        case "update_transaction":
            try normalizeUpdate(&op)
        case "delete_transaction":
            op.target = try normalizeTarget(op.target, required: true, context: "删除交易")
        case "set_budget":
            try normalizeBudgetMonth(&op)
            op.total = try normalizeAmount(op.total, field: "total", allowZero: true, required: true)
        case "reply":
            op.text = nonEmptyText(op.text)
            guard let text = op.text else {
                throw .issue("missing_reply", "回复内容不能为空。")
            }
            guard text.count <= maxReplyLength else {
                throw .issue("reply_too_long", "回复内容过长。")
            }
        default:
            throw .issue("unsupported_operation", "暂不支持操作：\(type)")
        }

        return op
    }

    static func canonicalOperationType(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let unified = lowered
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        return unified
    }

    private static func normalizeAdd(_ op: inout AssistantOperationDTO) throws(AssistantIntentValidationError) {
        op.amount = try normalizeAmount(op.amount, field: "amount", allowZero: false, required: true)
        if let rawType = nonEmptyText(op.kind) {
            op.kind = try normalizeTransactionType(rawType, field: "kind") ?? "expense"
        } else {
            op.kind = "expense"
        }
        op.category = nonEmptyText(op.category)
        op.account = nonEmptyText(op.account)
        op.merchant = nonEmptyText(op.merchant)
        op.note = nonEmptyText(op.note)
        if let date = nonEmptyText(op.date) {
            guard let normalizedDate = normalizeTransactionDate(date) else {
                throw .issue("invalid_date", "记账日期需要是 today、yesterday 或有效的 yyyy-MM-dd。")
            }
            op.date = normalizedDate
        } else {
            op.date = nil
        }
    }

    private static func normalizeUpdate(_ op: inout AssistantOperationDTO) throws(AssistantIntentValidationError) {
        op.target = try normalizeTarget(op.target, required: true, context: "修改交易")
        guard var changes = op.changes else {
            throw .issue("missing_changes", "修改交易时需要说明要改哪些字段。")
        }

        changes.amount = try normalizeAmount(changes.amount, field: "changes.amount", allowZero: false, required: false)
        if let rawType = changes.type {
            guard let type = try normalizeTransactionType(rawType, field: "changes.type") else {
                throw .issue("invalid_type", "交易类型只能是 expense、income 或 transfer。")
            }
            changes.type = type
        }
        changes.category = try nonEmptyTextIfPresent(changes.category, field: "changes.category")
        changes.account = try nonEmptyTextIfPresent(changes.account, field: "changes.account")
        changes.merchant = trimmedIfPresent(changes.merchant)
        changes.note = trimmedIfPresent(changes.note)
        if let rawDate = changes.date {
            let date = rawDate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !date.isEmpty else {
                throw .issue("invalid_date", "修改后的日期不能为空。")
            }
            guard let normalizedDate = normalizeTransactionDate(date) else {
                throw .issue("invalid_date", "修改后的日期需要是 today、yesterday 或有效的 yyyy-MM-dd。")
            }
            changes.date = normalizedDate
        }

        let hasChange = changes.amount != nil || changes.type != nil || changes.category != nil
            || changes.account != nil || changes.merchant != nil || changes.note != nil || changes.date != nil
        guard hasChange else {
            throw .issue("empty_changes", "没有识别出要修改的字段。")
        }
        op.changes = changes
    }

    private static func normalizeTarget(_ raw: AssistantTargetDTO?, required: Bool,
                                        context: String) throws(AssistantIntentValidationError) -> AssistantTargetDTO? {
        guard var target = raw else {
            if required {
                throw .issue("missing_target", "\(context)缺少目标交易。")
            }
            return nil
        }

        target.id = nonEmptyText(target.id)
        target.amount = try normalizeAmount(target.amount, field: "target.amount", allowZero: false, required: false)
        target.merchant = nonEmptyText(target.merchant)
        target.query = nonEmptyText(target.query)
        if let rawDate = target.date {
            let date = rawDate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let normalizedDate = normalizeTransactionDate(date) else {
                throw .issue("invalid_date", "目标交易日期需要是 today、yesterday 或有效的 yyyy-MM-dd。")
            }
            target.date = normalizedDate
        }

        let hasMatcher = target.id != nil || target.amount != nil || target.merchant != nil
            || target.query != nil || target.date != nil
        guard !required || hasMatcher else {
            throw .issue("missing_target", "\(context)需要交易 id，或至少一个可匹配条件。")
        }
        return hasMatcher ? target : nil
    }

    private static func normalizeRange(_ op: inout AssistantOperationDTO, required: Bool,
                                       context: String) throws(AssistantIntentValidationError) {
        try normalizeRangeIfPresent(&op)
        let hasRange = op.period != nil || (op.start != nil && op.end != nil)
        if required && !hasRange {
            throw .issue("missing_period", "\(context)缺少日期范围或相对时间段。")
        }
    }

    private static func normalizeRangeIfPresent(_ op: inout AssistantOperationDTO) throws(AssistantIntentValidationError) {
        op.period = try normalizePeriod(op.period)
        op.start = nonEmptyText(op.start)
        op.end = nonEmptyText(op.end)

        if (op.start == nil) != (op.end == nil) {
            throw .issue("incomplete_range", "start 和 end 必须同时提供。")
        }
        if let start = op.start, let end = op.end {
            guard isValidDay(start), isValidDay(end) else {
                throw .issue("invalid_date", "日期范围需要是有效的 yyyy-MM-dd。")
            }
            guard start <= end else {
                throw .issue("invalid_date_range", "开始日期不能晚于结束日期。")
            }
            // 显式日期优先，避免同一操作带两组可能冲突的范围。
            op.period = nil
        }
    }

    private static func normalizePeriod(_ raw: String?) throws(AssistantIntentValidationError) -> String? {
        guard let raw = nonEmptyText(raw) else { return nil }
        let lowered = raw.lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        let compact = lowered.replacingOccurrences(of: "_", with: "")
        let canonical: String?
        switch compact {
        case "today", "今天", "今日": canonical = "today"
        case "yesterday", "昨天", "昨日": canonical = "yesterday"
        case "thisweek", "本周", "这周", "本星期", "这个星期": canonical = "this_week"
        case "lastweek", "上周", "上星期", "上个星期": canonical = "last_week"
        case "thismonth", "本月", "这个月": canonical = "this_month"
        case "lastmonth", "上月", "上个月": canonical = "last_month"
        case "nextmonth", "下月", "下个月": canonical = "next_month"
        case "thisyear", "本年", "今年": canonical = "this_year"
        case "lastyear", "去年": canonical = "last_year"
        case "last7days", "最近7天", "近7天", "最近七天", "近七天":
            canonical = "last_7_days"
        case "last30days", "最近30天", "近30天", "最近三十天", "近三十天":
            canonical = "last_30_days"
        case "last90days", "最近90天", "近90天", "最近九十天", "近九十天":
            canonical = "last_90_days"
        case "last3months", "最近3个月", "近3个月", "最近三个月", "近三个月":
            canonical = "last_3_months"
        case "last6months", "最近6个月", "近6个月", "最近六个月", "近六个月":
            canonical = "last_6_months"
        case "last12months", "最近12个月", "近12个月", "最近十二个月", "近十二个月":
            canonical = "last_12_months"
        default: canonical = nil
        }
        guard let canonical else {
            throw .issue("invalid_period", "不支持的相对时间段：\(raw)")
        }
        return canonical
    }

    private static func normalizeKind(_ raw: String?, allowed: [String?]) throws(AssistantIntentValidationError) -> String? {
        guard let raw = nonEmptyText(raw) else {
            return nil
        }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalized: String
        switch key {
        case "expense", "expenses", "支出", "开销", "花费", "消费":
            normalized = "expense"
        case "income", "incomes", "收入":
            normalized = "income"
        case "transfer", "transfers", "转账":
            normalized = "transfer"
        case "both", "all", "summary", "收支", "全部":
            normalized = "both"
        case "balance", "net", "结余", "盈亏":
            normalized = "balance"
        default:
            throw .issue("invalid_kind", "不支持的统计口径：\(raw)")
        }
        guard allowed.contains(normalized) else {
            throw .issue("invalid_kind", "这个查询不支持统计口径：\(raw)")
        }
        return normalized
    }

    private static func normalizeTransactionType(_ raw: String, field: String) throws(AssistantIntentValidationError) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "expense", "支出", "开销", "花费": return "expense"
        case "income", "收入": return "income"
        case "transfer", "转账": return "transfer"
        case "": return nil
        default:
            throw .issue("invalid_type", "\(field) 只能是 expense、income 或 transfer。")
        }
    }

    private static func normalizeBudgetMonth(_ op: inout AssistantOperationDTO) throws(AssistantIntentValidationError) {
        if let rawMonth = op.month {
            let month = rawMonth.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidMonth(month) else {
                throw .issue("invalid_month", "预算月份需要是有效的 yyyy-MM。")
            }
            op.month = month
        }
        op.period = try normalizePeriod(op.period)
    }

    private static func normalizeTransactionQuery(
        _ op: inout AssistantOperationDTO
    ) throws(AssistantIntentValidationError) {
        try normalizeRangeIfPresent(&op)
        op.kind = try normalizeKind(
            op.kind,
            allowed: [nil, "expense", "income", "transfer", "both"]
        )
        try normalizeOptionalQueryFilters(&op)
        if let limit = op.limit {
            guard (1...30).contains(limit) else {
                throw .issue("invalid_limit", "交易查询数量需要在 1 到 30 之间。")
            }
        }
        op.sort = try normalizeSort(op.sort)
    }

    private static func normalizeOptionalQueryFilters(
        _ op: inout AssistantOperationDTO
    ) throws(AssistantIntentValidationError) {
        op.category = try nonEmptyTextIfPresent(op.category, field: "category")
        op.account = try nonEmptyTextIfPresent(op.account, field: "account")
        op.tag = try nonEmptyTextIfPresent(op.tag, field: "tag")
        op.merchant = try nonEmptyTextIfPresent(op.merchant, field: "merchant")
        op.query = try nonEmptyTextIfPresent(op.query, field: "query")
        op.minAmount = try normalizeAmount(
            op.minAmount,
            field: "minAmount",
            allowZero: true,
            required: false
        )
        op.maxAmount = try normalizeAmount(
            op.maxAmount,
            field: "maxAmount",
            allowZero: true,
            required: false
        )
        if let minimum = op.minAmount, let maximum = op.maxAmount, minimum > maximum {
            throw .issue("invalid_amount_range", "最小金额不能大于最大金额。")
        }
    }

    private static func normalizeMonthlyTrend(
        _ op: inout AssistantOperationDTO
    ) throws(AssistantIntentValidationError) {
        try normalizeRange(&op, required: true, context: "月度趋势")
        op.kind = try normalizeKind(op.kind, allowed: [nil, "expense", "income"])
        op.kind = op.kind ?? "expense"
        try normalizeOptionalQueryFilters(&op)
        if let limit = op.limit {
            guard (1...12).contains(limit) else {
                throw .issue("invalid_limit", "趋势查询月份数需要在 1 到 12 之间。")
            }
        } else {
            op.limit = 12
        }
    }

    private static func normalizeSort(
        _ raw: String?
    ) throws(AssistantIntentValidationError) -> String? {
        guard let raw = nonEmptyText(raw) else { return nil }
        let value = raw
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        switch value {
        case "date", "date_desc", "latest", "recent", "时间", "最新":
            return "date_desc"
        case "amount", "amount_desc", "largest", "金额", "金额从高到低":
            return "amount_desc"
        default:
            throw .issue("invalid_sort", "交易排序只支持 date_desc 或 amount_desc。")
        }
    }

    private static func normalizeAmount(_ raw: Double?, field: String, allowZero: Bool,
                                        required: Bool) throws(AssistantIntentValidationError) -> Double? {
        guard let raw else {
            if required {
                throw .issue("missing_amount", "缺少金额字段 \(field)。")
            }
            return nil
        }
        guard raw.isFinite else {
            throw .issue("invalid_amount", "\(field) 必须是有限数字。")
        }
        if allowZero {
            guard raw >= 0, raw <= maxAmount else {
                throw .issue("invalid_amount", "\(field) 需要在 0 到 1 亿之间。")
            }
        } else {
            guard raw > 0, raw <= maxAmount else {
                throw .issue("invalid_amount", "\(field) 需要大于 0 且不超过 1 亿。")
            }
        }

        let cents = (raw * 100).rounded()
        guard abs(raw * 100 - cents) <= 0.000_001 else {
            throw .issue("invalid_amount", "\(field) 最多保留两位小数。")
        }
        return raw == 0 ? 0 : raw
    }

    private static func trimmedIfPresent(_ value: String?) -> String? {
        guard let value else { return nil }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nonEmptyText(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func nonEmptyTextIfPresent(_ value: String?, field: String) throws(AssistantIntentValidationError) -> String? {
        guard let value else { return nil }
        guard let text = nonEmptyText(value) else {
            throw .issue("invalid_field", "\(field) 不能是空字符串。")
        }
        return text
    }

    private static func isValidDay(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
              let year = digits(bytes, 0..<4),
              let month = digits(bytes, 5..<7),
              let day = digits(bytes, 8..<10),
              year >= 1, (1...12).contains(month) else {
            return false
        }
        return (1...daysInMonth(year: year, month: month)).contains(day)
    }

    private static func isValidMonth(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 7, bytes[4] == 45,
              let year = digits(bytes, 0..<4),
              let month = digits(bytes, 5..<7) else {
            return false
        }
        return year >= 1 && (1...12).contains(month)
    }

    private static func normalizeTransactionDate(_ raw: String) -> String? {
        let lowered = raw.lowercased()
        switch lowered {
        case "today", "今天", "今日": return "today"
        case "yesterday", "昨天", "昨日": return "yesterday"
        default: return isValidDay(raw) ? raw : nil
        }
    }

    private static func digits(_ bytes: [UInt8], _ range: Range<Int>) -> Int? {
        var result = 0
        for byte in bytes[range] {
            guard (48...57).contains(byte) else { return nil }
            result = result * 10 + Int(byte - 48)
        }
        return result
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        default:
            let leap = year % 400 == 0 || (year % 4 == 0 && year % 100 != 0)
            return leap ? 29 : 28
        }
    }
}
