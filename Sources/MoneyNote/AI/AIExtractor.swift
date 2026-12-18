import Foundation
@preconcurrency import Vision
import UIKit
import os

struct AIExtractionBatch: Sendable {
    let bills: [BillInfo]
    let engine: LocalEngineUsed
}

// C 方案 AI 提取器：本地(Vision OCR) + 云端(OpenAI 兼容多模态) + 自动
@MainActor
final class AIExtractor {
    private let settings: AISettings
    private let categories: [Category]

    init(settings: AISettings, categories: [Category]) {
        self.settings = settings
        self.categories = categories
    }

    func extract(image: UIImage) async throws -> [BillInfo] {
        try await extractBatch(image: image).bills
    }

    func extractBatch(
        image: UIImage,
        onProgress: VisionRecognitionProgressHandler? = nil
    ) async throws -> AIExtractionBatch {
        try Task.checkCancellation()
        diagLog("AIExtractor", "开始识别：模式=\(settings.mode.rawValue) 本地引擎=\(settings.localEngine.rawValue) 模型=\(settings.selectedModelId ?? "-") 有云Key=\(!settings.cloudAPIKey.isEmpty)", category: .ai)
        await onProgress?(.preparingImage)
        let batch = try await resolveImageBatch(image: image, onProgress: onProgress)
        try Task.checkCancellation()
        await onProgress?(.normalizingResult)
        return normalizedImageBatch(batch)
    }

    private func resolveImageBatch(
        image: UIImage,
        onProgress: VisionRecognitionProgressHandler?
    ) async throws -> AIExtractionBatch {
        switch settings.mode {
        case .off:
            throw AIError.disabled
        case .cloud:
            let bills = try await extractCloud(image: image, onProgress: onProgress)
            try Task.checkCancellation()
            return AIExtractionBatch(bills: bills, engine: .cloud)
        case .local:
            return try await extractLocal(image: image, onProgress: onProgress)
        case .auto:
            // 语义修正：有云端 Key 时云端优先，失败或未解析出账单时回退本地；无 Key 直接本地。
            if !settings.cloudAPIKey.isEmpty {
                do {
                    let bills = try await extractCloud(image: image, onProgress: onProgress)
                    try Task.checkCancellation()
                    if !bills.isEmpty {
                        return AIExtractionBatch(bills: bills, engine: .cloud)
                    }
                    diagLog("AIExtractor", "云端返回内容但未解析出账单，回退本地引擎", category: .ai, level: .warn)
                } catch {
                    if Task.isCancelled
                        || error is CancellationError
                        || (error as? URLError)?.code == .cancelled {
                        throw CancellationError()
                    }
                    diagLog("AIExtractor", "云端失败，回退本地：\(error.localizedDescription)", category: .ai, level: .warn)
                }
                let local = try await extractLocal(image: image, onProgress: onProgress)
                if local.bills.isEmpty { throw AIError.noResult }
                return local
            } else {
                return try await extractLocal(image: image, onProgress: onProgress)
            }
        }
    }

    private func normalizedImageBatch(_ batch: AIExtractionBatch) -> AIExtractionBatch {
        let bills = ImageBillNormalizer.normalize(batch.bills)
        if bills.count != batch.bills.count {
            let amount = bills.first?.amount.map {
                String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0)
            } ?? "-"
            diagLog(
                "AIExtractor",
                "单图单笔约束：\(batch.bills.count) 笔 → \(bills.count) 笔，最终金额=\(amount)",
                category: .ai
            )
        }
        return AIExtractionBatch(bills: bills, engine: batch.engine)
    }

    // MARK: - 本地：统一本地引擎（MiniCPM-V / 系统模型 / 规则，自动降级）
    private func extractLocal(
        image: UIImage,
        onProgress: VisionRecognitionProgressHandler?
    ) async throws -> AIExtractionBatch {
        let ctx = LocalAIContext(categories: categories)
        let result = await LocalAIRouter.parseImage(
            image,
            settings: settings,
            context: ctx,
            onProgress: onProgress
        )
        try Task.checkCancellation()
        diagLog(
            "AIExtractor",
            "本地识别返回：引擎=\(result.used.rawValue) 原始笔数=\(result.bills.count)",
            category: .ai
        )
        if result.bills.isEmpty {
            if let reason = result.failureReason,
               !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw AIError.visionRecognitionFailed(reason)
            }
            throw AIError.noResult
        }
        return AIExtractionBatch(bills: result.bills, engine: result.used)
    }

    // MARK: - 云端：OpenAI 兼容多模态
    private func extractCloud(
        image: UIImage,
        onProgress: VisionRecognitionProgressHandler?
    ) async throws -> [BillInfo] {
        guard !settings.cloudAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError.noAPIKey
        }
        guard let endpoint = CloudChatEndpoint.make(from: settings) else {
            throw AIError.invalidCloudConfig
        }
        try Task.checkCancellation()
        diagLog("AIExtractor", "走云端：模型=\(endpoint.model) url=\(endpoint.chatCompletionsURL.absoluteString)", category: .ai)
        let b64 = image.jpegData(compressionQuality: 0.8)?.base64EncodedString() ?? ""
        let prompt = PromptBuilder.build(categories: categories.map { $0.name })

        var req = URLRequest(url: endpoint.chatCompletionsURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": endpoint.model,
            "temperature": 0.1,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "text", "text": prompt],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]],
                ],
            ]],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        await onProgress?(.understandingImage)
        let (data, resp) = try await URLSession.shared.data(for: req)
        try Task.checkCancellation()
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let snippet = String(data: data.prefix(400), encoding: .utf8)?
                .replacingOccurrences(of: "\n", with: " ") ?? ""
            diagLog("AIExtractor", "云端识图 HTTP \(status): \(snippet)", category: .ai, level: .error)
            throw AIError.httpError(status)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let content = Self.cloudMessageText(msg) else {
            throw AIError.parseError
        }
        await onProgress?(.parsingOutput)
        return Self.parseBills(content, captureSource: .vision)
    }

    /// 兼容 OpenAI 兼容接口的多种返回形态：
    /// - `content` 为字符串（最常见）
    /// - `content` 为分段数组 `[{"type":"text","text":"..."}]`（部分多模态网关/推理模型）
    /// - `content` 为空时退回 `reasoning_content`（推理模型把 JSON 写在思考通道）
    nonisolated static func cloudMessageText(_ message: [String: Any]) -> String? {
        if let content = message["content"] as? String {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return content }
        }
        if let parts = message["content"] as? [[String: Any]] {
            let joined = parts.compactMap { $0["text"] as? String }.joined()
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return joined }
        }
        if let reasoning = message["reasoning_content"] as? String,
           !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return reasoning
        }
        return nil
    }

    // 从模型文本抠 JSON 数组或单个对象（文字链保留多笔，图片链由 extractBatch 统一归一）
    nonisolated static func parseBills(
        _ content: String,
        captureSource: CaptureSource? = nil
    ) -> [BillInfo] {
        let extraction = BillOutputParser.extractJSONObjects(from: content)
        let bills = applyingCaptureSource(captureSource, to: extraction.objects)
        diagLog(
            "AIExtractor",
            "模型输出解析：bill=\(bills.count) 截断恢复=\(extraction.usedTruncatedRecovery) 忽略示例=\(extraction.ignoredExamples)",
            category: .ai,
            level: bills.isEmpty ? .warn : .info
        )
        return bills
    }

    nonisolated private static func applyingCaptureSource(
        _ source: CaptureSource?,
        to bills: [BillInfo]
    ) -> [BillInfo] {
        guard let source else { return bills }
        return bills.map { bill in
            var updated = bill
            updated.evidence = bill.evidence.map { item in
                var copy = item
                copy.captureSource = copy.captureSource ?? source
                return copy
            }
            return updated
        }
    }

    /// 修复「JSON 值漏了引号」的宽松 JSON：把冒号后未加引号的裸词（如 expense / 2026-11-17 / 餐饮）补上引号。
    nonisolated static func repairLooseJSON(_ s: String) -> String {
        BillOutputParser.repairLooseJSON(s)
    }
}

enum AIError: LocalizedError {
    case disabled, invalidImage, noAPIKey, httpError(Int), parseError, noResult
    case localEngineUnavailable   // 本地引擎不可用（模型未下载 / 后端未接入）
    case invalidCloudConfig       // 云端 Base URL / API Key / 模型名配置无效
    case visionRecognitionFailed(String)
    var errorDescription: String? {
        switch self {
        case .disabled: return "AI 识别已关闭"
        case .invalidImage: return "图片无效"
        case .noAPIKey: return "未配置云端 API Key"
        case .invalidCloudConfig: return "云端配置无效：请检查 Base URL（需以 http:// 或 https:// 开头）、API Key 与模型名称"
        case .httpError(let c): return "云端请求失败 (\(c))"
        case .parseError: return "云端返回解析失败"
        case .noResult: return "未识别到账单"
        case .localEngineUnavailable: return "本地引擎暂不可用"
        case .visionRecognitionFailed(let reason): return reason
        }
    }
}
