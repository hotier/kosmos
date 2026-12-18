import Foundation

enum AssistantModelError: Error, Equatable, LocalizedError, Sendable {
    case aiDisabled
    case modelUnavailable
    case emptyOutput
    case cancelled
    case incompleteOutput(ModelGenerationFinishReason)
    case parseFailed(error: AssistantIntentParseError, rawOutput: String)

    var errorDescription: String? {
        switch self {
        case .aiDisabled:
            return "AI 模式已关闭：请在「设置 → AI 记账」选择「本地」、「云端」或「自动」后再试。"
        case .modelUnavailable:
            return "当前没有可用的 AI 模型：请先下载离线模型，或在「设置 → AI 记账」配置云端 API Key。"
        case .emptyOutput:
            return "本地模型没有返回内容"
        case .cancelled:
            return "已停止理解"
        case .incompleteOutput(let reason):
            switch reason {
            case .contextExhausted:
                return "本次描述超出模型上下文，指令没有生成完整。请精简后重试。"
            case .maxTokens, .reasoningBudgetExceeded:
                return "模型生成指令时达到长度上限。请缩短描述后重试。"
            default:
                return "模型没有完整生成操作指令，请重试。"
            }
        case .parseFailed(let error, _):
            return error.localizedDescription
        }
    }
}
