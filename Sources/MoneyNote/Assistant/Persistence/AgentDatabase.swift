import Foundation
import SQLite3

/// Assistant 历史元数据数据库，继续使用既有的 `Application Support/MoneyNote/agent.sqlite`。
/// 表结构属于兼容格式：`agent_task`（当前任务记录）、`agent_checkpoint`（只读历史）、
/// `agent_episode`（当前任务完成记录）。不得自动删除或迁移用户已有文件。
final class AgentDatabase: @unchecked Sendable {
    static let shared = AgentDatabase()

    private var db: OpaquePointer?
    private let lock = NSLock()

    private init() { open() }

    private var fileURL: URL? {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let dir else { return nil }
        let d = dir.appendingPathComponent("MoneyNote", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("agent.sqlite")
    }

    private func open() {
        guard let url = fileURL else { return }
        if sqlite3_open(url.path, &db) != SQLITE_OK {
            diagLog("AgentDB", "open 失败: \(String(cString: sqlite3_errmsg(db)))", category: .ai, level: .warn)
            db = nil
            return
        }
        exec("""
        CREATE TABLE IF NOT EXISTS agent_task (
            id TEXT PRIMARY KEY, question TEXT, status TEXT, createdAt REAL, finishedAt REAL,
            stepsUsed INTEGER, toolCalls INTEGER, answer TEXT, failureReason TEXT
        );
        CREATE TABLE IF NOT EXISTS agent_checkpoint (
            id INTEGER PRIMARY KEY AUTOINCREMENT, taskId TEXT, step INTEGER, messages TEXT, createdAt REAL
        );
        CREATE TABLE IF NOT EXISTS agent_episode (
            id INTEGER PRIMARY KEY AUTOINCREMENT, taskId TEXT, question TEXT, answer TEXT, createdAt REAL
        );
        """)
    }

    private func exec(_ sql: String) {
        guard let db else { return }
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            diagLog("AgentDB", "exec 失败: \(String(cString: sqlite3_errmsg(db)))", category: .ai, level: .warn)
        }
    }

    // MARK: - task

    func saveTask(_ t: AgentTask) {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO agent_task (id,question,status,createdAt,finishedAt,stepsUsed,toolCalls,answer,failureReason)
        VALUES (?,?,?,?,?,?,?,?,?)
        """
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(st) }
        bindText(st, 1, t.id); bindText(st, 2, t.question); bindText(st, 3, t.status.rawValue)
        sqlite3_bind_double(st, 4, t.createdAt)
        if let f = t.finishedAt { sqlite3_bind_double(st, 5, f) } else { sqlite3_bind_null(st, 5) }
        sqlite3_bind_int(st, 6, Int32(t.stepsUsed)); sqlite3_bind_int(st, 7, Int32(t.toolCalls))
        if let a = t.answer { bindText(st, 8, a) } else { sqlite3_bind_null(st, 8) }
        if let fr = t.failureReason { bindText(st, 9, fr) } else { sqlite3_bind_null(st, 9) }
        sqlite3_step(st)
    }

    func loadRecentTasks(limit: Int = 20) -> [AgentTask] {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return [] }
        var out: [AgentTask] = []
        var st: OpaquePointer?
        let sql = "SELECT id,question,status,createdAt,finishedAt,stepsUsed,toolCalls,answer,failureReason FROM agent_task ORDER BY createdAt DESC LIMIT ?"
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int(st, 1, Int32(limit))
        while sqlite3_step(st) == SQLITE_ROW {
            let fallback = AgentTask(question: colText(st, 2) ?? "")
            let task = AgentTask(
                id: colText(st, 1) ?? fallback.id,
                question: colText(st, 2) ?? "",
                status: AgentTaskStatus(rawValue: colText(st, 3) ?? "") ?? .pending,
                createdAt: sqlite3_column_double(st, 4),
                finishedAt: sqlite3_column_type(st, 5) == SQLITE_NULL ? nil : sqlite3_column_double(st, 5),
                stepsUsed: Int(sqlite3_column_int(st, 6)),
                toolCalls: Int(sqlite3_column_int(st, 7)),
                answer: colText(st, 8),
                failureReason: colText(st, 9)
            )
            out.append(task)
        }
        return out
    }

    // MARK: - checkpoint（只读历史兼容）

    func latestCheckpoint(taskId: String) -> (step: Int, messages: String)? {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return nil }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT step,messages FROM agent_checkpoint WHERE taskId=? ORDER BY id DESC LIMIT 1", -1, &st, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(st) }
        bindText(st, 1, taskId)
        guard sqlite3_step(st) == SQLITE_ROW else { return nil }
        return (Int(sqlite3_column_int(st, 0)), colText(st, 1) ?? "")
    }

    // MARK: - episode

    func saveEpisode(taskId: String, question: String, answer: String) {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO agent_episode (taskId,question,answer,createdAt) VALUES (?,?,?,?)", -1, &st, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(st) }
        bindText(st, 1, taskId); bindText(st, 2, question); bindText(st, 3, answer)
        sqlite3_bind_double(st, 4, Date().timeIntervalSince1970)
        sqlite3_step(st)
    }

    // MARK: - 绑定小工具

    private func bindText(_ st: OpaquePointer?, _ i: Int32, _ s: String) {
        sqlite3_bind_text(st, i, s, -1, SQLITE_TRANSIENT)
    }

    private func colText(_ st: OpaquePointer?, _ i: Int32) -> String? {
        guard sqlite3_column_type(st, i) != SQLITE_NULL, let c = sqlite3_column_text(st, i) else { return nil }
        return String(cString: c)
    }
}

/// sqlite3 的「拷贝字符串」析构标记（Swift 里没有这个常量，要自己造）
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
