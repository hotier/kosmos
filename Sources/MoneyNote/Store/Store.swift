import Foundation
import SwiftUI
import Observation

// 全局状态：交易 + 分类 + 账户 + 账本 + 预算 + 周期规则 + 设置，JSON 存本地文件。
// iOS 17+ 用 @Observable（per-property 无效化，只重渲染用到的字段）。
@Observable
@MainActor
final class Store {
    // MARK: 数据
    private(set) var transactions: [Transaction] = []
    private(set) var categories: [Category] = Category.defaults
    private(set) var accounts: [Account] = Account.defaults
    private(set) var books: [Book] = Book.defaults
    private(set) var budgets: [Budget] = []
    private(set) var recurringRules: [RecurringRule] = []
    private(set) var savingsGoals: [SavingsGoal] = []
    var settings: AppSettings = AppSettings()

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("moneynote.json")
        }
        load()
    }

    // MARK: - 当前账本
    var currentBook: Book {
        books.first { $0.id == settings.currentBookId } ?? books.first ?? Book.defaults[0]
    }

    var currentBookId: String { currentBook.id }

    func switchBook(_ id: String) {
        guard books.contains(where: { $0.id == id }) else { return }
        settings.currentBookId = id
        scheduleSave()
    }

    // MARK: - 查询辅助
    func category(_ id: String) -> Category? { categories.first { $0.id == id } }
    func account(_ id: String?) -> Account? {
        guard let id else { return nil }
        return accounts.first { $0.id == id }
    }
    func categories(of type: TxType) -> [Category] { categories.filter { $0.type == type } }

    /// 当前账本的交易（已按 createdAt 倒序）。
    var currentTransactions: [Transaction] {
        let bookId = currentBookId
        return transactions.filter { $0.bookId == bookId }.sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: - 增删改
    func add(_ tx: Transaction) {
        transactions.insert(tx, at: 0)
        scheduleSave()
        maybeNotifyBudgetExceeded(for: tx)
    }

    func update(_ tx: Transaction) {
        guard let index = transactions.firstIndex(where: { $0.id == tx.id }) else { return }
        transactions[index] = tx
        scheduleSave()
    }

    func delete(_ id: String) {
        transactions.removeAll { $0.id == id }
        scheduleSave()
    }

    func addCategory(_ category: Category) { categories.append(category); scheduleSave() }

    func deleteCategory(_ id: String) {
        guard let target = categories.first(where: { $0.id == id }), !target.builtin else { return }
        categories.removeAll { $0.id == id }
        let fallback = categories(of: target.type == .income ? .income : .expense)
            .first(where: { $0.id.hasSuffix("other") })?.id
        if let fallback {
            for index in transactions.indices where transactions[index].categoryId == id {
                transactions[index].categoryId = fallback
            }
        }
        scheduleSave()
    }

    // MARK: - 账本管理
    func addBook(_ book: Book) { books.append(book); scheduleSave() }

    func deleteBook(_ id: String) {
        guard books.count > 1, id != currentBookId else { return }
        books.removeAll { $0.id == id }
        transactions.removeAll { $0.bookId == id }
        budgets.removeAll { $0.bookId == id }
        recurringRules.removeAll { $0.bookId == id }
        scheduleSave()
    }

    // MARK: - 账户余额（按汇率折算到基准 CNY 分）
    func accountBalance(_ accountId: String) -> Int {
        let rate = accounts.first(where: { $0.id == accountId })?.exchangeRate ?? 1.0
        var balance = accounts.first(where: { $0.id == accountId })?.initialBalanceCents ?? 0
        for tx in transactions {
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
        // 折算基准：余额(本币分) * 汇率
        return Int((Double(balance) * rate).rounded())
    }

    func totalBalance() -> Int {
        accounts.reduce(0) { $0 + accountBalance($1.id) }
    }

    func updateAccount(_ account: Account) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index] = account
        scheduleSave()
    }

    // MARK: - 预算
    func budget(month: String) -> Budget? {
        let bookId = currentBookId
        // 优先精确月份，其次通用（month 为空）
        if let exact = budgets.first(where: { $0.bookId == bookId && $0.month == month }) {
            return exact
        }
        return budgets.first { $0.bookId == bookId && $0.month.isEmpty }
    }

    func setBudget(_ budget: Budget) {
        budgets.removeAll { $0.bookId == budget.bookId && $0.month == budget.month }
        budgets.append(budget)
        scheduleSave()
    }

    /// 更新某分类在某月的预算上限（分）；0 表示清除。
    func setCategoryBudget(categoryId: String, cents: Int, month: String) {
        var current = budget(month: month) ?? Budget(bookId: currentBookId, month: month, totalCents: 0)
        if cents <= 0 {
            current.categoryCents[categoryId] = nil
        } else {
            current.categoryCents[categoryId] = cents
        }
        setBudget(current)
    }

    private func maybeNotifyBudgetExceeded(for tx: Transaction) {
        guard settings.notifications.budgetAlertsEnabled, tx.type == .expense else { return }
        _ = tx
        let month = currentMonth()
        guard let budget = budget(month: month), budget.totalCents > 0 else { return }
        let used = summary(month: month).expense
        guard used > budget.totalCents else { return }
        Task { await NotificationManager.shared.notifyBudgetExceeded(month: month, used: used, budget: budget.totalCents) }
    }

    // MARK: - 周期记账
    func addRecurringRule(_ rule: RecurringRule) { recurringRules.append(rule); scheduleSave() }
    func updateRecurringRule(_ rule: RecurringRule) {
        if let index = recurringRules.firstIndex(where: { $0.id == rule.id }) {
            recurringRules[index] = rule
            scheduleSave()
        }
    }
    func deleteRecurringRule(_ id: String) {
        recurringRules.removeAll { $0.id == id }
        scheduleSave()
    }

    /// 当前账本的周期规则。
    var currentRecurringRules: [RecurringRule] {
        recurringRules.filter { $0.bookId == currentBookId }
    }

    /// 为当前月份补生成所有到期的周期交易，返回新增数量。
    @discardableResult
    func generateDueRecurring(referenceMonth: String) -> Int {
        var created = 0
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        for index in recurringRules.indices {
            var rule = recurringRules[index]
            guard rule.isDue(forMonth: referenceMonth) else { continue }
            let dayString = String(rule.startDate.suffix(2))
            let day = min(Int(dayString) ?? 1, daysInMonth(referenceMonth))
            let dateStr = String(format: "\(referenceMonth)-%02d", day)
            transactions.insert(Transaction(
                amountCents: rule.amountCents,
                type: rule.type,
                categoryId: rule.categoryId,
                bookId: rule.bookId,
                accountId: rule.accountId,
                toAccountId: rule.toAccountId,
                note: rule.note,
                date: dateStr,
                tags: rule.tags
            ), at: 0)
            rule.lastGeneratedMonth = referenceMonth
            recurringRules[index] = rule
            created += 1
        }
        if created > 0 { scheduleSave() }
        return created
    }

    private func daysInMonth(_ month: String) -> Int {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        guard let date = formatter.date(from: month) else { return 28 }
        let calendar = Calendar(identifier: .gregorian)
        return calendar.range(of: .day, in: .month, for: date)?.count ?? 28
    }

    // MARK: - 设置
    func updateSettings(_ settings: AppSettings) {
        self.settings = settings
        scheduleSave()
    }

    func wipe() {
        transactions = []
        categories = Category.defaults
        accounts = Account.defaults
        books = Book.defaults
        budgets = []
        recurringRules = []
        settings.currentBookId = Book.defaults[0].id
        scheduleSave()
    }

    // MARK: - 统计
    func monthKey(_ dateStr: String) -> String { String(dateStr.prefix(7)) }

    func currentMonth() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: Date())
    }

    func monthOffset(_ month: String, by offset: Int) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        guard let date = formatter.date(from: month),
              let shifted = Calendar(identifier: .gregorian).date(byAdding: .month, value: offset, to: date) else {
            return month
        }
        return formatter.string(from: shifted)
    }

    /// 当前账本出现过的月份，倒序（最新在前）。
    func allMonths() -> [String] {
        let set = Set(currentTransactions.map { monthKey($0.date) })
        var months = set.sorted(by: >)
        let current = currentMonth()
        if !months.contains(current) { months.insert(current, at: 0) }
        return months
    }

    func summary(month: String) -> (income: Int, expense: Int) {
        var income = 0, expense = 0
        for tx in currentTransactions where monthKey(tx.date) == month {
            switch tx.type {
            case .income: income += abs(tx.amountCents)
            case .expense: expense += abs(tx.amountCents)
            case .transfer: break
            }
        }
        return (income, expense)
    }

    func balance(month: String) -> Int {
        let s = summary(month: month)
        return s.income - s.expense
    }

    func categoryBreakdown(month: String, type: TxType) -> [(category: Category?, amount: Int)] {
        var map: [String: Int] = [:]
        for tx in currentTransactions where monthKey(tx.date) == month && tx.type == type {
            map[tx.categoryId, default: 0] += abs(tx.amountCents)
        }
        return map.map { (category($0.key), $0.value) }.sorted { $0.1 > $1.1 }
    }

    /// 指定分类在指定月份的支出合计（分）。
    func categoryExpense(categoryId: String, month: String) -> Int {
        currentTransactions
            .filter { monthKey($0.date) == month && $0.type == .expense && $0.categoryId == categoryId }
            .reduce(0) { $0 + abs($1.amountCents) }
    }

    /// 近 N 个月的收支趋势（含当月，升序）。
    func trend(monthsCount: Int) -> [(month: String, income: Int, expense: Int)] {
        let current = currentMonth()
        var result: [(String, Int, Int)] = []
        for offset in stride(from: monthsCount - 1, through: 0, by: -1) {
            let month = monthOffset(current, by: -offset)
            let s = summary(month: month)
            result.append((month, s.income, s.expense))
        }
        return result
    }

    // MARK: - 任意日期区间统计（用于 周/月/年/自定义）
    /// 日期字符串比较（"yyyy-MM-dd" 可按字典序比较）。
    func transactions(inStart start: String, end: String) -> [Transaction] {
        currentTransactions.filter { $0.date >= start && $0.date <= end }
    }

    /// 区间收支合计（转账不计）。
    func summary(start: String, end: String) -> (income: Int, expense: Int) {
        var income = 0, expense = 0
        for tx in currentTransactions where tx.date >= start && tx.date <= end {
            switch tx.type {
            case .income: income += abs(tx.amountCents)
            case .expense: expense += abs(tx.amountCents)
            case .transfer: break
            }
        }
        return (income, expense)
    }

    /// 区间内按分类聚合（指定类型）。
    func categoryBreakdown(start: String, end: String, type: TxType) -> [(category: Category?, amount: Int)] {
        var map: [String: Int] = [:]
        for tx in currentTransactions where tx.date >= start && tx.date <= end && tx.type == type {
            map[tx.categoryId, default: 0] += abs(tx.amountCents)
        }
        return map.map { (category($0.key), $0.value) }.sorted { $0.1 > $1.1 }
    }

    /// 区间内每日某类型金额序列（用于每日趋势柱状图）；date 为 "yyyy-MM-dd"。
    func dailySeries(start: String, end: String, type: TxType) -> [(day: String, amount: Int)] {
        var map: [String: Int] = [:]
        for tx in currentTransactions where tx.date >= start && tx.date <= end && tx.type == type {
            map[tx.date, default: 0] += abs(tx.amountCents)
        }
        // 补齐区间内每一天（连续日期）
        var result: [(String, Int)] = []
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        guard let startDate = formatter.date(from: start), let endDate = formatter.date(from: end) else { return [] }
        var cursor = startDate
        let cal = Calendar(identifier: .gregorian)
        var guardCount = 0
        while cursor <= endDate && guardCount < 400 {
            let key = formatter.string(from: cursor)
            result.append((key, map[key] ?? 0))
            guard let next = cal.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
            guardCount += 1
        }
        return result
    }

    /// 区间内单笔 Top N（指定类型，金额倒序）。
    func topTransactions(start: String, end: String, type: TxType, limit: Int = 5) -> [Transaction] {
        currentTransactions
            .filter { $0.date >= start && $0.date <= end && $0.type == type }
            .sorted { abs($0.amountCents) > abs($1.amountCents) }
            .prefix(limit)
            .map { $0 }
    }

    /// 按分类统计指定月份区间（用于账户/标签维度）。
    func breakdownByAccount(month: String) -> [(account: Account?, amount: Int)] {
        var map: [String: Int] = [:]
        for tx in currentTransactions where monthKey(tx.date) == month && tx.type == .expense {
            let key = tx.accountId ?? ""
            map[key, default: 0] += abs(tx.amountCents)
        }
        return map.map { (account($0.key.isEmpty ? nil : $0.key), $0.value) }.sorted { $0.1 > $1.1 }
    }

    /// 按标签统计指定月份支出。
    func breakdownByTag(month: String) -> [(tag: String, amount: Int)] {
        var map: [String: Int] = [:]
        for tx in currentTransactions where monthKey(tx.date) == month && tx.type == .expense {
            let tags = tx.tags.isEmpty ? ["未标记"] : tx.tags
            for tag in tags { map[tag, default: 0] += abs(tx.amountCents) / tags.count }
        }
        return map.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
    }

    // MARK: - 搜索（可指定账本范围）
    func search(_ query: String, allBooks: Bool = false) -> [Transaction] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let pool = allBooks ? transactions.sorted { $0.createdAt > $1.createdAt } : currentTransactions
        guard !q.isEmpty else { return pool }
        return pool.filter { tx in
            if let note = tx.note?.lowercased(), note.contains(q) { return true }
            if tx.tags.contains(where: { $0.lowercased().contains(q) }) { return true }
            if let name = category(tx.categoryId)?.name.lowercased(), name.contains(q) { return true }
            if Money.display(tx.amountCents).contains(q) { return true }
            return false
        }
    }

    // MARK: - CSV 导出 / 导入
    func exportCSV() -> String {
        var lines = ["日期,类型,分类,金额,账户,备注,标签"]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        for tx in currentTransactions {
            let typeName = tx.type.displayName
            let categoryName = category(tx.categoryId)?.name ?? "未分类"
            let amount = String(format: "%.2f", Double(tx.amountCents) / 100)
            let accountName = account(tx.accountId)?.name ?? ""
            let note = (tx.note ?? "").replacingOccurrences(of: ",", with: "，")
            let tags = tx.tags.joined(separator: "|")
            lines.append("\(tx.date),\(typeName),\(categoryName),\(amount),\(accountName),\(note),\(tags)")
        }
        return "\u{FEFF}" + lines.joined(separator: "\n")
    }

    /// 解析 CSV 文本并导入到当前账本，返回 (成功, 失败) 数量。
    @discardableResult
    func importCSV(_ text: String) -> (imported: Int, failed: Int) {
        var imported = 0, failed = 0
        let rows = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
        var isHeader = true
        for rawRow in rows {
            let row = String(rawRow)
            if isHeader { isHeader = false; if row.contains("日期") || row.lowercased().contains("date") { continue } }
            let cols = row.split(separator: ",", omittingEmptySubsequences: false).map { String($0) }
            guard cols.count >= 4 else { failed += 1; continue }
            let date = cols[0].trimmingCharacters(in: .whitespaces)
            let typeName = cols[1].trimmingCharacters(in: .whitespaces)
            let categoryName = cols[2].trimmingCharacters(in: .whitespaces)
            let amountStr = cols.count > 3 ? cols[3].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "¥", with: "") : ""
            guard let amount = Double(amountStr), amount != 0 else { failed += 1; continue }
            let type: TxType = typeName.contains("收入") ? .income : (typeName.contains("转账") ? .transfer : .expense)
            let categoryId = categories.first(where: { $0.name == categoryName && $0.type == (type == .income ? .income : .expense) })?.id
                ?? categories(of: type == .income ? .income : .expense).first(where: { $0.id.hasSuffix("other") })?.id
                ?? "exp_other"
            let note = cols.count > 5 ? cols[5] : ""
            let tags = cols.count > 6 ? cols[6].split(separator: "|").map(String.init) : []
            transactions.insert(Transaction(
                amountCents: Int((abs(amount) * 100).rounded()),
                type: type,
                categoryId: categoryId,
                bookId: currentBookId,
                note: note.isEmpty ? nil : note,
                date: date.isEmpty ? formatToday() : date,
                tags: tags
            ), at: 0)
            imported += 1
        }
        if imported > 0 { scheduleSave() }
        return (imported, failed)
    }

    private func formatToday() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    // MARK: - 首次启动示例数据
    /// 若确实无任何数据，生成一组演示流水，便于新用户快速理解。
    func seedSampleDataIfNeeded() {
        guard transactions.isEmpty else { return }
        let month = currentMonth()
        let day: (Int) -> String = { String(format: "\(month)-%02d", $0) }
        let samples: [Transaction] = [
            .init(amountCents: 4500, type: .expense, categoryId: "exp_food", bookId: currentBookId, note: "早餐 包子豆浆", date: day(3)),
            .init(amountCents: 1200, type: .expense, categoryId: "exp_transport", bookId: currentBookId, note: "地铁", date: day(3)),
            .init(amountCents: 8900, type: .expense, categoryId: "exp_food", bookId: currentBookId, note: "午餐 日料", date: day(5)),
            .init(amountCents: 25900, type: .expense, categoryId: "exp_shopping", bookId: currentBookId, note: "新球鞋", date: day(7), tags: ["犒劳"]),
            .init(amountCents: 3200, type: .expense, categoryId: "exp_fun", bookId: currentBookId, note: "电影票", date: day(10)),
            .init(amountCents: 1500000, type: .income, categoryId: "inc_salary", bookId: currentBookId, note: "月薪", date: day(1)),
        ]
        transactions = samples
        scheduleSave()
    }

    // MARK: - 今日统计 / 速览
    /// 今日支出/收入（分，当前账本）。
    func todaySummary() -> (income: Int, expense: Int) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let today = formatter.string(from: Date())
        var income = 0, expense = 0
        for tx in currentTransactions where tx.date == today {
            switch tx.type {
            case .income: income += abs(tx.amountCents)
            case .expense: expense += abs(tx.amountCents)
            case .transfer: break
            }
        }
        return (income, expense)
    }

    /// 近 7 天每日支出（分），用于速览小柱状图。
    func last7DaysExpense() -> [(day: String, expense: Int)] {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let calendar = Calendar(identifier: .gregorian)
        var result: [(String, Int)] = []
        for offset in stride(from: 6, through: 0, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: Date()) else { continue }
            let key = formatter.string(from: date)
            let sum = currentTransactions
                .filter { $0.date == key && $0.type == .expense }
                .reduce(0) { $0 + abs($1.amountCents) }
            result.append((key, sum))
        }
        return result
    }

    // MARK: - 自动记账：关键词分类规则
    /// 根据备注文本推断分类 id（用于快捷指令/自动记账时自动归类）。
    /// 规则：备注命中关键词 -> 对应分类；否则回退「其他」。
    func autoCategoryId(forNote note: String?, type: TxType) -> String {
        let pool = categories(of: type == .income ? .income : .expense)
        let h = note ?? ""
        let rules: [([String], String)] = [
            (["餐", "饭", "食", "外卖", "咖啡", "奶茶", "早点", "午餐", "晚餐", "美团", "饿了么"], "餐饮"),
            (["打车", "滴滴", "地铁", "公交", "加油", "停车", "高铁", "火车", "机票"], "交通"),
            (["淘宝", "京东", "拼多多", "超市", "购物", "商场", "买"], "购物"),
            (["电影", "游戏", "KTV", "娱乐", "旅游"], "娱乐"),
            (["药", "医院", "挂号", "体检"], "医疗"),
            (["房租", "水费", "电费", "物业", "燃气"], "居住"),
            (["学费", "书", "培训", "课程"], "教育"),
            (["工资", "薪"], "工资"),
            (["奖金", "红包"], "奖金"),
            (["理财", "利息", "分红"], "理财"),
        ]
        for (keys, name) in rules where keys.contains(where: { h.contains($0) }) {
            if let c = pool.first(where: { $0.name.contains(name) }) { return c.id }
        }
        return pool.first(where: { $0.id.hasSuffix("other") })?.id ?? pool.first?.id ?? "exp_other"
    }

    /// 快捷指令/自动记账：用一句话快速记一笔（自动分类）。返回新建的交易。
    @discardableResult
    func quickAdd(note: String, amountCents: Int, type: TxType = .expense) -> Transaction {
        let cents = abs(amountCents)
        let categoryId = type == .transfer
            ? (categories.first(where: { $0.type == .transfer })?.id ?? "trf_default")
            : autoCategoryId(forNote: note, type: type)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let tx = Transaction(
            amountCents: cents,
            type: type,
            categoryId: categoryId,
            bookId: currentBookId,
            accountId: accounts.first?.id,
            note: note.isEmpty ? nil : note,
            date: formatter.string(from: Date())
        )
        add(tx)
        return tx
    }

    // MARK: - 攒钱计划
    var currentSavingsGoals: [SavingsGoal] {
        savingsGoals.filter { $0.bookId == currentBookId }
    }

    func addSavingsGoal(_ goal: SavingsGoal) { savingsGoals.append(goal); scheduleSave() }

    func updateSavingsGoal(_ goal: SavingsGoal) {
        if let index = savingsGoals.firstIndex(where: { $0.id == goal.id }) {
            savingsGoals[index] = goal
            scheduleSave()
        }
    }

    func deleteSavingsGoal(_ id: String) {
        savingsGoals.removeAll { $0.id == id }
        scheduleSave()
    }

    /// 向某攒钱计划存入/取出金额（分，正为存、负为取）。
    func contributeSavingsGoal(_ id: String, cents: Int) {
        guard let index = savingsGoals.firstIndex(where: { $0.id == id }) else { return }
        savingsGoals[index].savedCents = max(0, savingsGoals[index].savedCents + cents)
        scheduleSave()
    }

    // MARK: - 日历 / 连续记账统计
    /// 指定月份（"YYYY-MM"）内有记账的日期集合（1...31）。
    func recordedDays(month: String) -> Set<Int> {
        var days: Set<Int> = []
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        for tx in currentTransactions where monthKey(tx.date) == month {
            if let date = formatter.date(from: tx.date) {
                days.insert(Calendar(identifier: .gregorian).component(.day, from: date))
            }
        }
        return days
    }

    /// 当前账本的总记账笔数。
    var totalRecordCount: Int { currentTransactions.count }

    /// 当前账本的记账天数（去重不同日期）。
    var totalRecordDays: Int {
        Set(currentTransactions.map { $0.date }).count
    }

    /// 连续记账天数（从今天或最近记账日往前连续计数）。
    func consecutiveDays() -> Int {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let calendar = Calendar(identifier: .gregorian)
        let recordedSet = Set(currentTransactions.map { $0.date })
        guard !recordedSet.isEmpty else { return 0 }
        // 从今天开始；若今天没记，从昨天算起
        var cursor = Date()
        if !recordedSet.contains(formatter.string(from: cursor)) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor) else { return 0 }
            cursor = yesterday
        }
        var streak = 0
        while recordedSet.contains(formatter.string(from: cursor)) {
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }
        return streak
    }

    // MARK: - 资产管理（账户汇总）
    /// 账户资产列表：账户 + 当前余额（分）。
    var accountAssets: [(account: Account, balance: Int)] {
        accounts.map { (account: $0, balance: accountBalance($0.id)) }
    }

    /// 净资产（所有账户余额之和，分）。
    var netWorth: Int { totalBalance() }

    // MARK: - 持久化（去抖 200ms）
    private struct Snapshot: Codable {
        var transactions: [Transaction]
        var categories: [Category]
        var accounts: [Account]
        var books: [Book]
        var budgets: [Budget]
        var recurringRules: [RecurringRule]
        var savingsGoals: [SavingsGoal]?
        var settings: AppSettings
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            await self.flush()
        }
    }

    func flush() async {
        let snapshot = Snapshot(
            transactions: transactions,
            categories: categories,
            accounts: accounts,
            books: books,
            budgets: budgets,
            recurringRules: recurringRules,
            savingsGoals: savingsGoals,
            settings: settings
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        transactions = snapshot.transactions
        categories = snapshot.categories.isEmpty ? Category.defaults : snapshot.categories
        accounts = snapshot.accounts.isEmpty ? Account.defaults : snapshot.accounts
        books = snapshot.books.isEmpty ? Book.defaults : snapshot.books
        budgets = snapshot.budgets
        recurringRules = snapshot.recurringRules
        savingsGoals = snapshot.savingsGoals ?? []
        settings = snapshot.settings
        if !books.contains(where: { $0.id == settings.currentBookId }) {
            settings.currentBookId = books.first?.id ?? Book.defaults[0].id
        }
    }
}
