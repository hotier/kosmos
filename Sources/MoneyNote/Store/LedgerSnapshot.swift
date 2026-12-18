import Foundation

/// 主账本磁盘快照；所有字段保持原有 JSON 键以兼容旧版本存档。
struct LedgerSnapshot: Codable {
    var transactions: [Transaction]
    var categories: [Category]
    var accounts: [Account]
    var books: [Book]
    var budgets: [Budget]
    var recurringRules: [RecurringRule]
    var savingsGoals: [SavingsGoal]?
    var settings: AppSettings
    var revision: Int?
    var generation: Int?
}
