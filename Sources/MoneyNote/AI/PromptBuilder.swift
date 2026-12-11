import Foundation

// AI 提取 Prompt —— 移植 BeeCount 精华：多笔/时间推断/AA拆单/币种ISO
enum PromptBuilder {
    static func build(categories: [String]) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let now = f.string(from: Date())
        let catLine = categories.isEmpty ? "" : "可选分类：\(categories.joined(separator: "、"))"

        return """
        分析这张消费截图，提取记账信息，返回 JSON 数组。

        当前时间：\(now)

        \(catLine)

        输出格式：
        - 始终返回 JSON 数组，即使只有一笔也包成 [{...}]
        - 识别到多笔独立消费/收入/转账时，数组中每笔一个对象，按时间先后排列
        - 「拆开AA」「拼单」「报销」场景，每个独立支付/收款各算一笔
        - 同一商家多件商品一次性支付，合并为一笔

        字段说明：
        1. amount: 金额（支出为负数，收入为正数）。取"实付/合计"最终金额，不是单价/优惠额
        2. time: ISO8601 格式，尽量推断（明确时间直接用；相对日期推算；时间段早上09:00/中午12:00/晚上19:00；没说用当前时间）
        3. note: 备注（≤15字，超过精简）。优先级：商户/店铺名 > 商品名 > 用户描述
        4. category: 从可选分类选；转账填"转账"
        5. type: expense / income / transfer
        6. currency: 币种3位大写ISO代码（USD/EUR/JPY），原文无外币说法则省略
        7. confidence: 置信度0-1

        示例：
        外卖"实付款¥19.4 悦己砂米线" → [{"amount":-19.4,"note":"砂锅米线","category":"餐饮","type":"expense","confidence":0.95}]
        多笔"地铁5元，中午吃饭40元" → [{"amount":-5,"note":"地铁","category":"交通","type":"expense"},{"amount":-40,"category":"餐饮","type":"expense"}]

        注意：只返回 JSON 数组，不要任何解释文字。note ≤15字。
        """
    }

    // MARK: - 本地文本模型 prompt（Qwen2.5 / MiniCPM-V 文本模式，输出记账 JSON 数组）
    static func localText(text: String, categories: [String]) -> String {
        let catLine = categories.isEmpty ? "" : "可选分类：\(categories.joined(separator: "、"))"
        return """
        你是记账助手。把用户这句话转换成记账 JSON 数组，只输出 JSON，不要解释。

        \(catLine)

        用户：\(text)

        格式（始终返回数组）：
        [{"amount":数字,"note":"备注≤15字","category":"从可选分类选","type":"expense|income|transfer"}]

        规则：支出为负数，收入为正数。只输出 JSON 数组。
        """
    }

    // MARK: - 本地视觉模型 prompt（MiniCPM-V，输入图片，输出记账 JSON 数组）
    static func localVision(categories: [String]) -> String {
        let catLine = categories.isEmpty ? "" : "可选分类：\(categories.joined(separator: "、"))"
        return """
        识别这张消费截图，提取记账信息，只输出 JSON 数组，不要解释。

        \(catLine)

        格式（始终返回数组，即使一笔）：
        [{"amount":数字(支出为负,收入为正),"note":"商户或商品≤15字","category":"从可选分类选","type":"expense|income|transfer","time":"yyyy-MM-dd"}]

        多笔消费时每笔一个对象。只输出 JSON 数组。
        """
    }

    // MARK: - 按模型族选择视觉 prompt（不同图文模型对话模板/约束不同）
    // series 依据 ModelCatalog 的 modelId 判定，见 MiniCPMVEngine。
    enum VisionSeries {
        case qwen3VL      // VisionPsy2(基于Qwen3.5+Qwen3-VL) / Qwen3-VL
        case miniCPM      // MiniCPM-V 4.6/4.7
        case lfm3         // LFM3-VL
        case smolVLM      // SmolVLM2
        case generic
    }

    static func visionSeries(forModelId id: String?) -> VisionSeries {
        guard let id = id?.lowercased() else { return .generic }
        if id.contains("visionpsy") || id.contains("qwen3") { return .qwen3VL }
        if id.contains("minicpm") { return .miniCPM }
        if id.contains("lfm") { return .lfm3 }
        if id.contains("smolvlm") { return .smolVLM }
        return .generic
    }

    static func localVision(categories: [String], series: VisionSeries) -> String {
        let catLine = categories.isEmpty ? "" : "可选分类：\(categories.joined(separator: "、"))"
        // 各模型族引导语略差异；核心「一单=一笔」强约束 + 统一 schema 一致，便于 parseBills 解析。
        let head: String
        switch series {
        case .qwen3VL:
            head = "你是记账助手，阅读这张消费/账单/支付截图并记账。"
        case .miniCPM:
            head = "识别这张消费截图并记账。"
        case .lfm3:
            head = "Read this receipt/payment screenshot and record ONE transaction. / 识别这张账单截图记账。"
        case .smolVLM:
            head = "识别这张账单截图记账。"
        case .generic:
            head = "识别这张消费截图记账。"
        }
        return """
        \(head)规则：一张订单/支付截图只记 1 笔，取最终“实付款/合计”总额；不要拆商品明细、打包费、优惠。商户取店铺名。只有多个不相关付款才输出多条。

        \(catLine)

        只输出 JSON 数组：
        [{"amount":支出为负/收入为正,"note":"店铺名≤10字","category":"分类","type":"expense|income|transfer","time":"yyyy-MM-dd"}]

        例：外卖详情页多个商品最后“实付款¥19.4”店“悦己砂锅米线”
        → [{"amount":-19.4,"note":"砂锅米线","category":"餐饮","type":"expense","time":"2026-12-10"}]
        """
    }
}
