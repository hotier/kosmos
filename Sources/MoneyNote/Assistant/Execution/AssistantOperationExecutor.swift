import Foundation

enum AssistantOperationOutcome: Equatable, Sendable {
    case completed(String)
    case clarification(String)
    case cancelled(String)
    case failed(String)

    var text: String {
        switch self {
        case .completed(let text), .clarification(let text),
             .cancelled(let text), .failed(let text):
            return text
        }
    }
}

/// 固定能力执行器：查询直接读账本；新增记账经统一草稿校验后自动入账，
/// 修改、删除和预算变更仍先向用户确认。它不调用模型，也不接受任意脚本。
@MainActor
struct AssistantOperationExecutor {
    let now: Date
    private(set) var lastCommitReceipt: EntryCommitReceipt?
    private let captureLocation: @MainActor () async -> String?

    init(
        now: Date = Date(),
        captureLocation: @escaping @MainActor () async -> String? = { nil }
    ) {
        self.now = now
        self.captureLocation = captureLocation
    }

    mutating func execute(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        emit: @escaping (AgentStepType, String) -> Void,
        confirm: @escaping (AgentConfirmation) async -> Bool,
        isCancelled: @escaping () -> Bool,
        requestKey: String? = nil
    ) async -> AssistantOperationOutcome {
        guard !isCancelled() else {
            return .cancelled("已停止，没有执行操作。")
        }

        switch operation.type {
        case "query_summary":
            return querySummary(operation, store: store)
        case "query_categories":
            return queryCategories(operation, store: store)
        case "query_top":
            return queryTop(operation, store: store)
        case "search_transactions":
            return searchTransactions(operation, store: store)
        case "list_recent":
            return listRecent(operation, store: store)
        case "list_categories":
            return listCategories(store: store)
        case "list_accounts":
            return listAccounts(store: store)
        case "query_budget":
            return queryBudget(operation, store: store)
        case "query_transactions":
            return queryTransactions(operation, store: store)
        case "query_monthly_trend":
            return queryMonthlyTrend(operation, store: store)
        case "add_transaction":
            return await addTransaction(operation, store: store, emit: emit,
                                        isCancelled: isCancelled, requestKey: requestKey)
        case "update_transaction":
            return await updateTransaction(operation, store: store, emit: emit,
                                           confirm: confirm, isCancelled: isCancelled)
        case "delete_transaction":
            return await deleteTransaction(operation, store: store, emit: emit,
                                           confirm: confirm, isCancelled: isCancelled)
        case "set_budget":
            return await setBudget(operation, store: store, emit: emit,
                                   confirm: confirm, isCancelled: isCancelled)
        case "reply":
            guard let text = operation.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                return .clarification("我没有理解这句话，可以换成更明确的查账或记账说法。")
            }
            return .completed(text)
        default:
            return .failed("暂不支持这个助手操作。")
        }
    }

    // MARK: - 只读查询

    private func querySummary(_ operation: AssistantOperationDTO,
                              store: any AssistantLedgerAccess) -> AssistantOperationOutcome {
        guard let range = resolvedRange(operation) else {
            return .clarification("请告诉我想查哪段时间，例如“上个月”或“12月10日”。")
        }
        let value = store.summary(start: range.start, end: range.end)
        let title = rangeTitle(range)

        switch operation.kind ?? "both" {
        case "expense":
            return .completed("\(title)：支出 ¥\(Money.display(value.expense))。")
        case "income":
            return .completed("\(title)：收入 ¥\(Money.display(value.income))。")
        case "balance":
            let balance = value.income - value.expense
            return .completed("\(title)：结余 \(signedMoney(balance))。")
        case "transfer":
            let transfers = store.transactions(inStart: range.start, end: range.end)
                .filter { $0.type == .transfer }
            let total = transfers.reduce(0) { $0 + abs($1.amountCents) }
            return .completed("\(title)：转账 \(transfers.count) 笔，合计 ¥\(Money.display(total))。")
        default:
            let balance = value.income - value.expense
            return .completed(
                "\(title)：收入 ¥\(Money.display(value.income))，支出 ¥\(Money.display(value.expense))，"
                + "结余 \(signedMoney(balance))。"
            )
        }
    }

    private func queryCategories(_ operation: AssistantOperationDTO,
                                 store: any AssistantLedgerAccess) -> AssistantOperationOutcome {
        let breakdown = AssistantCategoryQuery.breakdown(operation, store: store, now: now)
        if let issue = breakdown.issue {
            return .clarification(issue)
        }
        let type = LedgerEntityResolver.txType(operation.kind) ?? .expense
        let rows = breakdown.rows
        guard !rows.isEmpty else {
            let scope = breakdown.range.map(rangeTitle) ?? "当前账本全部时间"
            return .completed("\(scope)没有\(type.displayName)记录。")
        }

        let limit = max(1, min(operation.limit ?? 10, 10))
        let total = breakdown.totalCents
        let visible = Array(rows.prefix(limit))
        let lines = visible.enumerated().map { index, row in
            let name = row.category?.name ?? "未分类"
            let share = total > 0 ? Double(row.amountCents) / Double(total) * 100 : 0
            return "\(index + 1). \(name) ¥\(Money.display(row.amountCents))（\(String(format: "%.1f", share))%）"
        }
        let truncation = rows.count > visible.count ? "（显示前 \(visible.count) 类）" : ""
        let filterNotes = trendFilterNotes(breakdown.filters)
        let subject = filterNotes.isEmpty ? type.displayName : "\(filterNotes)\(type.displayName)"
        let scope = breakdown.range.map(rangeTitle) ?? "当前账本全部时间"
        return .completed(
            "\(scope)\(subject)分类\(truncation)：\n"
                + lines.joined(separator: "\n")
        )
    }

    private func queryTop(_ operation: AssistantOperationDTO,
                          store: any AssistantLedgerAccess) -> AssistantOperationOutcome {
        guard let range = resolvedRange(operation) else {
            return .clarification("请补充大额交易查询的时间范围，例如“上个月”。")
        }
        let type = LedgerEntityResolver.txType(operation.kind) ?? .expense
        let limit = max(1, min(operation.limit ?? 5, 10))
        let rows = store.topTransactions(start: range.start, end: range.end,
                                         type: type, limit: limit)
        guard !rows.isEmpty else {
            return .completed("\(rangeTitle(range))没有\(type.displayName)记录。")
        }
        let lines = rows.enumerated().map { index, transaction in
            "\(index + 1). \(transactionTitle(transaction, store: store)) "
                + "¥\(Money.display(abs(transaction.amountCents)))（\(transactionDisplayDate(transaction.date))）"
        }
        return .completed(
            "\(rangeTitle(range))大额\(type.displayName) Top \(rows.count)：\n"
                + lines.joined(separator: "\n")
        )
    }

    private func searchTransactions(_ operation: AssistantOperationDTO,
                                   store: any AssistantLedgerAccess) -> AssistantOperationOutcome {
        guard let query = operation.query?.trimmingCharacters(in: .whitespacesAndNewlines),
              !query.isEmpty else {
            return .clarification("想搜索什么关键词？例如商户、备注或分类名。")
        }
        var rows = store.search(query, allBooks: false)
        if let range = resolvedRange(operation) {
            rows = rows.filter {
                let day = AppDate.dayPart($0.date)
                return day >= range.start && day <= range.end
            }
        }
        let limit = max(1, min(operation.limit ?? 20, 20))
        let visible = Array(rows.prefix(limit))
        guard !visible.isEmpty else {
            return .completed("没有找到包含“\(query)”的交易。")
        }
        return .completed(transactionListText(visible, total: rows.count, store: store))
    }

    private func listRecent(_ operation: AssistantOperationDTO,
                            store: any AssistantLedgerAccess) -> AssistantOperationOutcome {
        let limit = max(1, min(operation.limit ?? 10, 30))
        let rows = Array(store.currentTransactions.prefix(limit))
        guard !rows.isEmpty else {
            return .completed("当前账本还没有交易记录。")
        }
        return .completed(transactionListText(rows, total: rows.count, store: store))
    }

    private func listCategories(store: any AssistantLedgerAccess) -> AssistantOperationOutcome {
        let expense = store.categories(of: .expense).map(\.name).joined(separator: "、")
        let income = store.categories(of: .income).map(\.name).joined(separator: "、")
        return .completed("支出分类：\(expense)\n收入分类：\(income)")
    }

    private func listAccounts(store: any AssistantLedgerAccess) -> AssistantOperationOutcome {
        guard !store.accounts.isEmpty else {
            return .completed("还没有账户。")
        }
        let lines = store.accounts.map { account in
            "\(account.name) ¥\(Money.display(store.accountBalance(account.id)))"
        }
        return .completed(
            lines.joined(separator: "\n") + "\n总资产 ¥\(Money.display(store.totalBalance()))"
        )
    }

    private func queryBudget(_ operation: AssistantOperationDTO,
                             store: any AssistantLedgerAccess) -> AssistantOperationOutcome {
        guard let month = resolvedBudgetMonth(operation, store: store) else {
            return .clarification("请告诉我想查哪个月的预算，例如“上个月”。")
        }
        guard let budget = store.budget(month: month), budget.totalCents > 0 else {
            return .completed("\(MonthFormatter.display(month))还没有设置总预算。")
        }
        let spent = store.summary(month: month).expense
        let remaining = budget.totalCents - spent
        let state = remaining >= 0
            ? "剩余 ¥\(Money.display(remaining))"
            : "已超出 ¥\(Money.display(-remaining))"
        return .completed(
            "\(MonthFormatter.display(month))预算 ¥\(Money.display(budget.totalCents))，"
                + "已花 ¥\(Money.display(spent))，\(state)。"
        )
    }

    private func queryTransactions(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess
    ) -> AssistantOperationOutcome {
        let result = AssistantTransactionQuery.transactions(operation, store: store, now: now)
        if let issue = result.issue {
            return .clarification(issue)
        }
        guard result.matchingCount > 0 else {
            return .completed("没有找到符合条件的交易。")
        }
        let scope = result.range.map(rangeTitle) ?? "当前账本全部时间"
        let requestedKind: String?
        switch operation.kind?.lowercased() {
        case "expense", "expenses", "支出", "开销", "花费", "消费": requestedKind = "expense"
        case "income", "incomes", "收入", "进账": requestedKind = "income"
        case "transfer", "transfers", "转账", "转帐": requestedKind = "transfer"
        default: requestedKind = nil
        }
        let totals: String
        switch requestedKind {
        case "expense":
            totals = "合计支出 ¥\(Money.display(result.expenseCents))"
        case "income":
            totals = "合计收入 ¥\(Money.display(result.incomeCents))"
        case "transfer":
            totals = "合计转账 ¥\(Money.display(result.transferCents))"
        default:
            totals = "收入 ¥\(Money.display(result.incomeCents))，"
                + "支出 ¥\(Money.display(result.expenseCents))，"
                + "转账 ¥\(Money.display(result.transferCents))"
        }
        let summary = "\(scope)共 \(result.matchingCount) 笔，\(totals)"
        let lines = result.rows.map { transaction in
            "\(transactionDisplayDate(transaction.date)) "
                + "\(transactionTitle(transaction, store: store)) "
                + "\(transaction.type.displayName) ¥\(Money.display(abs(transaction.amountCents)))"
                + "（\(store.category(transaction.categoryId)?.name ?? "未分类")）"
        }
        let suffix = result.matchingCount > result.rows.count
            ? "，显示前 \(result.rows.count) 笔"
            : ""
        return .completed(
            "\(summary)\(suffix)：\n" + lines.joined(separator: "\n")
        )
    }

    private func queryMonthlyTrend(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess
    ) -> AssistantOperationOutcome {
        let result = AssistantMonthlyTrend.calculate(operation, store: store, now: now)
        if let issue = result.issue {
            return .clarification(issue)
        }
        guard let range = result.range else {
            return .clarification("请补充趋势查询的时间范围。")
        }
        let label = result.kind == .income ? "收入" : "支出"
        let filterNotes = trendFilterNotes(result.filters)
        let subject = filterNotes.isEmpty ? label : "\(filterNotes)\(label)"
        let lines = result.rows.map { row in
            "\(MonthFormatter.display(row.month)) ¥\(Money.display(row.amountCents))"
        }
        return .completed(
            "\(rangeTitle(range))\(subject)月度趋势：\n" + lines.joined(separator: "\n")
        )
    }

    private func trendFilterNotes(_ filters: [String: Any]) -> String {
        var notes: [String] = []
        for key in ["categoryName", "accountName", "tag", "merchant", "query"] {
            if let value = filters[key] as? String, !value.isEmpty {
                notes.append(value)
            }
        }
        if let amount = filters["minAmountYuan"] as? Double,
           let cents = LedgerEntityResolver.cents(fromYuan: amount) {
            notes.append("单笔不低于 ¥\(Money.display(cents))")
        }
        if let amount = filters["maxAmountYuan"] as? Double,
           let cents = LedgerEntityResolver.cents(fromYuan: amount) {
            notes.append("单笔不高于 ¥\(Money.display(cents))")
        }
        return notes.isEmpty ? "" : "（\(notes.joined(separator: " · "))）"
    }

    // MARK: - 写入

    private mutating func addTransaction(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        emit: @escaping (AgentStepType, String) -> Void,
        isCancelled: @escaping () -> Bool,
        requestKey: String?
    ) async -> AssistantOperationOutcome {
        let type = LedgerEntityResolver.txType(operation.kind) ?? .expense
        if type == .transfer {
            return .clarification("转账需要选择转出和转入账户，请用「手动记账」完成，避免生成缺账户的转账。")
        }
        guard let amountCents = positiveCents(operation.amount) else {
            return .clarification("记账金额需要是大于 0、最多两位小数的数字。")
        }
        let merchant = operation.merchant?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let note = operation.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note?.isEmpty == false ? note : nil
        let extraction = CaptureExtraction(
            source: .text,
            amountYuanText: String(
                format: "%.2f",
                locale: Locale(identifier: "en_US_POSIX"),
                Double(amountCents) / 100
            ),
            type: type,
            dateText: operation.date ?? "today",
            merchant: merchant,
            productName: nil,
            note: cleanNote,
            categoryHint: operation.category,
            accountHint: operation.account
        )
        guard !isCancelled() else {
            return .cancelled("已停止，这笔账没有写入。")
        }

        let location = await captureLocation()
        guard !isCancelled() else {
            return .cancelled("已停止，这笔账没有写入。")
        }
        let coordinator = EntryCoordinator.shared(for: store)
        let outcome = await coordinator.submit(
            extraction: extraction,
            origin: .text,
            idempotencyKey: requestKey ?? "assistant-text:\(UUID().uuidString)",
            explicitInput: ExplicitEntryInput(location: location),
            now: now
        )
        switch outcome {
        case .posted(let receipt, let replayed):
            lastCommitReceipt = receipt
            let transaction = store.transactions.first(where: { $0.id == receipt.transactionId })
                ?? receipt.transaction
            emit(.toolCall, replayed ? "命中幂等记录，未重复入账" : "硬校验通过，已自动入账")
            let result = "已记账：\(transactionTitle(transaction, store: store)) "
                + "\(transaction.type.displayName) ¥\(Money.display(transaction.amountCents)) · \(transaction.date)"
            return .completed(result)
        case .needsReview(_, let reasons, _):
            return .clarification(
                reasons.joined(separator: "\n") + "\n请补充缺失信息后再记一次，或使用「手动记账」。"
            )
        case .rejected(let errors, _):
            return .clarification(errors.joined(separator: "\n"))
        }
    }

    private func updateTransaction(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        emit: @escaping (AgentStepType, String) -> Void,
        confirm: @escaping (AgentConfirmation) async -> Bool,
        isCancelled: @escaping () -> Bool
    ) async -> AssistantOperationOutcome {
        guard let transaction = resolveTarget(operation.target, store: store) else {
            return targetResolutionFailure(operation.target, store: store)
        }
        guard let changes = operation.changes else {
            return .clarification("请说明要修改金额、日期、分类、账户还是备注。")
        }

        var updated = transaction
        if let newType = LedgerEntityResolver.txType(changes.type) {
            if newType == .transfer && transaction.type != .transfer {
                return .clarification("修改成转账需要同时选择转出和转入账户，请用交易详情页修改。")
            }
            updated.type = newType
        }
        if let rawAmount = changes.amount {
            guard let cents = positiveCents(rawAmount) else {
                return .clarification("修改后的金额需要是大于 0、最多两位小数的数字。")
            }
            updated.amountCents = cents
        }
        if let rawCategory = changes.category {
            guard let category = resolveCategory(rawCategory, type: updated.type, store: store) else {
                return .clarification(unresolvedCategoryMessage(rawCategory, type: updated.type, store: store))
            }
            updated.categoryId = category.id
        } else if updated.type != transaction.type {
            guard let category = LedgerEntityResolver.fallbackCategory(type: updated.type,
                                                                       categories: store.categories) else {
                return .failed("当前账本没有可用的\(updated.type.displayName)分类。")
            }
            updated.categoryId = category.id
        }
        if let rawAccount = changes.account {
            guard let accountId = resolveAccount(rawAccount, store: store) else {
                return .clarification(unresolvedAccountMessage(rawAccount, store: store))
            }
            updated.accountId = accountId
        }
        if let merchant = changes.merchant {
            updated.merchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let note = changes.note {
            let clean = note.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.note = clean.isEmpty ? nil : clean
        }
        if let date = changes.date {
            updated.date = resolvedDateValue(date)
        }

        let summary = updateConfirmationText(before: transaction, after: updated, store: store)
        guard await requestConfirmation(
            toolName: "update_transaction",
            summary: summary,
            sideEffect: .write,
            operation: operation,
            emit: emit,
            confirm: confirm
        ) else {
            return .cancelled("已取消，这笔交易没有修改。")
        }
        guard !isCancelled() else {
            return .cancelled("已停止，这笔交易没有修改。")
        }

        store.update(updated)
        return .completed("已修改：\(transactionSummary(updated, store: store))")
    }

    private func deleteTransaction(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        emit: @escaping (AgentStepType, String) -> Void,
        confirm: @escaping (AgentConfirmation) async -> Bool,
        isCancelled: @escaping () -> Bool
    ) async -> AssistantOperationOutcome {
        guard let transaction = resolveTarget(operation.target, store: store) else {
            return targetResolutionFailure(operation.target, store: store)
        }
        let summary = "删除交易：\n\(transactionSummary(transaction, store: store))\n删除后无法恢复。"
        guard await requestConfirmation(
            toolName: "delete_transaction",
            summary: summary,
            sideEffect: .destructive,
            operation: operation,
            emit: emit,
            confirm: confirm
        ) else {
            return .cancelled("已取消，交易没有删除。")
        }
        guard !isCancelled() else {
            return .cancelled("已停止，交易没有删除。")
        }

        store.delete(transaction.id)
        return .completed("已删除：\(transactionSummary(transaction, store: store))")
    }

    private func setBudget(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess,
        emit: @escaping (AgentStepType, String) -> Void,
        confirm: @escaping (AgentConfirmation) async -> Bool,
        isCancelled: @escaping () -> Bool
    ) async -> AssistantOperationOutcome {
        guard let month = resolvedBudgetMonth(operation, store: store) else {
            return .clarification("请说明要设置哪个月的预算，例如“这个月”。")
        }
        guard let total = operation.total,
              let cents = LedgerEntityResolver.cents(fromYuan: total),
              cents >= 0 else {
            return .clarification("预算金额需要是 0 到 1 亿之间、最多两位小数的数字。")
        }
        let previous = store.budget(month: month)
        let prefix = cents == 0 ? "清除总预算" : "设置总预算"
        let summary = "\(prefix)：\(MonthFormatter.display(month))\n"
            + "金额：\(cents == 0 ? "不限" : "¥\(Money.display(cents))")\n"
            + "已有分类预算会保留。"
        guard await requestConfirmation(
            toolName: "set_budget",
            summary: summary,
            sideEffect: .write,
            operation: operation,
            emit: emit,
            confirm: confirm
        ) else {
            return .cancelled("已取消，预算没有修改。")
        }
        guard !isCancelled() else {
            return .cancelled("已停止，预算没有修改。")
        }

        let budget = Budget(
            bookId: store.currentBookId,
            month: month,
            totalCents: cents,
            categoryCents: previous?.categoryCents ?? [:]
        )
        store.setBudget(budget)
        return .completed(
            cents == 0
                ? "已清除\(MonthFormatter.display(month))总预算，分类预算保持不变。"
                : "已设置\(MonthFormatter.display(month))预算 ¥\(Money.display(cents))。"
        )
    }

    private func requestConfirmation(
        toolName: String,
        summary: String,
        sideEffect: ToolSideEffect,
        operation: AssistantOperationDTO,
        emit: (AgentStepType, String) -> Void,
        confirm: (AgentConfirmation) async -> Bool
    ) async -> Bool {
        let arguments = encodedJSON(operation)
        let request = AgentConfirmation(
            toolName: toolName,
            summary: summary,
            sideEffect: sideEffect,
            argumentsJSON: arguments
        )
        emit(.awaitingConfirmation, "等待确认：\(summary)")
        guard await confirm(request) else { return false }

        if sideEffect == .destructive {
            var second = request
            second.secondPass = true
            emit(.awaitingConfirmation, "再次确认（不可恢复）：\(summary)")
            return await confirm(second)
        }
        return true
    }

    // MARK: - 实体与目标解析

    private func resolveCategory(_ raw: String?,
                                 type: TxType,
                                 store: any AssistantLedgerAccess) -> Category? {
        switch LedgerEntityResolver.resolveCategory(raw, type: type, categories: store.categories) {
        case .resolved(let category):
            return category.type == type ? category : nil
        case .ambiguous:
            return nil
        case .fallback(let requested, let category):
            return requested == nil && category?.type == type ? category : nil
        }
    }

    private func unresolvedCategoryMessage(_ raw: String?, type: TxType,
                                           store: any AssistantLedgerAccess) -> String {
        let available = store.categories(of: type).map(\.name).joined(separator: "、")
        let query = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolution = LedgerEntityResolver.resolveCategory(query, type: type, categories: store.categories)
        if case .ambiguous(let candidates) = resolution {
            return "分类“\(query)”匹配到多个结果：\(candidates.map(\.name).joined(separator: "、"))。"
                + "请说得更具体一些。"
        }
        return "没有找到适用于\(type.displayName)的分类“\(query)”。可用分类：\(available)。"
    }

    private func resolveAccount(_ raw: String?, store: any AssistantLedgerAccess) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if case .resolved(let account) = LedgerEntityResolver.resolveAccount(raw, accounts: store.accounts) {
            return account.id
        }
        return nil
    }

    private func unresolvedAccountMessage(_ raw: String?, store: any AssistantLedgerAccess) -> String {
        let query = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolution = LedgerEntityResolver.resolveAccount(query, accounts: store.accounts)
        if case .ambiguous(let candidates) = resolution {
            return "账户“\(query)”匹配到多个结果：\(candidates.map(\.name).joined(separator: "、"))。"
                + "请说得更具体一些。"
        }
        let available = store.accounts.map(\.name).joined(separator: "、")
        return "没有找到账户“\(query)”。可用账户：\(available)。"
    }

    private func resolveTarget(_ target: AssistantTargetDTO?,
                               store: any AssistantLedgerAccess) -> Transaction? {
        guard let target = normalizedTarget(target) else { return nil }
        switch AssistantTransactionMatcher.match(
            target: target,
            transactions: store.transactions,
            currentBookId: store.currentBookId,
            categories: store.categories
        ) {
        case .single(let transaction):
            return transaction
        case .none, .ambiguous:
            return nil
        }
    }

    private func targetResolutionFailure(_ target: AssistantTargetDTO?,
                                         store: any AssistantLedgerAccess) -> AssistantOperationOutcome {
        guard let target = normalizedTarget(target) else {
            return .clarification("请说明是哪一笔交易，例如交易方、金额或日期。")
        }
        let result = AssistantTransactionMatcher.match(
            target: target,
            transactions: store.transactions,
            currentBookId: store.currentBookId,
            categories: store.categories
        )
        switch result {
        case .none:
            return .clarification("没有找到符合条件的交易，请补充或换一个匹配条件。")
        case .ambiguous(let candidates):
            let lines = candidates.prefix(5).map {
                "\(transactionDisplayDate($0.date)) \(transactionTitle($0, store: store)) "
                    + "\($0.type.displayName) ¥\(Money.display(abs($0.amountCents)))"
            }
            let more = candidates.count > 5 ? "\n另有 \(candidates.count - 5) 笔" : ""
            return .clarification(
                "找到了 \(candidates.count) 笔可能的交易：\n" + lines.joined(separator: "\n") + more
                    + "\n请补充金额、日期或交易方，避免改错。"
            )
        case .single:
            return .clarification("请补充交易信息。")
        }
    }

    // MARK: - 日期与金额

    private func resolvedRange(_ operation: AssistantOperationDTO) -> AgentDateRange? {
        AgentDateResolver.range(
            period: operation.period,
            start: operation.start,
            end: operation.end,
            now: now
        )
    }

    private func resolvedBudgetMonth(_ operation: AssistantOperationDTO,
                                     store: any AssistantLedgerAccess) -> String? {
        if let month = operation.month, month.count == 7 {
            return month
        }
        if let range = resolvedRange(operation) {
            return String(range.start.prefix(7))
        }
        return store.currentMonth()
    }

    private func resolvedTransactionDate(_ operation: AssistantOperationDTO) -> String {
        if let date = operation.date {
            return resolvedDateValue(date)
        }
        if let range = resolvedRange(operation) {
            return range.start
        }
        return AppDate.dayString(now)
    }

    private func resolvedDateValue(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count == 10, AppDate.parseDay(value) != nil {
            return value
        }
        let period: String?
        switch value.lowercased() {
        case "today", "今天", "今日": period = "today"
        case "yesterday", "昨天", "昨日": period = "yesterday"
        default: period = nil
        }
        if let period,
           let range = AgentDateResolver.range(period: period, start: nil, end: nil, now: now) {
            return range.start
        }
        return AppDate.dayString(now)
    }

    private func normalizedTarget(_ target: AssistantTargetDTO?) -> AssistantTargetDTO? {
        guard var target else { return nil }
        if let date = target.date {
            target.date = resolvedDateValue(date)
        }
        return target
    }

    private func positiveCents(_ amount: Double?) -> Int? {
        guard let amount, let cents = LedgerEntityResolver.cents(fromYuan: amount),
              cents > 0 else {
            return nil
        }
        return cents
    }

    // MARK: - 展示文案

    private func rangeTitle(_ range: AgentDateRange) -> String {
        range.start == range.end ? range.start : "\(range.start) 至 \(range.end)"
    }

    private func signedMoney(_ cents: Int) -> String {
        if cents > 0 { return "+¥\(Money.display(cents))" }
        if cents < 0 { return "-¥\(Money.display(cents))" }
        return "¥0.00"
    }

    private func transactionTitle(_ transaction: Transaction,
                                  store: any AssistantLedgerAccess) -> String {
        let title = transaction.merchantOrNote.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "未命名交易" : title
    }

    private func transactionDisplayDate(_ raw: String) -> String {
        let time = AppDate.timePart(raw)
        return time.isEmpty ? AppDate.dayPart(raw) : "\(AppDate.dayPart(raw)) \(time)"
    }

    private func transactionSummary(_ transaction: Transaction,
                                    store: any AssistantLedgerAccess) -> String {
        let category = store.category(transaction.categoryId)?.name ?? "未分类"
        let account = transaction.accountId.flatMap(store.account)?.name
        var parts = [
            transactionDisplayDate(transaction.date),
            transactionTitle(transaction, store: store),
            transaction.type.displayName,
            "¥\(Money.display(abs(transaction.amountCents)))",
            "分类：\(category)",
        ]
        if let account { parts.append("账户：\(account)") }
        if let note = transaction.note, !note.isEmpty { parts.append("备注：\(note)") }
        return parts.joined(separator: " · ")
    }

    private func transactionListText(_ rows: [Transaction],
                                     total: Int,
                                     store: any AssistantLedgerAccess) -> String {
        let lines = rows.map { transaction in
            "\(transactionDisplayDate(transaction.date)) "
                + "\(transactionTitle(transaction, store: store)) "
                + "\(transaction.type.displayName) ¥\(Money.display(abs(transaction.amountCents)))"
                + "（\(store.category(transaction.categoryId)?.name ?? "未分类")）"
        }
        let suffix = total > rows.count ? "，显示前 \(rows.count) 笔" : ""
        return "共 \(total) 笔\(suffix)：\n" + lines.joined(separator: "\n")
    }

    private func addConfirmationText(_ transaction: Transaction,
                                     category: Category,
                                     account: Account?,
                                     store: any AssistantLedgerAccess) -> String {
        var lines = [
            "新增\(transaction.type.displayName)",
            "金额：¥\(Money.display(transaction.amountCents))",
            "交易方：\(transactionTitle(transaction, store: store))",
            "分类：\(category.name)",
            "日期：\(transaction.date)",
        ]
        if let account { lines.append("账户：\(account.name)") }
        if let note = transaction.note, !note.isEmpty { lines.append("备注：\(note)") }
        return lines.joined(separator: "\n")
    }

    private func updateConfirmationText(before: Transaction,
                                        after: Transaction,
                                        store: any AssistantLedgerAccess) -> String {
        "修改交易\n原：\(transactionSummary(before, store: store))\n"
            + "新：\(transactionSummary(after, store: store))"
    }

    private func encodedJSON(_ operation: AssistantOperationDTO) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(operation),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
