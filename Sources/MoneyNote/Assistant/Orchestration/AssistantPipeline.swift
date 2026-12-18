import Foundation

/// Assistant V2 主流程（工具代理版）：
/// 确定性追问/规则快速路径 → 否则进入有界工具代理循环（工具目录 Prompt + GBNF 工具调用）
/// → 代码强校验/写操作守卫 → 受控执行工具 → 事实后合成或确定性回答 → 一致性守卫。
/// 会话状态（上一轮查询条件、已执行工具）保存在代码中，模型每轮只拿到紧凑状态与工具结果摘要。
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
    private(set) var agentState: AssistantAgentState?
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
             history: [AssistantConversationTurn] = [],
             state: AssistantAgentState? = nil) async -> AgentReply {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else {
            return .failed("请输入想查询或记录的账目。")
        }

        beginTask(question: question, resumeTaskId: resumeTaskId)
        queryContext = nil
        let seedContext = context ?? state?.lastQueryContext
        if var existing = state {
            if let seedContext {
                existing.lastQueryContext = seedContext
            }
            agentState = existing
        } else if let seedContext {
            agentState = AssistantAgentState(
                lastQueryContext: seedContext,
                lastExecutedTools: [],
                updatedAt: now.timeIntervalSince1970
            )
        } else {
            agentState = nil
        }
        diagLog("AssistantPipeline", "run task=\(task?.id ?? "-") question=\(question.prefix(60))",
                category: .ai)
        DiagnosticLog.shared.flushNow()

        if isCancelled?() == true {
            return finishCancelled()
        }

        let route = AssistantRequestRouter.route(
            question,
            categories: store.categories
        )

        if let seedContext,
           let followUp = AssistantFollowUpIntentParser.parse(
               question,
               context: seedContext,
               categories: store.categories,
               accounts: store.accounts,
               now: now
           ) {
            emit(.toolCall, "理解请求：继承上一轮查询条件")
            return await runSingleBatch(
                followUp,
                source: .context,
                question: question,
                store: store,
                history: history
            )
        }
        if let ruleIntent = AssistantRuleIntentParser.parse(
            question,
            now: now,
            categories: store.categories,
            accounts: store.accounts
        ) {
            emit(.toolCall, "理解请求：命中确定性规则")
            return await runSingleBatch(
                ruleIntent,
                source: .rule,
                question: question,
                store: store,
                history: history
            )
        }
        if route == .general {
            return await runGeneralAnswer(question, history: history)
        }
        return await runModelToolLoop(
            question: question,
            store: store,
            history: history,
            seedContext: seedContext
        )
    }

    // MARK: - 执行批次

    private struct AgentBatch {
        var answers: [String] = []
        var completedOperations = 0
        var completedReadOperations = 0
        var readOperations: [AssistantOperationDTO] = []
        var operationsForScope: [AssistantOperationDTO] = []
        var observations: [AssistantToolObservation] = []
        var lastQueryContext: AssistantQueryContext?
    }

    private enum BatchStop {
        case done(AgentBatch)
        case finished(AgentReply)
    }

    private enum ValidationOutcome {
        case validated(AssistantIntentEnvelope)
        case rejected(AgentReply)
    }

    /// 工具代理有界循环：每轮模型只能从 `AssistantToolCatalog` 选工具；
    /// 只读工具执行后把精简观察记录回灌，最多 2 轮（深度思考）或 1 轮（普通）。
    /// 写工具必须单独一轮，执行后立即结束；任何工具调用都要经过强校验与自动入账守卫。
    private func runModelToolLoop(
        question: String,
        store: any AssistantLedgerAccess,
        history: [AssistantConversationTurn],
        seedContext: AssistantQueryContext?
    ) async -> AgentReply {
        let tools = AssistantToolCatalog.selection(for: question)
        let maxRounds = thinking ? 2 : 1
        let client = AssistantToolAgentClient(settings: settings)
        var accumulated = AgentBatch()
        var observations: [AssistantToolObservation] = []
        var activeContext = seedContext ?? agentState?.lastQueryContext
        var executedSignatures = Set<String>()
        var lastCommitID: String?
        emit(.toolCall, "理解请求：工具代理规划（最多 \(maxRounds) 轮）")

        rounds: for round in 0..<maxRounds {
            if isCancelled?() == true {
                return finishCancelled()
            }
            let isContinuation = round > 0
            let planned = await client.plan(
                question: question,
                currentBookName: store.currentBookName,
                categories: store.categories,
                accounts: store.accounts,
                history: history,
                queryContext: activeContext,
                tools: tools,
                observations: observations,
                isContinuation: isContinuation,
                now: now,
                onPartial: { [weak self] _ in
                    self?.onPartial?("正在理解你的请求…")
                },
                onThinking: { _ in },
                isCancelled: { [weak self] in self?.isCancelled?() ?? false }
            )

            switch planned {
            case .failure(let error):
                if error == .cancelled {
                    return finishCancelled()
                }
                if isContinuation, accumulated.completedOperations > 0 {
                    diagLog(
                        "AssistantPipeline",
                        "后续工具规划失败，使用已取得事实：\(error.localizedDescription)",
                        category: .ai,
                        level: .warn
                    )
                    break rounds
                }
                return await handleModelPlanningFailure(
                    error,
                    question: question,
                    context: activeContext,
                    store: store,
                    history: history
                )
            case .success(let plan):
                if round == 0, !plan.thinking.isEmpty {
                    emit(.thinking, "已完成请求理解")
                }
                switch plan.response {
                case .reply(let rawReply):
                    // 已有工具事实时，后续轮次的澄清不能覆盖已经查到的结果。
                    if isContinuation, accumulated.completedOperations > 0 {
                        break rounds
                    }
                    guard let clarification = AssistantIntentParser.safeLedgerClarification(
                        for: rawReply
                    ) else {
                        // 模型自己判断本轮不需要查询账本（例如被关键词误分到账本路由的通用问题）。
                        // 不在账本路由里直接采用模型的自然语言回复，改走通用回答。
                        diagLog(
                            "AssistantPipeline",
                            "模型未生成账本工具调用且回复不符合澄清格式，转入通用回答",
                            category: .ai,
                            level: .warn
                        )
                        return await runGeneralAnswer(question, history: history)
                    }
                    emit(.toolCall, "澄清请求")
                    return finishCompleted(clarification)

                case .calls(let calls):
                    if calls.isEmpty {
                        if accumulated.completedOperations > 0 {
                            break rounds
                        }
                        let message = "没有识别出要执行的查账或记账操作。"
                        emit(.validationError, message)
                        return finishFailed(message, reason: "空操作")
                    }
                    let resolvedEnvelope = AssistantIntentContextResolver.resolve(
                        AssistantIntentEnvelope(operations: calls),
                        context: activeContext
                    )
                    let validated: AssistantIntentEnvelope
                    switch validatedForExecution(
                        resolvedEnvelope,
                        question: question,
                        sourceIsRule: false,
                        store: store
                    ) {
                    case .validated(let operations):
                        validated = operations
                    case .rejected(let reply):
                        // validatedForExecution 已经发出失败步骤并结束任务，不能再用旧事实覆盖状态。
                        return reply
                    }

                    let readCount = validated.operations.filter {
                        AssistantReadFactBuilder.isReadOperation($0.type)
                    }.count
                    let predictedSynthesis = AssistantRequestRouter.shouldSynthesizeAnswer(
                        question: question,
                        readOperationCount: readCount,
                        completedOperationCount: validated.operations.count,
                        thinking: thinking
                    )
                    let enriched = predictedSynthesis
                        ? AssistantSynthesisEnricher.enrich(
                            validated.operations,
                            question: question,
                            thinking: thinking
                        )
                        : validated.operations

                    // 跨轮去重：同一只读工具与参数只执行一次，避免模型重复调用浪费上下文。
                    var operationsToExecute: [AssistantOperationDTO] = []
                    for operation in enriched {
                        if AssistantReadFactBuilder.isReadOperation(operation.type) {
                            let signature = canonicalOperationSignature(operation)
                            guard executedSignatures.insert(signature).inserted else { continue }
                        }
                        operationsToExecute.append(operation)
                    }
                    guard !operationsToExecute.isEmpty else {
                        if accumulated.completedOperations > 0 {
                            break rounds
                        }
                        let message = "没有识别出新的查询或记账操作。"
                        emit(.validationError, message)
                        return finishFailed(message, reason: "重复或空操作")
                    }

                    var executor = AssistantOperationExecutor(
                        now: now,
                        captureLocation: captureLocation
                    )
                    let stop = await executeOperations(
                        operationsToExecute,
                        store: store,
                        executor: &executor,
                        lastCommitID: &lastCommitID,
                        requestKeyPrefix: "model:\(round)"
                    )
                    let batch: AgentBatch
                    switch stop {
                    case .finished(let reply):
                        return reply
                    case .done(let done):
                        batch = done
                    }
                    merge(batch, into: &accumulated)
                    observations.append(contentsOf: batch.observations)
                    if let nextContext = batch.lastQueryContext {
                        activeContext = nextContext
                    }
                    let hasWrite = operationsToExecute.contains {
                        AssistantToolCatalog.spec(named: $0.type)?.kind == .write
                    }
                    if hasWrite || round == maxRounds - 1 {
                        break rounds
                    }
                }
            }
        }
        return await finalizeBatch(
            accumulated,
            question: question,
            store: store,
            history: history
        )
    }

    private func runSingleBatch(
        _ envelope: AssistantIntentEnvelope,
        source: IntentSource,
        question: String,
        store: any AssistantLedgerAccess,
        history: [AssistantConversationTurn]
    ) async -> AgentReply {
        let validated: AssistantIntentEnvelope
        switch validatedForExecution(
            envelope,
            question: question,
            sourceIsRule: source == .rule,
            store: store
        ) {
        case .validated(let operations):
            validated = operations
        case .rejected(let reply):
            return reply
        }

        let predictedSynthesis = AssistantRequestRouter.shouldSynthesizeAnswer(
            question: question,
            readOperationCount: validated.operations.filter {
                AssistantReadFactBuilder.isReadOperation($0.type)
            }.count,
            completedOperationCount: validated.operations.count,
            thinking: thinking
        )
        let operationsToRun = predictedSynthesis
            ? AssistantSynthesisEnricher.enrich(
                validated.operations,
                question: question,
                thinking: thinking
            )
            : validated.operations

        var executor = AssistantOperationExecutor(
            now: now,
            captureLocation: captureLocation
        )
        var lastCommitID: String?
        let stop = await executeOperations(
            operationsToRun,
            store: store,
            executor: &executor,
            lastCommitID: &lastCommitID,
            requestKeyPrefix: "single"
        )
        switch stop {
        case .finished(let reply):
            return reply
        case .done(let batch):
            return await finalizeBatch(
                batch,
                question: question,
                store: store,
                history: history
            )
        }
    }

    /// 统一的写前/执行前强校验：结构规范化、写操作必须独立、新增交易自动入账守卫。
    private func validatedForExecution(
        _ envelope: AssistantIntentEnvelope,
        question: String,
        sourceIsRule: Bool,
        store: any AssistantLedgerAccess
    ) -> ValidationOutcome {
        var validated: AssistantIntentEnvelope
        do {
            validated = try AssistantIntentValidator.validate(envelope)
        } catch {
            emit(.validationError, error.message)
            let prefix = sourceIsRule ? "没能可靠解析这个请求：" : "模型给出的操作未通过校验："
            return .rejected(finishFailed(prefix + error.message, reason: error.code))
        }
        if validated.operations.count == 1,
           let add = validated.operations.first,
           add.type == "add_transaction" {
            let decision = AssistantAutoPostGuard.decision(
                add,
                question: question,
                sourceIsRule: sourceIsRule,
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
                    return .rejected(finishFailed(
                        "自动入账的字段未通过校验：" + error.message,
                        reason: error.code
                    ))
                }
            case .rejected(let rejection):
                let failure = automaticPostFailure(for: rejection)
                emit(.validationError, failure.message)
                return .rejected(finishFailed(failure.message, reason: failure.reason))
            }
        }
        return .validated(validated)
    }

    private func executeOperations(
        _ operations: [AssistantOperationDTO],
        store: any AssistantLedgerAccess,
        executor: inout AssistantOperationExecutor,
        lastCommitID: inout String?,
        requestKeyPrefix: String
    ) async -> BatchStop {
        var batch = AgentBatch()
        for (operationIndex, operation) in operations.enumerated() {
            if isCancelled?() == true {
                return .finished(finishCancelled())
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
                requestKey: "assistant:\(task?.id ?? "task"):\(requestKeyPrefix):\(operationIndex)"
            )
            if let receipt = executor.lastCommitReceipt,
               lastCommitID != receipt.commitID {
                lastCommitID = receipt.commitID
                onCommit?(receipt)
            }

            switch outcome {
            case .completed(let text):
                batch.completedOperations += 1
                batch.operationsForScope.append(operation)
                if AssistantReadFactBuilder.isReadOperation(operation.type) {
                    batch.completedReadOperations += 1
                    batch.readOperations.append(operation)
                }
                let nextContext = makeQueryContext(operation, store: store)
                if let nextContext {
                    batch.lastQueryContext = nextContext
                    queryContext = nextContext
                }
                recordExecutedOperation(operation.type, context: nextContext)
                if !isReply {
                    emit(.toolResult, text)
                }
                batch.answers.append(text)
                batch.observations.append(AssistantToolObservation(tool: operation.type, summary: text))
            case .clarification(let text):
                emit(.toolResult, text)
                batch.answers.append(text)
                return .finished(finishCompleted(batch.answers.joined(separator: "\n\n")))
            case .cancelled(let text):
                emit(.toolResult, text)
                task?.status = .cancelled
                task?.failureReason = text
                finishTask()
                return .finished(.text(text))
            case .failed(let text):
                emit(.failed, text)
                batch.answers.append(text)
                return .finished(finishFailed(
                    batch.answers.joined(separator: "\n\n"),
                    reason: "操作执行失败"
                ))
            }
        }
        return .done(batch)
    }

    private func merge(_ batch: AgentBatch, into total: inout AgentBatch) {
        total.answers.append(contentsOf: batch.answers)
        total.completedOperations += batch.completedOperations
        total.completedReadOperations += batch.completedReadOperations
        total.readOperations.append(contentsOf: batch.readOperations)
        total.operationsForScope.append(contentsOf: batch.operationsForScope)
        total.observations.append(contentsOf: batch.observations)
        if let context = batch.lastQueryContext {
            total.lastQueryContext = context
        }
    }

    private func finalizeBatch(
        _ batch: AgentBatch,
        question: String,
        store: any AssistantLedgerAccess,
        history: [AssistantConversationTurn]
    ) async -> AgentReply {
        guard batch.completedOperations > 0 else {
            return finishFailed("没有执行任何操作。", reason: "空操作")
        }

        var finalText = batch.answers.joined(separator: "\n\n")
        let shouldSynthesize = AssistantRequestRouter.shouldSynthesizeAnswer(
            question: question,
            readOperationCount: batch.completedReadOperations,
            completedOperationCount: batch.completedOperations,
            thinking: thinking
        )
        let factSnapshots = AssistantReadFactBuilder.buildAll(
            for: batch.readOperations,
            store: store,
            now: now,
            maxCharacters: AssistantAnswerPromptBuilder.maxFactsCharacters
        )
        if shouldSynthesize,
           batch.completedReadOperations == batch.completedOperations,
           factSnapshots.count == batch.completedReadOperations {
            emit(.thinking, "正在综合账本事实")
            let wrappedFacts = AssistantReadFactBuilder.encodedFactsJSON(factSnapshots)
            let synthesized = await AssistantAnswerModelClient(settings: settings).synthesizeLedgerAnswer(
                question: question,
                factsJSON: wrappedFacts,
                currentBookName: store.currentBookName,
                queryScope: queryScopeText(batch.operationsForScope),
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
                    finalText = batch.answers.joined(separator: "\n\n")
                } else {
                    finalText = answer.text
                }
            case .failure(.cancelled):
                return finishCancelled()
            case .failure(let error):
                emit(.validationError, "综合回答暂不可用，已保留查询结果：\(error.localizedDescription)")
            }
        }
        if !shouldSynthesize || finalText == batch.answers.joined(separator: "\n\n") {
            if let comparison = comparisonSummary(batch.operationsForScope, store: store) {
                finalText += "\n\n" + comparison
            }
        }
        return finishCompleted(finalText)
    }

    private func handleModelPlanningFailure(
        _ error: AssistantIntentModelError,
        question: String,
        context: AssistantQueryContext?,
        store: any AssistantLedgerAccess,
        history: [AssistantConversationTurn]
    ) async -> AgentReply {
        switch error {
        case .cancelled:
            return finishCancelled()
        case .aiDisabled:
            let message = AssistantIntentModelError.aiDisabled.localizedDescription
            emit(.validationError, message)
            return finishFailed(message, reason: "AI 模式已关闭")
        case .modelUnavailable:
            let message = AssistantIntentModelError.modelUnavailable.localizedDescription
            emit(.validationError, message)
            return finishFailed(message, reason: "没有可用的 AI 模型")
        case .emptyOutput:
            let message = "模型没有返回可用结果。可以先用固定按钮或手动记账，也可以换成“上个月开销多少”这类明确说法。"
            emit(.validationError, message)
            return finishFailed(message, reason: "模型空输出")
        case .incompleteOutput(let reason):
            let message = "模型没有完整理解这句话（\(AssistantIntentModelError.incompleteOutput(reason).localizedDescription)）"
            emit(.validationError, message)
            return finishFailed(message, reason: "模型输出未完成")
        case .parseFailed(let parseError, _):
            if let context,
               let fallback = AssistantFollowUpIntentParser.failedModelFallback(
                   question: question,
                   context: context
               ) {
                diagLog(
                    "AssistantPipeline",
                    "模型工具调用解析失败，按上一轮查询上下文退回明细查询",
                    category: .ai,
                    level: .warn
                )
                emit(.toolCall, "理解请求：退回上一轮查询条件")
                return await runSingleBatch(
                    fallback,
                    source: .context,
                    question: question,
                    store: store,
                    history: history
                )
            }
            let message = "我没能可靠理解这句话（\(parseError.localizedDescription)）。"
                + "请换成“上个月开销多少”或“昨天午餐 25 元”这类明确说法。"
            emit(.validationError, message)
            return finishFailed(message, reason: parseError.localizedDescription)
        }
    }

    private func recordExecutedOperation(_ tool: String, context: AssistantQueryContext?) {
        var state = agentState ?? AssistantAgentState()
        state.recordQuery(context, tools: [tool], at: now.timeIntervalSince1970)
        agentState = state
    }

    private func canonicalOperationSignature(_ operation: AssistantOperationDTO) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(operation),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return operation.type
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
