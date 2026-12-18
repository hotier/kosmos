import Foundation

/// Assistant V2 主流程：
/// 上下文/规则/模型理解 → 强校验 → 受控批量只读查询 → 事实后合成或确定性回答。
/// 新增交易硬校验通过后自动入账；修改、删除与预算变更仍暂停确认。
/// 模型不拥有账本工具，也不进入自由工具循环。
@MainActor
final class AssistantPipeline {
    let settings: AISettings
    let thinking: Bool
    let now: Date
    let captureLocation: @MainActor () async -> String?

    var onStep: ((AgentStepType, String) -> Void)?
    var onPartial: ((String) -> Void)?
    var onThinking: ((String) -> Void)?
    var onCommit: ((EntryCommitReceipt) -> Void)?
    var confirm: ((AgentConfirmation) async -> Bool)?
    var isCancelled: (() -> Bool)?

    private(set) var task: AgentTask?
    private(set) var queryContext: AssistantQueryContext?
    private var stepCount = 0

    init(
        settings: AISettings,
        thinking: Bool,
        now: Date = Date(),
        captureLocation: @escaping @MainActor () async -> String? = { nil }
    ) {
        self.settings = settings
        self.thinking = thinking
        self.now = now
        self.captureLocation = captureLocation
    }

    func run(question rawQuestion: String,
             store: any AssistantLedgerAccess,
             resumeTaskId: String? = nil,
             context: AssistantQueryContext? = nil,
             history: [AssistantConversationTurn] = []) async -> AgentReply {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else {
            return .failed("请输入想查询或记录的账目。")
        }

        beginTask(question: question, resumeTaskId: resumeTaskId)
        queryContext = nil
        diagLog("AssistantPipeline", "run task=\(task?.id ?? "-") question=\(question.prefix(60))",
                category: .ai)
        DiagnosticLog.shared.flushNow()

        if isCancelled?() == true {
            return finishCancelled()
        }

        let envelope: AssistantIntentEnvelope
        let source: IntentSource
        let route = AssistantRequestRouter.route(
            question,
            categories: store.categories
        )

        if let context,
           let followUp = AssistantFollowUpIntentParser.parse(
               question,
               context: context,
               categories: store.categories,
               accounts: store.accounts,
               now: now
           ) {
            emit(.toolCall, "理解请求：继承上一轮查询条件")
            envelope = followUp
            source = .context
        } else if let ruleIntent = AssistantRuleIntentParser.parse(
            question,
            now: now,
            categories: store.categories,
            accounts: store.accounts
        ) {
            emit(.toolCall, "理解请求：命中确定性规则")
            envelope = ruleIntent
            source = .rule
        } else if route == .general {
            return await runGeneralAnswer(question, history: history)
        } else {
            emit(.toolCall, "理解请求：本地模型单次意图解析")
            let interpreted = await AssistantIntentModelClient(settings: settings).interpret(
                question: question,
                currentBookName: store.currentBookName,
                categories: store.categories,
                accounts: store.accounts,
                history: history,
                queryContext: context,
                now: now,
                onPartial: { [weak self] _ in
                    self?.onPartial?("正在理解你的请求…")
                },
                onThinking: { _ in },
                isCancelled: { [weak self] in self?.isCancelled?() ?? false }
            )

            switch interpreted {
            case .success(let result):
                if result.envelope.operations.count == 1,
                   let reply = result.envelope.operations.first,
                   AssistantIntentValidator.canonicalOperationType(reply.type) == "reply" {
                    guard let clarification = AssistantIntentParser.safeLedgerClarification(
                        for: reply.text ?? ""
                    ) else {
                        // 模型自己判断本轮不需要查询账本（例如被关键词误分到账本路由的通用问题）。
                        // 不在账本路由里直接采用模型的自然语言回复，改走通用回答：
                        // 通用回答提示词明确禁止访问或编造账本数据，只做稳定知识/一般问题回答。
                        diagLog(
                            "AssistantPipeline",
                            "模型未生成账本操作且回复不符合澄清格式，转入通用回答",
                            category: .ai,
                            level: .warn
                        )
                        return await runGeneralAnswer(question, history: history)
                    }
                    emit(.toolCall, "澄清请求")
                    return finishCompleted(clarification)
                }
                if !result.thinking.isEmpty {
                    emit(.thinking, "已完成请求理解")
                }
                let resolved = AssistantIntentContextResolver.resolve(
                    result.envelope,
                    context: context
                )
                envelope = resolved
                source = .model
            case .failure(.cancelled):
                return finishCancelled()
            case .failure(.aiDisabled):
                let message = AssistantIntentModelError.aiDisabled.localizedDescription
                emit(.validationError, message)
                return finishFailed(message, reason: "AI 模式已关闭")
            case .failure(.modelUnavailable):
                let message = AssistantIntentModelError.modelUnavailable.localizedDescription
                emit(.validationError, message)
                return finishFailed(message, reason: "没有可用的 AI 模型")
            case .failure(.emptyOutput):
                let message = "模型没有返回可用结果。可以先用固定按钮或手动记账，也可以换成“上个月开销多少”这类明确说法。"
                emit(.validationError, message)
                return finishFailed(message, reason: "模型空输出")
            case .failure(.incompleteOutput(let reason)):
                let message = "模型没有完整理解这句话（\(AssistantIntentModelError.incompleteOutput(reason).localizedDescription)）"
                emit(.validationError, message)
                return finishFailed(message, reason: "模型输出未完成")
            case .failure(.parseFailed(let error, _)):
                if let context,
                   let fallback = AssistantFollowUpIntentParser.failedModelFallback(
                       question: question,
                       context: context
                   ) {
                    diagLog(
                        "AssistantPipeline",
                        "模型意图解析失败，按上一轮查询上下文退回明细查询",
                        category: .ai,
                        level: .warn
                    )
                    emit(.toolCall, "理解请求：退回上一轮查询条件")
                    envelope = fallback
                    source = .context
                } else {
                    let message = "我没能可靠理解这句话（\(error.localizedDescription)）。"
                        + "请换成“上个月开销多少”或“昨天午餐 25 元”这类明确说法。"
                    emit(.validationError, message)
                    return finishFailed(message, reason: error.localizedDescription)
                }
            }
        }

        var validated: AssistantIntentEnvelope
        do {
            validated = try AssistantIntentValidator.validate(envelope)
        } catch {
            emit(.validationError, error.message)
            let prefix = source == .rule ? "没能可靠解析这个请求：" : "模型给出的操作未通过校验："
            return finishFailed(prefix + error.message, reason: error.code)
        }
        if validated.operations.count == 1,
           let add = validated.operations.first,
           add.type == "add_transaction" {
            let decision = AssistantAutoPostGuard.decision(
                add,
                question: question,
                sourceIsRule: source == .rule,
                now: now,
                categories: store.categories,
                accounts: store.accounts
            )
            switch decision {
            case .allowed(let canonical):
                do {
                    validated = try AssistantIntentValidator.validate(
                        AssistantIntentEnvelope(operations: [canonical])
                    )
                } catch {
                    emit(.validationError, error.message)
                    return finishFailed(
                        "自动入账的字段未通过校验：" + error.message,
                        reason: error.code
                    )
                }
            case .rejected(let rejection):
                let failure = automaticPostFailure(for: rejection)
                emit(.validationError, failure.message)
                return finishFailed(failure.message, reason: failure.reason)
            }
        }

        // 综合分析前补全确定性聚合事实：若本轮只有明细类查询，补上同口径的
        // query_summary / query_categories，避免让模型自行从明细行里做算术。
        let predictedSynthesis = AssistantRequestRouter.shouldSynthesizeAnswer(
            question: question,
            readOperationCount: validated.operations.filter {
                AssistantReadFactBuilder.isReadOperation($0.type)
            }.count,
            completedOperationCount: validated.operations.count,
            thinking: thinking
        )
        let operationsToRun = predictedSynthesis
            ? AssistantSynthesisEnricher.enrich(validated.operations, question: question, thinking: thinking)
            : validated.operations

        var executor = AssistantOperationExecutor(
            now: now,
            captureLocation: captureLocation
        )
        var answers: [String] = []
        var completedOperations = 0
        var completedReadOperations = 0
        var readOperations: [AssistantOperationDTO] = []
        var lastEmittedCommitID: String?

        for (operationIndex, operation) in operationsToRun.enumerated() {
            if isCancelled?() == true {
                return finishCancelled()
            }

            let isReply = AssistantIntentValidator.canonicalOperationType(operation.type) == "reply"
            if !isReply {
                emit(.toolCall, "执行 \(operation.type) \(compactArguments(operation))")
            }
            task?.toolCalls += 1

            let outcome = await executor.execute(
                operation,
                store: store,
                emit: { [weak self] kind, text in self?.emit(kind, text) },
                confirm: { [weak self] confirmation in
                    guard let self, let confirm = self.confirm else { return false }
                    return await confirm(confirmation)
                },
                isCancelled: { [weak self] in self?.isCancelled?() ?? false },
                requestKey: "assistant:\(task?.id ?? "task"):\(operationIndex)"
            )
            if let receipt = executor.lastCommitReceipt,
               receipt.commitID != lastEmittedCommitID {
                lastEmittedCommitID = receipt.commitID
                onCommit?(receipt)
            }

            switch outcome {
            case .completed(let text):
                completedOperations += 1
                if AssistantReadFactBuilder.isReadOperation(operation.type) {
                    completedReadOperations += 1
                    readOperations.append(operation)
                }
                if let nextContext = makeQueryContext(operation, store: store) {
                    queryContext = nextContext
                }
                if !isReply {
                    emit(.toolResult, text)
                }
                answers.append(text)
            case .clarification(let text):
                emit(.toolResult, text)
                answers.append(text)
                return finishCompleted(answers.joined(separator: "\n\n"))
            case .cancelled(let text):
                emit(.toolResult, text)
                task?.status = .cancelled
                task?.failureReason = text
                finishTask()
                return .text(text)
            case .failed(let text):
                emit(.failed, text)
                answers.append(text)
                return finishFailed(answers.joined(separator: "\n\n"), reason: "操作执行失败")
            }
        }

        guard completedOperations > 0 else {
            return finishFailed("没有执行任何操作。", reason: "空操作")
        }

        var finalText = answers.joined(separator: "\n\n")
        let shouldSynthesize = AssistantRequestRouter.shouldSynthesizeAnswer(
            question: question,
            readOperationCount: completedReadOperations,
            completedOperationCount: completedOperations,
            thinking: thinking
        )
        let factSnapshots = AssistantReadFactBuilder.buildAll(
            for: readOperations,
            store: store,
            now: now,
            maxCharacters: AssistantAnswerPromptBuilder.maxFactsCharacters
        )
        if shouldSynthesize,
           completedReadOperations == completedOperations,
           factSnapshots.count == completedReadOperations {
            emit(.thinking, "正在综合账本事实")
            let wrappedFacts = AssistantReadFactBuilder.encodedFactsJSON(factSnapshots)
            let synthesized = await AssistantAnswerModelClient(settings: settings).synthesizeLedgerAnswer(
                question: question,
                factsJSON: wrappedFacts,
                currentBookName: store.currentBookName,
                queryScope: queryScopeText(operationsToRun),
                history: history,
                thinking: thinking,
                onPartial: { [weak self] partial in
                    self?.onPartial?(partial)
                },
                onThinking: { [weak self] text in
                    self?.onThinking?(text)
                },
                isCancelled: { [weak self] in self?.isCancelled?() ?? false }
            )
            switch synthesized {
            case .success(let answer):
                if let issue = AssistantAnswerConsistencyGuard.check(
                    answer: answer.text,
                    factsJSON: wrappedFacts
                ) {
                    diagLog(
                        "AssistantPipeline",
                        "综合回答与账本事实不一致，已回退确定性查询结果：\(issue)",
                        category: .ai,
                        level: .warn
                    )
                    emit(.validationError, "综合回答与账本事实不一致，已回退为查询结果")
                    finalText = answers.joined(separator: "\n\n")
                } else {
                    finalText = answer.text
                }
            case .failure(.cancelled):
                return finishCancelled()
            case .failure(let error):
                emit(.validationError, "综合回答暂不可用，已保留查询结果：\(error.localizedDescription)")
            }
        }
        if !shouldSynthesize || finalText == answers.joined(separator: "\n\n") {
            if let comparison = comparisonSummary(operationsToRun, store: store) {
                finalText += "\n\n" + comparison
            }
        }
        return finishCompleted(finalText)
    }

    private enum IntentSource {
        case context
        case rule
        case model
    }

    private func runGeneralAnswer(
        _ question: String,
        history: [AssistantConversationTurn]
    ) async -> AgentReply {
        emit(.thinking, "正在组织通用回答")
        let result = await AssistantAnswerModelClient(settings: settings).answerGeneral(
            question: question,
            history: history,
            thinking: thinking,
            onPartial: { [weak self] partial in
                self?.onPartial?(partial)
            },
            onThinking: { [weak self] text in
                self?.onThinking?(text)
            },
            isCancelled: { [weak self] in self?.isCancelled?() ?? false }
        )
        switch result {
        case .success(let answer):
            return finishCompleted(answer.text)
        case .failure(.cancelled):
            return finishCancelled()
        case .failure(let error):
            return finishFailed(error.localizedDescription, reason: "通用回答失败")
        }
    }

    private func queryScopeText(_ operations: [AssistantOperationDTO]) -> String {
        let ranges = operations.map { operation -> String in
            if let start = operation.start, let end = operation.end {
                return "\(start) 至 \(end)"
            }
            if operation.period != nil || operation.type == "query_transactions" || operation.type == "search_transactions" {
                return "用户指定的时间范围"
            }
            if let month = operation.month {
                return "\(month)"
            }
            return ""
        }.filter { !$0.isEmpty }
        var unique: [String] = []
        for range in ranges where !unique.contains(range) {
            unique.append(range)
        }
        return unique.isEmpty ? "全部时间" : unique.joined(separator: "；")
    }

    private func makeQueryContext(
        _ operation: AssistantOperationDTO,
        store: any AssistantLedgerAccess
    ) -> AssistantQueryContext? {
        switch operation.type {
        case "query_summary", "query_categories", "query_top":
            let range = AgentDateResolver.range(
                period: operation.period,
                start: operation.start,
                end: operation.end,
                now: now
            )
            guard range != nil || operation.type == "query_categories" else { return nil }
            var snapshot = operation
            snapshot.period = nil
            snapshot.start = range?.start
            snapshot.end = range?.end
            return AssistantQueryContext(
                operationType: operation.type,
                kind: operation.kind,
                limit: operation.limit,
                start: range?.start,
                end: range?.end,
                month: nil,
                sourceOperation: snapshot
            )
        case "query_budget":
            let range = AgentDateResolver.range(
                period: operation.period,
                start: operation.start,
                end: operation.end,
                now: now
            )
            let month = operation.month
                ?? range.map { String($0.start.prefix(7)) }
                ?? store.currentMonth()
            let fullMonth = fullMonthRange(month)
            return AssistantQueryContext(
                operationType: operation.type,
                kind: nil,
                limit: nil,
                start: fullMonth?.start,
                end: fullMonth?.end,
                month: month,
                sourceOperation: operation
            )
        case "list_recent":
            return AssistantQueryContext(
                operationType: operation.type,
                kind: nil,
                limit: operation.limit,
                start: nil,
                end: nil,
                month: nil,
                sourceOperation: operation
            )
        case "query_transactions":
            let result = AssistantTransactionQuery.transactions(
                operation,
                store: store,
                now: now
            )
            guard result.issue == nil else { return nil }
            var snapshot = operation
            snapshot.period = nil
            snapshot.start = result.range?.start
            snapshot.end = result.range?.end
            return AssistantQueryContext(
                operationType: operation.type,
                kind: operation.kind,
                limit: operation.limit,
                start: result.range?.start,
                end: result.range?.end,
                month: nil,
                sourceOperation: snapshot
            )
        case "query_monthly_trend":
            let result = AssistantMonthlyTrend.calculate(
                operation,
                store: store,
                now: now
            )
            guard result.issue == nil else { return nil }
            var snapshot = operation
            snapshot.period = nil
            snapshot.start = result.range?.start
            snapshot.end = result.range?.end
            return AssistantQueryContext(
                operationType: operation.type,
                kind: result.kind.rawValue,
                limit: operation.limit,
                start: result.range?.start,
                end: result.range?.end,
                month: nil,
                sourceOperation: snapshot
            )
        case "search_transactions":
            let range = AgentDateResolver.range(
                period: operation.period,
                start: operation.start,
                end: operation.end,
                now: now
            )
            return AssistantQueryContext(
                operationType: operation.type,
                kind: nil,
                limit: operation.limit,
                start: range?.start,
                end: range?.end,
                month: nil,
                sourceOperation: operation
            )
        default:
            return nil
        }
    }

    private func fullMonthRange(_ month: String) -> AgentDateRange? {
        guard let date = AppDate.parseMonth(month),
              let days = Calendar(identifier: .gregorian)
                .range(of: .day, in: .month, for: date)?.count else {
            return nil
        }
        return AgentDateRange(
            start: "\(month)-01",
            end: "\(month)-\(String(format: "%02d", days))"
        )
    }

    private func comparisonSummary(
        _ operations: [AssistantOperationDTO],
        store: any AssistantLedgerAccess
    ) -> String? {
        let summaries = operations.filter { $0.type == "query_summary" }
        guard summaries.count == 2,
              let kind = summaries[0].kind,
              kind == summaries[1].kind,
              kind == "expense" || kind == "income",
              let firstRange = AgentDateResolver.range(
                period: summaries[0].period,
                start: summaries[0].start,
                end: summaries[0].end,
                now: now
              ),
              let secondRange = AgentDateResolver.range(
                period: summaries[1].period,
                start: summaries[1].start,
                end: summaries[1].end,
                now: now
              ) else {
            return nil
        }

        let first = metricValue(firstRange, kind: kind, store: store)
        let second = metricValue(secondRange, kind: kind, store: store)
        let laterRange = firstRange.start >= secondRange.start ? firstRange : secondRange
        let earlierRange = firstRange.start >= secondRange.start ? secondRange : firstRange
        let later = firstRange.start >= secondRange.start ? first : second
        let earlier = firstRange.start >= secondRange.start ? second : first
        let label = kind == "expense" ? "支出" : "收入"
        let laterTitle = rangeTitle(laterRange)
        let earlierTitle = rangeTitle(earlierRange)

        let difference = later - earlier
        if difference == 0 {
            return "对比：\(laterTitle)\(label)与\(earlierTitle)持平，均为 ¥\(Money.display(later))。"
        }
        if earlier == 0 {
            return "对比：\(laterTitle)\(label)从 ¥0.00 变为 ¥\(Money.display(later))。"
        }
        let percent = Double(abs(difference)) / Double(earlier) * 100
        let verb = difference > 0 ? "增加" : "减少"
        return "对比：\(laterTitle)\(label)较\(earlierTitle)\(verb) ¥\(Money.display(abs(difference)))"
            + "（\(String(format: "%.1f", percent))%）。"
    }

    private func metricValue(_ range: AgentDateRange,
                             kind: String,
                             store: any AssistantLedgerAccess) -> Int {
        let value = store.summary(start: range.start, end: range.end)
        return kind == "income" ? value.income : value.expense
    }

    private func rangeTitle(_ range: AgentDateRange) -> String {
        range.start == range.end ? range.start : "\(range.start) 至 \(range.end)"
    }

    private func automaticPostFailure(
        for rejection: AssistantAutoPostRejection
    ) -> (message: String, reason: String) {
        switch rejection {
        case .missingAmount:
            return (
                "没有从当前消息里确认到入账金额。请直接写明金额，例如“午餐 25.5 元”。",
                "自动入账缺少当前消息金额依据"
            )
        case .ambiguousAmount:
            return (
                "金额里出现了多个、范围或口语小数值，无法确认唯一金额。"
                    + "请只写一个精确金额，例如“午餐 25.5 元”。",
                "自动入账金额存在歧义"
            )
        case .notAffirmative:
            return (
                "这句话包含假设、否定或非记录语气，已取消自动入账。"
                    + "请直接写“记一笔午餐 25 元”。",
                "自动入账不是肯定记录语句"
            )
        case .ambiguousDirection:
            return (
                "这句话同时出现了收入和支出语义，无法确认交易方向。"
                    + "请改成只描述一笔收入或一笔支出。",
                "自动入账交易方向不明确"
            )
        case .unsupportedDate:
            return (
                "时间表达还不够明确，已取消自动入账。请写明“今天”“昨天”或完整日期，"
                    + "例如“2026-10-15 午餐 25 元”。",
                "自动入账日期缺少明确日"
            )
        case .question:
            return (
                "看起来是在询问而不是明确记账，已取消自动入账。"
                    + "需要入账时请直接说“记一笔午餐 25 元”。",
                "自动入账被识别为询问"
            )
        case .notRecordIntent:
            return (
                "没有从这句话确认到明确的记账意图。请直接写“记一笔午餐 25 元”。",
                "自动入账缺少明确记录意图"
            )
        case .unsupportedTransactionType:
            return (
                "退款、转账等需要关联原交易或账户，请在对应页面处理。",
                "自动入账不支持独立退款或转账"
            )
        case .unconfiguredAccount:
            return (
                "识别到了尚未配置的付款账户。请先添加该账户，或直接使用现有账户名称重新记账。",
                "自动入账的付款账户尚未配置"
            )
        }
    }

    private func beginTask(question: String, resumeTaskId: String?) {
        if let resumeTaskId {
            task = AgentTask(
                id: resumeTaskId,
                question: question,
                status: .running,
                createdAt: Date().timeIntervalSince1970,
                finishedAt: nil,
                stepsUsed: 0,
                toolCalls: 0,
                answer: nil,
                failureReason: nil
            )
        } else {
            task = AgentTask(question: question)
            task?.status = .running
        }
        stepCount = 0
    }

    private func emit(_ kind: AgentStepType, _ text: String) {
        stepCount += 1
        task?.stepsUsed = stepCount
        onStep?(kind, text)
    }

    private func finishCompleted(_ text: String) -> AgentReply {
        emit(.assistantMessage, text)
        emit(.completed, "完成")
        task?.status = .completed
        task?.answer = text
        finishTask()
        return .text(text)
    }

    private func finishFailed(_ text: String, reason: String) -> AgentReply {
        emit(.failed, reason)
        task?.status = .failed
        task?.failureReason = reason
        finishTask()
        return .failed(text)
    }

    private func finishCancelled() -> AgentReply {
        let text = "已停止。"
        emit(.failed, "用户停止")
        task?.status = .cancelled
        task?.failureReason = "用户停止"
        finishTask()
        return .text(text)
    }

    private func finishTask() {
        task?.finishedAt = Date().timeIntervalSince1970
    }

    private func compactArguments(_ operation: AssistantOperationDTO) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(operation),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text.count <= 320 ? text : String(text.prefix(319)) + "…"
    }
}
