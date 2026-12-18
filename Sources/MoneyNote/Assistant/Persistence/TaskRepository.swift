import Foundation

/// 当前 Assistant 任务记录；沿用 `agent_task` 的旧表结构和字段。
@MainActor
enum TaskRepository {
    static func save(_ t: AgentTask) { AgentDatabase.shared.saveTask(t) }
    static func loadRecent(limit: Int = 20) -> [AgentTask] { AgentDatabase.shared.loadRecentTasks(limit: limit) }
}

