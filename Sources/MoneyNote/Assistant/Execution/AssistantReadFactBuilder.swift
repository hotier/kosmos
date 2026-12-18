import Foundation

/// 交给模型组织答案的最小事实快照。金额统一为分，避免模型在文本中换算时引入精度误差。
struct AssistantFactSnapshot: Codable, Equatable, Sendable {
    let operationType: String
    let payloadJSON: String
}

/// 把已校验的只读操作转换为紧凑、可追溯的账本事实。
/// 这里不生成结论；模型只能基于这些事实进行解释和建议。
@MainActor
enum AssistantReadFactBuilder {
    private static let maxFactTextCharacters = 100

    private struct FactBudget {
        let maxCategoryRows: Int
        let maxTransactionRows: Int
        let maxTextCharacters: Int
        let includeTransactionIDs: Bool

        static let full = FactBudget(
            maxCategoryRows: 10,
            maxTransactionRows: 12,
            maxTextCharacters: 100,
            includeTransactionIDs: true
        )

        static let adaptiveTiers: [FactBudget] = [
            full,
            FactBudget(maxCategoryRows: 8, maxTransactionRows: 8,
                       maxTextCharacters: 72, includeTransactionIDs: false),
            FactBudget(maxCategoryRows: 6, maxTransactionRows: 6,
                       maxTextCharacters: 56, includeTransactionIDs: false),
            FactBudget(maxCategoryRows: 5, maxTransactionRows: 4,
                       maxTextCharacters: 40, includeTransactionIDs: false),
            FactBudget(maxCategoryRows: 3, maxTransactionRows: 3,
                       maxTextCharacters: 28, includeTransactionIDs: false),
            FactBudget(maxCategoryRows: 2, maxTransactionRows: 2,
                       maxTextCharacters: 20, includeTransactionIDs: false),
        ]
    }

    private static let readOperations: Set<String> = [
        "query_summary", "query_categories", "query_top", "query_transactions",
        "query_monthly_trend", "search_transactions", "list_recent",
        "list_categories", "list_accounts", "query_budget",
    ]

    static func isReadOperation(_ type: String) -> Bool {
        readOperations.contains(type)
    }

    static func build(
        for operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date
    ) -> AssistantFactSnapshot? {
        build(for: operation, store: store, now: now, budget: .full)
    }

    /// 按整体预算自适应压缩明细行数与文本长度，避免典型多查询分析稳定退回模板。
    /// 压缩只会截短已展示列表并显式标记 truncated；汇总金额和总条数始终基于完整结果。
    static func buildAll(
        for operations: [AssistantOperationDTO],
        store: any AssistantLedgerAccess,
        now: Date,
        maxCharacters: Int
    ) -> [AssistantFactSnapshot] {
        guard !operations.isEmpty, maxCharacters > 0 else { return [] }
        var lastSnapshots: [AssistantFactSnapshot] = []
        for budget in FactBudget.adaptiveTiers {
            let snapshots = operations.compactMap {
                build(for: $0, store: store, now: now, budget: budget)
            }
            lastSnapshots = snapshots
            if snapshots.count == operations.count,
               encodedFactsJSON(snapshots).count <= maxCharacters {
                return snapshots
            }
        }
        return lastSnapshots
    }

    static func encodedFactsJSON(_ snapshots: [AssistantFactSnapshot]) -> String {
        var fragments: [String] = []
        fragments.reserveCapacity(snapshots.count)
        for snapshot in snapshots {
            let operationType = jsonString(snapshot.operationType)
            fragments.append(
                "{\"operationType\":\(operationType),\"facts\":\(snapshot.payloadJSON)}"
            )
        }
        return "[\(fragments.joined(separator: ","))]"
    }

    private static func build(
        for operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date,
        budget: FactBudget
    ) -> AssistantFactSnapshot? {
        guard isReadOperation(operation.type) else { return nil }

        let payload: [String: Any]
        switch operation.type {
        case "query_summary":
            payload = summaryPayload(operation, store: store, now: now)
        case "query_categories":
            payload = categoryPayload(operation, store: store, now: now, budget: budget)
        case "query_top":
            payload = topPayload(operation, store: store, now: now, budget: budget)
        case "query_transactions":
            payload = transactionsPayload(operation, store: store, now: now, budget: budget)
        case "query_monthly_trend":
            payload = trendPayload(operation, store: store, now: now)
        case "search_transactions":
            payload = searchPayload(operation, store: store, now: now, budget: budget)
        case "list_recent":
            payload = recentPayload(operation, store: store, budget: budget)
        case "list_categories":
            payload = categoryListPayload(store: store, budget: budget)
        case "list_accounts":
            payload = accountsPayload(store: store, budget: budget)
        case "query_budget":
            payload = budgetPayload(operation, store: store, now: now, factBudget: budget)
        default:
            return nil
        }

        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(
                withJSONObject: payload,
                options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return AssistantFactSnapshot(operationType: operation.type, payloadJSON: json)
    }

    private static func summaryPayload(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date
    ) -> [String: Any] {
        guard let range = resolvedRange(operation, now: now) else {
            return scopePayload(operation, store: store)
        }
        let summary = store.summary(start: range.start, end: range.end)
        let transactions = store.transactions(inStart: range.start, end: range.end)
        let transfers = transactions.filter { $0.type == .transfer }
        var result = scopePayload(operation, store: store, range: range)
        result["kind"] = operation.kind ?? "both"
        result["incomeCents"] = summary.income
        result["expenseCents"] = summary.expense
        result["incomeCount"] = transactions.filter { $0.type == .income }.count
        result["expenseCount"] = transactions.filter { $0.type == .expense }.count
        result["balanceCents"] = summary.income - summary.expense
        result["transferCount"] = transfers.count
        result["transferCents"] = transfers.reduce(0) { $0 + abs($1.amountCents) }
        return result
    }

    private static func categoryPayload(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date,
        budget: FactBudget
    ) -> [String: Any] {
        let breakdown = AssistantCategoryQuery.breakdown(operation, store: store, now: now)
        guard breakdown.issue == nil else {
            return scopePayload(operation, store: store)
        }
        let rows = breakdown.rows
        let total = breakdown.totalCents
        let limit = max(1, min(operation.limit ?? 10, budget.maxCategoryRows))
        let visible = Array(rows.prefix(limit))
        var result = scopePayload(operation, store: store, range: breakdown.range)
        result["kind"] = operation.kind ?? "expense"
        result["filters"] = compactFilters(breakdown.filters)
        result["matchingCount"] = breakdown.matchingCount
        result["totalCents"] = total
        result["totalRowCount"] = rows.count
        result["shownRowCount"] = visible.count
        result["truncated"] = rows.count > visible.count
        result["rows"] = visible.map { row in
            var item: [String: Any] = [
                "category": row.category?.name ?? "未分类",
                "amountCents": row.amountCents,
                "count": row.count,
            ]
            if total > 0 {
                let percent = Double(row.amountCents) / Double(total) * 100
                item["sharePercent"] = (percent * 10).rounded() / 10
            }
            return item
        }
        return result
    }

    private static func topPayload(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date,
        budget: FactBudget
    ) -> [String: Any] {
        guard let range = resolvedRange(operation, now: now) else {
            return scopePayload(operation, store: store)
        }
        let type = LedgerEntityResolver.txType(operation.kind) ?? .expense
        let totalMatchingCount = store.transactions(inStart: range.start, end: range.end)
            .filter { $0.type == type }
            .count
        let limit = max(1, min(operation.limit ?? 5, budget.maxTransactionRows))
        let rows = store.topTransactions(
            start: range.start,
            end: range.end,
            type: type,
            limit: limit
        )
        var result = scopePayload(operation, store: store, range: range)
        result["kind"] = type.rawValue
        result["totalMatchingCount"] = totalMatchingCount
        result["shownTransactionCount"] = rows.count
        result["truncated"] = totalMatchingCount > rows.count
        result["transactions"] = rows.map {
            transactionPayload($0, store: store, budget: budget)
        }
        return result
    }

    private static func transactionsPayload(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date,
        budget: FactBudget
    ) -> [String: Any] {
        let filtered = AssistantTransactionQuery.transactions(
            operation,
            store: store,
            now: now
        )
        let visible = Array(filtered.rows.prefix(budget.maxTransactionRows))
        var result = scopePayload(
            operation,
            store: store,
            range: filtered.range
        )
        result["filters"] = compactFilters(filtered.filters)
        result["totalMatchingCount"] = filtered.matchingCount
        result["incomeCents"] = filtered.incomeCents
        result["expenseCents"] = filtered.expenseCents
        result["transferCents"] = filtered.transferCents
        result["shownTransactionCount"] = visible.count
        result["truncated"] = filtered.matchingCount > visible.count
        result["transactions"] = visible.map {
            transactionPayload($0, store: store, budget: budget)
        }
        return result
    }

    private static func trendPayload(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date
    ) -> [String: Any] {
        let trend = AssistantMonthlyTrend.calculate(operation, store: store, now: now)
        var result: [String: Any] = [
            "book": bounded(store.currentBookName, maxCharacters: maxFactTextCharacters),
            "kind": trend.kind.rawValue,
            "filters": compactFilters(trend.filters),
            "totalCents": trend.totalCents,
            "shownMonthCount": trend.rows.count,
            "rows": trend.rows.map { row in
                [
                    "month": row.month,
                    "amountCents": row.amountCents,
                ] as [String: Any]
            },
        ]
        if let range = trend.range {
            result["range"] = ["start": range.start, "end": range.end]
        }
        return result
    }

    private static func searchPayload(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date,
        budget: FactBudget
    ) -> [String: Any] {
        let query = operation.query ?? ""
        var rows = store.search(query, allBooks: false)
        let range = resolvedRange(operation, now: now)
        if let range {
            rows = rows.filter {
                let day = AppDate.dayPart($0.date)
                return day >= range.start && day <= range.end
            }
        }
        let limit = min(max(1, operation.limit ?? 20), budget.maxTransactionRows)
        let visible = Array(rows.prefix(limit))
        var result = scopePayload(operation, store: store, range: range)
        result["query"] = query
        result["timeScope"] = range == nil ? "all_time" : "range"
        result["totalMatchingCount"] = rows.count
        result["shownTransactionCount"] = visible.count
        result["truncated"] = rows.count > visible.count
        result["transactions"] = visible.map {
            transactionPayload($0, store: store, budget: budget)
        }
        return result
    }

    private static func recentPayload(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        budget: FactBudget
    ) -> [String: Any] {
        let limit = min(max(1, operation.limit ?? 10), budget.maxTransactionRows)
        let rows = store.currentTransactions
        let visible = Array(rows.prefix(limit))
        var result: [String: Any] = [
            "book": bounded(store.currentBookName, maxCharacters: maxFactTextCharacters),
        ]
        result["totalMatchingCount"] = rows.count
        result["shownTransactionCount"] = visible.count
        result["truncated"] = rows.count > visible.count
        result["transactions"] = visible.map {
            transactionPayload($0, store: store, budget: budget)
        }
        return result
    }

    private static func categoryListPayload(
        store: any AssistantLedgerAccess,
        budget: FactBudget
    ) -> [String: Any] {
        let expense = store.categories(of: .expense)
        let income = store.categories(of: .income)
        let visibleExpense = expense.prefix(budget.maxCategoryRows)
        let visibleIncome = income.prefix(budget.maxCategoryRows)
        return [
            "book": bounded(store.currentBookName, maxCharacters: maxFactTextCharacters),
            "expense": visibleExpense.map { bounded($0.name, maxCharacters: budget.maxTextCharacters) },
            "income": visibleIncome.map { bounded($0.name, maxCharacters: budget.maxTextCharacters) },
            "expenseCount": expense.count,
            "incomeCount": income.count,
            "truncated": expense.count > visibleExpense.count || income.count > visibleIncome.count,
        ]
    }

    private static func accountsPayload(
        store: any AssistantLedgerAccess,
        budget: FactBudget
    ) -> [String: Any] {
        let visible = store.accounts.prefix(budget.maxCategoryRows)
        return [
            "book": bounded(store.currentBookName, maxCharacters: maxFactTextCharacters),
            "accounts": visible.map { account in
                [
                    "name": bounded(account.name, maxCharacters: budget.maxTextCharacters),
                    "balanceCents": store.accountBalance(account.id),
                ] as [String: Any]
            },
            "accountCount": store.accounts.count,
            "truncated": store.accounts.count > visible.count,
            "totalBalanceCents": store.totalBalance(),
        ]
    }

    private static func budgetPayload(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date,
        factBudget: FactBudget
    ) -> [String: Any] {
        let month = resolvedBudgetMonth(operation, store: store, now: now)
        let spent = store.summary(month: month).expense
        var result: [String: Any] = [
            "book": bounded(store.currentBookName, maxCharacters: maxFactTextCharacters),
            "month": month,
            "spentCents": spent,
        ]
        if let budget = store.budget(month: month), budget.totalCents > 0 {
            result["totalBudgetCents"] = budget.totalCents
            result["remainingCents"] = budget.totalCents - spent
            let visibleBudgets = budget.categoryCents.prefix(factBudget.maxCategoryRows)
            result["categoryBudgets"] = visibleBudgets.map { categoryID, cents in
                [
                    "category": bounded(
                        store.category(categoryID)?.name ?? categoryID,
                        maxCharacters: factBudget.maxTextCharacters
                    ),
                    "amountCents": cents,
                ] as [String: Any]
            }
            result["budgetCategoryCount"] = budget.categoryCents.count
            result["truncated"] = budget.categoryCents.count > visibleBudgets.count
        }
        return result
    }

    private static func transactionPayload(
        _ transaction: Transaction,
        store: any AssistantLedgerAccess,
        budget: FactBudget
    ) -> [String: Any] {
        var item: [String: Any] = [
            "date": transaction.date,
            "type": transaction.type.rawValue,
            "amountCents": abs(transaction.amountCents),
            "category": bounded(
                store.category(transaction.categoryId)?.name ?? "未分类",
                maxCharacters: budget.maxTextCharacters
            ),
        ]
        if budget.includeTransactionIDs {
            item["id"] = transaction.id
        }
        let title = transaction.merchantOrNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { item["title"] = bounded(title, maxCharacters: budget.maxTextCharacters) }
        if !transaction.merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            item["merchant"] = bounded(transaction.merchant, maxCharacters: budget.maxTextCharacters)
        }
        if let productName = transaction.productName, !productName.isEmpty {
            item["productName"] = bounded(productName, maxCharacters: budget.maxTextCharacters)
        }
        if let note = transaction.note, !note.isEmpty {
            item["note"] = bounded(note, maxCharacters: budget.maxTextCharacters)
        }
        if let account = transaction.accountId.flatMap(store.account) {
            item["account"] = bounded(account.name, maxCharacters: budget.maxTextCharacters)
        }
        if !transaction.tags.isEmpty {
            item["tags"] = transaction.tags.prefix(8).map {
                bounded($0, maxCharacters: budget.maxTextCharacters)
            }
        }
        return item
    }

    private static func bounded(_ raw: String, maxCharacters: Int = maxFactTextCharacters) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count > maxCharacters else { return value }
        return String(value.prefix(max(0, maxCharacters - 1))) + "…"
    }

    private static func compactFilters(_ filters: [String: Any]) -> [String: Any] {
        var result = filters
        for key in ["bookId", "bookName", "limit", "categoryId", "accountId"] {
            result.removeValue(forKey: key)
        }
        return result
    }

    private static func jsonString(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let encoded = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return encoded
    }

    private static func scopePayload(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        range: AgentDateRange? = nil
    ) -> [String: Any] {
        var result: [String: Any] = [
            "book": bounded(store.currentBookName, maxCharacters: maxFactTextCharacters),
        ]
        if let range {
            result["range"] = ["start": range.start, "end": range.end]
        }
        return result
    }

    private static func resolvedRange(
        _ operation: AssistantOperationDTO,
        now: Date
    ) -> AgentDateRange? {
        AgentDateResolver.range(
            period: operation.period,
            start: operation.start,
            end: operation.end,
            now: now
        )
    }

    private static func resolvedBudgetMonth(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        now: Date
    ) -> String {
        if let month = operation.month, month.count == 7 { return month }
        if let range = resolvedRange(operation, now: now) {
            return String(range.start.prefix(7))
        }
        return store.currentMonth()
    }
}
