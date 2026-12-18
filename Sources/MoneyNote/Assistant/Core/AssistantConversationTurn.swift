import Foundation

enum AssistantConversationRole: String, Codable, Equatable, Sendable {
    case user
    case assistant
}

/// 传入本地模型的轻量会话快照。
/// 只保留最近几轮可读文本，不持久化图片、工具参数或隐藏推理。
struct AssistantConversationTurn: Codable, Equatable, Sendable {
    let role: AssistantConversationRole
    let text: String

    init(role: AssistantConversationRole, text: String) {
        self.role = role
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum AssistantConversationWindow {
    static let maxTurns = 6
    static let maxTotalCharacters = 1_000
    static let maxTurnCharacters = 500

    /// 从旧到新保留最近轮次，并优先保留较新的内容。
    static func recent(
        _ history: [AssistantConversationTurn],
        maxTurns: Int = maxTurns,
        maxTotalCharacters: Int = maxTotalCharacters
    ) -> [AssistantConversationTurn] {
        guard maxTurns > 0, maxTotalCharacters > 0 else { return [] }

        var remaining = maxTotalCharacters
        var selected: [AssistantConversationTurn] = []
        for turn in history.reversed() {
            guard selected.count < maxTurns, remaining > 0 else { break }
            var text = turn.text
            guard !text.isEmpty else { continue }
            let turnLimit = min(maxTurnCharacters, remaining)
            if text.count > turnLimit {
                text = String(text.prefix(max(0, turnLimit - 1))) + "…"
            }
            guard !text.isEmpty else { continue }
            selected.append(AssistantConversationTurn(role: turn.role, text: text))
            remaining -= text.count
        }
        return selected.reversed()
    }
}
