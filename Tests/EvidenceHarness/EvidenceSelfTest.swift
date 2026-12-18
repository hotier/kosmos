import Foundation

enum EvidenceSelfTest {
    struct Result: CustomStringConvertible {
        var passed = 0
        var failed = 0
        var details: [String] = []

        var succeeded: Bool { failed == 0 }

        var description: String {
            "Capture evidence self-test: \(passed) passed, \(failed) failed"
                + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
        }
    }

    static func run() -> Result {
        var result = Result()
        checkBillJSONEvidence(&result)
        checkBillOutputParser(&result)
        checkLegacyBillDecoding(&result)
        checkBillExtractionAutoEvidence(&result)
        checkExplicitEvidenceAndDeduplication(&result)
        checkFieldEvidenceSelection(&result)
        checkUserEditProvenance(&result)
        checkExplicitInputProvenance(&result)
        checkCandidatesErrorsAndReviewRows(&result)
        checkBillFieldCatalog(&result)
        checkImageBillNormalizer(&result)
        return result
    }

    private static let timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .gmt
    private static let now = date("2026-12-16 14:00")

    private static func checkBillJSONEvidence(_ result: inout Result) {
        let json: [String: Any] = [
            "amount": "¥1,234.50",
            "time": "2026-12-16 12:30:00",
            "merchant": "面馆",
            "product_name": "牛肉面",
            "note": "午餐",
            "category": "餐饮",
            "type": "income",
            "account": "微信",
            "to_account": "银行卡",
            "tags": ["工作日", "报销"],
            "currency": "美元",
            "confidence": 0.92,
        ]
        let bill = BillInfo.from(json: json)
        pass(&result, bill.amount == 1234.5, "JSON amount remains numeric")
        pass(&result, bill.type == .income, "JSON type remains mapped")
        pass(&result, bill.productName == "牛肉面", "snake_case product_name remains supported")
        pass(&result, bill.currency == "USD", "currency normalization remains unchanged")
        pass(
            &result,
            bill.evidence.allSatisfy { $0.source == .extraction },
            "JSON field evidence records extraction source"
        )
        pass(
            &result,
            bill.evidence.allSatisfy { $0.locator == nil },
            "text/cloud JSON evidence does not fabricate a locator"
        )
        pass(
            &result,
            bill.evidence.allSatisfy { $0.confidence == 0.92 },
            "JSON field evidence carries model confidence"
        )
        pass(
            &result,
            rawText(.amount, in: bill) == "¥1,234.50",
            "amount keeps the exact model rawText"
        )
        pass(
            &result,
            rawText(.date, in: bill) == "2026-12-16 12:30:00",
            "date keeps original text while parsed time is normalized"
        )
        pass(&result, rawText(.merchant, in: bill) == "面馆", "merchant rawText is preserved")
        pass(&result, rawText(.productName, in: bill) == "牛肉面", "product rawText is preserved")
        pass(&result, rawText(.note, in: bill) == "午餐", "note rawText is preserved")
        pass(&result, rawText(.category, in: bill) == "餐饮", "category rawText is preserved")
        pass(&result, rawText(.type, in: bill) == "income", "type rawText is preserved")
        pass(&result, rawText(.account, in: bill) == "微信", "account rawText is preserved")
        pass(&result, rawText(.toAccount, in: bill) == "银行卡", "toAccount rawText is preserved")
        pass(&result, rawText(.tags, in: bill) == "工作日,报销", "tags rawText is preserved")
        pass(&result, rawText(.currency, in: bill) == "美元", "currency rawText is preserved")

        let extraction = CaptureExtraction(bill: bill, source: .vision)
        pass(
            &result,
            extraction.evidence.allSatisfy { $0.captureSource == .vision },
            "image entry marks field evidence with vision capture source"
        )
        let draft = DraftComposer().compose(
            extraction: extraction,
            catalog: catalog(),
            now: now
        )
        let review = CaptureEvidenceReview.make(from: draft)
        let amountRow = review.fields.first { $0.field == .amount }
        pass(&result, amountRow?.evidence.first?.rawText == "¥1,234.50", "review keeps raw amount text")
        pass(&result, amountRow?.evidence.first?.locator == nil, "review shows no invented locator")
    }

    private static func checkBillOutputParser(_ result: inout Result) {
        let chineseBill = BillInfo.from(json: [
            "金额": "实付款￥25.90元",
            "时间": "2026年12月16日 12:30",
            "商户": "面馆",
            "商品名称": "牛肉面",
            "收支类型": "支出",
            "支付方式": "微信",
            "币种": "人民币",
            "标签": "午餐、工作日",
        ])
        pass(&result, chineseBill.amount == 25.9, "中文金额字段与全角货币单位可解析")
        pass(&result, chineseBill.time != nil, "分钟级中文时间可解析")
        pass(&result, chineseBill.merchant == "面馆", "中文字段别名映射商户")
        pass(&result, chineseBill.productName == "牛肉面", "中文字段别名映射商品")
        pass(&result, chineseBill.account == "微信", "中文字段别名映射支付账户")
        pass(&result, chineseBill.currency == "CNY", "中文币种归一为 CNY")
        pass(&result, chineseBill.tags == ["午餐", "工作日"], "中文标签按顿号拆分")

        let fallbackMerchant = BillInfo.from(json: [
            "amount": -18,
            "product_name": "咖啡",
        ])
        pass(&result, fallbackMerchant.merchant == "咖啡", "缺失商户时回退商品名以支持自动回填")

        let fenced = BillOutputParser.parse("""
        我先读取账单内容，再提取最终实付款。
        ```json
        {"amount":-498.2,"merchant":"多商户合并","category":"餐饮","type":"expense","time":"2026-12-16 12:30"}
        ```
        以上是最终结果。
        """)
        pass(&result, fenced.count == 1, "Markdown 围栏中的单对象可提取")
        pass(&result, fenced.first?.amount == -498.2, "围栏 JSON 金额保持正确")

        let thinkAndAnswer = BillOutputParser.parse("""
        <think>草稿示例 {"amount":-1,"merchant":"错误示例","type":"expense"}</think>
        最终结果：
        {"amount":-68.18,"merchant":"咖啡店","type":"expense"}
        """)
        pass(&result, thinkAndAnswer.count == 1, "闭合 think 前的示例不会混入账单")
        pass(&result, thinkAndAnswer.first?.amount == -68.18, "闭合 think 后仅取真实 JSON")

        let unclosedThink = BillOutputParser.parse("""
        <think>我先复述示例 {"amount":-1,"merchant":"错误示例","type":"expense"}
        现在输出实际结果：{"amount":-19.4,"merchant":"砂锅米线","type":"expense"}
        """)
        pass(&result, unclosedThink.count == 1, "未闭合 think 时只保留最后一个有效账单")
        pass(&result, unclosedThink.first?.merchant == "砂锅米线", "未闭合 think 不吞掉尾部真实 JSON")

        let wrappers = BillOutputParser.parse("""
        结果如下：{"bills":[{"amount":-10,"merchant":"A"},{"amount":-20,"merchant":"B"}]}
        """)
        pass(&result, wrappers.count == 2, "bills 包装数组可展开")

        let multiple = BillOutputParser.parse("""
        {"amount":-10,"merchant":"A","type":"expense"}
        {"amount":-20,"merchant":"B","type":"expense"}
        """)
        pass(&result, multiple.count == 2, "多个独立 JSON 对象分别提取")

        let withStrayBrace = BillOutputParser.parse("""
        票据中提到 {备注}，最终账单是：
        {"amount":-18,"merchant":"便利店","type":"expense"}
        """)
        pass(&result, withStrayBrace.count == 1, "说明文字中的杂散花括号不吞并真实 JSON")
        pass(&result, withStrayBrace.first?.merchant == "便利店", "杂散花括号后仍能解析真实账单")

        let loose = BillOutputParser.parse("""
        结果：{amount: -12.50, merchant: '便利店', note: '早餐, amount: 10', type: expense, category: 餐饮,}
        """)
        pass(&result, loose.count == 1, "单引号、裸键与尾逗号可宽松修复")
        pass(&result, loose.first?.amount == -12.5
             && loose.first?.merchant == "便利店"
             && loose.first?.note == "早餐, amount: 10",
             "宽松 JSON 字段值正确")

        let truncated = BillOutputParser.parse("""
        最终输出：{"amount": -55, "merchant": "多商户合并", "category": "餐饮", "type": "expense"
        """)
        pass(&result, truncated.count == 1, "截断的末尾 JSON 可补全并恢复")
        pass(&result, truncated.first?.amount == -55, "截断 JSON 的已输出金额被保留")

        let exampleThenTruncated = BillOutputParser.parse("""
        示例：{"amount": -1, "merchant": "格式示例", "type": "expense"}
        真实结果：{"amount": -498.2, "merchant": "多商户合并", "type": "expense"
        """)
        pass(&result, exampleThenTruncated.count == 1, "示例后截断的真实结果只保留真实账单")
        pass(&result, exampleThenTruncated.first?.amount == -498.2,
             "示例不会覆盖被截断的真实结果")

        let draftThenTruncated = BillOutputParser.parse("""
        草稿：{"amount": -10, "merchant": "草稿商户", "type": "expense"}
        最终结果：{"amount": -68.18, "merchant": "咖啡店", "type": "expense"
        """)
        pass(&result, draftThenTruncated.count == 1, "完整草稿后截断的最终结果优先")
        pass(&result, draftThenTruncated.first?.merchant == "咖啡店",
             "不会把先前完整草稿误当最终账单")

        let unclosedArray = BillOutputParser.parse("""
        [{"amount": -10, "merchant": "A", "type": "expense"},
         {"amount": -20, "merchant": "B", "type": "expense"}
        """)
        pass(&result, unclosedArray.count == 2, "未闭合数组不会因内外层恢复而重复计账")
        pass(&result, unclosedArray.map(\.amount).compactMap { $0 }.reduce(0, +) == -30,
             "未闭合数组两笔金额各计一次")

        let arrayWithTruncatedTail = BillOutputParser.parse("""
        [{"amount": -10, "merchant": "A", "type": "expense"},
         {"amount": -30, "merchant": "B", "type": "expense"
        """)
        pass(&result, arrayWithTruncatedTail.count == 2,
             "数组末项截断时保留前面完整账单")
        pass(&result, arrayWithTruncatedTail.map(\.amount).compactMap { $0 }.reduce(0, +) == -40,
             "数组末项截断后合并金额不遗漏首项")

        let objectsWithTruncatedTail = BillOutputParser.parse("""
        {"amount": -12, "merchant": "A", "type": "expense"}
        {"amount": -18, "merchant": "B", "type": "expense"
        """)
        pass(&result, objectsWithTruncatedTail.count == 2,
             "独立对象末项截断时保留前面完整账单")
        pass(&result, objectsWithTruncatedTail.map(\.amount).compactMap { $0 }.reduce(0, +) == -30,
             "独立对象末项截断后合并金额不遗漏首项")

        let qwenOutput = BillOutputParser.parse("""
        先读取长截图，再进行整理：
        ```json
        {"金额":"实付款￥30.40元","时间":"2026-12-16 12:30","商户":"面馆","分类":"餐饮","收支类型":"支出","支付方式":"微信支付"}
        ```
        """)
        pass(&result, qwenOutput.count == 1, "千问长输出中的中文账单对象可提取")
        if let bill = qwenOutput.first {
            var extraction = CaptureExtraction(bill: bill, source: .vision)
            extraction.location = "上海市浦东新区"
            let catalog = LedgerCatalog(
                currentBookId: "book_daily",
                preferences: CapturePreferences(
                    defaultBookId: "book_daily",
                    defaultExpenseCategoryId: "exp_food",
                    defaultAccountId: nil
                )
            )
            let draft = DraftComposer().compose(
                extraction: extraction,
                catalog: catalog,
                now: now
            )
            let validation = EntryValidator().validate(draft, catalog: catalog, now: now)
            pass(&result, draft.amountCents == 3040, "千问金额回填为 3040 分")
            pass(&result, draft.accountId == "acc_wechat", "微信支付可唯一回填默认微信账户")
            pass(&result, draft.location == "上海市浦东新区", "自动地点写入统一入账草稿")
            pass(&result, validation.isValid, "千问长输出经统一校验后可自动入账")
        } else {
            fail(&result, "千问长输出应产生可校验账单")
        }
    }

    private static func checkLegacyBillDecoding(_ result: inout Result) {
        let legacyJSON = """
        {
          "amount": -12.5,
          "time": "2026-12-16T04:30:00Z",
          "merchant": "早餐店",
          "category": "餐饮",
          "type": "expense"
        }
        """
        do {
            let decoded = try JSONDecoder().decode(
                BillInfo.self,
                from: Data(legacyJSON.utf8)
            )
            pass(&result, decoded.evidence.isEmpty, "legacy BillInfo defaults evidence to empty")
            pass(&result, decoded.editedFields.isEmpty, "legacy BillInfo defaults editedFields to empty")
            pass(&result, decoded.confidence == 0.8, "legacy BillInfo keeps default confidence")
            pass(&result, decoded.merchant == "早餐店", "legacy BillInfo keeps core fields")
        } catch {
            fail(&result, "legacy BillInfo decoding threw: \(error)")
        }

        let bill = BillInfo(
            amount: -18,
            merchant: "咖啡店",
            evidence: [
                CaptureEvidence(
                    source: .extraction,
                    field: .amount,
                    captureSource: .vision,
                    rawText: "¥18.00",
                    locator: .normalizedRegion(x: 0.1, y: 0.2, width: 0.3, height: 0.05),
                    confidence: 0.88
                ),
            ],
            editedFields: [.merchant]
        )
        do {
            let data = try JSONEncoder().encode(bill)
            let decoded = try JSONDecoder().decode(BillInfo.self, from: data)
            pass(&result, decoded == bill, "BillInfo evidence and editedFields round-trip")
        } catch {
            fail(&result, "BillInfo round-trip threw: \(error)")
        }
    }

    private static func checkBillExtractionAutoEvidence(_ result: inout Result) {
        let bill = BillInfo(
            amount: -12.34,
            time: "2026-12-16T04:30:00Z",
            merchant: "面馆",
            productName: "牛肉面",
            note: "午餐",
            category: "餐饮",
            type: .expense,
            account: "微信",
            tags: ["工作日", "午餐"],
            currency: "CNY",
            confidence: 0.77
        )
        let extraction = CaptureExtraction(bill: bill, source: .vision)
        let fields: [EntryField] = [
            .amount, .type, .date, .merchant, .productName,
            .note, .category, .account, .tags, .currency,
        ]
        for field in fields {
            let items = extraction.evidence.filter { $0.field == field }
            pass(&result, items.count == 1, "\(field.rawValue) gets one generated evidence item")
            guard let item = items.first else { continue }
            pass(&result, item.source == .extraction, "\(field.rawValue) generated source is extraction")
            pass(&result, item.captureSource == .vision, "\(field.rawValue) inherits capture source")
            pass(&result, item.confidence == 0.77, "\(field.rawValue) inherits confidence")
            pass(&result, item.locator == nil, "\(field.rawValue) does not invent locator")
            pass(
                &result,
                item.rawText?.isEmpty == false,
                "\(field.rawValue) generated evidence keeps rawText"
            )
        }
        pass(
            &result,
            extraction.evidence.allSatisfy { $0.field != .book && $0.field != .toAccount },
            "empty fields do not get fabricated evidence"
        )
        pass(
            &result,
            extraction.evidence.filter { $0.field == .tags }.first?.rawText == "工作日,午餐",
            "generated tags rawText is stable"
        )
    }

    private static func checkExplicitEvidenceAndDeduplication(_ result: inout Result) {
        let locator = CaptureLocator.normalizedRegion(
            x: 0.1,
            y: 0.2,
            width: 0.3,
            height: 0.05
        )
        let explicit = CaptureEvidence(
            source: .extraction,
            field: .amount,
            captureSource: .vision,
            rawText: "¥12.34",
            locator: locator,
            confidence: 0.9
        )
        let bill = BillInfo(
            amount: -12.34,
            time: "2026-12-16T04:30:00Z",
            merchant: "面馆",
            confidence: 0.5
        )
        let extraction = CaptureExtraction(
            bill: bill,
            source: .vision,
            evidence: [explicit]
        )
        let amountItems = extraction.evidence.filter { $0.field == .amount }
        pass(&result, amountItems.count == 1, "explicit evidence replaces generated amount evidence")
        pass(&result, amountItems.first?.locator == locator, "explicit locator is preserved")
        pass(&result, amountItems.first?.rawText == "¥12.34", "explicit rawText is preserved")
        pass(&result, amountItems.first?.confidence == 0.9, "explicit confidence is preserved")

        let items = [
            CaptureEvidence(
                source: .extraction,
                field: .amount,
                rawText: " ¥12.34 ",
                locator: locator,
                confidence: 0.6
            ),
            CaptureEvidence(
                source: .extraction,
                field: .amount,
                captureSource: .vision,
                rawText: "¥12.34",
                locator: locator,
                confidence: 0.91
            ),
            CaptureEvidence(
                source: .extraction,
                field: .amount,
                captureSource: .vision,
                rawText: "¥12.34",
                locator: locator,
                confidence: 0.82
            ),
            CaptureEvidence(
                source: .extraction,
                field: .merchant,
                rawText: "面馆",
                locator: locator,
                confidence: 0.7
            ),
            CaptureEvidence(
                source: .extraction,
                field: .amount,
                captureSource: .vision,
                rawText: "¥12.34",
                locator: .textLine(2),
                confidence: 0.95
            ),
        ]
        let deduplicated = CaptureEvidence.deduplicated(items)
        pass(&result, deduplicated.count == 3, "semantic duplicates collapse while distinct locators remain")
        pass(&result, deduplicated.first?.rawText == "¥12.34", "deduplicated rawText is normalized")
        pass(&result, deduplicated.first?.confidence == 0.91, "deduplication keeps max confidence")
        pass(&result, deduplicated.first?.captureSource == .vision, "deduplication merges captureSource")
        pass(&result, deduplicated[1].field == .merchant, "deduplication preserves first-seen order")

        let invalidConfidence = CaptureEvidence.deduplicated([
            CaptureEvidence(
                source: .extraction,
                field: .note,
                rawText: "  ",
                confidence: .infinity
            ),
        ])
        pass(&result, invalidConfidence.first?.confidence == nil, "non-finite confidence is discarded")
        pass(&result, invalidConfidence.first?.rawText == nil, "blank rawText becomes nil")
    }

    private static func checkFieldEvidenceSelection(_ result: inout Result) {
        let generic = CaptureEvidence(source: .extraction, rawText: "整句")
        let amount = CaptureEvidence(source: .extraction, field: .amount, rawText: "25")
        let merchant = CaptureEvidence(source: .extraction, field: .merchant, rawText: "午饭")
        let entries = [generic, amount, merchant]

        pass(
            &result,
            CaptureEvidence.forField(.amount, in: entries) == [amount],
            "field evidence selection never leaks another field"
        )
        pass(
            &result,
            CaptureEvidence.forField(.tags, in: entries) == [generic],
            "generic evidence is used only when no exact field evidence exists"
        )
        pass(
            &result,
            CaptureEvidence.forField(.tags, in: [amount, merchant]).isEmpty,
            "no exact or generic evidence returns empty"
        )
    }

    private static func checkUserEditProvenance(_ result: inout Result) {
        let json: [String: Any] = [
            "amount": -25,
            "time": "2026-12-16 12:30:00",
            "merchant": "旧模型商户",
            "category": "餐饮",
            "type": "expense",
            "account": "微信",
            "confidence": 0.95,
        ]
        let original = BillInfo.from(json: json)
        let initialDraft = DraftComposer().compose(
            extraction: CaptureExtraction(bill: original, source: .vision),
            catalog: catalog(),
            now: now
        )
        pass(
            &result,
            initialDraft.provenance(for: .merchant).source == .extraction,
            "unedited field starts as model extraction"
        )

        var edited = original
        edited.merchant = "用户商户"
        edited.markUserEdit(.merchant)
        edited.amount = -88.8
        edited.markUserEdit(.amount)
        edited.category = "交通"
        edited.markUserEdit(.category)
        edited.account = "acc_cash"
        edited.markUserEdit(.account)
        edited.time = "2026-12-15T01:00:00Z"
        edited.markUserEdit(.date)

        pass(
            &result,
            edited.evidence.contains(where: { $0.field == .merchant }) == false,
            "markUserEdit removes stale model evidence immediately"
        )

        let extraction = CaptureExtraction(bill: edited, source: .vision)
        let merchantEvidence = extraction.evidence.filter { $0.field == .merchant }
        pass(&result, merchantEvidence.count == 1, "edited merchant gets one final evidence item")
        pass(
            &result,
            merchantEvidence.first?.source == .userInput,
            "edited merchant final source is userInput"
        )
        pass(
            &result,
            merchantEvidence.first?.rawText == "用户商户",
            "edited merchant evidence keeps the user raw text"
        )
        pass(
            &result,
            extraction.evidence.contains {
                $0.field == .merchant && $0.source == .extraction
            } == false,
            "edited merchant no longer exposes model extraction evidence"
        )

        let draft = DraftComposer().compose(
            extraction: extraction,
            catalog: catalog(),
            now: now
        )
        pass(&result, draft.merchant == "用户商户", "edited merchant reaches draft")
        pass(&result, draft.amountCents == 8880, "edited amount reaches draft")
        pass(&result, draft.categoryId == "exp_transport", "edited category resolves")
        pass(&result, draft.accountId == "acc_cash", "edited account resolves")
        pass(
            &result,
            draft.date?.legacyTransactionString() == "2026-12-15 09:00",
            "edited date reaches draft"
        )
        for field in [EntryField.merchant, .amount, .category, .account, .date] {
            pass(
                &result,
                draft.provenance(for: field).source == .userInput,
                "\(field.rawValue) final provenance is userInput"
            )
            pass(
                &result,
                draft.provenance(for: field).evidence.allSatisfy { $0.source == .userInput },
                "\(field.rawValue) provenance evidence contains only userInput"
            )
        }
        pass(
            &result,
            draft.evidence.filter { $0.field == .merchant }
                .allSatisfy { $0.source == .userInput && $0.rawText == "用户商户" },
            "draft evidence has no stale model merchant source"
        )

        let review = CaptureEvidenceReview.make(from: draft)
        let merchantRow = review.fields.first { $0.field == .merchant }
        pass(&result, merchantRow?.source == .userInput, "review row reflects live userInput source")
        pass(
            &result,
            merchantRow?.evidence.allSatisfy { $0.source == .userInput } == true,
            "review row shows no stale extraction evidence"
        )
        pass(
            &result,
            merchantRow?.accessibilityDescription.contains("用户输入") == true,
            "review accessibility label names the live source"
        )

        var cleared = edited
        cleared.merchant = nil
        cleared.markUserEdit(.merchant)
        let clearedExtraction = CaptureExtraction(bill: cleared, source: .vision)
        let clearedEvidence = clearedExtraction.evidence.filter { $0.field == .merchant }
        pass(&result, clearedEvidence.count == 1, "cleared user field keeps one provenance item")
        pass(&result, clearedEvidence.first?.source == .userInput, "cleared field remains userInput")
        pass(&result, clearedEvidence.first?.rawText == nil, "cleared field does not fake rawText")
        let clearedDraft = DraftComposer().compose(
            extraction: clearedExtraction,
            catalog: catalog(),
            now: now
        )
        pass(&result, clearedDraft.merchant == nil, "cleared merchant stays empty")
        pass(
            &result,
            clearedDraft.provenance(for: .merchant).source == .userInput,
            "cleared merchant provenance is userInput"
        )
        pass(
            &result,
            clearedDraft.provenance(for: .merchant).status == .missing,
            "cleared merchant is marked missing"
        )
    }

    private static func checkExplicitInputProvenance(_ result: inout Result) {
        let bill = BillInfo(
            amount: -25,
            time: "2026-12-16T04:30:00Z",
            merchant: "旧模型商户",
            category: "餐饮",
            account: "微信",
            confidence: 0.9
        )
        let extraction = CaptureExtraction(bill: bill, source: .vision)
        let explicit = ExplicitEntryInput(
            amountCents: 3200,
            type: .expense,
            dateText: "2026-12-16 09:00",
            categoryId: "exp_transport",
            accountId: "acc_cash",
            merchant: "用户商户"
        )
        let draft = DraftComposer().compose(
            extraction: extraction,
            catalog: catalog(),
            explicitInput: explicit,
            now: now
        )
        for field in [EntryField.amount, .type, .date, .category, .account, .merchant] {
            pass(
                &result,
                draft.provenance(for: field).source == .userInput,
                "explicit \(field.rawValue) provenance is userInput"
            )
            pass(
                &result,
                draft.provenance(for: field).evidence.allSatisfy { $0.source == .userInput },
                "explicit \(field.rawValue) evidence has only userInput"
            )
        }
        pass(&result, draft.merchant == "用户商户", "explicit merchant overrides extraction")
        pass(&result, draft.amountCents == 3200, "explicit amount overrides extraction")
        pass(&result, draft.categoryId == "exp_transport", "explicit category overrides extraction")
        pass(&result, draft.accountId == "acc_cash", "explicit account overrides extraction")
        pass(
            &result,
            draft.provenance(for: .amount).evidence.first?.rawText == "32.00",
            "explicit amount evidence formats user yuan value"
        )
    }

    private static func checkCandidatesErrorsAndReviewRows(_ result: inout Result) {
        pass(
            &result,
            CaptureEvidenceReview.make(from: TransactionDraft()).isEmpty,
            "empty draft produces no evidence placeholder"
        )

        let categories = Category.defaults + [
            Category(id: "exp_coffee_a", name: "咖啡饮品", type: .expense, icon: "", builtin: false),
            Category(id: "exp_coffee_b", name: "咖啡烘焙", type: .expense, icon: "", builtin: false),
        ]
        let ambiguousCatalog = LedgerCatalog(
            categories: categories,
            accounts: Account.defaults,
            currentBookId: "book_daily"
        )
        let ambiguous = CaptureExtraction(
            source: .text,
            amountYuanText: "28.00",
            type: .expense,
            dateText: "2026-12-16 09:00",
            merchant: "咖啡",
            categoryHint: "咖啡",
            evidence: [
                CaptureEvidence(
                    source: .extraction,
                    field: .category,
                    captureSource: .text,
                    rawText: "咖啡",
                    locator: .textLine(2),
                    confidence: 0.6
                ),
            ]
        )
        let ambiguousDraft = DraftComposer().compose(
            extraction: ambiguous,
            catalog: ambiguousCatalog,
            now: now
        )
        let ambiguousReview = CaptureEvidenceReview.make(from: ambiguousDraft)
        let categoryRow = ambiguousReview.fields.first { $0.field == .category }
        pass(&result, categoryRow?.candidates.count == 2, "review exposes ambiguity candidates")
        pass(
            &result,
            categoryRow?.evidence.first?.locator == .textLine(2),
            "review exposes candidate source locator"
        )
        pass(
            &result,
            categoryRow?.accessibilityDescription.contains("候选：") == true,
            "candidate information is available to VoiceOver"
        )

        let invalidExtraction = CaptureExtraction(
            source: .text,
            amountYuanText: "12.345",
            type: .expense,
            dateText: "2026-12-16 09:00",
            merchant: "面馆",
            evidence: [
                CaptureEvidence(
                    source: .extraction,
                    field: .amount,
                    captureSource: .text,
                    rawText: "12.345",
                    locator: .textLine(1),
                    confidence: 0.55
                ),
            ]
        )
        let invalidDraft = DraftComposer().compose(
            extraction: invalidExtraction,
            catalog: catalog(),
            now: now
        )
        let invalidReview = CaptureEvidenceReview.make(from: invalidDraft)
        let amountRow = invalidReview.fields.first { $0.field == .amount }
        pass(&result, amountRow?.failureCode == .amountInvalid, "review exposes field failure code")
        pass(
            &result,
            amountRow?.accessibilityDescription.contains("错误：") == true,
            "field error is included in VoiceOver description"
        )

        let duplicateEvidence = [
            CaptureEvidence(
                source: .extraction,
                field: .merchant,
                captureSource: .text,
                rawText: " 面馆 ",
                confidence: 0.4
            ),
            CaptureEvidence(
                source: .extraction,
                field: .merchant,
                captureSource: .text,
                rawText: "面馆",
                confidence: 0.8
            ),
        ]
        let manualDraft = TransactionDraft(
            merchant: "面馆",
            fieldProvenance: [
                .merchant: FieldProvenance(
                    source: .extraction,
                    status: .resolved,
                    requestedValue: "面馆",
                    evidence: duplicateEvidence
                ),
            ],
            evidence: duplicateEvidence
        )
        let duplicateReview = CaptureEvidenceReview.make(from: manualDraft)
        let merchantRow = duplicateReview.fields.first { $0.field == .merchant }
        pass(&result, merchantRow?.evidence.count == 1, "review deduplicates field evidence")
        pass(&result, merchantRow?.confidence == 0.8, "review exposes highest field confidence")
    }

    private static func checkBillFieldCatalog(_ result: inout Result) {
        for type in [TxType.expense, .income, .transfer] {
            let template = BillFieldCatalog.jsonTemplate(for: type)
            let docs = BillFieldCatalog.fieldDoc(for: type)
            pass(
                &result,
                template.contains("\"type\":\"\(type.rawValue)\""),
                "\(type.rawValue) schema includes an explicit type"
            )
            pass(
                &result,
                docs.contains("type: 必须为 \(type.rawValue)"),
                "\(type.rawValue) field docs explain type"
            )
        }
        let rmbBill = BillInfo.from(json: [
            "amount": -12,
            "merchant": "面馆",
            "type": "expense",
            "currency": "RMB",
        ])
        pass(&result, rmbBill.currency == "CNY", "RMB is normalized to ISO CNY")
    }

    private static func checkImageBillNormalizer(_ result: inout Result) {
        let single = BillInfo(
            amount: -12,
            merchant: "面馆",
            category: "餐饮",
            confidence: 0.9
        )
        pass(
            &result,
            ImageBillNormalizer.normalize([single]) == [single],
            "single image bill passes through unchanged"
        )

        let first = BillInfo(
            amount: -12.34,
            time: "2026-12-16T04:30:00Z",
            merchant: "面馆",
            productName: "牛肉面",
            note: "午餐",
            category: "餐饮",
            type: .expense,
            account: "微信",
            tags: ["工作日"],
            currency: "CNY",
            confidence: 0.9,
            evidence: [
                CaptureEvidence(
                    source: .extraction,
                    field: .amount,
                    captureSource: .vision,
                    rawText: "¥12.34",
                    confidence: 0.9
                ),
            ]
        )
        let second = BillInfo(
            amount: -20.66,
            time: "2026-12-16T05:00:00Z",
            merchant: "面馆",
            productName: "牛肉面",
            note: "午餐",
            category: "餐饮",
            type: .expense,
            account: "微信",
            tags: ["报销"],
            currency: "CNY",
            confidence: 0.7,
            evidence: [
                CaptureEvidence(
                    source: .extraction,
                    field: .amount,
                    captureSource: .vision,
                    rawText: "¥20.66",
                    confidence: 0.7
                ),
            ]
        )
        let merged = ImageBillNormalizer.normalize([first, second])
        let bill = merged.first
        pass(&result, merged.count == 1, "multiple image bills collapse to one")
        pass(
            &result,
            bill?.amount.map { abs($0 + 33.0) < 0.0001 } == true,
            "multiple expense bills sum final amounts"
        )
        pass(&result, bill?.merchant == "面馆", "shared merchant is retained")
        pass(&result, bill?.productName == "牛肉面", "shared product is retained")
        pass(&result, bill?.category == "餐饮", "shared category is retained")
        pass(&result, bill?.account == "微信", "shared account is retained")
        pass(&result, bill?.time == first.time, "first available time is retained")
        pass(&result, bill?.tags == ["工作日", "报销"], "tags are unioned without duplicates")
        pass(&result, bill?.currency == "CNY", "shared currency is retained")
        pass(&result, bill?.confidence == 0.7, "merged confidence keeps the minimum")
        pass(
            &result,
            bill?.evidence.first?.source == .derived
                && bill?.evidence.first?.field == .amount
                && bill?.evidence.first?.rawText?.contains("-33.00") == true,
            "merged amount keeps derived calculation evidence"
        )

        let differentMerchants = ImageBillNormalizer.normalize([
            BillInfo(amount: -10, merchant: "咖啡店", note: "咖啡", type: .expense, currency: "CNY"),
            BillInfo(amount: -20, merchant: "面包店", note: "面包", type: .expense, currency: "CNY"),
        ]).first
        pass(
            &result,
            differentMerchants?.merchant == "多商户合并（2笔）",
            "different merchants are marked as a merged label"
        )
        pass(
            &result,
            differentMerchants?.note == "咖啡；面包",
            "different notes are preserved in merged note"
        )
        pass(
            &result,
            differentMerchants?.evidence.contains {
                $0.field == .merchant && $0.rawText == "咖啡店、面包店"
            } == true,
            "merged merchant evidence keeps original merchant names"
        )
        let productFallback = ImageBillNormalizer.normalize([
            BillInfo(amount: -10, merchant: "咖啡店", productName: "拿铁", type: .expense),
            BillInfo(amount: -20, merchant: "咖啡店", productName: "可颂", type: .expense),
        ]).first
        pass(
            &result,
            productFallback?.note == "拿铁；可颂",
            "merged note falls back to product summaries when notes are missing"
        )

        let missingAmount = ImageBillNormalizer.normalize([
            BillInfo(amount: -10, merchant: "面馆", type: .expense, currency: "CNY"),
            BillInfo(amount: nil, merchant: "面馆", type: .expense, currency: "CNY"),
        ]).first
        pass(&result, missingAmount?.amount == nil, "missing amount blocks silent merging")
        pass(
            &result,
            missingAmount?.evidence.contains {
                $0.source == .derived && $0.field == nil && $0.rawText?.contains("未识别到有效金额") == true
            } == true,
            "missing amount explains why total was not merged"
        )

        let zeroAmount = ImageBillNormalizer.normalize([
            BillInfo(amount: -10, merchant: "面馆", type: .expense),
            BillInfo(amount: -0.001, merchant: "面馆", type: .expense),
        ]).first
        pass(&result, zeroAmount?.amount == nil, "zero or sub-cent amount blocks silent merging")
        pass(
            &result,
            zeroAmount?.evidence.contains {
                $0.source == .derived && $0.rawText?.contains("未识别到有效金额") == true
            } == true,
            "zero amount is reported as a missing final amount"
        )

        let currencyConflict = ImageBillNormalizer.normalize([
            BillInfo(amount: -10, merchant: "面馆", type: .expense, currency: "CNY"),
            BillInfo(amount: -20, merchant: "面馆", type: .expense, currency: "USD"),
        ]).first
        pass(&result, currencyConflict?.amount == nil, "mixed currencies never sum silently")
        pass(&result, currencyConflict?.currency == nil, "mixed currency clears merged currency")
        pass(
            &result,
            currencyConflict?.evidence.contains {
                $0.field == nil && $0.rawText?.contains("多种币种") == true
            } == true,
            "currency conflict is surfaced in evidence"
        )

        let currencyAlias = ImageBillNormalizer.normalize([
            BillInfo(amount: -10, merchant: "面馆", type: .expense, currency: "RMB"),
            BillInfo(amount: -20, merchant: "面馆", type: .expense, currency: "CNY"),
        ]).first
        pass(&result, currencyAlias?.amount == -30, "RMB and CNY are treated as the same currency")
        pass(&result, currencyAlias?.currency == "CNY", "merged currency uses ISO code")

        let missingCurrency = ImageBillNormalizer.normalize([
            BillInfo(amount: -10, merchant: "面馆", type: .expense, currency: nil),
            BillInfo(amount: -20, merchant: "面馆", type: .expense, currency: "USD"),
        ]).first
        pass(&result, missingCurrency?.amount == nil, "missing and explicit currency never merge silently")
        pass(
            &result,
            missingCurrency?.evidence.contains {
                $0.field == nil && $0.rawText?.contains("未注明") == true
            } == true,
            "missing currency is identified in conflict evidence"
        )

        let netExpense = ImageBillNormalizer.normalize([
            BillInfo(amount: 30, merchant: "面馆", type: .expense, currency: "CNY"),
            BillInfo(amount: 10, merchant: "面馆", type: .income, currency: "CNY"),
        ]).first
        pass(&result, netExpense?.type == .expense, "mixed income and expense resolves net outflow")
        pass(&result, netExpense?.amount == -20, "mixed income and expense uses signed net amount")
        pass(
            &result,
            netExpense?.evidence.contains {
                $0.field == .amount && $0.rawText == "合并2笔最终金额：-30.00 + 10.00 = -20.00"
            } == true,
            "mixed transaction evidence reflects normalized signs"
        )

        let mixedTransfer = ImageBillNormalizer.normalize([
            BillInfo(amount: -30, merchant: "商店", type: .expense, currency: "CNY"),
            BillInfo(amount: 50, type: .transfer, currency: "CNY"),
        ]).first
        pass(&result, mixedTransfer?.amount == nil, "mixed transfer never silently sums")
        pass(
            &result,
            mixedTransfer?.evidence.contains {
                $0.field == nil && $0.rawText?.contains("转账与其他交易类型混合") == true
            } == true,
            "mixed transfer is surfaced in evidence"
        )

        let transfer = ImageBillNormalizer.normalize([
            BillInfo(amount: 10, type: .transfer, fromAccount: "现金", toAccount: "银行卡"),
            BillInfo(amount: 15, type: .transfer, fromAccount: "现金", toAccount: "银行卡"),
        ]).first
        pass(&result, transfer?.type == .transfer, "multiple transfers keep transfer type")
        pass(&result, transfer?.amount == 25, "transfer final amounts stay positive")
        pass(&result, transfer?.fromAccount == "现金", "shared transfer accounts are retained")
    }

    private static func rawText(_ field: EntryField, in bill: BillInfo) -> String? {
        bill.evidence.first(where: { $0.field == field })?.rawText
    }

    private static func catalog() -> LedgerCatalog {
        LedgerCatalog(
            currentBookId: "book_daily",
            preferences: CapturePreferences(
                defaultBookId: "book_daily",
                defaultExpenseCategoryId: "exp_food",
                defaultIncomeCategoryId: "inc_salary",
                defaultTransferCategoryId: "trf_default",
                defaultAccountId: "acc_wechat",
                defaultFromAccountId: "acc_cash",
                defaultToAccountId: "acc_card"
            )
        )
    }

    private static func date(_ raw: String) -> Date {
        EntryDateParser.parse(raw, now: Date(timeIntervalSince1970: 0), timeZone: timeZone)?.value
            ?? Date(timeIntervalSince1970: 0)
    }

    private static func pass(_ result: inout Result, _ condition: Bool, _ name: String) {
        if condition {
            result.passed += 1
        } else {
            fail(&result, name)
        }
    }

    private static func fail(_ result: inout Result, _ name: String) {
        result.failed += 1
        result.details.append("FAIL: \(name)")
    }
}
