import Foundation

struct AssistantModelInterpretation: Equatable, Sendable {
    let envelope: AssistantIntentEnvelope
    let rawOutput: String
    let thinking: String
}

enum AssistantIntentModelError: Error, Equatable, LocalizedError, Sendable {
    case aiDisabled
    case modelUnavailable
    case emptyOutput
    case cancelled
    case incompleteOutput(ModelGenerationFinishReason)
    case parseFailed(error: AssistantIntentParseError, rawOutput: String)

    var errorDescription: String? {
        switch self {
        case .aiDisabled:
            return "AI 模式已关闭：请在「设置 → AI 记账」选择「本地」、「云端」或「自动」后再试。"
        case .modelUnavailable:
            return "当前没有可用的 AI 模型：请先下载离线模型，或在「设置 → AI 记账」配置云端 API Key。"
        case .emptyOutput:
            return "本地模型没有返回内容"
        case .cancelled:
            return "已停止理解"
        case .incompleteOutput(let reason):
            switch reason {
            case .contextExhausted:
                return "本次描述超出模型上下文，指令没有生成完整。请精简后重试。"
            case .maxTokens, .reasoningBudgetExceeded:
                return "模型生成指令时达到长度上限。请缩短描述后重试。"
            default:
                return "模型没有完整生成操作指令，请重试。"
            }
        case .parseFailed(let error, _):
            return error.localizedDescription
        }
    }
}

/// 单次模型调用：问题 + 上一轮查询状态 → 紧凑 Prompt → 语法约束的结构化事件流 → 结构化意图。
/// 意图解析始终关闭思考并使用固定短预算；本地模型使用 GBNF 语法在解码层保证输出是
/// 合法 `{"operations":[...]}` JSON；首次解析失败时带同一语法做一次短重试。
@MainActor
struct AssistantIntentModelClient {
    let settings: AISettings

    init(settings: AISettings) {
        self.settings = settings
    }

    private struct AttemptOutcome {
        var envelope: AssistantIntentEnvelope?
        var answer: String
        var thinking: String
        var error: AssistantIntentModelError?
        var parseError: AssistantIntentParseError?
    }

    func interpret(
        question: String,
        currentBookName: String = "",
        categories: [Category] = [],
        accounts: [Account] = [],
        history: [AssistantConversationTurn] = [],
        queryContext: AssistantQueryContext? = nil,
        now: Date = Date(),
        onPartial: ((String) -> Void)? = nil,
        onThinking: ((String) -> Void)? = nil,
        isCancelled: (() -> Bool)? = nil
    ) async -> Result<AssistantModelInterpretation, AssistantIntentModelError> {
        #if DEBUG
        let trace = DebugAITraceStore.shared.begin(
            kind: .assistantIntent,
            modelID: AgentModelProvider.traceModelID(settings: settings),
            stage: .preparing
        )
        func finishTrace(
            _ status: DebugAITraceStatus,
            rawOutput: String,
            thinking: String,
            parsedCount: Int? = nil,
            error: String? = nil
        ) {
            let stage: DebugAITraceStage
            switch status {
            case .succeeded: stage = .completed
            case .cancelled: stage = .cancelled
            case .failed, .unavailable, .running: stage = .failed
            }
            DebugAITraceStore.shared.finish(
                trace,
                status: status,
                stage: stage,
                rawOutput: rawOutput.isEmpty ? nil : rawOutput,
                thinking: thinking.isEmpty ? nil : thinking,
                parsedCount: parsedCount,
                error: error
            )
        }
        #endif
        if settings.mode == .off {
            #if DEBUG
            finishTrace(.unavailable, rawOutput: "", thinking: "", error: "AI 模式已关闭")
            #endif
            return .failure(.aiDisabled)
        }
        guard await AgentModelProvider.hasAvailableEngine(settings: settings) else {
            #if DEBUG
            finishTrace(
                .unavailable,
                rawOutput: "",
                thinking: "",
                error: "当前没有可用的对话模型"
            )
            #endif
            return .failure(.modelUnavailable)
        }
        let prompt = AssistantPromptBuilder.build(
            question: question,
            currentBookName: currentBookName,
            categories: categories,
            accounts: accounts,
            history: history,
            queryContext: queryContext,
            now: now
        )
        #if DEBUG
        DebugAITraceStore.shared.transition(trace, to: .streaming)
        #endif

        var outcome = await runAttempt(
            prompt: prompt,
            question: question,
            categories: categories,
            onPartial: onPartial,
            onThinking: onThinking,
            isCancelled: isCancelled
        )

        // 解析失败：带同一语法与严格重试指令再试一次；取消不重试。
        if outcome.envelope == nil, let parseError = outcome.parseError {
            diagLog(
                "AssistantIntentModelClient",
                "意图 JSON 解析失败，启用语法约束重试: \(parseError.localizedDescription)",
                category: .ai,
                level: .warn
            )
            DiagnosticLog.shared.flushNow()
            let retryPrompt = prompt + "\n\n" + AssistantIntentGrammar.retryInstruction
            let retry = await runAttempt(
                prompt: retryPrompt,
                question: question,
                categories: categories,
                onPartial: onPartial,
                onThinking: onThinking,
                isCancelled: isCancelled
            )
            if let envelope = retry.envelope {
                outcome = AttemptOutcome(
                    envelope: envelope,
                    answer: retry.answer.isEmpty ? outcome.answer : retry.answer,
                    thinking: retry.thinking.isEmpty ? outcome.thinking : retry.thinking,
                    error: nil,
                    parseError: nil
                )
            } else if retry.error != nil {
                // 重试被取消/无输出等：返回重试阶段的真实错误。
                outcome = retry
            } else if let retryParseError = retry.parseError {
                outcome = AttemptOutcome(
                    envelope: nil,
                    answer: retry.answer.isEmpty ? outcome.answer : retry.answer,
                    thinking: retry.thinking.isEmpty ? outcome.thinking : retry.thinking,
                    error: nil,
                    parseError: retryParseError
                )
            }
        }

        #if DEBUG
        DebugAITraceStore.shared.transition(trace, to: .parsing)
        #endif

        if let envelope = outcome.envelope {
            #if DEBUG
            finishTrace(
                .succeeded,
                rawOutput: outcome.answer,
                thinking: outcome.thinking,
                parsedCount: envelope.operations.count
            )
            #endif
            return .success(AssistantModelInterpretation(
                envelope: envelope,
                rawOutput: outcome.answer,
                thinking: outcome.thinking
            ))
        }
        if let error = outcome.error {
            let status: DebugAITraceStatus = error == .cancelled ? .cancelled : .failed
            #if DEBUG
            finishTrace(
                status,
                rawOutput: outcome.answer,
                thinking: outcome.thinking,
                error: error.localizedDescription
            )
            #endif
            return .failure(error)
        }
        let error = outcome.parseError ?? .jsonNotFound
        #if DEBUG
        finishTrace(
            .failed,
            rawOutput: outcome.answer,
            thinking: outcome.thinking,
            error: error.localizedDescription
        )
        #endif
        return .failure(.parseFailed(error: error, rawOutput: outcome.answer))
    }

    func interpretThrowing(
        question: String,
        currentBookName: String = "",
        categories: [Category] = [],
        accounts: [Account] = [],
        history: [AssistantConversationTurn] = [],
        queryContext: AssistantQueryContext? = nil,
        now: Date = Date(),
        onPartial: ((String) -> Void)? = nil,
        onThinking: ((String) -> Void)? = nil,
        isCancelled: (() -> Bool)? = nil
    ) async throws -> AssistantModelInterpretation {
        switch await interpret(
            question: question,
            currentBookName: currentBookName,
            categories: categories,
            accounts: accounts,
            history: history,
            queryContext: queryContext,
            now: now,
            onPartial: onPartial,
            onThinking: onThinking,
            isCancelled: isCancelled
        ) {
        case .success(let result):
            return result
        case .failure(let error):
            throw error
        }
    }

    /// 单次模型调用：收集回答通道并按意图契约解析，不做 UI/轨迹副作用。
    private func runAttempt(
        prompt: String,
        question: String,
        categories: [Category],
        onPartial: ((String) -> Void)?,
        onThinking: ((String) -> Void)?,
        isCancelled: (() -> Bool)?
    ) async -> AttemptOutcome {
        let stream = AgentModelProvider.streamAnswer(
            prompt,
            settings: settings,
            thinking: false,
            grammar: AssistantIntentGrammar.envelope,
            budget: .structured,
            recoveryInstruction: AgentModelProvider.structuredRecoveryInstruction
        )

        var answer = ""
        var thinking = ""
        var lastAnswer = ""
        var lastThinking = ""
        var completion: ModelGenerationCompletion?

        for await event in stream {
            if isCancelled?() == true || Task.isCancelled {
                return AttemptOutcome(
                    envelope: nil,
                    answer: lastAnswer,
                    thinking: lastThinking,
                    error: .cancelled,
                    parseError: nil
                )
            }

            switch event {
            case .reasoningDelta(let delta):
                guard !delta.isEmpty else { continue }
                thinking += delta
                if thinking != lastThinking {
                    lastThinking = thinking
                    onThinking?(lastThinking)
                }
            case .answerDelta(let delta):
                guard !delta.isEmpty else { continue }
                answer += delta
                if answer != lastAnswer {
                    lastAnswer = answer
                    onPartial?(lastAnswer)
                }
            case .resetAnswer:
                answer = ""
                if !lastAnswer.isEmpty {
                    lastAnswer = ""
                    onPartial?("")
                }
            case .completed(let value):
                completion = value
            }
        }

        if isCancelled?() == true || Task.isCancelled {
            return AttemptOutcome(
                envelope: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .cancelled,
                parseError: nil
            )
        }

        guard let finalCompletion = completion else {
            return AttemptOutcome(
                envelope: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .incompleteOutput(.failed),
                parseError: nil
            )
        }
        diagLog(
            "AssistantIntentModelClient",
            "模型结束 reason=\(finalCompletion.finishReason.rawValue) "
                + "recovery=\(finalCompletion.recoveryUsed) answer=\(lastAnswer.count)字",
            category: .ai
        )
        if finalCompletion.finishReason == .cancelled {
            return AttemptOutcome(
                envelope: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .cancelled,
                parseError: nil
            )
        }
        guard finalCompletion.finishReason.isComplete else {
            return AttemptOutcome(
                envelope: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .incompleteOutput(finalCompletion.finishReason),
                parseError: nil
            )
        }

        let visibleAnswer = lastAnswer
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !visibleAnswer.isEmpty else {
            return AttemptOutcome(
                envelope: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .emptyOutput,
                parseError: nil
            )
        }

        switch AssistantIntentParser.parse(visibleAnswer) {
        case .success(let envelope):
            return AttemptOutcome(
                envelope: envelope,
                answer: visibleAnswer,
                thinking: lastThinking,
                error: nil,
                parseError: nil
            )
        case .failure(let error):
            if let fallback = AssistantIntentParser.plainTextReplyFallback(
                rawOutput: visibleAnswer,
                question: question,
                categories: categories
            ) {
                return AttemptOutcome(
                    envelope: fallback,
                    answer: visibleAnswer,
                    thinking: lastThinking,
                    error: nil,
                    parseError: nil
                )
            }
            return AttemptOutcome(
                envelope: nil,
                answer: visibleAnswer,
                thinking: lastThinking,
                error: nil,
                parseError: error
            )
        }
    }
}
