import Foundation
import UIKit

#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - 系统模型引擎：Apple Foundation Models（iOS 26+）
//
// 零下载、系统级隐私的端侧 LLM。仅支持纯文字记账（截图仍走视觉模型或规则 OCR）。
// 用 @Generable 结构直出账单数组，失败/不可用自动降级。
//
// 用 #if canImport(FoundationModels) 守卫：旧 SDK / 旧系统下整个实现为空壳，
// isAvailable 返回 false，Router 自动降级规则引擎。
struct FoundationModelsEngine: LocalAIEngine {
    var kind: LocalEngineUsed { .foundationModels }
    /// 系统模型只做纯文字，不参与图片候选链。
    var supportsImageParsing: Bool { false }

    func isAvailable() async -> Bool {
        if #available(iOS 26.0, macOS 26.0, *) {
            return FoundationModelsBridge.isAvailable
        }
        return false
    }

    func parseText(_ text: String, context: LocalAIContext) async throws -> [BillInfo] {
        try Task.checkCancellation()
        guard #available(iOS 26.0, macOS 26.0, *) else { throw AIError.localEngineUnavailable }
        let bills = try await FoundationModelsBridge.parseText(text, context: context)
        try Task.checkCancellation()
        return bills
    }

    func parseImage(_ image: UIImage, context: LocalAIContext) async throws -> [BillInfo] {
        // 系统模型不做图，交给视觉模型 / 规则 OCR
        throw AIError.localEngineUnavailable
    }
}

// MARK: - FoundationModels 桥接
enum FoundationModelsBridge {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, *)
    static func parseText(_ text: String, context: LocalAIContext) async throws -> [BillInfo] {
        try Task.checkCancellation()
        guard SystemLanguageModel.default.availability == .available else {
            throw AIError.localEngineUnavailable
        }
        let catLine = context.categoryNames.isEmpty
            ? "" : "可选分类：\(context.categoryNames.joined(separator: "、"))。"

        let session = LanguageModelSession(
            instructions: """
            你是记账助手。把用户这句话转换成一条记账记录，调用工具返回结果。\
            支出金额为负、收入为正；merchant（商户名）必填；productName（商品名）可选；category 从可选分类里选。\(catLine)
            """
        )
        let response = try await session.respond(
            to: text,
            generating: GeneratedBill.self
        )
        try Task.checkCancellation()
        let b = response.content
        var bill = BillInfo()
        bill.amount = b.amount
        bill.merchant = b.merchant
        bill.productName = b.productName
        bill.note = b.note
        bill.category = b.category
        bill.type = Self.mapType(b.type)
        bill.confidence = 0.8
        let confidence = 0.8
        func evidence(_ field: EntryField, _ rawText: String?) -> CaptureEvidence? {
            guard let rawText = rawText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawText.isEmpty else {
                return nil
            }
            return CaptureEvidence(
                source: .extraction,
                field: field,
                captureSource: .text,
                rawText: rawText,
                confidence: confidence
            )
        }
        var fieldEvidence: [CaptureEvidence] = []
        if let amount = b.amount, amount.isFinite {
            let rawAmount = String(
                format: "%.2f",
                locale: Locale(identifier: "en_US_POSIX"),
                amount
            )
            if let item = evidence(.amount, rawAmount) { fieldEvidence.append(item) }
        }
        if let item = evidence(.type, b.type.isEmpty ? bill.type.rawValue : b.type) {
            fieldEvidence.append(item)
        }
        if let item = evidence(.merchant, b.merchant) { fieldEvidence.append(item) }
        if let item = evidence(.productName, b.productName) { fieldEvidence.append(item) }
        if let item = evidence(.note, b.note) { fieldEvidence.append(item) }
        if let item = evidence(.category, b.category) { fieldEvidence.append(item) }
        bill.evidence = CaptureEvidence.deduplicated(fieldEvidence)
        return bill.amount == nil ? [] : [bill]
    }

    private static func mapType(_ s: String) -> TxType {
        let t = s.lowercased()
        if t.contains("income") || t.contains("收入") { return .income }
        if t.contains("transfer") || t.contains("转账") { return .transfer }
        return .expense
    }
    #endif
}

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
@Generable
struct GeneratedBill {
    @Guide(description: "金额，支出为负数，收入为正数，纯数字")
    var amount: Double?

    @Guide(description: "商户名（必填），店铺或商家的名字，不超过15字")
    var merchant: String?

    @Guide(description: "商品名（可选），购买的商品或服务名称")
    var productName: String?

    @Guide(description: "备注（可选）")
    var note: String?

    @Guide(description: "分类名称，从可选分类中选一个")
    var category: String?

    @Guide(description: "类型：expense 支出 / income 收入 / transfer 转账")
    var type: String
}
#endif
