import Foundation

/// 会话状态保存在代码里而不是靠模型记忆：最近一次只读查询条件，供下一轮规划继承。
struct AssistantAgentState: Codable, Equatable, Sendable {
    var lastQueryContext: AssistantQueryContext?
    var updatedAt: TimeInterval

    init(
        lastQueryContext: AssistantQueryContext? = nil,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.lastQueryContext = lastQueryContext
        self.updatedAt = updatedAt
    }

    mutating func recordQuery(
        _ context: AssistantQueryContext?,
        at timestamp: TimeInterval
    ) {
        if let context {
            lastQueryContext = context
        }
        updatedAt = timestamp
    }
}
