import Foundation
import SwiftUI
import Observation

enum StorePersistenceIssue: Equatable, Sendable {
    case encodingFailed
    case ioFailed(String)
    case corruptArchive(String)
    case crossProcessConflict

    var message: String {
        switch self {
        case .encodingFailed:
            return "账本数据暂时无法保存，请重试。"
        case .ioFailed(let detail):
            return "账本保存失败：\(detail)"
        case .corruptArchive(let detail):
            return "账本存档损坏，已停止写入以避免覆盖原文件：\(detail)"
        case .crossProcessConflict:
            return "另一处已更新账本，当前修改尚未写入磁盘。请重新载入后再操作。"
        }
    }
}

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
    /// 每次账本状态变更递增；AI 草稿在提交时据此检测目录/账本是否已变化。
    private(set) var revision: Int = 0
    /// 最近一次持久化失败原因；成功保存后自动清空。
    private(set) var persistenceIssue: StorePersistenceIssue?
    /// 最近一次隔离损坏主存档时保留的备份文件名。
    private(set) var recoveryBackupName: String?

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let diskArchive: LedgerDiskArchive
    @ObservationIgnored private let fileLock: CrossProcessFileLock
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var lastPersistedRevision: Int?
    @ObservationIgnored private var lastPersistedGeneration: Int = 0
    @ObservationIgnored private var lastPersistedFingerprint: UInt64?

    var hasUnsavedChanges: Bool {
        if let lastPersistedRevision {
            return lastPersistedRevision != revision
        }
        return revision != 0
    }

    init(fileURL: URL? = nil) {
        let resolvedURL: URL
        if let fileURL {
            resolvedURL = fileURL
        } else {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            resolvedURL = dir.appendingPathComponent("moneynote.json")
        }
        self.fileURL = resolvedURL
        self.diskArchive = LedgerDiskArchive(fileURL: resolvedURL)
        self.fileLock = CrossProcessFileLock(protectedFileURL: resolvedURL)
        do {
            try fileLock.withLock {
                _ = loadLocked()
            }
        } catch {
            persistenceIssue = .ioFailed(Self.readableDescription(of: error))
            diagLog("Store", "初始化读取失败: \(error.localizedDescription)", category: .error, level: .error)
        }
        // API Key 不随账本快照落盘：首次读取或空档时从 Keychain 恢复。
        if settings.ai.cloudAPIKey.isEmpty {
            settings.ai.cloudAPIKey = CloudCredentialStore.loadAPIKey()
        }
        diagLog("Store", "初始化完成：交易 \(transactions.count) 笔 · 分类 \(categories.count) · 账户 \(accounts.count) · 账本 \(books.count) · 文件 \(self.fileURL.lastPathComponent)", category: .app)
    }

    // MARK: - 当前账本
    var currentBook: Book {
        books.first { $0.id == settings.currentBookId } ?? books.first ?? Book.defaults[0]
    }

    var currentBookId: String { currentBook.id }

    func switchBook(_ id: String) {
        guard books.contains(where: { $0.id == id }) else { return }
        let name = books.first { $0.id == id }?.name ?? id
        settings.currentBookId = id
        scheduleSave()
        diagLog("Store", "切换账本 → \(name)", category: .data)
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
        LedgerQueries.currentTransactions(readModel)
    }

    private var readModel: LedgerReadModel {
        LedgerReadModel(transactions: transactions, categories: categories,
                        accounts: accounts, budgets: budgets, currentBookId: currentBookId)
    }

    // MARK: - 增删改
    func add(_ tx: Transaction) {
        transactions.insert(tx, at: 0)
        scheduleSave()
        maybeNotifyBudgetExceeded(for: tx)
        diagLog("Store", "新增交易 \(tx.type.rawValue) amount=\(tx.amountCents)分 cat=\(tx.categoryId) note=\(tx.note ?? "-") book=\(tx.bookId)", category: .data)
    }

    func update(_ tx: Transaction) {
        guard let index = transactions.firstIndex(where: { $0.id == tx.id }) else { return }
        transactions[index] = tx
        scheduleSave()
        diagLog("Store", "更新交易 id=\(tx.id) amount=\(tx.amountCents)分 note=\(tx.note ?? "-")", category: .data)
    }

    func delete(_ id: String) {
        transactions.removeAll { $0.id == id }
        scheduleSave()
        diagLog("Store", "删除交易 id=\(id)", category: .data)
    }

    func addCategory(_ category: Category) {
        categories.append(category); scheduleSave()
        diagLog("Store", "新增分类 \(category.name)", category: .data)
    }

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
        LedgerQueries.accountBalance(accountId: accountId, model: readModel)
    }

    func totalBalance() -> Int {
        LedgerQueries.totalBalance(readModel)
    }

    func addAccount(_ account: Account) {
        guard !accounts.contains(where: { $0.id == account.id }) else {
            updateAccount(account)
            return
        }
        accounts.append(account)
        scheduleSave()
        diagLog("Store", "新增账户 \(account.name) currency=\(account.currency)", category: .data)
    }

    func updateAccount(_ account: Account) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index] = account
        scheduleSave()
    }

    // MARK: - 预算
    func budget(month: String) -> Budget? {
        LedgerQueries.budget(month: month, model: readModel)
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
        for index in recurringRules.indices {
            var rule = recurringRules[index]
            guard rule.isDue(forMonth: referenceMonth) else { continue }
            let dayString = String(rule.startDate.suffix(2))
            let day = min(Int(dayString) ?? 1, daysInMonth(referenceMonth))
            let dateStr = String(format: "\(referenceMonth)-%02d 09:00", day)
            transactions.insert(Transaction(
                amountCents: rule.amountCents,
                type: rule.type,
                categoryId: rule.categoryId,
                bookId: rule.bookId,
                accountId: rule.accountId,
                toAccountId: rule.toAccountId,
                merchant: rule.note ?? "",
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
        guard let date = AppDate.parseMonth(month) else { return 28 }
        let calendar = Calendar(identifier: .gregorian)
        return calendar.range(of: .day, in: .month, for: date)?.count ?? 28
    }

    // MARK: - 设置
    func updateSettings(_ settings: AppSettings) {
        // 记录关键设置变更（AI 模式/本地引擎/模型）
        let old = self.settings.ai
        let new = settings.ai
        let oldModel = ModelCatalog.model(old.selectedModelId)
        let newModel = ModelCatalog.model(new.selectedModelId)
        if old.mode != new.mode || old.localEngine != new.localEngine || old.selectedModelId != new.selectedModelId {
            diagLog("Settings", "AI 设置变更：模式 \(old.mode.rawValue)→\(new.mode.rawValue) 引擎 \(old.localEngine.rawValue)→\(new.localEngine.rawValue) 模型 \(old.selectedModelId ?? "-")→\(new.selectedModelId ?? "-")", category: .settings)
        }
        if old.cloudAPIKey != new.cloudAPIKey || old.cloudBaseURL != new.cloudBaseURL || old.cloudModel != new.cloudModel {
            diagLog("Settings", "云端 AI 配置变更：模型 \(old.cloudModel)→\(new.cloudModel)", category: .settings)
        }
        if old.cloudAPIKey != new.cloudAPIKey {
            CloudCredentialStore.saveAPIKey(new.cloudAPIKey)
        }
        self.settings = settings
        scheduleSave()
        LocalModelLifecycle.settingsDidChange(
            oldAI: old,
            newAI: new,
            oldModel: oldModel,
            newModel: newModel
        )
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
        diagLog("Store", "清空所有数据（wipe）", category: .data, level: .warn)
    }

    // MARK: - 统计
    func monthKey(_ dateStr: String) -> String { LedgerQueries.monthKey(dateStr) }

    func currentMonth() -> String { AppDate.monthString() }

    func monthOffset(_ month: String, by offset: Int) -> String {
        guard let date = AppDate.parseMonth(month),
              let shifted = Calendar(identifier: .gregorian).date(byAdding: .month, value: offset, to: date) else {
            return month
        }
        return AppDate.monthString(shifted)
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
        LedgerQueries.summary(month: month, model: readModel)
    }

    func balance(month: String) -> Int {
        LedgerQueries.balance(month: month, model: readModel)
    }

    func categoryBreakdown(month: String, type: TxType) -> [(category: Category?, amount: Int)] {
        LedgerQueries.categoryBreakdown(month: month, type: type, model: readModel)
    }

    /// 指定分类在指定月份的支出合计（分）。
    func categoryExpense(categoryId: String, month: String) -> Int {
        LedgerQueries.categoryExpense(categoryId: categoryId, month: month, model: readModel)
    }

    /// 近 N 个月的收支趋势（含当月，升序）。
    func trend(monthsCount: Int) -> [(month: String, income: Int, expense: Int)] {
        LedgerQueries.trend(monthsCount: monthsCount, currentMonth: currentMonth(), model: readModel)
    }

    // MARK: - 任意日期区间统计（用于 周/月/年/自定义）
    /// 日期字符串比较（"yyyy-MM-dd" 可按字典序比较）。
    /// 账单 date 现在是 "yyyy-MM-dd HH:mm"，比较时统一取日期部分。
    func transactions(inStart start: String, end: String) -> [Transaction] {
        LedgerQueries.transactions(inStart: start, end: end, model: readModel)
    }

    /// 区间收支合计（转账不计）。
    func summary(start: String, end: String) -> (income: Int, expense: Int) {
        LedgerQueries.summary(start: start, end: end, model: readModel)
    }

    /// 区间内按分类聚合（指定类型）。
    func categoryBreakdown(start: String, end: String, type: TxType) -> [(category: Category?, amount: Int)] {
        LedgerQueries.categoryBreakdown(start: start, end: end, type: type, model: readModel)
    }

    /// 区间内每日某类型金额序列（用于每日趋势柱状图）；date 为 "yyyy-MM-dd"。
    func dailySeries(start: String, end: String, type: TxType) -> [(day: String, amount: Int)] {
        LedgerQueries.dailySeries(start: start, end: end, type: type, model: readModel)
    }

    /// 区间内单笔 Top N（指定类型，金额倒序）。
    func topTransactions(start: String, end: String, type: TxType, limit: Int = 5) -> [Transaction] {
        LedgerQueries.topTransactions(start: start, end: end, type: type, limit: limit, model: readModel)
    }

    /// 按分类统计指定月份区间（用于账户/标签维度）。
    func breakdownByAccount(month: String) -> [(account: Account?, amount: Int)] {
        LedgerQueries.breakdownByAccount(month: month, model: readModel)
    }

    /// 按标签统计指定月份支出。
    func breakdownByTag(month: String) -> [(tag: String, amount: Int)] {
        LedgerQueries.breakdownByTag(month: month, model: readModel)
    }

    // MARK: - 搜索（可指定账本范围）
    func search(_ query: String, allBooks: Bool = false) -> [Transaction] {
        LedgerQueries.search(query, allBooks: allBooks, model: readModel)
    }

    // MARK: - CSV 导出 / 导入
    func exportCSV() -> String {
        var lines = ["时间,类型,分类,金额,账户,商户名,商品名,备注,标签"]
        for tx in currentTransactions {
            let typeName = tx.type.displayName
            let categoryName = category(tx.categoryId)?.name ?? "未分类"
            let amount = String(format: "%.2f", Double(tx.amountCents) / 100)
            let accountName = account(tx.accountId)?.name ?? ""
            let merchant = (tx.merchant).replacingOccurrences(of: ",", with: "，")
            let product = (tx.productName ?? "").replacingOccurrences(of: ",", with: "，")
            let note = (tx.note ?? "").replacingOccurrences(of: ",", with: "，")
            let tags = tx.tags.joined(separator: "|")
            lines.append("\(tx.date),\(typeName),\(categoryName),\(amount),\(accountName),\(merchant),\(product),\(note),\(tags)")
        }
        diagLog("Store", "CSV 导出：\(currentTransactions.count) 笔", category: .io)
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
            if isHeader { isHeader = false; if row.contains("日期") || row.contains("时间") || row.lowercased().contains("date") { continue } }
            let cols = row.split(separator: ",", omittingEmptySubsequences: false).map { String($0) }
            guard cols.count >= 4 else { failed += 1; continue }
            let rawDate = cols[0].trimmingCharacters(in: .whitespaces)
            let typeName = cols[1].trimmingCharacters(in: .whitespaces)
            let categoryName = cols[2].trimmingCharacters(in: .whitespaces)
            let amountStr = cols.count > 3 ? cols[3].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "¥", with: "") : ""
            guard let amount = Double(amountStr), amount != 0 else { failed += 1; continue }
            let date: String
            if rawDate.isEmpty {
                date = formatToday()
            } else if let normalized = AppDate.canonicalTransactionString(from: rawDate) {
                date = normalized
            } else {
                failed += 1
                continue
            }
            let type: TxType = typeName.contains("收入") ? .income : (typeName.contains("转账") ? .transfer : .expense)
            let categoryId = categories.first(where: { $0.name == categoryName && $0.type == (type == .income ? .income : .expense) })?.id
                ?? categories(of: type == .income ? .income : .expense).first(where: { $0.id.hasSuffix("other") })?.id
                ?? "exp_other"
            // 新格式 9 列（含商户名/商品名）；旧格式 7 列（备注在 col5）兼容
            var merchant = ""
            var product = ""
            var note = ""
            var tags: [String] = []
            if cols.count >= 9 {
                merchant = cols[5].trimmingCharacters(in: .whitespaces)
                product = cols[6].trimmingCharacters(in: .whitespaces)
                note = cols[7]
                tags = cols[8].split(separator: "|").map(String.init)
            } else {
                note = cols.count > 5 ? cols[5] : ""
                tags = cols.count > 6 ? cols[6].split(separator: "|").map(String.init) : []
            }
            transactions.insert(Transaction(
                amountCents: Int((abs(amount) * 100).rounded()),
                type: type,
                categoryId: categoryId,
                bookId: currentBookId,
                merchant: merchant.isEmpty ? note : merchant,
                productName: product.isEmpty ? nil : product,
                note: note.isEmpty ? nil : note,
                date: date,
                tags: tags
            ), at: 0)
            imported += 1
        }
        if imported > 0 { scheduleSave() }
        diagLog("Store", "CSV 导入：成功 \(imported)，失败 \(failed)", category: .io, level: failed > 0 ? .warn : .info)
        return (imported, failed)
    }

    private func formatToday() -> String { AppDate.minuteString() }

    // MARK: - 首次启动示例数据
    /// 若确实无任何数据，生成一组演示流水，便于新用户快速理解。
    func seedSampleDataIfNeeded() {
        guard transactions.isEmpty else { return }
        let month = currentMonth()
        let day: (Int) -> String = { String(format: "\(month)-%02d 12:00", $0) }
        let samples: [Transaction] = [
            .init(amountCents: 4500, type: .expense, categoryId: "exp_food", bookId: currentBookId, merchant: "包子铺", productName: "包子豆浆", date: day(3)),
            .init(amountCents: 1200, type: .expense, categoryId: "exp_transport", bookId: currentBookId, merchant: "地铁", date: day(3)),
            .init(amountCents: 8900, type: .expense, categoryId: "exp_food", bookId: currentBookId, merchant: "日料店", productName: "午餐定食", date: day(5)),
            .init(amountCents: 25900, type: .expense, categoryId: "exp_shopping", bookId: currentBookId, merchant: "运动店", productName: "新球鞋", date: day(7), tags: ["犒劳"]),
            .init(amountCents: 3200, type: .expense, categoryId: "exp_fun", bookId: currentBookId, merchant: "电影院", productName: "电影票", date: day(10)),
            .init(amountCents: 1500000, type: .income, categoryId: "inc_salary", bookId: currentBookId, merchant: "公司", productName: "月薪", date: day(1)),
        ]
        transactions = samples
        scheduleSave()
    }

    // MARK: - 今日统计 / 速览
    /// 今日支出/收入（分，当前账本）。
    func todaySummary() -> (income: Int, expense: Int) {
        let today = AppDate.dayString(Date())
        var income = 0, expense = 0
        for tx in currentTransactions where AppDate.dayPart(tx.date) == today {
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
        let calendar = Calendar(identifier: .gregorian)
        var result: [(String, Int)] = []
        for offset in stride(from: 6, through: 0, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: Date()) else { continue }
            let key = AppDate.dayString(date)
            let sum = currentTransactions
                .filter { AppDate.dayPart($0.date) == key && $0.type == .expense }
                .reduce(0) { $0 + abs($1.amountCents) }
            result.append((key, sum))
        }
        return result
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
    /// 当前账本截至 now 的活跃度快照；非法日期和未来记录不参与。
    func calendarStats(month: String, now: Date = Date()) -> LedgerCalendarStats {
        LedgerQueries.calendarStats(month: month, now: now, model: readModel)
    }

    /// 指定月份（"YYYY-MM"）内有记账的日期集合（1...31）。
    func recordedDays(month: String) -> Set<Int> {
        Set(calendarStats(month: month).dailyCounts.keys)
    }

    /// 指定月份每天的有效交易笔数（热力图用）：[day: count]。
    func dailyCounts(month: String) -> [Int: Int] {
        calendarStats(month: month).dailyCounts
    }

    /// 当前账本截至今天的有效记录笔数。
    var totalRecordCount: Int {
        calendarStats(month: currentMonth()).totalRecordCount
    }

    /// 当前账本截至今天的记账天数（去重有效日期）。
    var totalRecordDays: Int {
        calendarStats(month: currentMonth()).totalRecordDays
    }

    /// 连续记账天数：今天未记时允许从昨天续算。
    func consecutiveDays() -> Int {
        calendarStats(month: currentMonth()).consecutiveDays
    }

    // MARK: - 资产管理（账户汇总）
    /// 账户资产列表：账户 + 当前余额（分）。
    var accountAssets: [(account: Account, balance: Int)] {
        accounts.map { (account: $0, balance: accountBalance($0.id)) }
    }

    /// 净资产（所有账户余额之和，分）。
    var netWorth: Int { totalBalance() }

    // MARK: - 持久化（去抖 200ms）
    private enum LoadOutcome {
        case missing
        case loaded
        case corrupt
        case unreadable
    }

    private func scheduleSave() {
        revision &+= 1
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            await self.flush()
        }
    }

    @discardableResult
    func flush() async -> Bool {
        do {
            return try fileLock.withLock { try flushLocked() }
        } catch {
            let detail = Self.readableDescription(of: error)
            persistenceIssue = .ioFailed(detail)
            diagLog("Store", "保存失败: \(detail)", category: .error, level: .error)
            return false
        }
    }

    private func flushLocked() throws -> Bool {
        let diskState = diskArchive.read()
        let diskGeneration: Int

        switch diskState {
        case .loaded(let snapshot, let fingerprint):
            diskGeneration = snapshot.generation ?? 0
            let changed = LedgerPersistencePolicy.hasExternalChange(
                persistedGeneration: lastPersistedGeneration,
                persistedFingerprint: lastPersistedFingerprint,
                diskGeneration: diskGeneration,
                diskFingerprint: fingerprint
            )
            if changed {
                guard !hasUnsavedChanges else {
                    persistenceIssue = .crossProcessConflict
                    diagLog(
                        "Store",
                        "保存冲突：磁盘 generation=\(diskGeneration)，本页基于 \(lastPersistedGeneration)",
                        category: .error,
                        level: .error
                    )
                    return false
                }
                apply(snapshot, fingerprint: fingerprint)
                persistenceIssue = nil
                return true
            }
            if !hasUnsavedChanges {
                persistenceIssue = nil
                return true
            }

        case .missing:
            diskGeneration = 0
            if !LedgerPersistencePolicy.canWriteMissingArchive(
                persistedGeneration: lastPersistedGeneration,
                persistedFingerprint: lastPersistedFingerprint
            ) {
                let detail = "账本文件意外缺失，已停止写入以保护现有数据"
                persistenceIssue = .ioFailed(detail)
                diagLog("Store", "保存失败: \(detail)", category: .error, level: .error)
                return false
            }

        case .corrupt(let detail):
            persistenceIssue = .corruptArchive(detail)
            diagLog("Store", "保存失败: \(detail)", category: .error, level: .error)
            return false

        case .unreadable(let detail):
            persistenceIssue = .ioFailed(detail)
            diagLog("Store", "保存失败: \(detail)", category: .error, level: .error)
            return false
        }

        let nextGeneration = LedgerPersistencePolicy.nextGeneration(
            persistedGeneration: lastPersistedGeneration,
            diskGeneration: diskGeneration
        )
        let snapshot = makeSnapshot(generation: nextGeneration)
        let encoded: (data: Data, fingerprint: UInt64)
        do {
            encoded = try diskArchive.encode(snapshot)
        } catch {
            persistenceIssue = .encodingFailed
            diagLog("Store", "保存失败: 快照编码失败", category: .error, level: .error)
            return false
        }

        do {
            try diskArchive.write(encoded.data)
        } catch {
            let detail = Self.readableDescription(of: error)
            persistenceIssue = .ioFailed(detail)
            diagLog("Store", "保存失败: \(detail)", category: .error, level: .error)
            return false
        }

        lastPersistedRevision = snapshot.revision
        lastPersistedGeneration = nextGeneration
        lastPersistedFingerprint = encoded.fingerprint
        persistenceIssue = nil
        return true
    }

    private func makeSnapshot(generation: Int) -> LedgerSnapshot {
        var persistedSettings = settings
        // API Key 只存 Keychain，绝不写入账本快照。
        persistedSettings.ai.cloudAPIKey = ""
        return LedgerSnapshot(
            transactions: transactions,
            categories: categories,
            accounts: accounts,
            books: books,
            budgets: budgets,
            recurringRules: recurringRules,
            savingsGoals: savingsGoals,
            settings: persistedSettings,
            revision: revision,
            generation: generation
        )
    }

    private func apply(_ snapshot: LedgerSnapshot, fingerprint: UInt64) {
        let snapshotKey = snapshot.settings.ai.cloudAPIKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
        transactions = snapshot.transactions
        categories = snapshot.categories.isEmpty ? Category.defaults : snapshot.categories
        accounts = snapshot.accounts.isEmpty ? Account.defaults : snapshot.accounts
        books = snapshot.books.isEmpty ? Book.defaults : snapshot.books
        budgets = snapshot.budgets
        recurringRules = snapshot.recurringRules
        savingsGoals = snapshot.savingsGoals ?? []
        settings = snapshot.settings
        if !snapshotKey.isEmpty {
            // 旧版存档里的明文 Key：迁移进 Keychain，下一次保存时从快照移除。
            if snapshotKey != CloudCredentialStore.loadAPIKey() {
                CloudCredentialStore.saveAPIKey(snapshotKey)
            }
            settings.ai.cloudAPIKey = snapshotKey
        } else {
            settings.ai.cloudAPIKey = CloudCredentialStore.loadAPIKey()
        }
        revision = snapshot.revision ?? 0
        lastPersistedRevision = revision
        lastPersistedGeneration = snapshot.generation ?? 0
        lastPersistedFingerprint = fingerprint
        if !books.contains(where: { $0.id == settings.currentBookId }) {
            settings.currentBookId = books.first?.id ?? Book.defaults[0].id
        }
    }

    private func loadLocked() -> LoadOutcome {
        switch diskArchive.read() {
        case .missing:
            diagLog("Store", "首次启动（无存档文件），使用默认数据", category: .app)
            return .missing

        case .loaded(let snapshot, let fingerprint):
            apply(snapshot, fingerprint: fingerprint)
            persistenceIssue = nil
            diagLog("Store", "读档成功：交易 \(transactions.count) 笔 · 账本 \(books.count) · 当前账本 \(currentBook.name)", category: .app)
            return .loaded

        case .corrupt(let detail):
            persistenceIssue = .corruptArchive(detail)
            diagLog("Store", "存档损坏，已停止写入: \(detail)", category: .error, level: .error)
            return .corrupt

        case .unreadable(let detail):
            persistenceIssue = .ioFailed(detail)
            diagLog("Store", "读取存档失败: \(detail)", category: .error, level: .error)
            return .unreadable
        }
    }

    /// 锁内按 generation + 内容指纹检查外部变更。`discardLocalChanges` 仅用于用户明确选择重新载入。
    private func synchronizeLocked(
        discardLocalChanges: Bool = false
    ) -> (safe: Bool, applied: Bool) {
        switch diskArchive.read() {
        case .missing:
            if !LedgerPersistencePolicy.canWriteMissingArchive(
                persistedGeneration: lastPersistedGeneration,
                persistedFingerprint: lastPersistedFingerprint
            ) {
                let detail = "账本文件不存在，无法确认磁盘数据是否完整"
                persistenceIssue = .ioFailed(detail)
                diagLog("Store", "同步失败: \(detail)", category: .error, level: .error)
                return (false, false)
            }
            return (true, false)

        case .corrupt(let detail):
            persistenceIssue = .corruptArchive(detail)
            diagLog("Store", "同步失败: \(detail)", category: .error, level: .error)
            return (false, false)

        case .unreadable(let detail):
            persistenceIssue = .ioFailed(detail)
            diagLog("Store", "同步失败: \(detail)", category: .error, level: .error)
            return (false, false)

        case .loaded(let snapshot, let fingerprint):
            let changed = LedgerPersistencePolicy.hasExternalChange(
                persistedGeneration: lastPersistedGeneration,
                persistedFingerprint: lastPersistedFingerprint,
                diskGeneration: snapshot.generation ?? 0,
                diskFingerprint: fingerprint
            )
            if changed && hasUnsavedChanges && !discardLocalChanges {
                persistenceIssue = .crossProcessConflict
                diagLog("Store", "检测到外部更新，但本实例还有未保存修改", category: .data, level: .warn)
                return (false, false)
            }
            if changed || discardLocalChanges {
                apply(snapshot, fingerprint: fingerprint)
                persistenceIssue = nil
                return (true, true)
            }
            return (true, false)
        }
    }

    /// App Intent 可能由独立进程写入同一存档；回到前台时按 generation 和内容指纹重载。
    @discardableResult
    func reloadFromDiskIfNewer() -> Bool {
        do {
            let result = try fileLock.withLock { synchronizeLocked() }
            if result.applied {
                diagLog("Store", "检测到外部写入，已从磁盘重载最新账本", category: .data)
            }
            return result.applied
        } catch {
            persistenceIssue = .ioFailed(Self.readableDescription(of: error))
            return false
        }
    }

    /// 提交新的 AI 写入前同步外部变更；任何无法确认磁盘一致性的情况都拒绝继续。
    func synchronizeExternalChanges() -> Bool {
        do {
            return try fileLock.withLock { synchronizeLocked().safe }
        } catch {
            persistenceIssue = .ioFailed(Self.readableDescription(of: error))
            return false
        }
    }

    /// 解决跨进程保存冲突：放弃本实例未保存的本地修改，载入锁内最新磁盘快照。
    @discardableResult
    func recoverFromExternalConflict() -> Bool {
        guard persistenceIssue == .crossProcessConflict else { return false }
        do {
            let result = try fileLock.withLock {
                synchronizeLocked(discardLocalChanges: true)
            }
            if result.applied {
                saveTask?.cancel()
                diagLog("Store", "已放弃本地冲突修改并重新载入最新账本", category: .data, level: .warn)
            }
            return result.applied
        } catch {
            persistenceIssue = .ioFailed(Self.readableDescription(of: error))
            return false
        }
    }

    /// 用户明确确认后，将损坏原文件另存为唯一备份，并以当前内存状态重建可写存档。
    @discardableResult
    func repairCorruptArchive() -> Bool {
        guard let issue = persistenceIssue, case .corruptArchive = issue else { return false }
        do {
            return try fileLock.withLock { try repairCorruptArchiveLocked() }
        } catch {
            persistenceIssue = .ioFailed(Self.readableDescription(of: error))
            diagLog("Store", "修复损坏存档失败: \(error.localizedDescription)", category: .error, level: .error)
            return false
        }
    }

    private func repairCorruptArchiveLocked() throws -> Bool {
        switch diskArchive.read() {
        case .loaded(let snapshot, let fingerprint):
            guard !hasUnsavedChanges else {
                persistenceIssue = .crossProcessConflict
                return false
            }
            apply(snapshot, fingerprint: fingerprint)
            persistenceIssue = nil
            return true

        case .unreadable(let detail):
            persistenceIssue = .ioFailed(detail)
            return false

        case .missing:
            lastPersistedRevision = nil
            lastPersistedGeneration = 0
            lastPersistedFingerprint = nil

        case .corrupt:
            do {
                if let backupURL = try diskArchive.quarantineInvalidArchive() {
                    recoveryBackupName = backupURL.lastPathComponent
                    diagLog("Store", "损坏存档已隔离备份: \(backupURL.lastPathComponent)", category: .data, level: .warn)
                }
            } catch {
                persistenceIssue = .ioFailed(Self.readableDescription(of: error))
                return false
            }
            lastPersistedRevision = nil
            lastPersistedGeneration = 0
            lastPersistedFingerprint = nil
        }

        let snapshot = makeSnapshot(generation: 1)
        let encoded = try diskArchive.encode(snapshot)
        try diskArchive.write(encoded.data)
        lastPersistedRevision = snapshot.revision
        lastPersistedGeneration = 1
        lastPersistedFingerprint = encoded.fingerprint
        persistenceIssue = nil
        return true
    }

    private static func readableDescription(of error: Error) -> String {
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? "未知文件错误" : description
    }
}
