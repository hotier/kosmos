import Foundation

/// 当前 Assistant 完成任务后的 episode 持久化入口。
/// 继续写入历史 `agent_episode` 表，不自动清理已有数据。
@MainActor
enum MemoryManager {
    static func recordEpisode(taskId: String, question: String, answer: String) {
        AgentDatabase.shared.saveEpisode(taskId: taskId, question: question, answer: answer)
    }
}
