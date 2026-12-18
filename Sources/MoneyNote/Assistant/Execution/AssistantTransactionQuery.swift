import Foundation

/// 交易筛选与月度趋势的统一只读实现。
/// 执行器文案和交给模型的账本事实都从这里取数，避免两套过滤规则产生不同口径。
@MainActor
enum AssistantTransactionQuery {
    struct Result {
        let rows: [Transaction]
        let matchingCount: Int
        let incomeCents: Int
        let expenseCents: Int
        let transferCents: Int
        let range: AgentDateRange?
        let filters: [String: Any]
        let issue: String?

        var total: Int { matchingCount }
    }

    static func transactions(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date = Date(),
        applyRowLimit: Bool = true
    ) -> Result {
        let requestedRange = AgentDateResolver.range(
            period: operation.period,
            start: operation.start,
            end: operation.end,
            now: now
        )
        if operation.period != nil || operation.start != nil || operation.end != nil,
           requestedRange == nil {
            return Result(
                rows: [],
                matchingCount: 0,
                incomeCents: 0,
                expenseCents: 0,
                transferCents: 0,
                range: nil,
                filters: [:],
                issue: "没能确定查询日期范围，请换一种时间说法。"
            )
        }

        var resolvedCategory: Category?
        if let raw = nonEmpty(operation.category) {
            switch resolveCategory(raw, kind: operation.kind, categories: store.categories) {
            case .resolved(let category):
                resolvedCategory = category
            case .ambiguous(let candidates):
                return Result(
                    rows: [],
                    matchingCount: 0,
                    incomeCents: 0,
                    expenseCents: 0,
                    transferCents: 0,
                    range: requestedRange,
                    filters: [:],
                    issue: "分类“\(raw)”匹配到多个结果：\(candidates.map(\.name).joined(separator: "、"))。"
                )
            case .notFound:
                let available = store.categories.map(\.name).joined(separator: "、")
                return Result(
                    rows: [],
                    matchingCount: 0,
                    incomeCents: 0,
                    expenseCents: 0,
                    transferCents: 0,
                    range: requestedRange,
                    filters: [:],
                    issue: "没有找到分类“\(raw)”。可用分类：\(available)。"
                )
            }
        }

        var resolvedAccount: Account?
        if let raw = nonEmpty(operation.account) {
            switch LedgerEntityResolver.resolveAccount(raw, accounts: store.accounts) {
            case .resolved(let account):
                resolvedAccount = account
            case .ambiguous(let candidates):
                return Result(
                    rows: [],
                    matchingCount: 0,
                    incomeCents: 0,
                    expenseCents: 0,
                    transferCents: 0,
                    range: requestedRange,
                    filters: [:],
                    issue: "账户“\(raw)”匹配到多个结果：\(candidates.map(\.name).joined(separator: "、"))。"
                )
            case .notFound:
                let available = store.accounts.map(\.name).joined(separator: "、")
                return Result(
                    rows: [],
                    matchingCount: 0,
                    incomeCents: 0,
                    expenseCents: 0,
                    transferCents: 0,
                    range: requestedRange,
                    filters: [:],
                    issue: "没有找到账户“\(raw)”。可用账户：\(available)。"
                )
            }
        }

        let requestedKind = normalizedKind(operation.kind)
        let type: TxType?
        if requestedKind == nil || requestedKind == "all" {
            type = nil
        } else {
            type = LedgerEntityResolver.txType(requestedKind)
        }
        if requestedKind != nil, requestedKind != "all", type == nil {
            return Result(
                rows: [],
                matchingCount: 0,
                incomeCents: 0,
                expenseCents: 0,
                transferCents: 0,
                range: requestedRange,
                filters: [:],
                issue: "不支持的交易类型：\(operation.kind ?? "")。"
            )
        }
        if let resolvedCategory, let type, resolvedCategory.type != type {
            return Result(
                rows: [],
                matchingCount: 0,
                incomeCents: 0,
                expenseCents: 0,
                transferCents: 0,
                range: requestedRange,
                filters: [:],
                issue: "分类“\(resolvedCategory.name)”不属于\(type.displayName)。"
            )
        }

        let tag = nonEmpty(operation.tag)
        let merchant = nonEmpty(operation.merchant)
        let keyword = nonEmpty(operation.query)
        let keywordIDs: Set<String>? = keyword.map { query in
            Set(store.search(query, allBooks: false).map(\.id))
        }
        let minimumCents = operation.minAmount.flatMap {
            LedgerEntityResolver.cents(fromYuan: $0)
        }
        let maximumCents = operation.maxAmount.flatMap {
            LedgerEntityResolver.cents(fromYuan: $0)
        }

        var rows = store.currentTransactions.filter { transaction in
            let day = AppDate.dayPart(transaction.date)
            if let range = requestedRange, day < range.start || day > range.end {
                return false
            }
            if let type, transaction.type != type { return false }
            if let resolvedCategory, transaction.categoryId != resolvedCategory.id { return false }
            if let resolvedAccount,
               transaction.accountId != resolvedAccount.id,
               transaction.toAccountId != resolvedAccount.id {
                return false
            }
            if let tag, !matchesTag(tag, transaction.tags) { return false }
            if let merchant, !matchesMerchant(merchant, transaction: transaction) { return false }
            if let keywordIDs, !keywordIDs.contains(transaction.id) { return false }
            let amount = abs(transaction.amountCents)
            if let minimumCents, amount < minimumCents { return false }
            if let maximumCents, amount > maximumCents { return false }
            return true
        }

        switch operation.sort ?? "date_desc" {
        case "amount_desc":
            rows.sort {
                let left = abs($0.amountCents)
                let right = abs($1.amountCents)
                if left != right { return left > right }
                return transactionDateOrder($0, $1)
            }
        default:
            rows.sort { transactionDateOrder($0, $1) }
        }

        let matchingCount = rows.count
        let incomeCents = rows
            .filter { $0.type == .income }
            .reduce(0) { $0 + abs($1.amountCents) }
        let expenseCents = rows
            .filter { $0.type == .expense }
            .reduce(0) { $0 + abs($1.amountCents) }
        let transferCents = rows
            .filter { $0.type == .transfer }
            .reduce(0) { $0 + abs($1.amountCents) }
        let limit = max(1, min(operation.limit ?? 20, 30))
        let visibleRows = applyRowLimit ? Array(rows.prefix(limit)) : rows

        var filters: [String: Any] = [
            "bookId": store.currentBookId,
            "bookName": store.currentBookName,
            "sort": operation.sort ?? "date_desc",
            "timeScope": requestedRange == nil ? "all_time" : "range",
        ]
        if applyRowLimit { filters["limit"] = limit }
        if let requestedKind { filters["kind"] = requestedKind }
        if let resolvedCategory {
            filters["categoryId"] = resolvedCategory.id
            filters["categoryName"] = resolvedCategory.name
        }
        if let resolvedAccount {
            filters["accountId"] = resolvedAccount.id
            filters["accountName"] = resolvedAccount.name
        }
        if let tag { filters["tag"] = tag }
        if let merchant { filters["merchant"] = merchant }
        if let keyword { filters["query"] = keyword }
        if let minAmount = operation.minAmount { filters["minAmountYuan"] = minAmount }
        if let maxAmount = operation.maxAmount { filters["maxAmountYuan"] = maxAmount }

        return Result(
            rows: visibleRows,
            matchingCount: matchingCount,
            incomeCents: incomeCents,
            expenseCents: expenseCents,
            transferCents: transferCents,
            range: requestedRange,
            filters: filters,
            issue: nil
        )
    }

    private static func resolveCategory(
        _ raw: String,
        kind: String?,
        categories: [Category]
    ) -> LedgerEntityResolution<Category> {
        let normalized = normalizedText(raw)
        let requestedType = LedgerEntityResolver.txType(normalizedKind(kind))
        let scoped = requestedType.map { type in
            categories.filter { $0.type == type }
        } ?? categories
        let exactIDs = scoped.filter {
            normalizedText($0.id) == normalized || $0.id == raw
        }
        if !exactIDs.isEmpty {
            return categoryResolution(exactIDs)
        }

        let exactNames = scoped.filter { normalizedText($0.name) == normalized }
        if !exactNames.isEmpty {
            return categoryResolution(exactNames)
        }

        if let requestedType {
            switch LedgerEntityResolver.matchCategory(raw, type: requestedType, categories: categories) {
            case .resolved(let category): return .resolved(category)
            case .ambiguous(let candidates): return .ambiguous(candidates)
            case .notFound: break
            }
        }

        return categoryResolution(scoped.filter { category in
            let name = normalizedText(category.name)
            return !name.isEmpty && (name.contains(normalized) || normalized.contains(name))
        })
    }

    private static func categoryResolution(
        _ categories: [Category]
    ) -> LedgerEntityResolution<Category> {
        switch categories.count {
        case 0: return .notFound
        case 1: return .resolved(categories[0])
        default:
            let unique = Dictionary(grouping: categories, by: \.id)
                .compactMapValues({ $0.first })
                .values
            if unique.count == 1, let category = unique.first {
                return .resolved(category)
            }
            return .ambiguous(Array(unique).sorted { $0.name < $1.name })
        }
    }

    private static func normalizedKind(_ raw: String?) -> String? {
        guard let raw = nonEmpty(raw)?.lowercased() else { return nil }
        switch raw {
        case "expense", "expenses", "支出", "开销", "花费", "消费": return "expense"
        case "income", "incomes", "收入", "进账": return "income"
        case "transfer", "transfers", "转账", "转帐": return "transfer"
        case "all", "both", "summary", "全部", "收支": return "all"
        default: return raw
        }
    }

    private static func matchesTag(_ query: String, _ tags: [String]) -> Bool {
        let needle = normalizedText(query)
        return tags.contains { tag in
            let value = normalizedText(tag)
            return value == needle || value.contains(needle) || needle.contains(value)
        }
    }

    private static func matchesMerchant(_ query: String, transaction: Transaction) -> Bool {
        let needle = normalizedText(query)
        let candidates = [transaction.merchant, transaction.productName ?? ""]
        return candidates.contains { value in
            let normalized = normalizedText(value)
            return !normalized.isEmpty
                && (normalized == needle || normalized.contains(needle) || needle.contains(normalized))
        }
    }

    private static func transactionDateOrder(
        _ left: Transaction,
        _ right: Transaction
    ) -> Bool {
        let leftDay = AppDate.dayPart(left.date)
        let rightDay = AppDate.dayPart(right.date)
        if leftDay != rightDay { return leftDay > rightDay }
        return left.createdAt > right.createdAt
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func normalizedText(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "zh_CN")
            )
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
    }
}

@MainActor
enum AssistantCategoryQuery {
    struct Row {
        let category: Category?
        let amountCents: Int
        let count: Int
    }

    struct Result {
        let rows: [Row]
        let matchingCount: Int
        let totalCents: Int
        let range: AgentDateRange?
        let filters: [String: Any]
        let issue: String?
    }

    static func breakdown(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date = Date()
    ) -> Result {
        var normalized = operation
        normalized.kind = operation.kind == "income" ? "income" : "expense"
        let matched = AssistantTransactionQuery.transactions(
            normalized,
            store: store,
            now: now,
            applyRowLimit: false
        )
        guard matched.issue == nil else {
            return Result(
                rows: [],
                matchingCount: 0,
                totalCents: 0,
                range: matched.range,
                filters: matched.filters,
                issue: matched.issue
            )
        }

        var totals: [String: (amount: Int, count: Int)] = [:]
        for transaction in matched.rows {
            let categoryID = store.category(transaction.categoryId)?.id ?? "__uncategorized__"
            var entry = totals[categoryID] ?? (0, 0)
            entry.amount += abs(transaction.amountCents)
            entry.count += 1
            totals[categoryID] = entry
        }
        let rows = totals.map { categoryID, value in
            Row(
                category: categoryID == "__uncategorized__" ? nil : store.category(categoryID),
                amountCents: value.amount,
                count: value.count
            )
        }.sorted { left, right in
            if left.amountCents != right.amountCents {
                return left.amountCents > right.amountCents
            }
            return (left.category?.name ?? "未分类") < (right.category?.name ?? "未分类")
        }
        var filters = matched.filters
        filters["groupBy"] = "category"
        return Result(
            rows: rows,
            matchingCount: matched.matchingCount,
            totalCents: rows.reduce(0) { $0 + $1.amountCents }, // row.amountCents totals per category
            range: matched.range,
            filters: filters,
            issue: nil
        )
    }
}

@MainActor
enum AssistantMonthlyTrend {
    struct Row {
        let month: String
        let amountCents: Int
    }

    struct Result {
        let kind: TxType
        let rows: [Row]
        let range: AgentDateRange?
        let totalCents: Int
        let filters: [String: Any]
        let issue: String?
    }

    static func calculate(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date = Date()
    ) -> Result {
        let type: TxType = operation.kind == "income" ? .income : .expense
        var normalizedOperation = operation
        normalizedOperation.kind = type.rawValue
        let matched = AssistantTransactionQuery.transactions(
            normalizedOperation,
            store: store,
            now: now,
            applyRowLimit: false
        )
        guard let range = matched.range else {
            return Result(
                kind: type,
                rows: [],
                range: nil,
                totalCents: 0,
                filters: ["bookId": store.currentBookId, "bookName": store.currentBookName],
                issue: matched.issue ?? "请补充趋势查询的时间范围，例如“最近 6 个月”。"
            )
        }
        if let issue = matched.issue {
            return Result(
                kind: type,
                rows: [],
                range: range,
                totalCents: 0,
                filters: matched.filters,
                issue: issue
            )
        }

        let limit = max(1, min(operation.limit ?? 12, 12))
        let months = monthKeys(
            endingAt: range.end,
            notBefore: range.start,
            limit: limit
        )
        let effectiveRange: AgentDateRange
        if let firstMonth = months.first,
           firstMonth != String(range.start.prefix(7)) {
            effectiveRange = AgentDateRange(start: "\(firstMonth)-01", end: range.end)
        } else {
            effectiveRange = range
        }
        let monthSet = Set(months)

        var totals: [String: Int] = [:]
        for transaction in matched.rows {
            let month = String(transaction.date.prefix(7))
            guard monthSet.contains(month) else { continue }
            totals[month, default: 0] += abs(transaction.amountCents)
        }
        let rows = months.map {
            Row(month: $0, amountCents: totals[$0, default: 0])
        }
        let totalCents = rows.reduce(0) { $0 + $1.amountCents }

        var filters = matched.filters
        filters["groupBy"] = "month"
        filters["limit"] = limit
        return Result(
            kind: type,
            rows: rows,
            range: effectiveRange,
            totalCents: totalCents,
            filters: filters,
            issue: nil
        )
    }

    private static func monthKeys(
        endingAt end: String,
        notBefore start: String,
        limit: Int
    ) -> [String] {
        guard let startMonth = AppDate.parseMonth(String(start.prefix(7))),
              var cursor = AppDate.parseMonth(String(end.prefix(7))) else {
            return []
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        var reversed: [String] = []
        while cursor >= startMonth, reversed.count < limit {
            reversed.append(AppDate.monthString(cursor))
            guard let previous = calendar.date(byAdding: .month, value: -1, to: cursor) else {
                break
            }
            cursor = previous
        }
        return Array(reversed.reversed())
    }
}
