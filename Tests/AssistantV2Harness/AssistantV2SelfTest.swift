import Foundation

enum AssistantV2SelfTest {
    struct Result: CustomStringConvertible {
        var passed = 0
        var failed = 0
        var details: [String] = []

        var succeeded: Bool { failed == 0 }

        var description: String {
            "Assistant V2: \(passed) passed, \(failed) failed"
                + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
        }
    }

    static func run() -> Result {
        var result = Result()
        let now = fixedNow()
        checkChineseNumbers(&result)
        checkPromptSanitizer(&result)
        checkAnswerSanitizerAndFacts(&result)
        checkStreamingPresentation(&result)
        checkUnifiedModelOutput(&result)
        checkRouting(&result)
        checkRuleIntents(&result, now: now)
        checkFollowUps(&result, now: now)
        checkContextInheritanceAndGrammar(&result, now: now)
        checkSynthesisEnrichmentAndGuard(&result, now: now)
        checkToolCatalogAndAgentProtocol(&result, now: now)
        checkAutoPostGuard(&result, now: now)
        return result
    }

    private static func checkChineseNumbers(_ result: inout Result) {
        expect(&result, AssistantChineseNumberParser.integer("二十五") == 25,
               "中文整数：二十五")
        expect(&result, AssistantChineseNumberParser.integer("一百零五") == 105,
               "中文整数：一百零五")
        expect(&result, AssistantChineseNumberParser.integer("两百五十") == 250,
               "中文整数：两百五十")
        expect(&result, AssistantChineseNumberParser.integer("一万五") == 15_000,
               "中文口语：一万五")
        expect(&result, AssistantChineseNumberParser.integer("十二万") == 120_000,
               "中文整数：十二万")
        expect(&result, AssistantChineseNumberParser.integer("一万零五百") == 10_500,
               "中文整数：一万零五百")
        for invalid in ["二五", "一二三", "十十", "一百零十", "百", "万"] {
            expect(&result, AssistantChineseNumberParser.integer(invalid) == nil,
                   "拒绝非规范中文数字：\(invalid)")
        }
        expect(&result,
               AssistantChineseNumberParser.containsLedgerAmount(in: "记一笔午餐二十五元"),
               "中文金额处于记账语境")
        for question in ["一元二次方程是什么", "三元牛奶多少钱", "一块蛋糕多少钱", "一块儿去跑步好吗"] {
            expect(&result,
                   !AssistantChineseNumberParser.containsLedgerAmount(in: question),
                   "普通问题不被中文金额词劫持：\(question)")
        }
        for phrase in ["午餐二十五元", "午餐二十五元呢", "花了二十五元", "午餐二十五元微信支付"] {
            expect(&result,
                   AssistantChineseNumberParser.containsLedgerAmount(in: phrase),
                   "明确金额语境命中账本：\(phrase)")
        }
        expect(&result,
               AssistantChineseNumberParser.hasFractionalYuanAmount(in: "午餐二十五块五"),
               "中文小数金额不会被截成整数")
        expect(&result,
               AssistantChineseNumberParser.hasFractionalYuanAmount(in: "午餐25块5"),
               "混合小数金额不会被截成整数")
        expect(&result,
               !AssistantChineseNumberParser.hasFractionalYuanAmount(in: "午餐25.5元"),
               "标准阿拉伯小数金额仍被接受")
        for phrase in ["午餐25点五元", "午餐25点5元", "午餐25元半", "午餐二十五块半"] {
            expect(&result,
                   AssistantChineseNumberParser.hasFractionalYuanAmount(in: phrase),
                   "金额小数不会被截断：\(phrase)")
        }
        for phrase in ["三元牛奶", "一块蛋糕", "五分钟", "十分钟", "三块钱五个包子"] {
            expect(&result,
                   !AssistantChineseNumberParser.hasFractionalYuanAmount(in: phrase),
                   "非小数表达不误报：\(phrase)")
        }
    }

    private static func checkPromptSanitizer(_ result: inout Result) {
        let raw = "正常文本 <|im_start|><think> [INST] </SYS> <s> </s> <unk> <eos>"
        let clean = AssistantPromptSanitizer.untrusted(raw)
        for token in ["<|", "<think>", "[INST]", "<<SYS>>", "<s>", "</s>", "<unk>", "<eos>"] {
            expect(&result, !clean.lowercased().contains(token.lowercased()),
                   "Prompt 控制 token 被处理：\(token)")
        }
        expect(&result, clean.contains("正常文本"), "Prompt 清理保留普通用户文本")

        let promptQuestion = "下下个月餐饮支出多少"
        let prompt = AssistantPromptBuilder.build(
            question: promptQuestion,
            currentBookName: "日常账本",
            categories: Category.defaults,
            accounts: Account.defaults,
            now: fixedNow()
        )
        expect(&result,
               prompt.count <= AssistantPromptBuilder.maxPromptCharacters
                   && prompt.contains(promptQuestion)
                   && prompt.contains("next_month")
                   && prompt.contains("下下个月"),
               "Prompt 在长度上限内保留当前问题与日期目录")

        let longHistory = [
            AssistantConversationTurn(role: .user, text: String(repeating: "历", count: 500)),
            AssistantConversationTurn(role: .assistant, text: String(repeating: "答", count: 500)),
        ]
        let boundedPrompt = AssistantPromptBuilder.build(
            question: promptQuestion,
            categories: Category.defaults,
            accounts: Account.defaults,
            history: longHistory,
            now: fixedNow()
        )
        expect(&result,
               boundedPrompt.count <= AssistantPromptBuilder.maxPromptCharacters
                   && boundedPrompt.contains(promptQuestion),
               "长历史上限不会挤掉当前问题")

    }

    private static func checkRouting(_ result: inout Result) {
        let general = [
            "复利是什么",
            "消费税是什么",
            "餐饮行业利润多少",
            "吃饭有什么讲究",
            "物业费一般多少钱",
            "房贷利率怎么算",
            "退款怎么处理",
            "房租合同注意什么",
            "一元二次方程是什么",
            "三元牛奶多少钱",
            "一块蛋糕多少钱",
            "一块儿去跑步好吗",
            "查询天气怎么样",
            "查询一下航班",
        ]
        for question in general {
            expect(&result, AssistantRequestRouter.route(question) == .general,
                   "通用路由：\(question)")
        }

        let ledger = [
            "查一下餐饮",
            "物业费多少",
            "上个月吃饭多少钱",
            "本月支出合理吗",
            "本月餐饮合理吗",
            "我的消费合理吗",
            "记一笔午餐二十五元",
            "午餐二十五元",
            "钱去哪了",
            "最近3个月收支走势",
            "这个月工作收入多少",
            "本月房贷多少",
            "10月15日午餐多少钱",
            "本月娱乐多少",
            "本月餐饮对比上月",
            "今天午饭多少",
            "午饭多少钱",
            "查一下午饭",
            "这个月宠物多少",
            "2026年10月最大的一笔",
            "下个月收入多少",
            "查询支出详细",
            "这笔钱用来干嘛了",
        ]
        for question in ledger {
            expect(&result, AssistantRequestRouter.route(question) == .ledger,
                   "账本路由：\(question)")
        }

        expect(&result,
               AssistantIntentParser.plainTextReplyFallback(
                   rawOutput: "复利是长期积累后的收益增长。",
                   question: "如何理解复利？"
               )?.operations.first?.type == "reply",
               "通用问题允许纯文本兜底")
        expect(&result,
               AssistantIntentParser.plainTextReplyFallback(
                   rawOutput: "建议减少外卖支出。",
                   question: "11月怎么省钱"
               ) == nil,
               "账本问题不允许纯文本绕过事实查询")
        expect(&result,
               !AssistantIntentParser.isSafeLedgerClarification("建议减少外卖支出。"),
               "账本回复拒绝未经查询的财务建议")
        expect(&result,
               AssistantIntentParser.isSafeLedgerClarification("请问你想查询哪个月份？"),
               "账本回复允许安全的槽位澄清")
        expect(&result,
               AssistantIntentValidator.canonicalOperationType("Reply") == "reply",
               "操作类型大小写会规范化为 reply")
        expect(&result,
               !AssistantIntentParser.isSafeLedgerClarification("能少点外卖来省钱吗？"),
               "伪装成问句的财务建议仍被拒绝")
        expect(&result,
               !AssistantIntentParser.isSafeLedgerClarification("请问本月分类支出怎么样？"),
               "带提问词的账本结论仍被拒绝")
        expect(&result,
               !AssistantIntentParser.isSafeLedgerClarification("请问怎么通过交易省钱？"),
               "带槽位词的财务建议仍被拒绝")
        expect(&result,
               AssistantIntentParser.isSafeLedgerClarification("请补充你想查询的时间。"),
               "简短的时间槽位澄清仍可识别")
        expect(&result,
               AssistantIntentParser.isSafeLedgerClarification("请说明你想统计哪一类支出？"),
               "含统计字样的槽位询问不被误拒绝")
        expect(&result,
               AssistantIntentParser.safeLedgerClarification(
                   for: "请问你想查询哪个月份？"
               ) == "请补充要查询的时间范围，例如“上个月”或“12月10日”。",
               "账本澄清只输出确定性固定文案")
        expect(&result,
               !AssistantIntentParser.isSafeLedgerClarification(
                   "请说明这个月分类支出里餐饮占多数。"
               ),
               "陈述式账本结论不能伪装成澄清")
        expect(&result,
               !AssistantIntentParser.isSafeLedgerClarification(
                   "请问这个月分类支出中餐饮居首，对吗？"
               ),
               "征询式账本结论不能伪装成澄清")
    }

    private static func checkAnswerSanitizerAndFacts(_ result: inout Result) {
        let raw = """
        ### 结论
        **498.2 元**
        总预算 (Income) 1500 元（来自 query_summary 的 incomeCents），本月支出 30 元 (Expense)。
        来自 query_categories 的 matchingCount 表示 2 笔。
        """
        let clean = AssistantAnswerOutputSanitizer.sanitize(raw)
        expect(&result, clean.contains("### 结论") && clean.contains("**498.2 元**"),
               "回答清洗保留 Markdown 结构")
        expect(&result, clean.contains("收入") && clean.contains("支出"),
               "回答清洗把英文枚举转成自然语言")
        for leaked in ["query_summary", "query_categories", "incomeCents", "matchingCount", "(Income)", "(Expense)"] {
            expect(&result, !clean.contains(leaked),
                   "回答清洗移除内部字段：\(leaked)")
        }
        expect(&result,
               AssistantAnswerOutputSanitizer.sanitize("工资来自银行卡，收入稳定。")
                   == "工资来自银行卡，收入稳定。",
               "回答清洗不误伤正常中文来源句")
        let streaming = AssistantAnswerOutputSanitizer.sanitize(
            "本月支出 30 元（来自 query_summary 的 income"
        )
        expect(&result,
               streaming == "本月支出 30 元",
               "流式阶段隐藏尚未闭合的内部来源片段")

        let facts = """
        [{"operationType":"query_summary","facts":{"start":"2026-12-01","end":"2026-12-17","kind":"expense","incomeCents":49820,"expenseCents":3040,"matchingCount":2,"sharePercent":12.5,"tags":["工作日","报销"],"rows":[{"category":"餐饮","amountCents":3040,"sharePercent":100.0}]}}]
        """
        let presented = AssistantModelFacingFactFormatter.format(facts) ?? ""
        expect(&result,
               presented.contains("【收支汇总】")
                   && presented.contains("收入：498.20 元")
                   && presented.contains("支出：30.40 元")
                   && presented.contains("占比：12.5%")
                   && presented.contains("标签：工作日、报销")
                   && presented.contains("分类：餐饮"),
               "模型事实摘要完成中文映射与金额换算")
        for identifier in ["query_summary", "incomeCents", "expenseCents", "sharePercent", "matchingCount", "amountCents", "\"rows\""] {
            expect(&result, !presented.contains(identifier),
                   "模型事实摘要不暴露内部字段：\(identifier)")
        }
    }

    private static func checkStreamingPresentation(_ result: inout Result) {
        var incremental = AssistantAnswerStreamAccumulator()
        let first = incremental.consume("## 本月结论\n\n")
        expect(&result,
               first?.snapshot.visibleAnswer == "## 本月结论"
                   && first?.visibleAnswerChanged == true,
               "流式首段立即形成可见 Markdown 快照")
        _ = incremental.consume("本月支出 ")
        let bold = incremental.consume("**30 元**")
        expect(&result,
               bold?.snapshot.visibleAnswer == "## 本月结论\n\n本月支出 **30 元**",
               "普通增量按顺序累积到同一文本")
        expect(&result,
               incremental.consume("**30 元**") == nil,
               "重复尾部 chunk 不产生重复文本或虚假刷新")
        let snapshotChunk = incremental.consume(
            "## 本月结论\n\n本月支出 **30 元**，共 2 笔。"
        )
        expect(&result,
               snapshotChunk?.snapshot.visibleAnswer
                   == "## 本月结论\n\n本月支出 **30 元**，共 2 笔。",
               "整段重发式 chunk 替换旧快照而不拼接重复内容")
        expect(&result, incremental.consume("") == nil,
               "空 chunk 不产生更新")

        var thinking = AssistantAnswerStreamAccumulator()
        let hiddenThinking = thinking.consume("<think>先核对本月流水")
        expect(&result,
               hiddenThinking?.snapshot.visibleAnswer == ""
                   && hiddenThinking?.snapshot.thinking == "先核对本月流水"
                   && hiddenThinking?.visibleAnswerChanged == false,
               "未闭合 thinking 只进入内部状态，不进入回答")
        let thinkingFinished = thinking.consume("</think>\n\n## 结论")
        expect(&result,
               thinkingFinished?.snapshot.visibleAnswer == "## 结论"
                   && thinkingFinished?.snapshot.thinking == "先核对本月流水",
               "thinking 闭合后才显示答案并保留完整思考段")
        expect(&result,
               !thinking.snapshot.visibleAnswer.contains("<think>")
                   && !thinking.snapshot.visibleAnswer.contains("先核对本月流水"),
               "可见回答永不泄漏 thinking 内容或标签")

        var sanitizer = AssistantAnswerStreamAccumulator()
        _ = sanitizer.consume("本月支出 30 元")
        _ = sanitizer.consume("（来自 query_summary 的 income")
        expect(&result,
               sanitizer.snapshot.visibleAnswer == "本月支出 30 元",
               "流式中的半截内部来源说明保持隐藏")
        _ = sanitizer.consume("Cents）")
        expect(&result,
               sanitizer.snapshot.visibleAnswer == "本月支出 30 元",
               "流式闭合内部字段后仍不闪现机器字段")
        _ = sanitizer.consume("，其中餐饮 12.6 元。")
        expect(&result,
               sanitizer.snapshot.visibleAnswer == "本月支出 30 元，其中餐饮 12.6 元。",
               "内部来源被完整移除后自然接续正常内容")

        let querySteps = [
            AgentStep(kind: .thinking, text: "正在理解你的问题…"),
            AgentStep(
                kind: .toolCall,
                text: #"执行 query_transactions {"period":"this_month","type":"expense","fields":["incomeCents","expenseCents"]}"#
            ),
            AgentStep(kind: .toolResult, text: "查到 6 笔支出，合计 ¥486.50。"),
            AgentStep(kind: .thinking, text: "正在综合账本事实"),
            AgentStep(kind: .assistantMessage, text: "最终回答"),
            AgentStep(kind: .completed, text: "完成"),
        ]
        let runningQuery = AssistantProcessPresentation.model(
            for: Array(querySteps.prefix(2)),
            terminalState: .completed,
            isActive: true
        )
        expect(&result,
               runningQuery.activities.count == 1
                   && runningQuery.activities[0].kind == .query
                   && runningQuery.activities[0].state == .running
                   && runningQuery.activities[0].title == "正在查询账目明细…"
                   && runningQuery.activities[0].detail == nil
                   && runningQuery.headerTitle == "正在查询账目明细…",
               "查询开始后只出现一条领域动作，不提前展示参数")

        let completedQuery = AssistantProcessPresentation.model(
            for: querySteps,
            terminalState: .completed,
            isActive: false
        )
        expect(&result,
               completedQuery.activities.count == 1
                   && completedQuery.activities[0].kind == .query
                   && completedQuery.activities[0].state == .completed
                   && completedQuery.activities[0].title == "已查询账目明细"
                   && completedQuery.activities[0].detail == "查到 6 笔支出，合计 ¥486.50。"
                   && completedQuery.headerTitle == "已查询账目明细"
                   && completedQuery.terminalIconName == "checkmark.circle"
                   && !completedQuery.needsWarning,
               "调用开始与结果合并成一条已完成账本动作")
        let queryPresentation = ([completedQuery.headerTitle]
            + completedQuery.activities.flatMap { [$0.title, $0.detail ?? ""] })
            .joined(separator: "\n")
        for leaked in [
            "query_transactions", "incomeCents", "expenseCents",
            "period", "{", "调用工具", "工具结果", "分析",
        ] {
            expect(&result, !queryPresentation.contains(leaked),
                   "主过程不泄漏内部调用信息：\(leaked)")
        }

        let activeUnderstanding = AssistantProcessPresentation.model(
            for: [AgentStep(kind: .thinking, text: "正在理解你的问题…")],
            terminalState: .completed,
            isActive: true
        )
        expect(&result,
               activeUnderstanding.activities.count == 1
                   && activeUnderstanding.activities[0].isTransient
                   && activeUnderstanding.activities[0].title == "正在理解你的问题…"
                   && activeUnderstanding.headerTitle == "正在理解你的问题…",
               "首 token 前只显示可读的临时当前状态")
        let completedGeneral = AssistantProcessPresentation.model(
            for: [
                AgentStep(kind: .thinking, text: "正在理解你的问题…"),
                AgentStep(kind: .assistantMessage, text: "直接回答"),
                AgentStep(kind: .completed, text: "完成"),
            ],
            terminalState: .completed,
            isActive: false
        )
        expect(&result,
               !completedGeneral.hasContent
                   && completedGeneral.headerTitle == "已完成",
               "普通回答完成后不残留“分析”步骤")
        let synthesizing = AssistantProcessPresentation.model(
            for: querySteps,
            terminalState: .completed,
            isActive: true
        )
        expect(&result,
               synthesizing.activities.count == 1
                   && synthesizing.activities[0].title == "已查询账目明细"
                   && synthesizing.headerTitle == "正在整理回答…"
                   && !synthesizing.activities.contains(where: { $0.title == "分析" }),
               "综合回答阶段只更新顶部状态，不把模型整理伪装成工具步骤")

        let addSteps = [
            AgentStep(
                kind: .toolCall,
                text: #"执行 add_transaction {"amount":25,"merchant":"午餐","kind":"expense"}"#
            ),
            AgentStep(kind: .toolCall, text: "硬校验通过，已自动入账"),
            AgentStep(kind: .toolResult, text: "已记账：午餐 支出 ¥25.00 · 2026-12-18"),
            AgentStep(kind: .completed, text: "完成"),
        ]
        let added = AssistantProcessPresentation.model(
            for: addSteps,
            terminalState: .completed,
            isActive: false
        )
        expect(&result,
               added.activities.count == 1
                   && added.activities[0].kind == .addTransaction
                   && added.activities[0].state == .completed
                   && added.activities[0].title == "已记录账目"
                   && added.activities[0].detail == "午餐 支出 ¥25.00 · 2026-12-18"
                   && added.headerTitle == "已记录账目",
               "自动入账的校验进度并入同一条动作")

        let confirmationPrefix = [
            AgentStep(
                kind: .toolCall,
                text: #"执行 update_transaction {"target":{"merchant":"午餐"},"changes":{"amount":30}}"#
            ),
            AgentStep(kind: .awaitingConfirmation, text: "等待确认：将金额从 ¥25 改为 ¥30"),
        ]
        let waiting = AssistantProcessPresentation.model(
            for: confirmationPrefix,
            terminalState: .completed,
            isActive: true
        )
        expect(&result,
               waiting.activities.count == 1
                   && waiting.activities[0].state == .waitingConfirmation
                   && waiting.activities[0].title == "等待你确认"
                   && waiting.activities[0].detail == "将金额从 ¥25 改为 ¥30"
                   && waiting.headerTitle == "等待你确认…",
               "需要副作用的操作把原动作切换为等待确认")
        let updated = AssistantProcessPresentation.model(
            for: confirmationPrefix + [
                AgentStep(kind: .awaitingConfirmation, text: "再次确认（不可恢复）：删除后无法恢复"),
                AgentStep(kind: .toolResult, text: "已修改：午餐 支出 ¥30.00 · 2026-12-18"),
                AgentStep(kind: .completed, text: "完成"),
            ],
            terminalState: .completed,
            isActive: false
        )
        expect(&result,
               updated.activities.count == 1
                   && updated.activities[0].kind == .updateTransaction
                   && updated.activities[0].state == .completed
                   && updated.activities[0].title == "已更新账目"
                   && updated.activities[0].detail == "午餐 支出 ¥30.00 · 2026-12-18",
               "两次确认与最终结果仍归并到同一条动作")

        let denied = AssistantProcessPresentation.model(
            for: [
                AgentStep(
                    kind: .toolCall,
                    text: #"执行 update_transaction {"target":{"merchant":"午餐"},"changes":{"amount":30}}"#
                ),
                AgentStep(kind: .awaitingConfirmation, text: "等待确认：将金额从 ¥25 改为 ¥30"),
                AgentStep(kind: .toolResult, text: "已取消，这笔交易没有修改。"),
            ],
            terminalState: .cancelled,
            isActive: false
        )
        expect(&result,
               denied.activities.count == 1
                   && denied.activities[0].state == .stopped
                   && denied.activities[0].title == "处理已停止"
                   && denied.headerTitle == "处理已停止"
                   && denied.terminalIconName == "stop.circle"
                   && !denied.needsWarning,
               "用户拒绝确认显示为停止而不是操作成功或失败警告")
        let cancelledBeforeTool = AssistantProcessPresentation.model(
            for: [
                AgentStep(kind: .thinking, text: "正在理解你的问题…"),
                AgentStep(kind: .failed, text: "用户停止"),
            ],
            terminalState: .cancelled,
            isActive: false
        )
        expect(&result,
               cancelledBeforeTool.hasContent
                   && cancelledBeforeTool.headerTitle == "处理已停止"
                   && cancelledBeforeTool.terminalIconName == "stop.circle"
                   && !cancelledBeforeTool.needsWarning,
               "没有查询步骤时取消仍保留可折叠的停止状态")

        let validationFailed = AssistantProcessPresentation.model(
            for: [
                AgentStep(
                    kind: .toolCall,
                    text: #"执行 add_transaction {"amount":25,"merchant":"午餐"}"#
                ),
                AgentStep(kind: .validationError, text: "金额缺失"),
                AgentStep(kind: .failed, text: "自动入账校验失败"),
            ],
            terminalState: .failed,
            isActive: false
        )
        expect(&result,
               validationFailed.activities.count == 1
                   && validationFailed.activities[0].state == .failed
                   && validationFailed.activities[0].title == "记录账目未完成"
                   && validationFailed.activities[0].detail == "金额缺失"
                   && validationFailed.headerTitle == "记录账目未完成"
                   && validationFailed.terminalIconName
                       == "exclamationmark.triangle.fill"
                   && validationFailed.needsWarning,
               "校验失败保留原动作与可读原因，不重复追加失败步骤")

        let imageSteps = [
            VisionRecognitionStage.preparingImage.statusText,
            VisionRecognitionStage.loadingModel.statusText,
            VisionRecognitionStage.understandingImage.statusText,
            VisionRecognitionStage.parsingOutput.statusText,
            VisionRecognitionStage.normalizingResult.statusText,
            VisionRecognitionStage.submittingEntry.statusText,
            "已完成识别与账单处理",
        ].map { AgentStep(kind: .thinking, text: $0) }
        let recognized = AssistantProcessPresentation.model(
            for: imageSteps,
            terminalState: .completed,
            isActive: false
        )
        expect(&result,
               recognized.activities.count == 1
                   && recognized.activities[0].kind == .recognizeReceipt
                   && recognized.activities[0].state == .completed
                   && recognized.activities[0].title == "已识别账单"
                   && recognized.headerTitle == "已识别账单",
               "图片识别的多个真实阶段归并成一条识别动作")

        let multiple = AssistantProcessPresentation.model(
            for: [
                AgentStep(kind: .toolCall, text: #"执行 query_summary {"period":"this_month"}"#),
                AgentStep(kind: .toolResult, text: "本月：支出 ¥486.50。"),
                AgentStep(kind: .toolCall, text: #"执行 list_accounts {}"#),
                AgentStep(kind: .toolResult, text: "共 3 个账户。"),
            ],
            terminalState: .completed,
            isActive: false
        )
        expect(&result,
               multiple.activities.count == 2
                   && multiple.headerTitle == "已完成 2 项操作"
                   && multiple.accessibilityLabel == "已完成处理过程，共 2 项操作",
               "多操作只显示动作数量，不在主标题暴露内部步骤总数")
    }

    private static func checkRuleIntents(_ result: inout Result, now: Date) {
        func add(_ question: String) -> AssistantOperationDTO? {
            guard let operations = AssistantRuleIntentParser.parse(question, now: now)?.operations,
                  operations.count == 1,
                  operations[0].type == "add_transaction" else {
                return nil
            }
            return operations[0]
        }

        if let operations = AssistantRuleIntentParser.parse("记一笔午餐二十五元", now: now)?.operations {
            expect(&result,
                   operations.count == 1
                       && operations[0].type == "add_transaction"
                       && operations[0].amount == 25,
                   "中文金额显式记账生成新增交易")
        } else {
            fail(&result, "中文金额显式记账应命中规则")
        }

        if let operations = AssistantRuleIntentParser.parse("那记一笔午餐25元呢", now: now)?.operations {
            expect(&result,
                   operations.count == 1
                       && operations[0].type == "add_transaction"
                       && operations[0].amount == 25,
                   "语气词包装的明确记账仍命中规则")
        } else {
            fail(&result, "语气词包装的明确记账应命中规则")
        }

        let trend = AssistantRuleIntentParser.parse("最近3个月收支走势", now: now)?.operations
        expect(&result,
               trend?.count == 2
                   && Set(trend?.compactMap(\.kind) ?? []) == Set(["expense", "income"])
                   && trend?.allSatisfy { $0.type == "query_monthly_trend" } == true,
               "收支走势同时查询收入和支出")

        let incomeTop = AssistantRuleIntentParser.parse("本月收入最高的一笔", now: now)?.operations.first
        expect(&result,
               incomeTop?.type == "query_top"
                   && incomeTop?.kind == "income"
                   && incomeTop?.limit == 1,
               "收入最高一笔使用 income Top 1")

        let categoryTop = AssistantRuleIntentParser.parse("本月支出最高的分类", now: now)?.operations.first
        expect(&result,
               categoryTop?.type == "query_categories" && categoryTop?.limit == 1,
               "最高分类使用分类排行 Top 1")

        expect(&result,
               AssistantRuleIntentParser.parse("记一笔午餐", now: now) == nil,
               "缺少金额的记账不进入新增操作")
        expect(&result,
               AssistantRuleIntentParser.parse("记一笔10月15日午餐", now: now) == nil,
               "日期数字不会被当作金额")
        expect(&result,
               AssistantRuleIntentParser.parse("那复利是什么呢", now: now) == nil,
               "定义问题不被规则编码成账本操作")
        expect(&result,
               AssistantRuleIntentParser.parse("2026-01省钱效果", now: now) == nil,
               "省钱效果不忽略显式月份")

        for (question, amount) in [
            ("记一笔25元", 25.0),
            ("记一笔25", 25.0),
            ("记一笔二十五元", 25.0),
            ("记一笔25.5元", 25.5),
            ("记一笔250元", 250.0),
            ("记一笔¥25元", 25.0),
        ] {
            let operation = add(question)
            expect(&result,
                   operation?.amount == amount && operation?.merchant == nil,
                   "纯金额显式记账不拆分数字：\(question)")
        }
        let groupedAmount = add("记一笔午餐1,250元")
        expect(&result,
               groupedAmount?.amount == 1_250 && groupedAmount?.merchant == "午餐",
               "千位分隔符金额可被正确解析")

        let amountFirst = add("记一笔25元午餐")
        expect(&result,
               amountFirst?.amount == 25 && amountFirst?.merchant == "午餐",
               "金额前置且无空格仍保留交易方")
        let naturalAmountFirst = add("25元午餐")
        expect(&result,
               naturalAmountFirst?.amount == 25 && naturalAmountFirst?.merchant == "午餐",
               "自然金额前置可生成新增交易")
        let cake = add("记一笔一块蛋糕25元")
        expect(&result,
               cake?.amount == 25 && cake?.merchant == "一块蛋糕",
               "商户中的中文数字保持原样：一块蛋糕")
        let milk = add("记一笔三元牛奶25元")
        expect(&result,
               milk?.amount == 25 && milk?.merchant == "三元牛奶",
               "商户中的品牌数字保持原样：三元牛奶")
        let polite = add("请帮我记一笔午餐25元")
        expect(&result,
               polite?.amount == 25 && polite?.merchant == "午餐",
               "礼貌前缀不会污染交易方")
        expect(&result,
               add("记一笔正常午餐25元")?.merchant == "正常午餐",
               "正常商户描述可进入记账规则")
        expect(&result,
               add("记一笔合同打印费25元")?.merchant == "合同打印费",
               "含合同字样的真实商户可进入记账规则")
        expect(&result,
               add("收入25元")?.kind == "income" && add("收入25元")?.amount == 25,
               "无交易方的自然收入表达可进入规则")

        let search = AssistantRuleIntentParser.parse("搜索一元店", now: now)?.operations.first
        expect(&result,
               search?.type == "search_transactions" && search?.query == "一元店",
               "搜索关键词不被中文金额改坏")

        let dateCases: [(String, String?)] = [
            ("记一笔2026-10-15午餐25元", "2026-10-15"),
            ("记一笔10月15日午餐25元", "2026-10-15"),
            ("记一笔十月十五日午餐25元", "2026-10-15"),
            ("记一笔2026年十月十五日午餐25元", "2026-10-15"),
            ("记一笔3号午餐25元", "2026-12-03"),
            ("记一笔今天午餐25元", "2026-12-17"),
            ("记一笔昨天午餐25元", "2026-12-16"),
            ("记一笔前天午餐25元", "2026-12-15"),
            ("记一笔大前天午餐25元", "2026-12-14"),
        ]
        for (question, expectedDate) in dateCases {
            expect(&result,
                   add(question)?.date == expectedDate,
                   "显式交易日期解析：\(question)")
        }
        for invalidDate in [
            "记一笔2月30日午餐25元",
            "记一笔2026-02-30午餐25元",
            "记一笔2026-1-5午餐25元",
            "记一笔10月15日午餐25元，10月16日报销25元",
        ] {
            expect(&result,
                   AssistantRuleIntentParser.parse(invalidDate, now: now) == nil,
                   "无效或冲突日期不静默落到今天：\(invalidDate)")
        }
        let battery = add("记一笔5号电池25元")
        expect(&result,
               battery?.date == nil && battery?.merchant == "5号电池",
               "商品型号中的号不被误认为日期")
        let chineseBattery = add("记一笔五号电池25元")
        expect(&result,
               chineseBattery?.date == nil && chineseBattery?.merchant == "五号电池",
               "中文型号中的号不被误认为日期")

        let explicitQuery = AssistantRuleIntentParser.parse("2026-10-15支出多少", now: now)?
            .operations.first
        expect(&result,
               explicitQuery?.type == "query_summary"
                   && explicitQuery?.start == "2026-10-15"
                   && explicitQuery?.end == "2026-10-15",
               "显式 ISO 日期查询不会导致越界")
        let chineseQuery = AssistantRuleIntentParser.parse("10月15日支出多少", now: now)?
            .operations.first
        expect(&result,
               chineseQuery?.type == "query_summary"
                   && chineseQuery?.start == "2026-10-15"
                   && chineseQuery?.end == "2026-10-15",
               "中文月日查询解析一致")
        let lastYearQuery = AssistantRuleIntentParser.parse(
            "去年10月15日支出多少",
            now: now
        )?.operations.first
        expect(&result,
               lastYearQuery?.start == "2025-10-15"
                   && lastYearQuery?.end == "2025-10-15",
               "相对年份与月日组合按去年解析")
        let chineseLastYearQuery = AssistantRuleIntentParser.parse(
            "去年十月十五日支出多少",
            now: now
        )?.operations.first
        expect(&result,
               chineseLastYearQuery?.start == "2025-10-15"
                   && chineseLastYearQuery?.end == "2025-10-15",
               "中文相对年份日期查询保持一致")

        let monthQueries: [(question: String, start: String, end: String)] = [
            ("今年10月支出多少", "2026-10-01", "2026-10-31"),
            ("2026年10月支出多少", "2026-10-01", "2026-10-31"),
            ("10月支出多少", "2026-10-01", "2026-10-31"),
        ]
        for item in monthQueries {
            let operation = AssistantRuleIntentParser.parse(
                item.question,
                now: now
            )?.operations.first
            expect(&result,
                   operation?.type == "query_summary"
                       && operation?.start == item.start
                       && operation?.end == item.end,
                   "仅月份查询覆盖完整自然月：\(item.question)")
        }
        let monthTop = AssistantRuleIntentParser.parse(
            "2026年10月最大的一笔",
            now: now
        )?.operations.first
        expect(&result,
               monthTop?.type == "query_top"
                   && monthTop?.start == "2026-10-01"
                   && monthTop?.end == "2026-10-31"
                   && monthTop?.limit == 1,
               "年月范围的最大一笔进入 Top 1")
        expect(&result,
               AssistantRuleIntentParser.parse(
                   "2026年13月支出多少",
                   now: now
               ) == nil,
               "无效月份不会回退成整年查询")
        let nextMonth = AssistantRuleIntentParser.parse(
            "下个月收入多少",
            now: now
        )?.operations.first
        expect(&result,
               nextMonth?.type == "query_summary"
                   && nextMonth?.period == "next_month"
                   && nextMonth?.kind == "income",
               "下个月收入生成下一自然月周期")

        let nextTwoMonths = AssistantRuleIntentParser.parse(
            "下下个月支出多少",
            now: now
        )?.operations.first
        expect(&result,
               nextTwoMonths?.type == "query_summary"
                   && nextTwoMonths?.start == "2027-02-01"
                   && nextTwoMonths?.end == "2027-02-28",
               "下下个月解析为第二个后续自然月")
        let nextTwoBudget = AssistantRuleIntentParser.parse(
            "设置下下个月预算为3000",
            now: now
        )?.operations.first
        expect(&result,
               nextTwoBudget?.type == "set_budget"
                   && nextTwoBudget?.month == "2027-02"
                   && nextTwoBudget?.total == 3_000,
               "下下个月预算使用正确月份")

        let nextMonthDay = AssistantRuleIntentParser.parse(
            "下个月15日支出多少",
            now: now
        )?.operations.first
        expect(&result,
               nextMonthDay?.start == "2027-01-15"
                   && nextMonthDay?.end == "2027-01-15",
               "下个月具体日期解析正确")
        let thisMonthStart = AssistantRuleIntentParser.parse(
            "本月上旬支出多少",
            now: now
        )?.operations.first
        expect(&result,
               thisMonthStart?.start == "2026-12-01"
                   && thisMonthStart?.end == "2026-12-10",
               "本月上旬范围解析正确")
        let absoluteMonthStart = AssistantRuleIntentParser.parse(
            "12月上旬支出多少",
            now: now
        )?.operations.first
        expect(&result,
               absoluteMonthStart?.start == "2026-12-01"
                   && absoluteMonthStart?.end == "2026-12-10",
               "裸月份上旬按当前年份解析")
        let explicitMonthStart = AssistantRuleIntentParser.parse(
            "2026年12月上旬支出多少",
            now: now
        )?.operations.first
        expect(&result,
               explicitMonthStart?.start == "2026-12-01"
                   && explicitMonthStart?.end == "2026-12-10",
               "显式年份月份上旬解析正确")
        let chineseYearMonthStart = AssistantRuleIntentParser.parse(
            "二〇二五年十二月上旬支出多少",
            now: now
        )?.operations.first
        expect(&result,
               chineseYearMonthStart?.start == "2025-12-01"
                   && chineseYearMonthStart?.end == "2025-12-10",
               "中文年份月份上旬不会被误按当前年份解析")
        let yearBeforeLastStart = AssistantRuleIntentParser.parse(
            "前年十二月上旬支出多少",
            now: now
        )?.operations.first
        expect(&result,
               yearBeforeLastStart?.start == "2024-12-01"
                   && yearBeforeLastStart?.end == "2024-12-10",
               "前年月份上旬按正确年份解析")
        let chineseYearWholeMonth = AssistantRuleIntentParser.parse(
            "二〇二五年十二月支出多少",
            now: now
        )?.operations.first
        expect(&result,
               chineseYearWholeMonth?.start == "2025-12-01"
                   && chineseYearWholeMonth?.end == "2025-12-31",
               "中文年份整月范围解析正确")
        let threeYearsAgoStart = AssistantRuleIntentParser.parse(
            "大前年十二月上旬支出多少",
            now: now
        )?.operations.first
        expect(&result,
               threeYearsAgoStart?.start == "2023-12-01"
                   && threeYearsAgoStart?.end == "2023-12-10",
               "大前年月份上旬按正确年份解析")
        let yearAfterNextStart = AssistantRuleIntentParser.parse(
            "后年十二月上旬支出多少",
            now: now
        )?.operations.first
        expect(&result,
               yearAfterNextStart?.start == "2028-12-01"
                   && yearAfterNextStart?.end == "2028-12-10",
               "后年月份上旬按正确年份解析")
        expect(&result,
               AssistantRuleIntentParser.parse(
                   "今年12月底支出多少",
                   now: now
               ) == nil,
               "显式月份月底不会误查整月")
        expect(&result,
               AssistantRuleIntentParser.parse(
                   "下下个月底支出多少",
                   now: now
               ) == nil,
               "相对月份月底不会误查整月")
        for question in ["本周末支出多少", "上周末收入多少", "下周末支出多少"] {
            expect(&result,
                   AssistantRuleIntentParser.parse(question, now: now) == nil,
                   "模糊周末范围不会静默扩成整周：\(question)")
        }
        let thisMonthWhole = AssistantRuleIntentParser.parse(
            "本月整月支出多少",
            now: now
        )?.operations.first
        expect(&result,
               thisMonthWhole?.start == "2026-12-01"
                   && thisMonthWhole?.end == "2026-12-31",
               "本月整月不会被截到查询日")
        expect(&result,
               AssistantRuleIntentParser.parse(
                   "下个月初支出多少",
                   now: now
               ) == nil,
               "无法精确界定的月初不会误查整月")
        expect(&result,
               AssistantRuleIntentParser.parse(
                   "上上个月怎么省钱",
                   now: now
               ) == nil,
               "带明确月份的省钱问题不会静默分析本月")
        let lastMonthDay = AssistantRuleIntentParser.parse(
            "上个月3号支出多少",
            now: now
        )?.operations.first
        expect(&result,
               lastMonthDay?.start == "2026-11-03"
                   && lastMonthDay?.end == "2026-11-03",
               "带月份的裸日期按指定月份解析")
        expect(&result,
               AssistantRuleIntentParser.parse(
                   "去年3号支出多少",
                   now: now
               ) == nil,
               "仅年份加日号不会静默落到今年当月")

        let accountCases: [(String, String, String?, Double)] = [
            ("记一笔25元微信支付", "微信", nil, 25),
            ("记一笔午餐25元支付宝", "支付宝", "午餐", 25),
            ("记一笔支付宝午餐二十五元", "支付宝", "午餐", 25),
            ("记一笔用银行卡支付晚餐30元", "银行卡", "晚餐", 30),
            ("记一笔午餐微信支付25元", "微信", "午餐", 25),
        ]
        for item in accountCases {
            let operation = add(item.0)
            expect(&result,
                   operation?.account == item.1
                       && operation?.merchant == item.2
                       && operation?.amount == item.3,
                   "账户表达回填并剥离交易方：\(item.0)")
        }
        let customAccount = AssistantRuleIntentParser.parse(
            "记一笔用招行付款午餐25元",
            now: now,
            accounts: [
                Account(
                    id: "acc_cmb",
                    name: "招行储蓄卡",
                    icon: "creditcard",
                    initialBalanceCents: 0
                ),
            ]
        )?.operations.first
        expect(&result,
               customAccount?.account == "招行储蓄卡"
                   && customAccount?.merchant == "午餐",
               "唯一账户简写可按目录回填真实账户")
        for question in [
            "记一笔从招行付款午餐25元",
            "记一笔招行卡支付午餐25元",
        ] {
            let operation = AssistantRuleIntentParser.parse(
                question,
                now: now,
                accounts: [
                    Account(
                        id: "acc_cmb",
                        name: "招行储蓄卡",
                        icon: "creditcard",
                        initialBalanceCents: 0
                    ),
                ]
            )?.operations.first
            expect(&result,
                   operation?.account == "招行储蓄卡"
                       && operation?.merchant == "午餐",
                   "常见账户句式回填并剥离账户：\(question)")
        }

        if case .notFound = LedgerEntityResolver.matchAccount(
            "支付宝花呗",
            accounts: Account.defaults
        ) {
            expect(&result, true, "未知付款子账户不反向绑定到上级账户")
        } else {
            fail(&result, "未知付款子账户不反向绑定到上级账户")
        }
        if case .notFound = LedgerEntityResolver.matchAccount(
            "支",
            accounts: Account.defaults
        ) {
            expect(&result, true, "单字残缺账户不会误匹配")
        } else {
            fail(&result, "单字残缺账户不会误匹配")
        }
        if case .resolved(let resolved) = LedgerEntityResolver.matchAccount(
            "微信支付",
            accounts: Account.defaults
        ) {
            expect(&result, resolved.name == "微信",
                   "截图付款方式『微信支付』可回填默认微信账户")
        } else {
            fail(&result, "截图付款方式『微信支付』应可回填默认微信账户")
        }
        if case .notFound = LedgerEntityResolver.matchAccount(
            "支付宝花呗支付",
            accounts: Account.defaults
        ) {
            expect(&result, true, "带支付后缀的具体子账户仍不会误绑到上级账户")
        } else {
            fail(&result, "带支付后缀的具体子账户不应误绑到上级账户")
        }
        if case .resolved(let resolved) = LedgerEntityResolver.matchAccount(
            "招行",
            accounts: [
                Account(
                    id: "acc_cmb",
                    name: "招行储蓄卡",
                    icon: "creditcard",
                    initialBalanceCents: 0
                ),
            ]
        ) {
            expect(&result,
                   resolved.name == "招行储蓄卡",
                   "目录内唯一简写仍可解析")
        } else {
            fail(&result, "目录内唯一简写仍可解析")
        }
        if case .resolved(let resolved) = LedgerEntityResolver.matchAccount(
            "招行卡",
            accounts: [
                Account(
                    id: "acc_cmb",
                    name: "招行储蓄卡",
                    icon: "creditcard",
                    initialBalanceCents: 0
                ),
            ]
        ) {
            expect(&result,
                   resolved.name == "招行储蓄卡",
                   "卡后缀简写可按唯一账户回填")
        } else {
            fail(&result, "卡后缀简写可按唯一账户回填")
        }
        if case .notFound = LedgerEntityResolver.matchAccount(
            "招行信用卡",
            accounts: [
                Account(
                    id: "acc_cmb",
                    name: "招行储蓄卡",
                    icon: "creditcard",
                    initialBalanceCents: 0
                ),
            ]
        ) {
            expect(&result, true, "具体卡种不会跨类型绑定账户")
        } else {
            fail(&result, "具体卡种不会跨类型绑定账户")
        }

        expect(&result,
               AssistantRuleIntentParser.parse("记一笔25点五元", now: now) == nil,
               "阿拉伯小数加点的歧义金额不进入新增")
    }

    private static func checkFollowUps(_ result: inout Result, now: Date) {
        let categories = Category.defaults
        let source = AssistantOperationDTO(
            type: "query_summary",
            start: "2026-12-01",
            end: "2026-12-17",
            kind: "expense"
        )
        let context = AssistantQueryContext(
            operationType: "query_summary",
            kind: "expense",
            limit: 5,
            start: "2026-12-01",
            end: "2026-12-17",
            month: nil,
            sourceOperation: source
        )

        let income = AssistantFollowUpIntentParser.parse(
            "那收入多少呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               income?.type == "query_summary" && income?.kind == "income",
               "收入追问继承时间并切换类型")

        let categoryBreakdown = AssistantFollowUpIntentParser.parse(
            "钱去哪了",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               categoryBreakdown?.type == "query_categories"
                   && categoryBreakdown?.kind == "expense",
               "钱去哪了切换为分类统计")

        let spendDetail = AssistantFollowUpIntentParser.parse(
            "这笔钱用来干嘛了",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               spendDetail?.type == "query_transactions"
                   && spendDetail?.kind == "expense"
                   && spendDetail?.start == "2026-12-01"
                   && spendDetail?.end == "2026-12-17"
                   && spendDetail?.sort == "date_desc"
                   && spendDetail?.limit == 5,
               "“这笔钱用来干嘛了”转为继承时间与类型的逐笔明细")

        let boughtDetail = AssistantFollowUpIntentParser.parse(
            "具体买了什么",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               boughtDetail?.type == "query_transactions"
                   && boughtDetail?.kind == "expense"
                   && boughtDetail?.start == "2026-12-01"
                   && boughtDetail?.end == "2026-12-17",
               "“具体买了什么”转为同一时间范围的支出明细")

        let categoryDetail = AssistantFollowUpIntentParser.parse(
            "餐饮明细",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               categoryDetail?.type == "query_transactions"
                   && categoryDetail?.kind == "expense"
                   && categoryDetail?.category == "餐饮"
                   && categoryDetail?.start == "2026-12-01"
                   && categoryDetail?.end == "2026-12-17",
               "分类明细保留分类筛选并列出逐笔交易")

        let detailWithNewRange = AssistantFollowUpIntentParser.parse(
            "上个月买了什么",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               detailWithNewRange?.type == "query_transactions"
                   && detailWithNewRange?.start == "2026-11-01"
                   && detailWithNewRange?.end == "2026-11-30",
               "明细追问可同时切换时间范围")

        let detailCategoryBreakdown = AssistantFollowUpIntentParser.parse(
            "这笔钱花在哪些分类",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               detailCategoryBreakdown?.type == "query_categories",
               "分类分布问题仍走分类统计而非明细")

        let unrelatedDefinition = AssistantFollowUpIntentParser.parse(
            "那复利是什么呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               unrelatedDefinition == nil,
               "定义类问题不会被当作账本明细追问")

        let foodMonth = AssistantFollowUpIntentParser.parse(
            "那上个月餐饮多少钱呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               foodMonth?.type == "query_categories"
                   && foodMonth?.category == "餐饮"
                   && foodMonth?.start == "2026-11-01"
                   && foodMonth?.end == "2026-11-30",
               "槽位追问同时继承分类并切换月份")

        let top = AssistantFollowUpIntentParser.parse(
            "那2026-01大额前三个呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               top?.type == "query_top"
                   && top?.start == "2026-01-01"
                   && top?.end == "2026-01-31"
                   && top?.limit == 3,
               "年份不会被误当成 TopN，中文数量可继承")

        let arabicTop = AssistantFollowUpIntentParser.parse(
            "那2026-01大额前3个呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               arabicTop?.type == "query_top"
                   && arabicTop?.start == "2026-01-01"
                   && arabicTop?.end == "2026-01-31"
                   && arabicTop?.limit == 3,
               "阿拉伯数字 TopN 与中文 TopN 等价")

        let topSource = AssistantOperationDTO(
            type: "query_top",
            start: "2026-12-01",
            end: "2026-12-17",
            kind: "expense",
            limit: 5,
            category: "餐饮",
            account: "微信",
            merchant: "星巴克"
        )
        let topContext = AssistantQueryContext(
            operationType: "query_top",
            kind: "expense",
            limit: 5,
            start: "2026-12-01",
            end: "2026-12-17",
            month: nil,
            sourceOperation: topSource
        )
        let limitedTop = AssistantFollowUpIntentParser.parse(
            "那前3笔呢",
            context: topContext,
            categories: categories,
            accounts: Account.defaults,
            now: now
        )?.operations.first
        expect(&result,
               limitedTop?.type == "query_top"
                   && limitedTop?.limit == 3
                   && limitedTop?.category == "餐饮"
                   && limitedTop?.account == "微信"
                   && limitedTop?.merchant == "星巴克",
               "TopN 只改数量时保留原筛选条件")

        let chineseLimitedTop = AssistantFollowUpIntentParser.parse(
            "那前三个呢",
            context: topContext,
            categories: categories,
            accounts: Account.defaults,
            now: now
        )?.operations.first
        expect(&result,
               chineseLimitedTop?.type == "query_top"
                   && chineseLimitedTop?.limit == 3,
               "TopN 中文数量追问可直接执行")

        let exactDateFollowUp = AssistantFollowUpIntentParser.parse(
            "那10月15日呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               exactDateFollowUp?.type == "query_summary"
                   && exactDateFollowUp?.start == "2026-10-15"
                   && exactDateFollowUp?.end == "2026-10-15",
               "完整月日追问从旧上下文中切换日期")
        expect(&result,
               AssistantFollowUpIntentParser.parse(
                   "那午餐二十五元呢",
                   context: context,
                   categories: categories,
                   now: now
               ) == nil,
               "中文金额记账不被旧查询上下文劫持")

        expect(&result,
               AssistantFollowUpIntentParser.parse(
                   "今天天气",
                   context: context,
                   categories: categories,
                   now: now
               ) == nil,
               "带日期的普通短句不被旧账本上下文劫持")
        expect(&result,
               AssistantFollowUpIntentParser.parse(
                   "那复利是什么呢",
                   context: context,
                   categories: categories,
                   now: now
               ) == nil,
               "定义问题不复用旧账本上下文")

        let filteredTransactions = AssistantOperationDTO(
            type: "query_transactions",
            start: "2026-12-01",
            end: "2026-12-17",
            kind: "expense",
            limit: 20,
            query: "咖啡",
            tag: "早餐",
            minAmount: 10,
            maxAmount: 100,
            category: "餐饮",
            account: "微信",
            merchant: "星巴克"
        )
        let transactionContext = AssistantQueryContext(
            operationType: "query_transactions",
            kind: "expense",
            limit: 20,
            start: "2026-12-01",
            end: "2026-12-17",
            month: nil,
            sourceOperation: filteredTransactions
        )
        let filteredCategories = AssistantFollowUpIntentParser.parse(
            "那分类呢",
            context: transactionContext,
            categories: categories,
            accounts: Account.defaults,
            now: now
        )?.operations.first
        expect(&result,
               filteredCategories?.type == "query_categories"
                   && filteredCategories?.category == "餐饮"
                   && filteredCategories?.account == "微信"
                   && filteredCategories?.tag == "早餐"
                   && filteredCategories?.query == "咖啡"
                   && filteredCategories?.merchant == "星巴克"
                   && filteredCategories?.minAmount == 10
                   && filteredCategories?.maxAmount == 100,
               "交易筛选后切分类保留全部过滤条件")

        let trendSource = AssistantOperationDTO(
            type: "query_monthly_trend",
            start: "2026-10-01",
            end: "2026-12-17",
            kind: "expense",
            limit: 3
        )
        let trendContext = AssistantQueryContext(
            operationType: "query_monthly_trend",
            kind: "expense",
            limit: 3,
            start: "2026-10-01",
            end: "2026-12-17",
            month: nil,
            sourceOperation: trendSource
        )
        let trendCategories = AssistantFollowUpIntentParser.parse(
            "那分类呢",
            context: trendContext,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               trendCategories?.type == "query_categories"
                   && trendCategories?.start == "2026-10-01"
                   && trendCategories?.end == "2026-12-17",
               "趋势后切分类保留原时间范围")

        let bothTrends = AssistantFollowUpIntentParser.parse(
            "那收支呢",
            context: trendContext,
            categories: categories,
            now: now
        )?.operations
        expect(&result,
               bothTrends?.count == 2
                   && Set(bothTrends?.compactMap(\.kind) ?? []) == Set(["expense", "income"]),
               "趋势上下文追问收支生成两条趋势")

        let nextMonthIncome = AssistantFollowUpIntentParser.parse(
            "那下个月收入多少呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               nextMonthIncome?.type == "query_summary"
                   && nextMonthIncome?.kind == "income"
                   && nextMonthIncome?.start == "2027-01-01"
                   && nextMonthIncome?.end == "2027-01-31",
               "下个月收入追问切换到下一整月")

        let nextMonthFood = AssistantFollowUpIntentParser.parse(
            "那下个月餐饮呢",
            context: context,
            categories: categories,
            accounts: Account.defaults,
            now: now
        )?.operations.first
        expect(&result,
               nextMonthFood?.type == "query_categories"
                   && nextMonthFood?.category == "餐饮"
                   && nextMonthFood?.start == "2027-01-01"
                   && nextMonthFood?.end == "2027-01-31",
               "下个月分类追问使用完整自然月")

        let nextTwoMonths = AssistantFollowUpIntentParser.parse(
            "那下下个月呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               nextTwoMonths?.type == "query_summary"
                   && nextTwoMonths?.start == "2027-02-01"
                   && nextTwoMonths?.end == "2027-02-28",
               "下下个月追问使用第二个后续自然月")

        let twoItemTop = AssistantFollowUpIntentParser.parse(
            "那前两笔呢",
            context: topContext,
            categories: categories,
            accounts: Account.defaults,
            now: now
        )?.operations.first
        expect(&result,
               twoItemTop?.type == "query_top" && twoItemTop?.limit == 2,
               "TopN 追问支持中文两")

        let invalidZeroTop = AssistantFollowUpIntentParser.parse(
            "那前0笔呢",
            context: topContext,
            categories: categories,
            accounts: Account.defaults,
            now: now
        )?.operations.first
        expect(&result,
               invalidZeroTop?.type == "reply"
                   && invalidZeroTop?.text?.contains("1 到 10") == true,
               "越界 TopN 返回澄清而非静默改写数量")

        let invalidLargeTop = AssistantFollowUpIntentParser.parse(
            "那前99笔呢",
            context: topContext,
            categories: categories,
            accounts: Account.defaults,
            now: now
        )?.operations.first
        expect(&result,
               invalidLargeTop?.type == "reply",
               "过大 TopN 不静默截断")

        let recentMonths = AssistantFollowUpIntentParser.parse(
            "那最近三个月呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               recentMonths?.type == "query_summary"
                   && recentMonths?.start == "2026-10-01"
                   && recentMonths?.end == "2026-12-17",
               "最近三个月追问进入三个月汇总")

        let october = AssistantFollowUpIntentParser.parse(
            "那2026年10月呢",
            context: context,
            categories: categories,
            now: now
        )?.operations.first
        expect(&result,
               october?.type == "query_summary"
                   && october?.start == "2026-10-01"
                   && october?.end == "2026-10-31",
               "年份月份追问切换到完整自然月")

        let octoberTop = AssistantFollowUpIntentParser.parse(
            "那2026年10月前3笔呢",
            context: topContext,
            categories: categories,
            accounts: Account.defaults,
            now: now
        )?.operations.first
        expect(&result,
               octoberTop?.type == "query_top"
                   && octoberTop?.start == "2026-10-01"
                   && octoberTop?.end == "2026-10-31"
                   && octoberTop?.limit == 3
                   && octoberTop?.category == "餐饮",
               "月份 TopN 追问同时切换时间并保留筛选")

        let exactDateTop = AssistantFollowUpIntentParser.parse(
            "那10月15日最大的一笔呢",
            context: topContext,
            categories: categories,
            accounts: Account.defaults,
            now: now
        )?.operations.first
        expect(&result,
               exactDateTop?.type == "query_top"
                   && exactDateTop?.start == "2026-10-15"
                   && exactDateTop?.end == "2026-10-15"
                   && exactDateTop?.limit == 1
                   && exactDateTop?.account == "微信",
               "精确日期最大一笔追问保留原筛选")

        let followUpAccounts = [
            Account(
                id: "acc_cmb",
                name: "招行储蓄卡",
                icon: "creditcard",
                initialBalanceCents: 0
            ),
            Account(
                id: "acc_wxpay",
                name: "微信支付",
                icon: "b.circle",
                initialBalanceCents: 0
            ),
        ]
        let accountFollowUp = AssistantFollowUpIntentParser.parse(
            "那招行呢",
            context: context,
            categories: categories,
            accounts: followUpAccounts,
            now: now
        )?.operations.first
        expect(&result,
               accountFollowUp?.type == "query_transactions"
                   && accountFollowUp?.account == "招行储蓄卡"
                   && accountFollowUp?.start == "2026-12-01"
                   && accountFollowUp?.end == "2026-12-17",
               "账户简称追问解析到唯一账户并保留时间范围")

        let nextMonthAccount = AssistantFollowUpIntentParser.parse(
            "那下个月微信呢",
            context: context,
            categories: categories,
            accounts: followUpAccounts,
            now: now
        )?.operations.first
        expect(&result,
               nextMonthAccount?.type == "query_transactions"
                   && nextMonthAccount?.account == "微信支付"
                   && nextMonthAccount?.start == "2027-01-01"
                   && nextMonthAccount?.end == "2027-01-31",
               "账户别名追问可同时切换月份")

        let topAccountFollowUp = AssistantFollowUpIntentParser.parse(
            "那微信呢",
            context: topContext,
            categories: categories,
            accounts: followUpAccounts,
            now: now
        )?.operations.first
        expect(&result,
               topAccountFollowUp?.type == "query_transactions"
                   && topAccountFollowUp?.account == "微信支付"
                   && topAccountFollowUp?.sort == "amount_desc"
                   && topAccountFollowUp?.limit == 5,
               "Top 上下文按账户追问转为受控大额筛选")

        let ambiguousAccounts = [
            Account(
                id: "acc_cmb_credit",
                name: "招行信用卡",
                icon: "creditcard",
                initialBalanceCents: 0
            ),
            Account(
                id: "acc_cmb_saving",
                name: "招行储蓄卡",
                icon: "creditcard",
                initialBalanceCents: 0
            ),
        ]
        expect(&result,
               AssistantFollowUpIntentParser.parse(
                   "那招行呢",
                   context: context,
                   categories: categories,
                   accounts: ambiguousAccounts,
                   now: now
               ) == nil,
               "账户简称歧义时不会任选第一个")
    }

    private static func checkContextInheritanceAndGrammar(_ result: inout Result, now: Date) {
        let source = AssistantOperationDTO(
            type: "query_summary",
            start: "2026-12-01",
            end: "2026-12-17",
            kind: "expense",
            limit: 5,
            category: "餐饮"
        )
        let context = AssistantQueryContext(
            operationType: "query_summary",
            kind: "expense",
            limit: 5,
            start: "2026-12-01",
            end: "2026-12-17",
            month: nil,
            sourceOperation: source
        )

        // 1. Prompt 注入上一轮结构化查询条件与继承规则
        let prompt = AssistantPromptBuilder.build(
            question: "这笔钱用来干嘛了",
            categories: Category.defaults,
            accounts: Account.defaults,
            history: [
                AssistantConversationTurn(role: .user, text: "我昨天花了多少钱"),
                AssistantConversationTurn(role: .assistant, text: "2026-12-17：支出 ¥20.30。"),
            ],
            queryContext: context,
            now: now
        )
        expect(&result,
               prompt.contains("上一轮查询条件")
                   && prompt.contains("\"operationType\":\"query_summary\"")
                   && prompt.contains("\"start\":\"2026-12-01\"")
                   && prompt.contains("\"kind\":\"expense\"")
                   && prompt.contains("inherit")
                   && prompt.count <= AssistantPromptBuilder.maxPromptCharacters,
               "模型 Prompt 注入上一轮查询状态与增量继承规则")

        let noContextPrompt = AssistantPromptBuilder.build(
            question: "昨天午餐 25 元",
            categories: Category.defaults,
            accounts: Account.defaults,
            now: now
        )
        expect(&result,
               !noContextPrompt.contains("上一轮查询条件（JSON"),
               "没有上一轮查询时不注入状态段")

        let longSource = AssistantOperationDTO(
            type: "query_transactions",
            start: "2026-12-01",
            end: "2026-12-17",
            kind: "expense",
            limit: 20,
            query: String(repeating: "商", count: 400),
            tag: String(repeating: "标", count: 200),
            sort: "date_desc",
            category: "餐饮",
            account: "微信",
            merchant: "星巴克"
        )
        let longContext = AssistantQueryContext(
            operationType: "query_transactions",
            kind: "expense",
            limit: 20,
            start: "2026-12-01",
            end: "2026-12-17",
            month: nil,
            sourceOperation: longSource
        )
        let bounded = AssistantPromptBuilder.build(
            question: "这笔钱用来干嘛了",
            categories: Category.defaults,
            accounts: Account.defaults,
            history: [
                AssistantConversationTurn(role: .user, text: String(repeating: "历", count: 500)),
                AssistantConversationTurn(role: .assistant, text: String(repeating: "答", count: 500)),
            ],
            queryContext: longContext,
            now: now
        )
        expect(&result,
               bounded.count <= AssistantPromptBuilder.maxPromptCharacters
                   && bounded.contains("这笔钱用来干嘛了")
                   && bounded.contains("上一轮查询条件"),
               "超长上下文/历史仍在上限内且保留当前问题")

        // 2. inherit 增量协议解析
        func decodeEnvelope(_ json: String) -> AssistantIntentEnvelope {
            guard let data = json.data(using: .utf8),
                  let envelope = try? JSONDecoder().decode(AssistantIntentEnvelope.self, from: data) else {
                return AssistantIntentEnvelope(operations: [])
            }
            return envelope
        }
        let inheritOnly = AssistantIntentContextResolver.resolve(
            decodeEnvelope(#"{"operations":[{"type":"query_transactions","inherit":true}]}"#),
            context: context
        ).operations.first
        expect(&result,
               inheritOnly?.type == "query_transactions"
                   && inheritOnly?.start == "2026-12-01"
                   && inheritOnly?.end == "2026-12-17"
                   && inheritOnly?.kind == "expense"
                   && inheritOnly?.limit == 5
                   && inheritOnly?.category == "餐饮"
                   && inheritOnly?.inherit == nil,
               "inherit:true 继承上一轮时间/类型/数量/分类")

        let inheritOverride = AssistantIntentContextResolver.resolve(
            decodeEnvelope(#"{"operations":[{"type":"query_transactions","inherit":true,"start":"2026-11-01","end":"2026-11-30","kind":"income"}]}"#),
            context: context
        ).operations.first
        expect(&result,
               inheritOverride?.start == "2026-11-01"
                   && inheritOverride?.end == "2026-11-30"
                   && inheritOverride?.kind == "income"
                   && inheritOverride?.category == nil
                   && inheritOverride?.limit == 5,
               "inherit 增量只覆盖变化字段，切换收支类型时清掉旧分类")

        let noInherit = AssistantIntentContextResolver.resolve(
            decodeEnvelope(#"{"operations":[{"type":"query_summary","start":"2026-10-01","end":"2026-10-31","kind":"expense"}]}"#),
            context: context
        ).operations.first
        expect(&result,
               noInherit?.start == "2026-10-01" && noInherit?.category == nil,
               "未标记 inherit 的操作不继承上一轮条件")

        let writeInherit = AssistantIntentContextResolver.resolve(
            decodeEnvelope(#"{"operations":[{"type":"add_transaction","inherit":true,"kind":"expense","amount":25}]}"#),
            context: context
        ).operations.first
        expect(&result,
               writeInherit?.inherit == nil && writeInherit?.start == nil,
               "写操作永不继承上一轮查询条件")

        // 3. 纯指代追问与失败退路
        let pureReference = AssistantFollowUpIntentParser.parse(
            "这笔钱呢",
            context: context,
            categories: Category.defaults,
            now: now
        )?.operations.first
        expect(&result,
               pureReference?.type == "query_transactions"
                   && pureReference?.start == "2026-12-01"
                   && pureReference?.end == "2026-12-17"
                   && pureReference?.kind == "expense"
                   && pureReference?.category == "餐饮",
               "纯指代追问继承上一轮条件并展开为明细")

        let fallback = AssistantFollowUpIntentParser.failedModelFallback(
            question: "这笔钱用来干嘛了",
            context: context
        )?.operations.first
        expect(&result,
               fallback?.type == "query_transactions"
                   && fallback?.start == "2026-12-01"
                   && fallback?.end == "2026-12-17"
                   && fallback?.kind == "expense",
               "模型解析失败时按上一轮条件退回明细查询")
        expect(&result,
               AssistantFollowUpIntentParser.failedModelFallback(
                   question: "帮我设置下个月预算",
                   context: context
               ) == nil,
               "非指代问题不会误用上一轮明细退路")

        // 4. GBNF 语法自洽性：引用到的规则都有定义
        let grammar = AssistantIntentGrammar.envelope
        let ruleLines = grammar.split(separator: "\n")
            .map(String.init)
            .filter { $0.contains("::=") }
        var definedRules = Set<String>()
        for line in ruleLines {
            let name = line.components(separatedBy: "::=").first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            if !name.isEmpty { definedRules.insert(name) }
        }
        var undefinedRules: [String] = []
        for line in ruleLines {
            var body = line.components(separatedBy: "::=").dropFirst().joined(separator: "::=")
            // 先移除字符类，再移除字符串字面量，剩下的标识符都是规则引用。
            body = body.replacingOccurrences(
                of: #"\[(?:\\.|[^\]\\])*\]"#,
                with: " ",
                options: .regularExpression
            )
            body = body.replacingOccurrences(
                of: #"\"(?:\\.|[^\"\\])*\""#,
                with: " ",
                options: .regularExpression
            )
            let tokens = body.components(separatedBy: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_").inverted)
                .filter { !$0.isEmpty && $0.first?.isLetter == true }
            for token in tokens where !definedRules.contains(token) && !undefinedRules.contains(token) {
                undefinedRules.append(token)
            }
        }
        expect(&result,
               grammar.hasPrefix("root ::= ")
                   && definedRules.contains("root")
                   && definedRules.contains("operations")
                   && definedRules.contains("operationType")
                   && definedRules.contains("inheritMember")
                   && undefinedRules.isEmpty,
               "GBNF 语法含 operations/type 约束且所有引用规则已定义（未定义：\(undefinedRules)）")
    }

    private static func checkSynthesisEnrichmentAndGuard(_ result: inout Result, now: Date) {
        // 1. 新问题“12月花钱主要用来干嘛了”应确定性走分类统计，而不是只证明细交由模型算术
        let categoryIntent = AssistantRuleIntentParser.parse(
            "12月花钱主要用来干嘛了",
            now: now,
            categories: Category.defaults,
            accounts: Account.defaults
        )?.operations.first
        expect(&result,
               categoryIntent?.type == "query_categories"
                   && categoryIntent?.kind == "expense"
                   && categoryIntent?.start == "2026-12-01"
                   && categoryIntent?.end == "2026-12-31",
               "“12月花钱主要用来干嘛了”确定性解析为 12 月支出分类统计")

        // 2. 综合分析前的事实补全
        let detailOnly = AssistantOperationDTO(
            type: "query_transactions",
            start: "2026-12-01",
            end: "2026-12-31",
            kind: "expense",
            limit: 20
        )
        let enriched = AssistantSynthesisEnricher.enrich(
            [detailOnly],
            question: "12月花钱主要用来干嘛了",
            thinking: false
        )
        let summaryOp = enriched.first { $0.type == "query_summary" }
        let categoriesOp = enriched.first { $0.type == "query_categories" }
        expect(&result,
               enriched.count == 3
                   && enriched.last?.type == "query_transactions"
                   && summaryOp?.start == "2026-12-01"
                   && summaryOp?.end == "2026-12-31"
                   && summaryOp?.kind == "expense"
                   && categoriesOp?.start == "2026-12-01"
                   && categoriesOp?.end == "2026-12-31"
                   && categoriesOp?.kind == "expense"
                   && categoriesOp?.limit == 10,
               "仅明细查询的综合分析自动补全同口径汇总与分类统计")

        let alreadyAggregated = [
            AssistantOperationDTO(type: "query_summary", period: "this_month", kind: "expense"),
            AssistantOperationDTO(type: "query_categories", period: "this_month", kind: "expense", limit: 10),
        ]
        expect(&result,
               AssistantSynthesisEnricher.enrich(
                   alreadyAggregated,
                   question: "这个月主要花在哪",
                   thinking: false
               ).count == 2,
               "已有汇总与分类统计时不重复补全")

        let writeOperation = AssistantOperationDTO(type: "add_transaction", kind: "expense", amount: 25)
        expect(&result,
               AssistantSynthesisEnricher.enrich(
                   [writeOperation],
                   question: "昨天午餐 25 元",
                   thinking: false
               ).count == 1,
               "写操作不触发事实补全")

        // 3. 综合回答事实一致性守卫
        let factsJSON = """
        [{"operationType":"query_summary","facts":{"kind":"expense","expenseCents":45890,"expenseCount":8,"incomeCents":0,"incomeCount":0}},
         {"operationType":"query_categories","facts":{"kind":"expense","totalCents":45890,"matchingCount":8,"rows":[
           {"category":"购物","amountCents":25900,"sharePercent":56.4,"count":1},
           {"category":"餐饮","amountCents":15590,"sharePercent":34.0,"count":6},
           {"category":"娱乐","amountCents":3200,"sharePercent":7.0,"count":1},
           {"category":"交通","amountCents":1200,"sharePercent":2.6,"count":1}
         ]}}]
        """
        let goodAnswer = """
        2026 年 12 月共 8 笔支出，合计 458.90 元。其中购物 259.00 元（占比 56.4%），餐饮 155.90 元（占比 34.0%，共 6 笔），娱乐 32.00 元（占比 7.0%），交通 12.00 元（占比 2.6%）。
        """
        expect(&result,
               AssistantAnswerConsistencyGuard.check(answer: goodAnswer, factsJSON: factsJSON) == nil,
               "与事实一致的金额/占比/笔数通过一致性守卫")

        let badShare = """
        2026 年 12 月，合计支出 498.20 元。其中，餐饮支出占比最高，为 100.00%；娱乐支出占比次之，为 6.41%。
        """
        expect(&result,
               AssistantAnswerConsistencyGuard.check(answer: badShare, factsJSON: factsJSON) != nil,
               "截图中的 100% 占比与错误合计被一致性守卫拦截")

        let badCount = "2026 年 12 月共 9 笔支出，合计 458.90 元，餐饮 155.90 元（占比 34.0%）。"
        expect(&result,
               AssistantAnswerConsistencyGuard.check(answer: badCount, factsJSON: factsJSON) != nil,
               "汇总笔数与事实不符时被一致性守卫拦截")

        let badPercentOnly = "餐饮占比 100.0%，购物占比 56.4%。"
        expect(&result,
               AssistantAnswerConsistencyGuard.check(answer: badPercentOnly, factsJSON: factsJSON) != nil,
               "事实之外的自算百分比被拦截")

        let summaryOnlyFacts = """
        [{"operationType":"query_summary","facts":{"kind":"expense","expenseCents":45890,"expenseCount":8}}]
        """
        expect(&result,
               AssistantAnswerConsistencyGuard.check(
                   answer: "本月支出 458.90 元，共 8 笔，比上月增长约 20%。",
                   factsJSON: summaryOnlyFacts
               ) == nil,
               "事实未提供占比时不误拦模型给出的近似增长率")
    }

    private static func checkToolCatalogAndAgentProtocol(_ result: inout Result, now: Date) {
        func parseCalls(_ raw: String) -> [AssistantOperationDTO]? {
            switch AssistantToolResponseParser.parse(raw) {
            case .success(.calls(let operations)): return operations
            default: return nil
            }
        }
        func parseReply(_ raw: String) -> String? {
            switch AssistantToolResponseParser.parse(raw) {
            case .success(.reply(let text)): return text
            default: return nil
            }
        }
        func undefinedGrammarRules(_ grammar: String) -> [String] {
            let ruleLines = grammar.split(separator: "\n")
                .map(String.init)
                .filter { $0.contains("::=") }
            var defined = Set<String>()
            for line in ruleLines {
                let name = line.components(separatedBy: "::=").first?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                if !name.isEmpty { defined.insert(name) }
            }
            var undefined: [String] = []
            for line in ruleLines {
                var body = line.components(separatedBy: "::=").dropFirst().joined(separator: "::=")
                body = body.replacingOccurrences(
                    of: #"\[(?:\\.|[^\]\\])*\]"#,
                    with: " ",
                    options: .regularExpression
                )
                body = body.replacingOccurrences(
                    of: #"\"(?:\\.|[^\"\\])*\""#,
                    with: " ",
                    options: .regularExpression
                )
                let tokens = body
                    .components(separatedBy: CharacterSet(
                        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
                    ).inverted)
                    .filter { !$0.isEmpty && $0.first?.isLetter == true }
                for token in tokens where !defined.contains(token) && !undefined.contains(token) {
                    undefined.append(token)
                }
            }
            return undefined
        }

        // 1. 工具契约目录：覆盖全部操作、读写分离、按问题裁剪
        let expectedNames: Set<String> = [
            "query_summary", "query_categories", "query_top", "query_transactions",
            "query_monthly_trend", "search_transactions", "list_recent",
            "list_categories", "list_accounts", "query_budget",
            "add_transaction", "update_transaction", "delete_transaction", "set_budget", "reply",
        ]
        expect(&result,
               Set(AssistantToolCatalog.all.map(\.name)) == expectedNames
                   && AssistantToolCatalog.readTools.count == 10
                   && AssistantToolCatalog.writeTools.count == 4
                   && AssistantToolCatalog.replyTool.kind == .reply,
               "工具目录类型化覆盖全部 15 个操作且读写分离")
        let readSelection = AssistantToolCatalog.selection(for: "上个月餐饮支出多少")
        expect(&result,
               readSelection.contains { $0.name == "query_categories" }
                   && readSelection.contains { $0.name == "reply" }
                   && !readSelection.contains { $0.name == "add_transaction" },
               "纯查询问题只装载只读工具与 reply")
        let writeSelection = AssistantToolCatalog.selection(for: "昨天午餐 25 元")
        let explicitWriteSelection = AssistantToolCatalog.selection(for: "帮我删除刚才那笔交易")
        let budgetWriteSelection = AssistantToolCatalog.selection(for: "帮我设置下个月预算")
        let budgetReadSelection = AssistantToolCatalog.selection(for: "这个月预算还剩多少")
        expect(&result,
               writeSelection.contains { $0.name == "add_transaction" }
                   && explicitWriteSelection.contains { $0.name == "delete_transaction" }
                   && budgetWriteSelection.contains { $0.name == "set_budget" }
                   && !budgetReadSelection.contains { $0.name == "set_budget" },
               "记账语句与显式写操作按需装载写工具，纯预算查询保持只读")

        // 2. 工具 Prompt 由目录生成并保持状态注入/长度上限
        let source = AssistantOperationDTO(
            type: "query_transactions",
            start: "2026-12-01",
            end: "2026-12-17",
            kind: "expense",
            category: "餐饮"
        )
        let context = AssistantQueryContext(
            operationType: "query_transactions",
            kind: "expense",
            limit: 12,
            start: "2026-12-01",
            end: "2026-12-17",
            month: nil,
            sourceOperation: source
        )
        let prompt = AssistantToolPromptBuilder.build(
            question: "这笔钱用来干嘛了",
            currentBookName: "日常账本",
            categories: Category.defaults,
            accounts: Account.defaults,
            history: [
                AssistantConversationTurn(role: .user, text: "我昨天花了多少钱"),
                AssistantConversationTurn(role: .assistant, text: "2026-12-17：支出 ¥20.30。"),
            ],
            queryContext: context,
            tools: readSelection,
            now: now
        )
        expect(&result,
               prompt.contains("{\"tool_calls\"")
                   && prompt.contains("query_transactions(")
                   && prompt.contains("这笔钱用来干嘛了")
                   && prompt.contains("\"operationType\":\"query_transactions\"")
                   && prompt.contains("inherit")
                   && prompt.contains("next_month")
                   && prompt.contains("下下个月")
                   && prompt.count <= AssistantToolPromptBuilder.maxPromptCharacters,
               "工具 Prompt 由目录生成并注入状态与日期目录")
        expect(&result,
               !prompt.contains("- add_transaction("),
               "只读问题的工具 Prompt 不暴露写工具")

        let writePrompt = AssistantToolPromptBuilder.build(
            question: "昨天午餐 25 元",
            tools: writeSelection,
            now: now
        )
        expect(&result,
               !writePrompt.contains("上一轮查询条件（JSON")
                   && writePrompt.contains("- add_transaction("),
               "无上一轮状态时不注入状态段，记账语句装载 add_transaction")

        let longHistory = [
            AssistantConversationTurn(role: .user, text: String(repeating: "历", count: 500)),
            AssistantConversationTurn(role: .assistant, text: String(repeating: "答", count: 500)),
        ]
        let longSource = AssistantOperationDTO(
            type: "query_transactions",
            start: "2026-12-01",
            end: "2026-12-17",
            kind: "expense",
            limit: 20,
            query: String(repeating: "商", count: 400),
            tag: String(repeating: "标", count: 200),
            sort: "date_desc",
            category: "餐饮",
            account: "微信",
            merchant: "星巴克"
        )
        let longContext = AssistantQueryContext(
            operationType: "query_transactions",
            kind: "expense",
            limit: 20,
            start: "2026-12-01",
            end: "2026-12-17",
            month: nil,
            sourceOperation: longSource
        )
        let boundedPrompt = AssistantToolPromptBuilder.build(
            question: "这笔钱用来干嘛了",
            categories: Category.defaults,
            accounts: Account.defaults,
            history: longHistory,
            queryContext: longContext,
            tools: readSelection,
            now: now
        )
        expect(&result,
               boundedPrompt.count <= AssistantToolPromptBuilder.maxPromptCharacters
                   && boundedPrompt.contains("这笔钱用来干嘛了")
                   && boundedPrompt.contains("上一轮查询条件"),
               "超长历史/上下文下工具 Prompt 仍在上限内且保留当前问题")

        let longObservation = AssistantToolObservation(
            tool: "query_summary",
            summary: String(repeating: "结", count: 300)
        )
        let continuationPrompt = AssistantToolPromptBuilder.build(
            question: "帮我分析怎么省钱",
            tools: readSelection,
            observations: [
                AssistantToolObservation(tool: "query_summary", summary: "2026-12：支出 ¥100.00"),
                longObservation,
            ],
            isContinuation: true,
            now: now
        )
        expect(&result,
               continuationPrompt.contains("{\"tool_calls\":[]}")
                   && continuationPrompt.contains("上一轮工具结果摘要")
                   && continuationPrompt.contains("query_summary：")
                   && longObservation.summary.count == 240
                   && longObservation.summary.hasSuffix("…"),
               "续轮 Prompt 回灌工具观察摘要并限制单条长度")

        // 3. 工具调用 GBNF 语法：由目录派生、子集可用、引用规则闭合
        let grammar = AssistantToolGrammar.response
        let subsetGrammar = AssistantToolGrammar.response(for: ["query_categories", "reply"])
        expect(&result,
               grammar.hasPrefix("root ::= ")
                   && grammar.contains("\"\\\"query_summary\\\"\"")
                   && grammar.contains("\"\\\"query_categories\\\"\"")
                   && grammar.contains("tool_calls")
                   && undefinedGrammarRules(grammar).isEmpty,
               "工具调用 GBNF 语法包含全部工具名且引用规则闭合（未定义：\(undefinedGrammarRules(grammar))）")
        expect(&result,
               subsetGrammar.contains("query_categories")
                   && !subsetGrammar.contains("query_summary")
                   && !subsetGrammar.contains("add_transaction"),
               "工具子集生成对应语法，不泄露未装载工具")

        // 4. 工具调用解析：新协议、嵌套参数、reply、容错与降级
        let fencedCall = """
        ```json
        {"tool_calls":[{"name":"query_categories","arguments":{"period":"last_month","kind":"expense","limit":5}}]}
        ```
        """
        let singleCall = parseCalls(fencedCall)?.first
        expect(&result,
               singleCall?.type == "query_categories"
                   && singleCall?.period == "last_month"
                   && singleCall?.kind == "expense"
                   && singleCall?.limit == 5,
               "解析 Markdown 包围的单工具调用")

        let multiCalls = parseCalls(
            #"{"tool_calls":[{"name":"query_transactions","arguments":{"inherit":true,"start":"2026-12-01","end":"2026-12-02"}},{"name":"query_summary","arguments":{"period":"this_month","kind":"expense"}}]}"#
        )
        expect(&result,
               multiCalls?.count == 2
                   && multiCalls?[0].type == "query_transactions"
                   && multiCalls?[0].inherit == true
                   && multiCalls?[1].type == "query_summary"
                   && multiCalls?[1].period == "this_month",
               "解析多工具调用并保留 inherit 增量标记")

        let nestedCall = parseCalls(
            #"{"tool_calls":[{"name":"update_transaction","arguments":{"target":{"merchant":"星巴克"},"changes":{"amount":30,"category":"餐饮"}}}]}"#
        )?.first
        expect(&result,
               nestedCall?.target?.merchant == "星巴克"
                   && nestedCall?.changes?.amount == 30
                   && nestedCall?.changes?.category == "餐饮",
               "解析 update_transaction 的嵌套 target/changes 参数")

        let flatCall = parseCalls(#"{"tool_calls":[{"name":"list_recent","limit":5}]}"#)?.first
        expect(&result,
               flatCall?.type == "list_recent" && flatCall?.limit == 5,
               "兼容参数平铺在调用对象上的工具调用")

        let looseCall = parseCalls("{'tool_calls':[{'name':'query_categories','arguments':{'period':'last_month','kind':'expense',}}],}")
        expect(&result,
               looseCall?.first?.type == "query_categories"
                   && looseCall?.first?.period == "last_month",
               "工具调用解析复用宽松 JSON 归一化（单引号/尾随逗号）")

        let legacyCall = parseCalls(#"{"operations":[{"type":"list_recent","limit":3}]}"#)?.first
        expect(&result,
               legacyCall?.type == "list_recent" && legacyCall?.limit == 3,
               "兼容旧 operations 协议输出")

        let surrounded = parseCalls(
            #"好的，结果如下：{"tool_calls":[{"name":"list_accounts","arguments":{}}]} 希望有帮助"#
        )
        expect(&result,
               surrounded?.first?.type == "list_accounts",
               "从解释文本中提取工具调用 JSON")

        expect(&result,
               parseReply(#"{"reply":"请补充要查询的时间范围"}"#) == "请补充要查询的时间范围",
               "解析 reply 澄清响应")
        expect(&result,
               parseCalls(#"{"tool_calls":[]}"#)?.isEmpty == true,
               "解析空 tool_calls 用于续轮结束信号")

        if case .failure(.tooManyOperations(let count, _)) = AssistantToolResponseParser.parse(
            #"{"tool_calls":[{"name":"list_recent"},{"name":"list_recent"},{"name":"list_recent"},{"name":"list_recent"},{"name":"list_recent"},{"name":"list_recent"},{"name":"list_recent"}]}"#
        ) {
            expect(&result, count == 7, "拒绝超过上限的工具调用数量")
        } else {
            expect(&result, false, "拒绝超过上限的工具调用数量")
        }
        if case .failure(.missingOperationType(let index)) = AssistantToolResponseParser.parse(
            #"{"tool_calls":[{"arguments":{"limit":1}}]}"#
        ) {
            expect(&result, index == 0, "缺少工具名的调用被拒绝")
        } else {
            expect(&result, false, "缺少工具名的调用被拒绝")
        }
        if case .failure = AssistantToolResponseParser.parse(
            #"{"tool_calls":[{"name":"query_summary"#
        ) {
            expect(&result, true, "不完整工具调用 JSON 被拒绝")
        } else {
            expect(&result, false, "不完整工具调用 JSON 被拒绝")
        }

        // 5. 解析后的工具调用接入 inherit 合并与校验器
        let inherited = parseCalls(
            #"{"tool_calls":[{"name":"query_transactions","arguments":{"inherit":true}}]}"#
        ) ?? []
        let resolved = AssistantIntentContextResolver.resolve(
            AssistantIntentEnvelope(operations: inherited),
            context: context
        )
        let validated = try? AssistantIntentValidator.validate(resolved)
        expect(&result,
               validated?.operations.first?.start == "2026-12-01"
                   && validated?.operations.first?.end == "2026-12-17"
                   && validated?.operations.first?.kind == "expense"
                   && validated?.operations.first?.category == "餐饮"
                   && validated?.operations.first?.inherit == nil,
               "工具调用 inherit 经状态解析后可执行")

        // 6. 会话状态外置：记录最近查询条件与已执行工具，限制长度
        var state = AssistantAgentState(updatedAt: now.timeIntervalSince1970)
        expect(&result, state.promptJSON().isEmpty, "无历史状态时不输出状态 JSON")
        for index in 0..<14 {
            state.recordQuery(context, tools: ["query_summary"], at: now.timeIntervalSince1970 + Double(index))
        }
        let stateJSON = state.promptJSON()
        expect(&result,
               state.lastExecutedTools.count == 12
                   && state.lastQueryContext?.operationType == "query_transactions"
                   && stateJSON.contains("\"lastQueryContext\"")
                   && stateJSON.contains("\"lastExecutedTools\"")
                   && stateJSON.contains("query_transactions"),
               "Agent 状态保存在代码中并生成紧凑状态 JSON")
    }

    private static func checkAutoPostGuard(_ result: inout Result, now: Date) {
        func operation(amount: Double = 25) -> AssistantOperationDTO {
            AssistantOperationDTO(type: "add_transaction", kind: "expense", amount: amount)
        }

        let allowed: [(String, Double)] = [
            ("记一笔午餐25元", 25),
            ("午餐25元", 25),
            ("午餐二十五元", 25),
            ("今天午餐25元", 25),
            ("昨天午餐25元", 25),
            ("2026-01-15午餐25元", 25),
            ("记一笔茶几500元", 500),
            ("记一笔合同款25元", 25),
            ("记一笔正常午餐25元", 25),
            ("记一笔合同打印费25元", 25),
            ("请帮我记一笔午餐25元", 25),
            ("记一笔25元", 25),
            ("记一笔25", 25),
            ("记一笔¥25元", 25),
            ("记一笔25元午餐", 25),
            ("记一笔一块蛋糕25元", 25),
            ("记一笔三元牛奶25元", 25),
            ("收入二十五元", 25),
            ("记一笔10月15日午餐25元", 25),
            ("记一笔十月十五日午餐25元", 25),
            ("大前天午餐25元", 25),
            ("那记一笔午餐25元呢", 25),
            ("记一笔检查费25元", 25),
            ("记一笔午餐1,250元", 1250),
            ("记一笔5号电池25元", 25),
            ("记一笔五号电池25元", 25),
            ("记一笔2026年十月十五日午餐25元", 25),
        ]
        for (question, amount) in allowed {
            expect(&result,
                   AssistantAutoPostGuard.allows(
                       operation(amount: amount),
                       question: question,
                       sourceIsRule: true,
                       now: now,
                       categories: Category.defaults,
                       accounts: Account.defaults
                   ),
                   "肯定记账通过自动入账保护：\(question)")
        }

        let refused = [
            "25元太贵了",
            "午餐一般25元",
            "奶茶25元好喝",
            "如果午餐25元",
            "不要记午餐25元",
            "明天午餐25元",
            "上个月午餐25元",
            "午餐二十五块五",
            "记一笔午餐二十五块五",
            "记一笔10月15日午餐",
            "没有买午餐25元",
            "不买午餐25元",
            "未付款25元",
            "没有消费25元",
            "没有收到工资25元",
            "没有收入25元",
            "不要帮我记一笔午餐25元",
            "别帮我记一笔午餐25元",
            "不用帮我记一笔午餐25元",
            "不需要记一笔午餐25元",
            "不能记一笔午餐25元",
            "今天支付25元如何",
            "记一笔午餐25元左右",
            "记一笔午餐25元还是30元",
            "午餐25元，打车10元",
            "记一笔午餐25元 打车10元",
            "记一笔午餐25-30元",
            "记一笔午餐25,50元",
            "记一笔25点五元",
            "记一笔25元半",
            "记一笔午餐二十五块半",
            "记一笔2月30日午餐25元",
            "2027-01-01午餐25元",
            "上个月3号午餐25元",
            "去年10月15日午餐25元",
            "昨晚午餐25元",
            "记一笔午餐25元大约",
            "记一笔25元不要",
            "记一笔25元不需要",
            "记一笔25元行不行",
            "记一笔25元好不好",
            "不要帮我把今天中午在食堂这顿饭记一笔25元",
            "记一笔三天后午餐25元",
            "记一笔三周后午餐25元",
            "记一笔三个月后午餐25元",
            "记一笔一周后午餐25元",
            "记一笔后年午餐25元",
            "记一笔三日后午餐25元",
            "记一笔下月15日午餐25元",
            "记一笔下月午餐25元",
            "记一笔下下月午餐25元",
            "记一笔明早午餐25元",
            "记一笔上礼拜一午餐25元",
            "记一笔下礼拜一午餐25元",
            "记一笔周末午餐25元",
            "记一笔¥25午餐30元",
            "退款25元",
            "记一笔退款25元",
            "转账25元",
        ]
        for question in refused {
            expect(&result,
                   !AssistantAutoPostGuard.allows(
                       operation(),
                       question: question,
                       sourceIsRule: true,
                       now: now,
                       categories: Category.defaults,
                       accounts: Account.defaults
                   ),
                   "非肯定或金额不清的表达拒绝自动入账：\(question)")
        }

        let nonMonetaryUnits: [(String, Double)] = [
            ("一块蛋糕", 1),
            ("买了一块蛋糕", 1),
            ("我吃了一块", 1),
            ("25块积木", 25),
            ("两块积木", 2),
            ("记一笔三元牛奶", 3),
            ("买三元牛奶", 3),
        ]
        for (question, amount) in nonMonetaryUnits {
            expect(&result,
                   !AssistantAutoPostGuard.allows(
                       operation(amount: amount),
                       question: question,
                       sourceIsRule: true,
                       now: now,
                       categories: Category.defaults,
                       accounts: Account.defaults
                   ),
                   "商品量词或品牌数字不被自动当作金额：\(question)")
        }

        expect(&result,
               AssistantAutoPostGuard.allows(
                   operation(),
                   question: "午餐25元",
                   sourceIsRule: false,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ),
               "模型回答可由确定性规则复核后自动入账")
        expect(&result,
               !AssistantAutoPostGuard.allows(
                   operation(),
                   question: "25元",
                   sourceIsRule: false,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ),
               "模型不能仅凭裸金额自动入账")
        expect(&result,
               AssistantAutoPostGuard.amountEvidence(in: "记一笔10月15日午餐").isEmpty,
               "日期没有金额证据")
        expect(&result,
               AssistantAutoPostGuard.amountEvidence(in: "第1笔25元") == [25],
               "序号不干扰金额证据")

        if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
            AssistantOperationDTO(type: "add_transaction", kind: "income", amount: 25),
            question: "昨天午餐25元",
            sourceIsRule: false,
            now: now,
            categories: Category.defaults,
            accounts: Account.defaults
        ) {
            expect(&result,
                   canonical.kind == "expense" && canonical.date == "2026-12-16",
                   "模型篡改交易类型和日期时按原话规范化")
        } else {
            fail(&result, "模型字段漂移应通过校验并规范化")
        }

        if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
            AssistantOperationDTO(type: "add_transaction", kind: "expense", amount: 25,
                                  date: "2026-12-17"),
            question: "收入25元",
            sourceIsRule: false,
            now: now,
            categories: Category.defaults,
            accounts: Account.defaults
        ) {
            expect(&result,
                   canonical.kind == "income"
                       && canonical.date == nil
                       && canonical.merchant == nil,
                   "无日期收入记录清除模型臆造日期并修正方向与交易方")
        } else {
            fail(&result, "收入方向应按用户原话规范化为 income")
        }

        if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
            AssistantOperationDTO(type: "add_transaction", kind: "expense", amount: 25),
            question: "2026-01-15午餐25元",
            sourceIsRule: false,
            now: now,
            categories: Category.defaults,
            accounts: Account.defaults
        ) {
            expect(&result, canonical.date == "2026-01-15",
                   "模型漏掉显式日期时自动回填")
        } else {
            fail(&result, "显式日期应由守卫回填")
        }

        if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
            operation(),
            question: "记一笔25",
            sourceIsRule: true,
            now: now,
            categories: Category.defaults,
            accounts: Account.defaults
        ) {
            expect(&result, canonical.merchant == nil && canonical.amount == 25,
                   "裸金额规范化不会把金额写成交易方")
        } else {
            fail(&result, "裸金额显式记账应通过规范化")
        }

        expect(&result,
               AssistantAutoPostGuard.decision(
                   operation(),
                   question: "没有买午餐25元",
                   sourceIsRule: true,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ) == .rejected(.notAffirmative),
               "否定表达返回明确拒绝原因")
        expect(&result,
               AssistantAutoPostGuard.decision(
                   operation(),
                   question: "2月30日午餐25元",
                   sourceIsRule: true,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ) == .rejected(.unsupportedDate),
               "无效日期返回日期拒绝原因")
        expect(&result,
               AssistantAutoPostGuard.decision(
                   operation(),
                   question: "今天支付25元如何",
                   sourceIsRule: true,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ) == .rejected(.question),
               "疑问语气返回询问拒绝原因")
        expect(&result,
               AssistantAutoPostGuard.decision(
                   operation(),
                   question: "退款25元",
                   sourceIsRule: true,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ) == .rejected(.unsupportedTransactionType),
               "独立退款不会自动记成普通支出")

        if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
            AssistantOperationDTO(
                type: "add_transaction",
                kind: "expense",
                amount: 25,
                category: "娱乐",
                account: "招行储蓄卡",
                note: "模型生成备注"
            ),
            question: "记一笔，我花25元在美团点了外卖",
            sourceIsRule: false,
            now: now,
            categories: Category.defaults,
            accounts: Account.defaults
        ) {
            expect(&result,
                   canonical.category == "餐饮"
                       && canonical.account == nil
                       && canonical.note == nil,
                   "自动入账丢弃模型臆造字段并按原话回填分类")
        } else {
            fail(&result, "可确定金额的外卖记录应自动入账")
        }

        let customAccounts = [
            Account(
                id: "acc_cmb",
                name: "招行储蓄卡",
                icon: "creditcard",
                initialBalanceCents: 0
            ),
        ]
        if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
            operation(),
            question: "记一笔，我花25元用招行储蓄卡在美团点了外卖",
            sourceIsRule: false,
            now: now,
            categories: Category.defaults,
            accounts: customAccounts
        ) {
            expect(&result,
                   canonical.account == "招行储蓄卡"
                       && canonical.category == "餐饮",
                   "自动入账从原话回填明确账户与分类")
        } else {
            fail(&result, "含明确账户的外卖记录应自动入账")
        }

        expect(&result,
               AssistantAutoPostGuard.decision(
                   AssistantOperationDTO(
                       type: "add_transaction",
                       kind: "expense",
                       amount: 25,
                       account: "支付宝"
                   ),
                   question: "记一笔用支付宝花呗付款午餐25元",
                   sourceIsRule: false,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ) == .rejected(.unconfiguredAccount),
               "未配置的付款子账户不会误绑到上级账户")
        expect(&result,
               AssistantAutoPostGuard.decision(
                   operation(),
                   question: "记一笔用招行付款午餐25元",
                   sourceIsRule: true,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ) == .rejected(.unconfiguredAccount),
               "目录外账户简写不会自动回退默认账户")
        if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
            operation(),
            question: "记一笔用招行付款午餐25元",
            sourceIsRule: true,
            now: now,
            categories: Category.defaults,
            accounts: customAccounts
        ) {
            expect(&result,
                   canonical.account == "招行储蓄卡"
                       && canonical.merchant == "午餐",
                   "目录内唯一账户简写可由守卫回填")
        } else {
            fail(&result, "目录内唯一账户简写应由守卫回填")
        }
        for question in [
            "记一笔从招行付款午餐25元",
            "记一笔招行卡支付午餐25元",
            "记一笔在招行付款午餐25元",
            "记一笔今天招行卡支付午餐25元",
        ] {
            expect(&result,
                   AssistantAutoPostGuard.decision(
                       operation(),
                       question: question,
                       sourceIsRule: true,
                       now: now,
                       categories: Category.defaults,
                       accounts: Account.defaults
                   ) == .rejected(.unconfiguredAccount),
                   "目录外常见账户表达不会回退默认账户：\(question)")
            if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
                operation(),
                question: question,
                sourceIsRule: true,
                now: now,
                categories: Category.defaults,
                accounts: customAccounts
            ) {
                let expectedDate = question.contains("今天") ? "2026-12-17" : nil
                expect(&result,
                       canonical.account == "招行储蓄卡"
                           && canonical.merchant == "午餐"
                           && canonical.date == expectedDate,
                       "目录内常见账户表达可由守卫回填：\(question)")
            } else {
                fail(&result, "目录内常见账户表达应由守卫回填：\(question)")
            }
        }
        expect(&result,
               AssistantAutoPostGuard.decision(
                   operation(),
                   question: "记一笔从招行信用卡付款午餐25元",
                   sourceIsRule: true,
                   now: now,
                   categories: Category.defaults,
                   accounts: customAccounts
               ) == .rejected(.unconfiguredAccount),
               "明确信用卡不会被自动改绑到储蓄卡")
        expect(&result,
               AssistantAutoPostGuard.decision(
                   operation(),
                   question: "记一笔京东白条付款午餐25元",
                   sourceIsRule: true,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ) == .rejected(.unconfiguredAccount),
               "未配置京东白条不会静默落到默认账户")
        let jdAccounts = [
            Account(
                id: "acc_jd",
                name: "京东白条",
                icon: "creditcard",
                initialBalanceCents: 0
            ),
        ]
        if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
            operation(),
            question: "记一笔京东白条付款午餐25元",
            sourceIsRule: true,
            now: now,
            categories: Category.defaults,
            accounts: jdAccounts
        ) {
            expect(&result,
                   canonical.account == "京东白条"
                       && canonical.merchant == "午餐",
                   "已配置京东白条可按原话回填")
        } else {
            fail(&result, "已配置京东白条应可回填")
        }
        expect(&result,
               AssistantAutoPostGuard.decision(
                   operation(),
                   question: "记一笔用云闪付付款午餐25元",
                   sourceIsRule: true,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ) == .rejected(.unconfiguredAccount),
               "未配置云闪付不会静默落到默认账户")
        expect(&result,
               AssistantAutoPostGuard.decision(
                   operation(),
                   question: "记一笔微信支付午餐25元",
                   sourceIsRule: true,
                   now: now,
                   categories: Category.defaults,
                   accounts: customAccounts
               ) == .rejected(.unconfiguredAccount),
               "目录外微信支付不会静默回退默认账户")
        if case .allowed(let canonical) = AssistantAutoPostGuard.decision(
            operation(),
            question: "记一笔微信支付午餐25元",
            sourceIsRule: true,
            now: now,
            categories: Category.defaults,
            accounts: Account.defaults
        ) {
            expect(&result,
                   canonical.account == "微信"
                       && canonical.merchant == "午餐",
                   "目录内微信支付可回填账户")
        } else {
            fail(&result, "目录内微信支付应可回填账户")
        }
        expect(&result,
               AssistantAutoPostGuard.decision(
                   AssistantOperationDTO(
                       type: "add_transaction",
                       kind: "expense",
                       amount: 25,
                       account: "支付宝花呗"
                   ),
                   question: "记一笔用支付宝花呗付款午餐25元",
                   sourceIsRule: false,
                   now: now,
                   categories: Category.defaults,
                   accounts: Account.defaults
               ) == .rejected(.unconfiguredAccount),
               "模型回填未配置花呗仍被拒绝")
    }

    private static func checkUnifiedModelOutput(_ result: inout Result) {
        let untagged = ModelOutputChannelDecoder.decodeComplete(
            "先核对流水\n本月共 3 笔</think>\n\n本月支出 **30 元**。",
            initialChannel: .reasoning
        )
        expect(&result,
               untagged.thinking == "先核对流水\n本月共 3 笔"
                   && untagged.answer == "本月支出 **30 元**。",
               "开启思考时无起始标签的推理也只进入思考通道")

        var decoder = ModelOutputChannelDecoder(initialChannel: .reasoning)
        let first = decoder.consume("先算一下")
        let partialClose = decoder.consume("</thi")
        let closed = decoder.consume("nk>\n\n结论")
        let tail = decoder.finish()
        let reasoningText = (first + partialClose + closed + tail)
            .filter { $0.channel == .reasoning }
            .map(\.text)
            .joined()
        let answerText = (first + partialClose + closed + tail)
            .filter { $0.channel == .answer }
            .map(\.text)
            .joined()
        expect(&result,
               reasoningText == "先算一下"
                   && answerText == "结论"
                   && !reasoningText.contains("</thi"),
               "跨 chunk 的半截思考结束标签不会泄漏到任何通道")

        let guarded = ModelOutputChannelDecoder.decodeComplete(
            "<think>意外推理</think>正式回答",
            initialChannel: .answer
        )
        expect(&result,
               guarded.thinking == "意外推理" && guarded.answer == "正式回答",
               "关闭思考时模型意外输出思考标签也不会进入正文")

        let plain = ModelOutputChannelDecoder.decodeComplete(
            "直接回答",
            initialChannel: .answer
        )
        expect(&result,
               plain.thinking.isEmpty && plain.answer == "直接回答",
               "快速模式无标签正文完整保留")

        expect(&result,
               ModelGenerationBudget.fastAnswer.resolved(effectiveThinking: true)
                   == ModelGenerationBudget(
                       maxOutputTokens: 640,
                       reasoningMaxTokens: 0,
                       answerMaxTokens: 640
                   ),
               "快速模式不分配思考预算")
        let deep = ModelGenerationBudget.deepAnswer.resolved(effectiveThinking: true)
        expect(&result,
               deep.maxOutputTokens == 1_024
                   && deep.reasoningMaxTokens == 384
                   && deep.answerMaxTokens == 640,
               "深度模式思考预算与最终回答预算分离")
        let deepWithoutThinking = ModelGenerationBudget.deepAnswer.resolved(
            effectiveThinking: false
        )
        expect(&result,
               deepWithoutThinking.maxOutputTokens == 640
                   && deepWithoutThinking.reasoningMaxTokens == 0
                   && deepWithoutThinking.answerMaxTokens == 640,
               "不支持思考的模型自动退回快速预算")

        expect(&result,
               ModelGenerationFinishReason.maxTokens.needsCompactRetry
                   && ModelGenerationFinishReason.reasoningBudgetExceeded.needsCompactRetry
                   && !ModelGenerationFinishReason.endOfGeneration.needsCompactRetry
                   && !ModelGenerationFinishReason.cancelled.needsCompactRetry,
               "仅长度类未完成原因触发短回答恢复")

        var loopDetector = ModelReasoningLoopDetector()
        let repeatedReasoning = String(
            repeating: "我需要再检查一下金额是否正确。\n",
            count: 20
        )
        expect(&result,
               loopDetector.consume(repeatedReasoning) && loopDetector.isTripped,
               "思考通道的重复行会触发复读保护")

        var calmDetector = ModelReasoningLoopDetector()
        let variedReasoning = [
            "先核对截图里的实付金额，确认是否已经包含优惠。",
            "再看商户名称，外卖订单要优先归入餐饮分类。",
            "接着检查支付时间，若截图只有日期就省略时分。",
            "然后确认付款账户，只有明确出现微信或支付宝才填写。",
            "最后检查是否多笔订单，多笔时合并最终支付总额。",
            "全部确认后只保留一个 JSON 对象作为最终输出。",
        ].joined(separator: "\n")
        expect(&result,
               !calmDetector.consume(variedReasoning) && !calmDetector.isTripped,
               "内容各不相同的长思考不会误报复读")

        var qualityGate = ModelAnswerQualityGate()
        expect(&result,
               qualityGate.consume("Thinking Process: 1. Analyze the Request")
                   && qualityGate.isTripped,
               "正文开头的 Thinking Process 被识别为内部思考")
        qualityGate = ModelAnswerQualityGate()
        expect(&result,
               qualityGate.consume("Role: MoneyNote AI Assistant\nConstraints:")
                   && qualityGate.isTripped,
               "正文回声角色与约束提示词被拦截")
        qualityGate = ModelAnswerQualityGate()
        let normalAnswerTripped = qualityGate.consume(
            "本月支出主要集中在餐饮，共 12 笔，合计 680 元。"
        )
        expect(&result,
               !normalAnswerTripped,
               "正常中文回答不被质量闸门误判")
        qualityGate = ModelAnswerQualityGate()
        expect(&result,
               !qualityGate.consume("思考过程是解决问题时逐步分析的能力。"),
               "解释思考过程的正常回答不被误判")

        var accumulator = AssistantAnswerStreamAccumulator()
        _ = accumulator.consume(.reasoningDelta("第一轮思考"))
        _ = accumulator.consume(.answerDelta("半截回答"))
        let reset = accumulator.consume(.resetAnswer)
        expect(&result,
               reset?.answerReset == true
                   && accumulator.snapshot.visibleAnswer.isEmpty
                   && accumulator.snapshot.thinking == "第一轮思考",
               "重置回答只清空正文，不清空已展示的思考")
        _ = accumulator.consume(.answerDelta("恢复后的完整回答"))
        let completed = accumulator.consume(.completed(ModelGenerationCompletion(
            finishReason: .endOfGeneration,
            usage: ModelGenerationUsage(generatedTokens: 120),
            recoveryUsed: true
        )))
        expect(&result,
               accumulator.snapshot.visibleAnswer == "恢复后的完整回答"
                   && completed?.completionChanged == true
                   && accumulator.snapshot.completion?.recoveryUsed == true
                   && accumulator.snapshot.completion?.finishReason == .endOfGeneration,
               "结构化完成事件保留恢复标记和真实结束原因")

        let truncated = ModelOutputChannelDecoder.decodeComplete(
            "只写到一半",
            initialChannel: .answer
        )
        expect(&result,
               truncated.answer == "只写到一半",
               "解码器如实交付截断正文，由路由与客户端判断是否可交付")
    }

    private static func fixedNow() -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 17, hour: 12
        )) ?? Date()
    }

    private static func expect(_ result: inout Result, _ condition: Bool, _ name: String) {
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
