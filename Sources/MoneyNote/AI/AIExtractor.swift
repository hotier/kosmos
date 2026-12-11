import Foundation
@preconcurrency import Vision
import UIKit
import os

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
        switch settings.mode {
        case .off:
            throw AIError.disabled
        case .cloud:
            return try await extractCloud(image: image)
        case .local:
            return try await extractLocal(image: image)
        case .auto:
            // 语义修正：有云端 Key 时云端优先，失败回退本地；无 Key 直接本地。
            if !settings.cloudAPIKey.isEmpty {
                do {
                    return try await extractCloud(image: image)
                } catch {
                    let local = try await extractLocal(image: image)
                    if local.isEmpty { throw error }
                    return local
                }
            }
            return try await extractLocal(image: image)
        }
    }

    // MARK: - 本地：统一本地引擎（MiniCPM-V / 系统模型 / 规则，自动降级）
    private func extractLocal(image: UIImage) async throws -> [BillInfo] {
        let ctx = LocalAIContext(categories: categories)
        let result = await LocalAIRouter.parseImage(image, settings: settings, context: ctx)
        if result.bills.isEmpty { throw AIError.noResult }
        return result.bills
    }

    // MARK: - 云端：OpenAI 兼容多模态
    private func extractCloud(image: UIImage) async throws -> [BillInfo] {
        guard !settings.cloudAPIKey.isEmpty else { throw AIError.noAPIKey }
        let b64 = image.jpegData(compressionQuality: 0.8)?.base64EncodedString() ?? ""
        let prompt = PromptBuilder.build(categories: categories.map { $0.name })
        let url = URL(string: settings.cloudBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions")!

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(settings.cloudAPIKey)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": settings.cloudModel,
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

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw AIError.httpError((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let msg = choices.first?["message"] as? [String: Any],
              let content = msg["content"] as? String else {
            throw AIError.parseError
        }
        return Self.parseBills(content)
    }

    // 从模型文本抠 JSON 数组
    nonisolated static func parseBills(_ content: String) -> [BillInfo] {
        var text = content
        if let r = text.range(of: "</think>") { text = String(text[r.upperBound...]) }
        guard let s = text.firstIndex(of: "["), let e = text.lastIndex(of: "]") else {
            // 退化单对象
            if let os = text.firstIndex(of: "{"), let oe = text.lastIndex(of: "}") {
                let j = String(text[os...oe])
                if let d = try? JSONSerialization.jsonObject(with: Data(j.utf8)) as? [String: Any] {
                    return [BillInfo.from(json: d)]
                }
            }
            return []
        }
        let arrText = String(text[s...e])
        guard let arr = try? JSONSerialization.jsonObject(with: Data(arrText.utf8)) as? [[String: Any]] else {
            return []
        }
        return arr.map { BillInfo.from(json: $0) }
    }
}

enum AIError: LocalizedError {
    case disabled, invalidImage, noAPIKey, httpError(Int), parseError, noResult
    case localEngineUnavailable   // 本地引擎不可用（模型未下载 / 后端未接入）
    var errorDescription: String? {
        switch self {
        case .disabled: return "AI 识别已关闭"
        case .invalidImage: return "图片无效"
        case .noAPIKey: return "未配置云端 API Key"
        case .httpError(let c): return "云端请求失败 (\(c))"
        case .parseError: return "云端返回解析失败"
        case .noResult: return "未识别到账单"
        case .localEngineUnavailable: return "本地引擎暂不可用"
        }
    }
}
