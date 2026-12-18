import Foundation

/// Assistant 任务状态。rawValue 是 `agent_task.status` 的历史持久化格式，不可修改。
enum AgentTaskStatus: String, Codable, Sendable {
    case pending
    case running
    case completed
    case failed
    case cancelled
    case awaitingConfirmation
}

/// 一次 Assistant 请求的任务记录。
/// 字段和 Codable 键对应历史 `agent_task` 数据，保留用于任务展示、持久化与失败重试。
struct AgentTask: Codable, Identifiable, Sendable {
    let id: String
    let question: String
    var status: AgentTaskStatus = .pending
    var createdAt: TimeInterval
    var finishedAt: TimeInterval? = nil
    var stepsUsed: Int = 0
    var toolCalls: Int = 0
    var answer: String? = nil
    var failureReason: String? = nil

    init(question: String) {
        self.id = "task_" + UUID().uuidString.prefix(8)
        self.question = question
        self.createdAt = Date().timeIntervalSince1970
    }

    init(id: String, question: String, status: AgentTaskStatus, createdAt: TimeInterval,
         finishedAt: TimeInterval?, stepsUsed: Int, toolCalls: Int,
         answer: String?, failureReason: String?) {
        self.id = id
        self.question = question
        self.status = status
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.stepsUsed = stepsUsed
        self.toolCalls = toolCalls
        self.answer = answer
        self.failureReason = failureReason
    }
}
