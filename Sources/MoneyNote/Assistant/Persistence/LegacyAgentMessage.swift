import Foundation

/// 历史 Agent checkpoint 的消息模型。
/// Codable 线格式与旧版本完全一致，仅用于读取 `agent_checkpoint.messages` 中的已有数据。
enum AgentMessage: Codable, Equatable {
    case user(String)
    case assistantText(String)
    case assistantToolCall(AgentModelToolCall)
    case toolResult(toolName: String, text: String, ok: Bool)

    private enum Keys: String, CodingKey {
        case type
        case text
        case call
        case toolName
        case ok
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "user":
            self = .user(try c.decode(String.self, forKey: .text))
        case "assistantText":
            self = .assistantText(try c.decode(String.self, forKey: .text))
        case "assistantToolCall":
            self = .assistantToolCall(try c.decode(AgentModelToolCall.self, forKey: .call))
        case "toolResult":
            self = .toolResult(
                toolName: try c.decode(String.self, forKey: .toolName),
                text: try c.decode(String.self, forKey: .text),
                ok: try c.decode(Bool.self, forKey: .ok)
            )
        default:
            throw DecodingError.dataCorrupted(.init(
                codingPath: c.codingPath,
                debugDescription: "unknown AgentMessage type \(type)"
            ))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case .user(let text):
            try c.encode("user", forKey: .type)
            try c.encode(text, forKey: .text)
        case .assistantText(let text):
            try c.encode("assistantText", forKey: .type)
            try c.encode(text, forKey: .text)
        case .assistantToolCall(let call):
            try c.encode("assistantToolCall", forKey: .type)
            try c.encode(call, forKey: .call)
        case .toolResult(let toolName, let text, let ok):
            try c.encode("toolResult", forKey: .type)
            try c.encode(toolName, forKey: .toolName)
            try c.encode(text, forKey: .text)
            try c.encode(ok, forKey: .ok)
        }
    }
}

/// 历史 checkpoint 中记录的模型工具调用。
struct AgentModelToolCall: Equatable, Identifiable, Codable {
    let id: String
    let name: String
    let argumentsJSON: String
}
