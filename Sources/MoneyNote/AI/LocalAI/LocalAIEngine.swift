import Foundation
import UIKit

// MARK: - 本地 AI 引擎统一契约
//
// 三条本地路径（规则 / 系统模型 / 离线小模型 MiniCPM-V）都实现本协议，
// 输出只作为统一 Entry/CaptureExtraction 的原始提取结果。
//
// 调用方（AIExtractor 截图识别）只依赖本协议，
// 不关心底下用的哪个引擎。

/// 一次识别实际使用的引擎（用于 UI 展示「由 XX 识别」）
enum LocalEngineUsed: String, Sendable {
    case miniCPMV = "离线模型"
    case foundationModels = "系统模型"
    case rule = "规则引擎"
    case cloud = "云端"
    case none = "未识别"
}

struct LocalAIResult: Sendable {
    var bills: [BillInfo]
    var used: LocalEngineUsed
    /// 全部候选引擎都未产出账单时，最后一个可读的失败原因。
    var failureReason: String? = nil
}

/// 本地引擎接口
protocol LocalAIEngine: Sendable {
    /// 引擎标识
    var kind: LocalEngineUsed { get }
    /// 是否支持自然语言问答输出；不支持问答的引擎仍可用于结构化记账提取。
    var supportsAnswering: Bool { get }
    /// 是否支持图片（截图/票据）解析。纯文字引擎（如系统模型）不参与识图候选链，
    /// 避免把“不支持图片”误报成识图失败的最终原因。
    var supportsImageParsing: Bool { get }
    /// 当前是否可用（例如模型未下载、系统模型不可用 → false）
    func isAvailable() async -> Bool
    /// 从一段自然语言文本解析账单
    func parseText(_ text: String, context: LocalAIContext) async throws -> [BillInfo]
    /// 从一张图片（截图/票据）解析账单
    func parseImage(_ image: UIImage, context: LocalAIContext) async throws -> [BillInfo]
    /// 带真实阶段反馈的图片解析；未实现时回退到普通入口。
    func parseImage(
        _ image: UIImage,
        context: LocalAIContext,
        onProgress: VisionRecognitionProgressHandler?
    ) async throws -> [BillInfo]
    /// 查账问答（自然语言回答，非 JSON）—— 可选能力，默认不支持（extension 里给默认实现）
    func answer(_ prompt: String) async -> String?
    /// 流式查账问答：思考与回答使用独立通道，并携带预算与真实结束原因。
    func answerEvents(
        _ prompt: String,
        thinking: Bool,
        grammar: String?,
        budget: ModelGenerationBudget
    ) -> AsyncStream<ModelStreamEvent>
}

extension LocalAIEngine {
    var supportsAnswering: Bool { false }
    var supportsImageParsing: Bool { true }
    /// 可选能力：查账问答（自然语言回答，非 JSON）。默认不支持 → nil。
    func answer(_ prompt: String) async -> String? { nil }
    /// 可选能力：流式问答。默认不支持并返回失败结束事件。
    func answerEvents(
        _ prompt: String,
        thinking: Bool,
        grammar: String?,
        budget: ModelGenerationBudget
    ) -> AsyncStream<ModelStreamEvent> {
        AsyncStream { continuation in
            continuation.yield(.completed(ModelGenerationCompletion(
                finishReason: .failed,
                usage: .zero
            )))
            continuation.finish()
        }
    }

    func parseImage(
        _ image: UIImage,
        context: LocalAIContext,
        onProgress: VisionRecognitionProgressHandler?
    ) async throws -> [BillInfo] {
        try await parseImage(image, context: context)
    }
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
    /// 「查账问答」：按引擎链找能 natural-language 回答的引擎（目前只有 MiniCPM-V 支持）
    static func answer(_ prompt: String, settings: AISettings) async -> String? {
        for engine in engineChain(settings: settings) {
            guard !Task.isCancelled else { return nil }
            guard engine.supportsAnswering else { continue }
            let available = await engine.isAvailable()
            guard !Task.isCancelled else { return nil }
            if available, let a = await engine.answer(prompt), !Task.isCancelled, !a.isEmpty {
                return a
            }
        }
        return nil
    }

    /// 解析文本
    static func parseText(_ text: String, settings: AISettings, context: LocalAIContext) async -> LocalAIResult {
        let chain = engineChain(settings: settings)
        for engine in chain {
            guard !Task.isCancelled else { break }
            let available = await engine.isAvailable()
            guard !Task.isCancelled else { break }
            if available {
                do {
                    let bills = try await engine.parseText(text, context: context)
                    guard !Task.isCancelled else { break }
                    if !bills.isEmpty { return LocalAIResult(bills: bills, used: engine.kind) }
                } catch is CancellationError {
                    break
                } catch {
                    if Task.isCancelled { break }
                }
            }
        }
        return LocalAIResult(bills: [], used: .none)
    }

    /// 解析图片
    static func parseImage(
        _ image: UIImage,
        settings: AISettings,
        context: LocalAIContext,
        onProgress: VisionRecognitionProgressHandler? = nil
    ) async -> LocalAIResult {
        var lastFailureReason: String?
        func failureDescription(_ error: Error) -> String {
            if let aiError = error as? AIError,
               let description = aiError.errorDescription,
               !description.isEmpty {
                return description
            }
            return error.localizedDescription
        }
        // 用户明确选了某引擎 → 就按它来（不擅自先跑 OCR）。
        // 只有「自动(推荐)」才走「OCR+规则优先 → 小模型 → 系统模型」的启发式链。
        let rule = RuleNLEngine()
        var ruleAttempted = false
        if settings.localEngine == .auto {
            // 自动：先试 Vision OCR + 规则（快、准、跨 App、零下载），命中即返回
            ruleAttempted = true
            guard !Task.isCancelled else { return LocalAIResult(bills: [], used: .none) }
            let available = await rule.isAvailable()
            guard !Task.isCancelled else { return LocalAIResult(bills: [], used: .none) }
            if available {
                do {
                    await onProgress?(.understandingImage)
                    let bills = try await rule.parseImage(image, context: context)
                    guard !Task.isCancelled else { return LocalAIResult(bills: [], used: .none) }
                    if !bills.isEmpty { return LocalAIResult(bills: bills, used: .rule) }
                } catch is CancellationError {
                    return LocalAIResult(bills: [], used: .none)
                } catch {
                    if Task.isCancelled { return LocalAIResult(bills: [], used: .none) }
                    lastFailureReason = failureDescription(error)
                    diagLog(
                        "LocalAIRouter",
                        "规则识图失败：\(lastFailureReason ?? "-")",
                        category: .ai,
                        level: .warn
                    )
                }
            }
        }
        // 显式选择模型时只使用该模型；自动模式才按候选链降级。
        // - 不支持图片解析的引擎（系统模型）直接跳过，避免它的“不支持”覆盖真实失败原因；
        // - 自动模式已经跑过规则引擎，这里不再重复执行第二遍 OCR。
        for engine in engineChain(settings: settings) {
            if ruleAttempted, engine.kind == .rule { continue }
            guard engine.supportsImageParsing else { continue }
            guard !Task.isCancelled else { break }
            let available = await engine.isAvailable()
            guard !Task.isCancelled else { break }
            if available {
                do {
                    let bills = try await engine.parseImage(
                        image,
                        context: context,
                        onProgress: onProgress
                    )
                    guard !Task.isCancelled else { break }
                    if !bills.isEmpty { return LocalAIResult(bills: bills, used: engine.kind) }
                } catch is CancellationError {
                    break
                } catch {
                    if Task.isCancelled { break }
                    lastFailureReason = failureDescription(error)
                    diagLog(
                        "LocalAIRouter",
                        "引擎 \(engine.kind.rawValue) 识图失败：\(lastFailureReason ?? "-")",
                        category: .ai,
                        level: .warn
                    )
                }
            }
        }
        if lastFailureReason == nil, settings.localEngine == .miniCPMV {
            lastFailureReason = "当前选择的离线模型不可用（未下载完成、文件不完整或设备内存不足）"
        }
        return LocalAIResult(
            bills: [],
            used: .none,
            failureReason: lastFailureReason
        )
    }

    /// 对话/问答候选链（Assistant V2 使用）：按 AI 模式决定是否接入云端模型。
    /// - local：只用本地引擎链
    /// - cloud：只用云端（未配置时整条链不可用）
    /// - auto ：有云 Key 时云端优先，失败自动回退本地链
    /// - off  ：不调用任何模型
    static func answeringEngineChain(settings: AISettings) -> [LocalAIEngine] {
        let local = engineChain(settings: settings)
        switch settings.mode {
        case .off:
            return []
        case .local:
            return local
        case .cloud:
            return [CloudChatEngine(settings: settings)]
        case .auto:
            let cloud = CloudChatEngine(settings: settings)
            return cloud.isConfigured ? [cloud] + local : local
        }
    }

    /// 依据用户设置生成候选引擎顺序（自动降级链）
    static func engineChain(settings: AISettings) -> [LocalAIEngine] {
        let rule = RuleNLEngine()
        switch settings.localEngine {
        case .rule:
            return [rule]
        case .foundationModels:
            return [FoundationModelsEngine()]
        case .miniCPMV:
            // 用户明确选了「离线模型」→ 只用模型，不再用规则引擎兜底
            // （以前 rule 兜底会在模型 JSON 解析失败时返回很差的规则结果）
            return [MiniCPMVEngine(modelId: settings.selectedModelId)]
        case .auto:
            // 自动：仍保留逐级降级
            return [
                MiniCPMVEngine(modelId: settings.selectedModelId),
                FoundationModelsEngine(),
                rule,
            ]
        }
    }
}
