import Foundation

// MARK: - 周期记账规则
/// 周期重复的自动记账（房租、订阅、工资等）。
/// 每次 App 启动或用户触发时，Store 会根据 lastGeneratedMonth 补生成到当前月。
enum RecurrenceFrequency: String, Codable, CaseIterable, Identifiable, Sendable {
    case monthly = "每月"
    case weekly = "每周"
    case daily = "每天"

    var id: String { rawValue }
}

struct RecurringRule: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var bookId: String
    /// 模板交易（date 会被规则按频率覆盖）
    var amountCents: Int
    var type: TxType
    var categoryId: String
    var accountId: String?
    var toAccountId: String?
    var note: String?
    var tags: [String] = []
    var frequency: RecurrenceFrequency
    /// 起始日期 "YYYY-MM-DD"
    var startDate: String
    /// 是否启用
    var enabled: Bool = true
    /// 最后已生成的月份（"YYYY-MM"），避免重复生成
    var lastGeneratedMonth: String?

    /// 该规则是否到期需要在 referenceMonth 生成。
    func isDue(forMonth referenceMonth: String) -> Bool {
        guard enabled else { return false }
        // 只对 >= 起始月 且 > 已生成月的月份生成
        let startMonth = String(startDate.prefix(7))
        if referenceMonth < startMonth { return false }
        if let last = lastGeneratedMonth, referenceMonth <= last { return false }
        return true
    }
}
