import Foundation
import UserNotifications

/// 本地通知管理：预算超支预警 + 每日记账提醒。
/// 遵循 ios-application-dev 规范：权限在使用时按需请求，不启动即弹。
@MainActor
final class NotificationManager {
    static let shared = NotificationManager()
    private init() {}

    private let center = UNUserNotificationCenter.current()

    /// 请求通知权限。
    func requestAuthorization() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    /// 安排每日记账提醒。
    func scheduleDailyReminder(hour: Int, minute: Int) async {
        center.removePendingNotificationRequests(withIdentifiers: ["moneynote.daily"])
        let content = UNMutableNotificationContent()
        content.title = "记一笔吧"
        content.body = "今天的收支别忘记录，账本才记得清。"
        content.sound = .default
        var components = DateComponents()
        components.hour = hour
        components.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        let request = UNNotificationRequest(identifier: "moneynote.daily", content: content, trigger: trigger)
        try? await center.add(request)
    }

    func cancelDailyReminder() {
        center.removePendingNotificationRequests(withIdentifiers: ["moneynote.daily"])
    }

    /// 预算超支即时提醒（同一月份只提醒一次）。
    func notifyBudgetExceeded(month: String, used: Int, budget: Int) async {
        let id = "moneynote.budget.\(month)"
        let pending = await center.pendingNotificationRequests()
        guard !pending.contains(where: { $0.identifier == id }) else { return }
        let content = UNMutableNotificationContent()
        content.title = "⚠️ 预算已超支"
        content.body = "\(MonthFormatter.display(month)) 已花费 ¥\(Money.display(used))，超出预算 ¥\(Money.display(budget))。"
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try? await center.add(request)
    }
}
