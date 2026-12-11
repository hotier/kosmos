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

    func isAvailable() async -> Bool {
        if #available(iOS 26.0, macOS 26.0, *) {
            return FoundationModelsBridge.isAvailable
        }
        return false
    }

    func parseText(_ text: String, context: LocalAIContext) async throws -> [BillInfo] {
        guard #available(iOS 26.0, macOS 26.0, *) else { throw AIError.localEngineUnavailable }
        return try await FoundationModelsBridge.parseText(text, context: context)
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
        guard SystemLanguageModel.default.availability == .available else {
            throw AIError.localEngineUnavailable
        }
        let catLine = context.categoryNames.isEmpty
            ? "" : "可选分类：\(context.categoryNames.joined(separator: "、"))。"

        let session = LanguageModelSession(
            instructions: """
            你是记账助手。把用户这句话转换成一条记账记录，调用工具返回结果。\
            支出金额为负、收入为正；note≤15字；category 从可选分类里选。\(catLine)
            """
        )
        let response = try await session.respond(
            to: text,
            generating: GeneratedBill.self
        )
        let b = response.content
        var bill = BillInfo()
        bill.amount = b.amount
        bill.note = b.note
        bill.category = b.category
        bill.type = Self.mapType(b.type)
        bill.confidence = 0.8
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

    @Guide(description: "备注，商户或商品名，不超过15字")
    var note: String?

    @Guide(description: "分类名称，从可选分类中选一个")
    var category: String?

    @Guide(description: "类型：expense 支出 / income 收入 / transfer 转账")
    var type: String
}
#endif
