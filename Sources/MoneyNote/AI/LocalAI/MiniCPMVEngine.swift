import Foundation
import UIKit

// MARK: - 离线小模型引擎（llama.cpp 多模态 / 文本）
//
// 支持两类模型（由 ModelCatalog 中 ModelDescriptor.capability 决定）：
//   - vision：MiniCPM-V 4.6 / 2.6 —— 可喂图（截图理解记账）+ 文字
//   - text  ：Qwen2.5-1.5B / 0.5B —— 仅文字理解记账
//
// 运行时流程：
//   1. isAvailable：模型组已完整下载 + 内存达标 + LlamaBridge 符号已加载
//   2. parseImage：视觉模型 → 图片预处理 → LlamaBridge 图文推理 → JSON → BillInfo
//   3. parseText ：任一模型 → 文本 prompt → LlamaBridge 文本推理 → JSON → BillInfo
//   任一环节不可用 → 抛错，Router 自动降级。
struct MiniCPMVEngine: LocalAIEngine {
    let modelId: String?

    var kind: LocalEngineUsed { .miniCPMV }

    private var model: ModelDescriptor? { ModelCatalog.model(modelId) }

    func isAvailable() async -> Bool {
        guard let model = model else { return false }
        guard Self.physicalMemory() >= model.minRAMBytes else { return false }
        let ready = await MainActor.run { ModelDownloadManager.shared.isReady(model) }
        // framework 已链接即可用；模型加载在首次 parse 时按需完成（mn_load）。
        return ready && LlamaBridge.shared.isLinked
    }

    // MARK: - 文本
    func parseText(_ text: String, context: LocalAIContext) async throws -> [BillInfo] {
        guard model != nil, await isAvailable() else { throw AIError.localEngineUnavailable }
        guard let model else { throw AIError.localEngineUnavailable }
        let prompt = PromptBuilder.localText(text: text, categories: context.categoryNames)
        let path = await MainActor.run { self.modelPath(model) }
        guard let raw = LlamaBridge.shared.generate(
            prompt: prompt,
            modelPath: path,
            mmprojPath: nil
        ) else { throw AIError.localEngineUnavailable }
        return AIExtractor.parseBills(raw)
    }

    // MARK: - 图片（仅视觉模型）
    func parseImage(_ image: UIImage, context: LocalAIContext) async throws -> [BillInfo] {
        guard let model, model.isVision else { throw AIError.localEngineUnavailable }
        guard await isAvailable() else { throw AIError.localEngineUnavailable }
        let mmproj = await MainActor.run { self.mmprojPath(model) }
        guard let mmproj else { throw AIError.localEngineUnavailable }
        let prepared = ImagePreprocess.normalized(image)
        let series = PromptBuilder.visionSeries(forModelId: model.id)
        let prompt = PromptBuilder.localVision(categories: context.categoryNames, series: series)
        let path = await MainActor.run { self.modelPath(model) }
        guard let raw = LlamaBridge.shared.generate(
            prompt: prompt,
            image: prepared,
            modelPath: path,
            mmprojPath: mmproj
        ) else {
            diagLog("MiniCPMVEngine", "推理返回 nil（模型/图像预处理/评估失败）model=\(model.id)")
            throw AIError.localEngineUnavailable
        }
        diagLog("MiniCPMVEngine", "原始输出(\(model.id), \(raw.count)字): \(raw.prefix(800))")
        let bills = AIExtractor.parseBills(raw)
        diagLog("MiniCPMVEngine", "解析出 \(bills.count) 笔")
        let merged = Self.mergeIfSingleOrder(bills)
        if merged.count != bills.count {
            diagLog("MiniCPMVEngine", "多条归并为 1 笔：原 \(bills.count) → \(merged.count)，金额 \(merged.first?.amount ?? 0)")
        }
        return merged
    }

    /// 账单截图兜底归并：模型常把订单里的商品明细/费用/优惠逐行拆成多笔。
    /// 若解析出多笔且金额都很小（典型订单明细），合并为 1 笔，取「最合理的实付金额」。
    static func mergeIfSingleOrder(_ bills: [BillInfo]) -> [BillInfo] {
        guard bills.count > 1 else { return bills }
        let amounts = bills.compactMap { $0.amount }.map { abs($0) }
        guard !amounts.isEmpty else { return bills }
        // 过滤明显误读（>5000：日常账单/外卖极少超过）；订单最终实付通常是其中最大的合理值
        let sane = amounts.filter { $0 > 0 && $0 <= 5000 }
        let chosen = sane.max() ?? amounts.max() ?? 0
        let note = bills.compactMap { ($0.note?.isEmpty == false) ? $0.note : nil }.first
        let cat = bills.compactMap { $0.category }.first
        let time = bills.compactMap { $0.time }.first
        var merged = bills[0]
        merged.amount = -chosen
        merged.type = .expense
        merged.note = note
        merged.category = cat
        merged.time = time
        merged.confidence = 0.5
        return [merged]
    }

    // MARK: - 路径（@MainActor：依赖 ModelDownloadManager 的主线程状态）
    @MainActor
    private func modelPath(_ model: ModelDescriptor) -> String {
        let llm = model.files.first { $0.role == .llm } ?? model.files[0]
        return ModelDownloadManager.shared.localPath(model, file: llm).path
    }

    @MainActor
    private func mmprojPath(_ model: ModelDescriptor) -> String? {
        guard let f = model.files.first(where: { $0.role == .mmproj }) else { return nil }
        return ModelDownloadManager.shared.localPath(model, file: f).path
    }

    static func physicalMemory() -> Int64 {
        Int64(ProcessInfo.processInfo.physicalMemory)
    }
}
