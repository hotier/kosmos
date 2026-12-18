import Foundation

/// 会话状态保存在代码里而不是靠模型记忆：最近一次只读查询条件、最近执行过的工具，
/// 以及供下一轮规划使用的结构化摘要。模型每轮只收到这份紧凑状态。
struct AssistantAgentState: Codable, Equatable, Sendable {
    var lastQueryContext: AssistantQueryContext?
    var lastExecutedTools: [String]
    var updatedAt: TimeInterval

    init(
        lastQueryContext: AssistantQueryContext? = nil,
        lastExecutedTools: [String] = [],
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        self.lastQueryContext = lastQueryContext
        self.lastExecutedTools = lastExecutedTools
        self.updatedAt = updatedAt
    }

    mutating func recordQuery(
        _ context: AssistantQueryContext?,
        tools: [String],
        at timestamp: TimeInterval
    ) {
        if let context {
            lastQueryContext = context
        }
        for tool in tools where !tool.isEmpty {
            lastExecutedTools.append(tool)
        }
        if lastExecutedTools.count > 12 {
            lastExecutedTools = Array(lastExecutedTools.suffix(12))
        }
        updatedAt = timestamp
    }

    /// 给模型看的会话状态 JSON，只包含最近查询条件与已执行工具名。
    func promptJSON(maxCharacters: Int = 520) -> String {
        guard lastQueryContext != nil || !lastExecutedTools.isEmpty else { return "" }
        var payload: [String: Any] = [:]
        if !lastExecutedTools.isEmpty {
            payload["lastExecutedTools"] = lastExecutedTools
        }
        if let context = lastQueryContext,
           let data = try? JSONEncoder().encode(context),
           let object = try? JSONSerialization.jsonObject(with: data) {
            payload["lastQueryContext"] = object
        }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        if text.count <= maxCharacters { return text }
        return AssistantIntentContextResolver.promptContextJSON(
            lastQueryContext,
            maxCharacters: maxCharacters
        )
    }
}
