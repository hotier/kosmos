import Foundation

/// 一次只读查询所需的账本快照。数组采用 Swift 的写时复制，按需构造成本很低。
struct LedgerReadModel {
    let transactions: [Transaction]
    let categories: [Category]
    let accounts: [Account]
    let budgets: [Budget]
    let currentBookId: String
}

struct LedgerCalendarStats: Equatable, Sendable {
    let dailyCounts: [Int: Int]
    let totalRecordDays: Int
    let totalRecordCount: Int
    let consecutiveDays: Int
}

/// 无状态账本查询层。所有规则只依赖显式输入，不持有 Store，也不触发持久化或通知副作用。
enum LedgerQueries {
    static func currentTransactions(_ model: LedgerReadModel) -> [Transaction] {
        model.transactions
            .filter { $0.bookId == model.currentBookId }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// 当前账本截至 today 的记录活跃度；非法日期和未来账单不进入统计。
    static func calendarStats(
        month: String,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        model: LedgerReadModel
    ) -> LedgerCalendarStats {
        let today = AppDate.dayString(now, timeZone: timeZone)
        let monthPrefix = month + "-"
        var recordedDays = Set<String>()
        var dailyCounts: [Int: Int] = [:]
        var totalRecordCount = 0

        for tx in currentTransactions(model) {
            guard let day = AppDate.calendarDay(from: tx.date, timeZone: timeZone),
                  day <= today else { continue }
            totalRecordCount += 1
            recordedDays.insert(day)
            if day.hasPrefix(monthPrefix), let dayNumber = Int(day.suffix(2)) {
                dailyCounts[dayNumber, default: 0] += 1
            }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var cursor = calendar.startOfDay(for: now)
        var cursorKey = AppDate.dayString(cursor, timeZone: timeZone)
        if !recordedDays.contains(cursorKey) {
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
            cursorKey = AppDate.dayString(cursor, timeZone: timeZone)
        }
        var consecutiveDays = 0
        while recordedDays.contains(cursorKey) {
            consecutiveDays += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
            cursorKey = AppDate.dayString(cursor, timeZone: timeZone)
        }

        return LedgerCalendarStats(
            dailyCounts: dailyCounts,
            totalRecordDays: recordedDays.count,
            totalRecordCount: totalRecordCount,
            consecutiveDays: consecutiveDays
        )
    }

    static func accountBalance(accountId: String, model: LedgerReadModel) -> Int {
        let account = model.accounts.first { $0.id == accountId }
        let rate = account?.exchangeRate ?? 1.0
        var balance = account?.initialBalanceCents ?? 0
        for tx in model.transactions {
            switch tx.type {
            case .income where tx.accountId == accountId:
                balance += abs(tx.amountCents)
            case .expense where tx.accountId == accountId:
                balance -= abs(tx.amountCents)
            case .transfer:
                if tx.accountId == accountId { balance -= abs(tx.amountCents) }
                if tx.toAccountId == accountId { balance += abs(tx.amountCents) }
            default:
                break
            }
        }
        return Int((Double(balance) * rate).rounded())
    }

    static func totalBalance(_ model: LedgerReadModel) -> Int {
        model.accounts.reduce(0) { $0 + accountBalance(accountId: $1.id, model: model) }
    }

    static func budget(month: String, model: LedgerReadModel) -> Budget? {
        if let exact = model.budgets.first(where: { $0.bookId == model.currentBookId && $0.month == month }) {
            return exact
        }
        return model.budgets.first { $0.bookId == model.currentBookId && $0.month.isEmpty }
    }

    static func monthKey(_ date: String) -> String { String(date.prefix(7)) }

    static func summary(month: String, model: LedgerReadModel) -> (income: Int, expense: Int) {
        var income = 0
        var expense = 0
        for tx in currentTransactions(model) where monthKey(tx.date) == month {
            switch tx.type {
            case .income: income += abs(tx.amountCents)
            case .expense: expense += abs(tx.amountCents)
            case .transfer: break
            }
        }
        return (income, expense)
    }

    static func balance(month: String, model: LedgerReadModel) -> Int {
        let value = summary(month: month, model: model)
        return value.income - value.expense
    }

    static func categoryBreakdown(month: String, type: TxType,
                                  model: LedgerReadModel) -> [(category: Category?, amount: Int)] {
        var totals: [String: Int] = [:]
        for tx in currentTransactions(model) where monthKey(tx.date) == month && tx.type == type {
            totals[tx.categoryId, default: 0] += abs(tx.amountCents)
        }
        return totals.map { id, amount in
            (model.categories.first { $0.id == id }, amount)
        }.sorted { $0.1 > $1.1 }
    }

    static func categoryExpense(categoryId: String, month: String, model: LedgerReadModel) -> Int {
        currentTransactions(model)
            .filter { monthKey($0.date) == month && $0.type == .expense && $0.categoryId == categoryId }
            .reduce(0) { $0 + abs($1.amountCents) }
    }

    static func trend(monthsCount: Int, currentMonth: String,
                      model: LedgerReadModel) -> [(month: String, income: Int, expense: Int)] {
        var result: [(String, Int, Int)] = []
        for offset in stride(from: monthsCount - 1, through: 0, by: -1) {
            let month = monthOffset(currentMonth, by: -offset)
            let value = summary(month: month, model: model)
            result.append((month, value.income, value.expense))
        }
        return result
    }

    static func transactions(inStart start: String, end: String,
                             model: LedgerReadModel) -> [Transaction] {
        currentTransactions(model).filter { inRange($0.date, start, end) }
    }

    static func summary(start: String, end: String,
                        model: LedgerReadModel) -> (income: Int, expense: Int) {
        var income = 0
        var expense = 0
        for tx in currentTransactions(model) where inRange(tx.date, start, end) {
            switch tx.type {
            case .income: income += abs(tx.amountCents)
            case .expense: expense += abs(tx.amountCents)
            case .transfer: break
            }
        }
        return (income, expense)
    }

    static func categoryBreakdown(start: String, end: String, type: TxType,
                                  model: LedgerReadModel) -> [(category: Category?, amount: Int)] {
        var totals: [String: Int] = [:]
        for tx in currentTransactions(model) where inRange(tx.date, start, end) && tx.type == type {
            totals[tx.categoryId, default: 0] += abs(tx.amountCents)
        }
        return totals.map { id, amount in
            (model.categories.first { $0.id == id }, amount)
        }.sorted { $0.1 > $1.1 }
    }

    static func dailySeries(start: String, end: String, type: TxType,
                            model: LedgerReadModel) -> [(day: String, amount: Int)] {
        var totals: [String: Int] = [:]
        for tx in currentTransactions(model) where inRange(tx.date, start, end) && tx.type == type {
            totals[AppDate.dayPart(tx.date), default: 0] += abs(tx.amountCents)
        }
        guard let startDate = AppDate.parseDay(start), let endDate = AppDate.parseDay(end) else { return [] }
        var result: [(String, Int)] = []
        var cursor = startDate
        let calendar = Calendar(identifier: .gregorian)
        var count = 0
        while cursor <= endDate && count < 400 {
            let key = AppDate.dayString(cursor)
            result.append((key, totals[key] ?? 0))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
            count += 1
        }
        return result
    }

    static func topTransactions(start: String, end: String, type: TxType, limit: Int = 5,
                                model: LedgerReadModel) -> [Transaction] {
        currentTransactions(model)
            .filter { inRange($0.date, start, end) && $0.type == type }
            .sorted { abs($0.amountCents) > abs($1.amountCents) }
            .prefix(limit)
            .map { $0 }
    }

    static func breakdownByAccount(month: String,
                                   model: LedgerReadModel) -> [(account: Account?, amount: Int)] {
        var totals: [String: Int] = [:]
        for tx in currentTransactions(model) where monthKey(tx.date) == month && tx.type == .expense {
            totals[tx.accountId ?? "", default: 0] += abs(tx.amountCents)
        }
        return totals.map { id, amount in
            (model.accounts.first { $0.id == id }, amount)
        }.sorted { $0.1 > $1.1 }
    }

    static func breakdownByTag(month: String, model: LedgerReadModel) -> [(tag: String, amount: Int)] {
        var totals: [String: Int] = [:]
        for tx in currentTransactions(model) where monthKey(tx.date) == month && tx.type == .expense {
            let tags = tx.tags.isEmpty ? ["未标记"] : tx.tags
            for tag in tags {
                totals[tag, default: 0] += abs(tx.amountCents) / tags.count
            }
        }
        return totals.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
    }

    static func search(_ query: String, allBooks: Bool = false,
                       model: LedgerReadModel) -> [Transaction] {
        let keyword = query.trimmingCharacters(in: .whitespaces).lowercased()
        let pool = allBooks
            ? model.transactions.sorted { $0.createdAt > $1.createdAt }
            : currentTransactions(model)
        guard !keyword.isEmpty else { return pool }
        return pool.filter { tx in
            if tx.merchant.lowercased().contains(keyword) { return true }
            if let product = tx.productName?.lowercased(), product.contains(keyword) { return true }
            if let note = tx.note?.lowercased(), note.contains(keyword) { return true }
            if tx.tags.contains(where: { $0.lowercased().contains(keyword) }) { return true }
            if let name = model.categories.first(where: { $0.id == tx.categoryId })?.name.lowercased(),
               name.contains(keyword) { return true }
            if Money.display(tx.amountCents).contains(keyword) { return true }
            return false
        }
    }

    private static func inRange(_ dateTime: String, _ start: String, _ end: String) -> Bool {
        let day = AppDate.dayPart(dateTime)
        return day >= start && day <= end
    }

    private static func monthOffset(_ month: String, by offset: Int) -> String {
        guard let date = AppDate.parseMonth(month),
              let shifted = Calendar(identifier: .gregorian).date(byAdding: .month, value: offset, to: date) else {
            return month
        }
        return AppDate.monthString(shifted)
    }
}
