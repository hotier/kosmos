import Foundation

/// 识图链路中真实发生的阶段，用于展示可读进度；不包含模型原始思维链或 JSON。
enum VisionRecognitionStage: Equatable, Sendable {
    case preparingImage
    case loadingModel
    case understandingImage
    case parsingOutput
    case normalizingResult
    case submittingEntry

    var statusText: String {
        switch self {
        case .preparingImage:
            return "正在读取并准备截图…"
        case .loadingModel:
            return "正在准备本地视觉模型…"
        case .understandingImage:
            return "正在理解账单截图内容…"
        case .parsingOutput:
            return "正在整理识别到的交易信息…"
        case .normalizingResult:
            return "正在核对金额、商户和交易类型…"
        case .submittingEntry:
            return "正在校验并尝试自动入账…"
        }
    }
}

typealias VisionRecognitionProgressHandler = @Sendable (VisionRecognitionStage) async -> Void
