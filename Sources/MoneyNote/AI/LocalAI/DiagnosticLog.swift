import Foundation
import Observation

// MARK: - 全局诊断日志（真机可在 设置→关于→诊断日志 查看）
//
// 环形缓冲，线程安全；AI 识别链路关键节点都写入这里。
// 同时仍输出到 NSLog，便于接 Mac 时用 Console 看。
@Observable
final class DiagnosticLog: @unchecked Sendable {
    static let shared = DiagnosticLog()

    struct Entry: Identifiable {
        let id = UUID()
        let time: Date
        let tag: String
        let message: String
    }

    /// 最近日志（新→旧，最多保留 maxCount 条）
    private(set) var entries: [Entry] = []
    private let maxCount = 500
    private let lock = NSLock()

    private init() {}

    /// 记录一条（tag 如 "MiniCPMVEngine"/"ScanView"/"LlamaBridge"）
    func log(_ tag: String, _ message: String) {
        let entry = Entry(time: Date(), tag: tag, message: message)
        lock.lock()
        entries.insert(entry, at: 0)
        if entries.count > maxCount { entries.removeLast(entries.count - maxCount) }
        lock.unlock()
        NSLog("[\(tag)] \(message)")
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }

    /// 纯文本导出（复制用）
    func exportText() -> String {
        lock.lock(); defer { lock.unlock() }
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return entries.reversed().map { "[\(fmt.string(from: $0.time))] \($0.tag): \($0.message)" }
            .joined(separator: "\n")
    }
}

/// 便捷全局函数
func diagLog(_ tag: String, _ message: String) {
    DiagnosticLog.shared.log(tag, message)
}
