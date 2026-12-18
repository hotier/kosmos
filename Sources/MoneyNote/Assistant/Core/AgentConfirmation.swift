import Foundation

/// 用户确认请求（由 Assistant 执行层发起，UI 展示确认卡）。
struct AgentConfirmation: Identifiable {
    let id = UUID()
    let toolName: String
    let summary: String
    let sideEffect: ToolSideEffect
    let argumentsJSON: String
    /// destructive 的第二次确认（同一操作再次确认）。
    var secondPass: Bool = false
}

/// Assistant 管线的最终结果。
enum AgentReply {
    case text(String)
    case failed(String)
}
