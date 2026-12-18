import Foundation

/// 当前 Assistant 任务记录；沿用 `agent_task` 的旧表结构和字段。
@MainActor
enum TaskRepository {
    static func save(_ t: AgentTask) { AgentDatabase.shared.saveTask(t) }
    static func loadRecent(limit: Int = 20) -> [AgentTask] { AgentDatabase.shared.loadRecentTasks(limit: limit) }
}

/// 旧 Agent checkpoint 的只读兼容入口。
@MainActor
enum CheckpointRepository {
    static func latestMessages(taskId: String) -> (step: Int, messages: [AgentMessage])? {
        guard let raw = AgentDatabase.shared.latestCheckpoint(taskId: taskId),
              let data = raw.messages.data(using: .utf8),
              let messages = try? JSONDecoder().decode([AgentMessage].self, from: data) else {
            return nil
        }
        return (raw.step, messages)
    }

    static func latest(taskId: String) -> (step: Int, messages: String)? {
        AgentDatabase.shared.latestCheckpoint(taskId: taskId)
    }
}
