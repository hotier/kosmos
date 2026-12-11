import Foundation
import UIKit

// MARK: - 本地 AI 引擎统一契约
//
// 三条本地路径（规则 / 系统模型 / 离线小模型 MiniCPM-V）都实现本协议，
// 输出统一为 [BillInfo]，后续经 BillInfo.toTransaction 入账。
//
// 调用方（AIExtractor 截图识别、AssistantChatView 文字记账）只依赖本协议，
// 不关心底下用的哪个引擎。

/// 一次识别实际使用的引擎（用于 UI 展示「由 XX 识别」）
enum LocalEngineUsed: String, Sendable {
    case miniCPMV = "MiniCPM-V 4.6"
    case foundationModels = "系统模型"
    case rule = "规则引擎"
    case cloud = "云端"
    case none = "未识别"
}

struct LocalAIResult: Sendable {
    var bills: [BillInfo]
    var used: LocalEngineUsed
}

/// 本地引擎接口
protocol LocalAIEngine: Sendable {
    /// 引擎标识
    var kind: LocalEngineUsed { get }
    /// 当前是否可用（例如模型未下载、系统模型不可用 → false）
    func isAvailable() async -> Bool
    /// 从一段自然语言文本解析账单
    func parseText(_ text: String, context: LocalAIContext) async throws -> [BillInfo]
    /// 从一张图片（截图/票据）解析账单
    func parseImage(_ image: UIImage, context: LocalAIContext) async throws -> [BillInfo]
}

/// 引擎调用上下文（传给 prompt / 规则做分类映射）
struct LocalAIContext: Sendable {
    var categories: [Category]
    var now: Date = Date()

    var categoryNames: [String] { categories.map { $0.name } }
}

// MARK: - 统一入口
//
// 按 AISettings 选择引擎，并实现逐级降级：
//   auto:  MiniCPM-V(已下载) → 系统模型 → 规则
//   指定引擎不可用时同样降级到规则，保证「任何情况离线都能记账」。
enum LocalAIRouter {
    /// 解析文本
    static func parseText(_ text: String, settings: AISettings, context: LocalAIContext) async -> LocalAIResult {
        let chain = engineChain(settings: settings)
        for engine in chain {
            if await engine.isAvailable(),
               let bills = try? await engine.parseText(text, context: context),
               !bills.isEmpty {
                return LocalAIResult(bills: bills, used: engine.kind)
            }
        }
        return LocalAIResult(bills: [], used: .none)
    }

    /// 解析图片
    static func parseImage(_ image: UIImage, settings: AISettings, context: LocalAIContext) async -> LocalAIResult {
        // 截图识别策略：优先「Vision OCR + 规则提取」（快、准、跨 App 通用、全设备零下载）；
        // OCR/规则没结果时，再按用户所选引擎(小模型/系统模型)兜底。
        let rule = RuleNLEngine()
        if settings.localEngine != .rule {
            // 非纯规则模式：先试 OCR+规则，命中即可返回
            if await rule.isAvailable(),
               let bills = try? await rule.parseImage(image, context: context),
               !bills.isEmpty {
                return LocalAIResult(bills: bills, used: .rule)
            }
        }
        // 兜底：按用户选择的引擎链（含小模型/系统模型/规则）
        for engine in engineChain(settings: settings) {
            if await engine.isAvailable(),
               let bills = try? await engine.parseImage(image, context: context),
               !bills.isEmpty {
                return LocalAIResult(bills: bills, used: engine.kind)
            }
        }
        return LocalAIResult(bills: [], used: .none)
    }

    /// 依据用户设置生成候选引擎顺序（自动降级链）
    static func engineChain(settings: AISettings) -> [LocalAIEngine] {
        // 规则引擎永远兜底，放最后
        let rule = RuleNLEngine()
        switch settings.localEngine {
        case .rule:
            return [rule]
        case .foundationModels:
            return [FoundationModelsEngine(), rule]
        case .miniCPMV:
            return [MiniCPMVEngine(modelId: settings.selectedModelId), rule]
        case .auto:
            return [
                MiniCPMVEngine(modelId: settings.selectedModelId),
                FoundationModelsEngine(),
                rule,
            ]
        }
    }
}
