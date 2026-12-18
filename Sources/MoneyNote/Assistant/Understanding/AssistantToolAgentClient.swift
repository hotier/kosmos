import Foundation

struct AssistantToolPlan: Equatable, Sendable {
    let response: AssistantToolResponse
    let rawOutput: String
    let thinking: String
}

/// 单轮工具规划调用：问题 + 会话状态 + 上轮工具观察 → 工具目录 Prompt
/// → GBNF 约束的工具调用 JSON 流 → 解析为只读/写工具调用或澄清回复。
/// 解析失败时带同一语法做一次短重试；是否继续下一轮由 Pipeline 的有界循环决定。
@MainActor
struct AssistantToolAgentClient {
    let settings: AISettings

    init(settings: AISettings) {
        self.settings = settings
    }

    private struct AttemptOutcome {
        var response: AssistantToolResponse?
        var answer: String
        var thinking: String
        var error: AssistantIntentModelError?
        var parseError: AssistantIntentParseError?
    }

    func plan(
        question: String,
        currentBookName: String = "",
        categories: [Category] = [],
        accounts: [Account] = [],
        history: [AssistantConversationTurn] = [],
        queryContext: AssistantQueryContext? = nil,
        tools: [AssistantToolSpec] = AssistantToolCatalog.all,
        observations: [AssistantToolObservation] = [],
        isContinuation: Bool = false,
        now: Date = Date(),
        onPartial: ((String) -> Void)? = nil,
        onThinking: ((String) -> Void)? = nil,
        isCancelled: (() -> Bool)? = nil
    ) async -> Result<AssistantToolPlan, AssistantIntentModelError> {
        let selectedTools = tools.isEmpty ? AssistantToolCatalog.all : tools
        let grammar = AssistantToolGrammar.response(for: selectedTools.map(\.name))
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
            finishTrace(.unavailable, rawOutput: "", thinking: "", error: "当前没有可用的对话模型")
            #endif
            return .failure(.modelUnavailable)
        }

        let prompt = AssistantToolPromptBuilder.build(
            question: question,
            currentBookName: currentBookName,
            categories: categories,
            accounts: accounts,
            history: history,
            queryContext: queryContext,
            tools: selectedTools,
            observations: observations,
            isContinuation: isContinuation,
            now: now
        )
        #if DEBUG
        DebugAITraceStore.shared.transition(trace, to: .streaming)
        #endif

        var outcome = await runAttempt(
            prompt: prompt,
            grammar: grammar,
            onPartial: onPartial,
            onThinking: onThinking,
            isCancelled: isCancelled
        )

        if outcome.response == nil, let parseError = outcome.parseError {
            diagLog(
                "AssistantToolAgentClient",
                "工具调用 JSON 解析失败，启用语法约束重试: \(parseError.localizedDescription)",
                category: .ai,
                level: .warn
            )
            DiagnosticLog.shared.flushNow()
            let retryPrompt = prompt + "\n\n" + AssistantToolGrammar.retryInstruction
            let retry = await runAttempt(
                prompt: retryPrompt,
                grammar: grammar,
                onPartial: onPartial,
                onThinking: onThinking,
                isCancelled: isCancelled
            )
            if let response = retry.response {
                outcome = AttemptOutcome(
                    response: response,
                    answer: retry.answer.isEmpty ? outcome.answer : retry.answer,
                    thinking: retry.thinking.isEmpty ? outcome.thinking : retry.thinking,
                    error: nil,
                    parseError: nil
                )
            } else if retry.error != nil {
                outcome = retry
            } else if let retryParseError = retry.parseError {
                outcome = AttemptOutcome(
                    response: nil,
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

        if let response = outcome.response {
            #if DEBUG
            finishTrace(
                .succeeded,
                rawOutput: outcome.answer,
                thinking: outcome.thinking,
                parsedCount: response.operations.count
            )
            #endif
            return .success(AssistantToolPlan(
                response: response,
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

    private func runAttempt(
        prompt: String,
        grammar: String,
        onPartial: ((String) -> Void)?,
        onThinking: ((String) -> Void)?,
        isCancelled: (() -> Bool)?
    ) async -> AttemptOutcome {
        let stream = AgentModelProvider.streamAnswer(
            prompt,
            settings: settings,
            thinking: false,
            grammar: grammar,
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
                    response: nil,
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
                response: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .cancelled,
                parseError: nil
            )
        }
        guard let finalCompletion = completion else {
            return AttemptOutcome(
                response: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .incompleteOutput(.failed),
                parseError: nil
            )
        }
        diagLog(
            "AssistantToolAgentClient",
            "模型结束 reason=\(finalCompletion.finishReason.rawValue) "
                + "recovery=\(finalCompletion.recoveryUsed) answer=\(lastAnswer.count)字",
            category: .ai
        )
        if finalCompletion.finishReason == .cancelled {
            return AttemptOutcome(
                response: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .cancelled,
                parseError: nil
            )
        }
        guard finalCompletion.finishReason.isComplete else {
            return AttemptOutcome(
                response: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .incompleteOutput(finalCompletion.finishReason),
                parseError: nil
            )
        }

        let visibleAnswer = lastAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !visibleAnswer.isEmpty else {
            return AttemptOutcome(
                response: nil,
                answer: lastAnswer,
                thinking: lastThinking,
                error: .emptyOutput,
                parseError: nil
            )
        }

        switch AssistantToolResponseParser.parse(visibleAnswer) {
        case .success(let response):
            return AttemptOutcome(
                response: response,
                answer: visibleAnswer,
                thinking: lastThinking,
                error: nil,
                parseError: nil
            )
        case .failure(let error):
            return AttemptOutcome(
                response: nil,
                answer: visibleAnswer,
                thinking: lastThinking,
                error: nil,
                parseError: error
            )
        }
    }
}
