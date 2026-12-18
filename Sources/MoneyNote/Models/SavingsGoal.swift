import Foundation

// MARK: - 攒钱计划
/// 攒钱目标：设定目标金额，记录已攒金额与截止日。
struct SavingsGoal: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var bookId: String
    var name: String
    var icon: String = "target"
    /// 目标金额（分）
    var targetCents: Int
    /// 已攒金额（分），可手动调整或由交易累计
    var savedCents: Int = 0
    /// 目标达成日期 "YYYY-MM-DD"，可选
    var deadline: String?
    var createdAt: TimeInterval = Date().timeIntervalSince1970

    /// 完成进度 0...1
    var progress: Double {
        guard targetCents > 0 else { return 0 }
        return min(1, max(0, Double(savedCents) / Double(targetCents)))
    }

    var isCompleted: Bool { targetCents > 0 && savedCents >= targetCents }
}
