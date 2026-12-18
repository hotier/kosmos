import Foundation

// AI 提取 Prompt：图片单图单笔合并；文字按句支持多笔；含时间推断与币种 ISO
enum PromptBuilder {
    /// 分类判断规则（动态）：用「已创建的分类」∩ CategoryGuesser 的关键词表拼出来。
    /// 只列当前 app 里存在的分类名 —— 用户改过名/新增分类也能对上。
    static func categoryRules(for categories: [String]) -> String {
        let existing = Set(categories)
        var lines: [String] = []
        for r in CategoryGuesser.rules where existing.contains(r.name) {
            lines.append("- \(r.keys.prefix(8).joined(separator: "/")) → \(r.name)")
        }
        // 分类名不在 guesser 表里的（用户自建/改名）→ 也列出来，让模型按名字判断
        let known = Set(CategoryGuesser.rules.map { $0.name })
        let extra = categories.filter { !known.contains($0) }
        if !extra.isEmpty {
            lines.append("- 其他分类：" + extra.joined(separator: "、") + "（按名字含义判断）")
        }
        if lines.isEmpty { return "" }
        return "分类怎么选（关键，只能从可选分类里选）：\n" + lines.joined(separator: "\n")
            + "\n- 外卖餐饮截图（有食物名、有美团/饿了么等）一律算「餐饮」，不要算购物"
    }

    /// 场景 → 字段 的 prompt 片段（由 BillFieldCatalog 动态拼）。
    /// 三场景：支出 / 收入 / 转账 各自的 JSON 模板 + 字段说明。
    static func sceneSchemaBlock() -> String {
        let scenes: [(TxType, String)] = [(.expense, "支出"), (.income, "收入"), (.transfer, "转账")]
        var parts: [String] = [
            "通用字段：type 必须匹配所选场景；currency 为3位大写ISO币种（原文无外币说法则省略）；confidence 为0~1。",
        ]
        for (t, name) in scenes {
            parts.append("【\(name) \(t.rawValue)】JSON 对象示例：\(BillFieldCatalog.jsonTemplate(for: t))")
            parts.append(BillFieldCatalog.fieldDoc(for: t))
        }
        return parts.joined(separator: "\n")
    }

    static func build(categories: [String]) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let now = f.string(from: Date())
        let catLine = categories.isEmpty ? "" : "可选分类：\(categories.joined(separator: "、"))"

        return """
        分析这张消费截图，只提取最终要记入账本的 1 笔订单，返回 1 个 JSON 对象。

        当前时间：\(now)

        \(catLine)

        强制规则（必须遵守）：
        - 一张图片始终只输出 1 笔订单；JSON 只能有 1 个对象，绝不能拆成多条。
        - 图片里有多笔订单、多次付款、多件商品、AA/拼单或分账时，全部合并为这 1 笔。
        - amount 取合并后的最终实付总额：单笔取“实付款/合计”；多笔取各笔最终实付金额之和。
        - 支出为负数，收入为正数，转账为正数；不要把原价、单价、优惠额或找零当成实付金额。
        - 不要拆商品明细、打包费、配送费、优惠、红包或分账；也不要按商家、商品或支付方式拆成多个对象。
        - merchant 必填：单商户取商户名；多商户可写“多商户合并”，并在 note 保留各笔摘要。

        字段说明（按 type 选对应场景，只输出该场景的字段）：
        \(sceneSchemaBlock())

        \(categoryRules(for: categories))

        示例：
        单笔外卖"实付款¥19.4 悦己砂东北砂锅米线" → {"amount":-19.4,"merchant":"悦己砂东北砂锅米线","productName":"砂锅米线","category":"餐饮","type":"expense","time":"2026-12-04T21:26:26","confidence":0.95}
        图片里有两笔"午饭实付25元、晚饭实付30元" → {"amount":-55,"merchant":"多商户合并","note":"午饭 25 元；晚饭 30 元","category":"餐饮","type":"expense","confidence":0.9}

        注意：只返回 1 个 JSON 对象，不要用 [ ] 包裹，不要返回多个对象，也不要任何解释文字。merchant 必填。
        """
    }

    // MARK: - 本地文本模型 prompt（Qwen2.5 / MiniCPM-V 文本模式，输出记账 JSON 数组）
    static func localText(text: String, categories: [String]) -> String {
        let catLine = categories.isEmpty ? "" : "可选分类：\(categories.joined(separator: "、"))"
        return """
        你是记账助手。把用户这句话转换成记账 JSON 数组，只输出 JSON，不要解释。

        \(categoryRules(for: categories))

        \(catLine)

        用户：\(text)

        按场景选字段（只输出该场景的）：
        \(sceneSchemaBlock())

        规则：支出为负数，收入为正数。只输出 JSON 数组。
        """
    }

    // MARK: - 本地视觉模型 prompt（MiniCPM-V，输入图片，输出单笔记账 JSON 对象）
    static func localVision(categories: [String]) -> String {
        let catLine = categories.isEmpty ? "" : "可选分类：\(categories.joined(separator: "、"))"
        return """
        识别这张消费截图，只提取 1 笔订单，只输出 1 个 JSON 对象，不要解释。

        \(categoryRules(for: categories))

        \(catLine)

        按场景选字段（只输出该场景的）：
        \(sceneSchemaBlock())

        强制规则：一张图片始终只输出 1 笔订单。图片有多笔订单、多次付款或多件商品时全部合并，amount 取各笔最终实付金额之和；支出为负数，收入/转账为正数。不要拆商品、打包费、优惠或分账。多商户时 merchant 写“多商户合并”，note 保留各笔摘要。只输出 1 个 JSON 对象，不要用数组包裹。
        """
    }

    // MARK: - 按模型族选择视觉 prompt（不同图文模型对话模板/约束不同）
    // Prompt 文案族由 ModelDescriptor 显式声明，不再从 modelId 猜。
    enum VisionSeries {
        case qwen3VL      // VisionPsy2(基于Qwen3.5+Qwen3-VL) / Qwen3-VL
        case miniCPM      // MiniCPM-V 4.6/4.7
        case lfm3         // LFM3-VL
        case smolVLM      // SmolVLM2
        case generic
    }

    static func visionSeries(for model: ModelDescriptor) -> VisionSeries {
        switch model.templateFamily {
        case .qwen3ChatML, .qwen35ChatML, .visionPsy2ChatML:
            return .qwen3VL
        case .miniCPMV46ChatML, .miniCPMV47ChatML:
            return .miniCPM
        case .lfm3:
            return .lfm3
        case .smolVLM2:
            return .smolVLM
        }
    }

    /// 兼容旧调用：只接受内置目录中的精确 modelId；未知模型返回 `.generic`。
    static func visionSeries(forModelId id: String?) -> VisionSeries {
        guard let model = ModelCatalog.model(id) else { return .generic }
        return visionSeries(for: model)
    }

    static func localVision(categories: [String], model: ModelDescriptor) -> String {
        localVision(categories: categories, series: visionSeries(for: model))
    }

    /// 本地小模型的精简视觉 prompt。
    ///
    /// 去掉三场景长模板、占位符字段说明和重复示例：既减少图片可用的上下文占用，
    /// 也降低小模型复述模板或输出占位符的概率。用于首次输出无法解析时的重试，
    /// 以及上下文不足时缩小图片后的重试。
    static func localVisionCompact(categories: [String]) -> String {
        let catLine = categories.isEmpty
            ? ""
            : "\n可选分类：\(categories.joined(separator: "、"))"
        return """
        识别这张消费/支付截图，只记 1 笔账。只输出 1 个 JSON 对象，不要输出思考、解释、Markdown 或数组。
        规则：一张图只记 1 笔；图里有多笔订单或多次付款时全部合并，amount 取各笔实付金额之和；支出为负数，收入/转账为正数；不要拆商品、优惠、红包或打包费；merchant 必填；无法确认的字段直接省略。\(catLine)

        JSON 字段：type（expense/income/transfer）、amount、merchant、productName、category、time（yyyy-MM-ddTHH:mm:ss）、account、note。
        示例：{"type":"expense","amount":-19.4,"merchant":"砂锅米线店","productName":"砂锅米线","category":"餐饮","time":"2026-12-04T21:26:26","account":"微信"}
        """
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
        \(head)

        请直接给出最终答案，不要输出思考过程、不要复述要求、不要输出示例或格式说明。只输出一行 JSON。
        规则：一张图片始终只输出 1 笔订单（最多 1 个 JSON 对象）。单笔订单取最终“实付款/合计”总额；图片有多笔订单或多次付款时，全部合并为一笔，amount 取各笔最终实付金额之和。不要拆商品明细、打包费、优惠、红包或分账；支出为负数，收入/转账为正数。单商户取店铺名；多商户 merchant 写“多商户合并”并在 note 保留各笔摘要。
        time 必须带时分（yyyy-MM-ddTHH:mm:ss），截图里的下单时间/支付时间有什么就照抄。

        \(sceneSchemaBlock())

        \(categoryRules(for: categories))

        \(catLine)

        JSON 格式：只输出 1 个按上面「场景 → 字段」给出的对象，不要用数组包裹。
        """
    }
}
