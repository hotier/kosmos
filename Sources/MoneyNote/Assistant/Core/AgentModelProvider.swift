import Foundation

/// Assistant 单次模型调用的只读路由。
///
/// 统一职责：
/// - 按 engineChain 顺序选择可回答的模型；
/// - 只转发结构化的思考/回答事件，不在这里猜测模型标签；
/// - 输出被 token 预算截断或只产生思考时，用同一模型做一次关闭思考的短回答恢复；
/// - 恢复仍失败时保留真实停止原因，绝不把半截回答标记为成功。
@MainActor
enum AgentModelProvider {
    static let generalRecoveryInstruction = """
    上一次输出未形成可交付的最终回答。请忽略此前的分析过程，直接输出面向用户的最终结论：不要继续思考，不要复述提示词、角色设定、约束、字段名或内部英文分析，不要出现 Thinking Process、Analysis、Role、Constraints；先给结论，最多三点，总字数不超过 250 字。
    """

    static let structuredRecoveryInstruction = """
    上一次输出因长度限制未完成。请只输出一个完整、合法的 JSON 对象，不要输出 Markdown 代码块、解释或思考过程；保留必要字段，省略可选的长文本。
    """

    private struct Attempt {
        var completion: ModelGenerationCompletion
        var answer: String
    }

    static func streamAnswer(
        _ prompt: String,
        settings: AISettings,
        thinking: Bool,
        grammar: String? = nil,
        budget: ModelGenerationBudget? = nil,
        recoveryInstruction: String? = nil
    ) -> AsyncStream<ModelStreamEvent> {
        let requestedBudget = budget
            ?? (grammar != nil ? .structured : (thinking ? .deepAnswer : .fastAnswer))
        let resolvedRecoveryInstruction = recoveryInstruction
            ?? (grammar != nil
                ? structuredRecoveryInstruction
                : generalRecoveryInstruction)

        diagLog(
            "AgentModelProvider",
            "streamAnswer 进入 prompt=\(prompt.count)字 thinking=\(thinking) "
                + "grammar=\(grammar != nil) budget=\(requestedBudget.maxOutputTokens)",
            category: .ai
        )
        DiagnosticLog.shared.flushNow()

        return AsyncStream { continuation in
            let worker = Task.detached {
                diagLog("AgentModelProvider", "streamAnswer Task 启动", category: .ai)
                DiagnosticLog.shared.flushNow()
                let chain = await MainActor.run {
                    LocalAIRouter.answeringEngineChain(settings: settings)
                }
                await MainActor.run {
                    diagLog("AgentModelProvider", "engineChain=\(chain.count) 个", category: .ai)
                    DiagnosticLog.shared.flushNow()
                }

                var lastCompletion: ModelGenerationCompletion?
                for engine in chain {
                    guard !Task.isCancelled else { break }
                    guard engine.supportsAnswering else {
                        diagLog(
                            "AgentModelProvider",
                            "跳过不支持问答的引擎 \(engine.kind.rawValue)",
                            category: .ai
                        )
                        continue
                    }
                    let available = await engine.isAvailable()
                    guard !Task.isCancelled else { break }
                    diagLog(
                        "AgentModelProvider",
                        "engine \(engine.kind.rawValue) isAvailable=\(available)",
                        category: .ai
                    )
                    DiagnosticLog.shared.flushNow()
                    guard available else { continue }

                    let first = await runAttempt(
                        engine: engine,
                        prompt: prompt,
                        thinking: thinking,
                        grammar: grammar,
                        budget: requestedBudget,
                        continuation: continuation
                    )
                    guard !Task.isCancelled else {
                        lastCompletion = cancelledCompletion(merging: first.completion)
                        break
                    }

                    let firstReason = first.completion.finishReason
                    diagLog(
                        "AgentModelProvider",
                        "engine \(engine.kind.rawValue) 首次结束 reason=\(firstReason.rawValue) "
                            + "answer=\(first.answer.count)字",
                        category: .ai
                    )
                    DiagnosticLog.shared.flushNow()

                    if firstReason == .cancelled {
                        lastCompletion = first.completion
                        break
                    }
                    if firstReason.isComplete, !first.answer.isEmpty {
                        continuation.yield(.completed(first.completion))
                        continuation.finish()
                        return
                    }
                    if firstReason == .failed {
                        lastCompletion = first.completion
                        if !first.answer.isEmpty {
                            continuation.yield(.resetAnswer)
                        }
                        continue
                    }

                    // 到这里说明：长度/思考预算截断，或完整结束但没有正文。
                    // 先清掉可能已经流出的半截正文，再用同一模型关闭思考短答一次。
                    if !first.answer.isEmpty {
                        continuation.yield(.resetAnswer)
                    }
                    let isStructured = grammar != nil
                        || requestedBudget == .structured
                    let recoveryBudget: ModelGenerationBudget =
                        isStructured ? .structured : .compactRecovery
                    let recoveryPrompt = prompt
                        + "\n\n"
                        + resolvedRecoveryInstruction
                    diagLog(
                        "AgentModelProvider",
                        "engine \(engine.kind.rawValue) 启动短回答恢复 "
                            + "budget=\(recoveryBudget.maxOutputTokens)",
                        category: .ai
                    )
                    DiagnosticLog.shared.flushNow()
                    let second = await runAttempt(
                        engine: engine,
                        prompt: recoveryPrompt,
                        thinking: false,
                        grammar: grammar,
                        budget: recoveryBudget,
                        continuation: continuation
                    )
                    guard !Task.isCancelled else {
                        lastCompletion = cancelledCompletion(merging: second.completion)
                        break
                    }

                    let mergedUsage = first.completion.usage
                        .merged(with: second.completion.usage)
                    let secondReason = second.completion.finishReason
                    diagLog(
                        "AgentModelProvider",
                        "engine \(engine.kind.rawValue) 恢复结束 reason=\(secondReason.rawValue) "
                            + "answer=\(second.answer.count)字",
                        category: .ai
                    )
                    DiagnosticLog.shared.flushNow()

                    if secondReason == .cancelled {
                        lastCompletion = ModelGenerationCompletion(
                            finishReason: .cancelled,
                            usage: mergedUsage
                        )
                        break
                    }
                    if secondReason.isComplete, !second.answer.isEmpty {
                        lastCompletion = ModelGenerationCompletion(
                            finishReason: .endOfGeneration,
                            usage: mergedUsage,
                            recoveryUsed: true
                        )
                        continuation.yield(.completed(lastCompletion!))
                        continuation.finish()
                        return
                    }

                    // 恢复也失败：清掉恢复过程中可能产生的半截正文。
                    if !second.answer.isEmpty {
                        continuation.yield(.resetAnswer)
                    }
                    if secondReason == .failed {
                        lastCompletion = ModelGenerationCompletion(
                            finishReason: .failed,
                            usage: mergedUsage
                        )
                        continue
                    }

                    // 两次都被截断：对调用方报告真实的未完成原因。
                    let finalReason: ModelGenerationFinishReason =
                        secondReason.isComplete ? firstReason : secondReason
                    lastCompletion = ModelGenerationCompletion(
                        finishReason: finalReason,
                        usage: mergedUsage
                    )
                    continuation.yield(.completed(lastCompletion!))
                    continuation.finish()
                    return
                }

                if Task.isCancelled {
                    lastCompletion = cancelledCompletion(merging: lastCompletion)
                }
                let completion = lastCompletion ?? ModelGenerationCompletion(
                    finishReason: Task.isCancelled ? .cancelled : .failed,
                    usage: .zero
                )
                diagLog(
                    "AgentModelProvider",
                    "streamAnswer 结束 reason=\(completion.finishReason.rawValue) "
                        + "recovery=\(completion.recoveryUsed)",
                    category: .ai
                )
                DiagnosticLog.shared.flushNow()
                continuation.yield(.completed(completion))
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in
                worker.cancel()
            }
        }
    }

    static func hasAvailableEngine(settings: AISettings) async -> Bool {
        for engine in LocalAIRouter.answeringEngineChain(settings: settings) {
            if engine.supportsAnswering, await engine.isAvailable() { return true }
        }
        return false
    }

    /// 诊断页展示用的模型标识：云端优先模式下显示实际会先调用的云端模型名。
    static func traceModelID(settings: AISettings) -> String? {
        switch settings.mode {
        case .cloud:
            let name = settings.cloudModel.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "云端模型" : name
        case .auto:
            if CloudChatEngine(settings: settings).isConfigured {
                let name = settings.cloudModel.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? "云端模型" : name
            }
            return settings.selectedModelId
        default:
            return settings.selectedModelId
        }
    }

    private nonisolated static func cancelledCompletion(
        merging completion: ModelGenerationCompletion?
    ) -> ModelGenerationCompletion {
        ModelGenerationCompletion(
            finishReason: .cancelled,
            usage: completion?.usage ?? .zero,
            recoveryUsed: completion?.recoveryUsed ?? false
        )
    }

    /// 消费一次模型调用：思考/正文增量实时转发，最终完成信息由本函数保存，
    /// 由路由决定是直接交付、清空重试，还是保留真实未完成原因。
    private nonisolated static func runAttempt(
        engine: any LocalAIEngine,
        prompt: String,
        thinking: Bool,
        grammar: String?,
        budget: ModelGenerationBudget,
        continuation: AsyncStream<ModelStreamEvent>.Continuation
    ) async -> Attempt {
        var answer = ""
        var completion: ModelGenerationCompletion?
        var consumerTerminated = false
        var reasoningLoopDetected = false
        var metaAnswerDetected = false
        var reasoningLoop = ModelReasoningLoopDetector()
        var answerGate = ModelAnswerQualityGate()
        let watchesReasoningLoop = thinking

        let stream = engine.answerEvents(
            prompt,
            thinking: thinking,
            grammar: grammar,
            budget: budget
        )
        attemptLoop: for await event in stream {
            if Task.isCancelled {
                consumerTerminated = true
                break
            }
            switch event {
            case .reasoningDelta(let delta):
                guard !delta.isEmpty else { continue }
                if watchesReasoningLoop, reasoningLoop.consume(delta) {
                    reasoningLoopDetected = true
                    diagLog(
                        "AgentModelProvider",
                        "检测到思考内容复读，提前结束本次思考并转入短回答恢复",
                        category: .ai,
                        level: .warn
                    )
                    break attemptLoop
                }
                if case .terminated = continuation.yield(.reasoningDelta(delta)) {
                    consumerTerminated = true
                    break attemptLoop
                }
            case .answerDelta(let delta):
                guard !delta.isEmpty else { continue }
                answer += delta
                if answerGate.consume(delta) {
                    metaAnswerDetected = true
                    answer = ""
                    diagLog(
                        "AgentModelProvider",
                        "正文出现内部思考/提示词回声，清空正文并转入短回答恢复",
                        category: .ai,
                        level: .warn
                    )
                    if case .terminated = continuation.yield(.resetAnswer) {
                        consumerTerminated = true
                    }
                    break attemptLoop
                }
                if case .terminated = continuation.yield(.answerDelta(delta)) {
                    consumerTerminated = true
                    break attemptLoop
                }
            case .resetAnswer:
                answer = ""
                if case .terminated = continuation.yield(.resetAnswer) {
                    consumerTerminated = true
                    break attemptLoop
                }
            case .completed(let value):
                completion = value
            }
        }

        if Task.isCancelled || consumerTerminated {
            completion = ModelGenerationCompletion(
                finishReason: .cancelled,
                usage: completion?.usage ?? .zero,
                recoveryUsed: completion?.recoveryUsed ?? false
            )
        } else if reasoningLoopDetected || metaAnswerDetected {
            completion = ModelGenerationCompletion(
                finishReason: .reasoningBudgetExceeded,
                usage: completion?.usage ?? .zero,
                recoveryUsed: false
            )
        } else if completion == nil {
            completion = ModelGenerationCompletion(
                finishReason: .failed,
                usage: .zero
            )
        }
        return Attempt(
            completion: completion ?? ModelGenerationCompletion(
                finishReason: .failed,
                usage: .zero
            ),
            answer: answer.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}
