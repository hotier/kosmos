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

/// 单次模型调用：问题 → 紧凑 Prompt → 结构化事件流 → 结构化意图。
/// 意图解析始终关闭思考并使用固定短预算；只解析 answer 通道，
/// 通道内容不经自然语言清洗，避免破坏 JSON 字段。
@MainActor
struct AssistantIntentModelClient {
    let settings: AISettings

    init(settings: AISettings) {
        self.settings = settings
    }

    func interpret(
        question: String,
        currentBookName: String = "",
        categories: [Category] = [],
        accounts: [Account] = [],
        history: [AssistantConversationTurn] = [],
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
            now: now
        )
        let stream = AgentModelProvider.streamAnswer(
            prompt,
            settings: settings,
            thinking: false,
            grammar: nil,
            budget: .structured,
            recoveryInstruction: AgentModelProvider.structuredRecoveryInstruction
        )
        #if DEBUG
        DebugAITraceStore.shared.transition(trace, to: .streaming)
        #endif

        var answer = ""
        var thinking = ""
        var lastAnswer = ""
        var lastThinking = ""
        var completion: ModelGenerationCompletion?

        for await event in stream {
            if isCancelled?() == true || Task.isCancelled {
                #if DEBUG
                finishTrace(
                    .cancelled,
                    rawOutput: lastAnswer,
                    thinking: lastThinking,
                    error: "已停止理解"
                )
                #endif
                return .failure(.cancelled)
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

            #if DEBUG
            DebugAITraceStore.shared.recordStreamProgress(
                trace,
                rawOutput: lastAnswer,
                thinking: lastThinking,
                phase: .streaming
            )
            #endif
        }

        #if DEBUG
        DebugAITraceStore.shared.transition(trace, to: .parsing)
        #endif
        if isCancelled?() == true || Task.isCancelled {
            #if DEBUG
            finishTrace(
                .cancelled,
                rawOutput: lastAnswer,
                thinking: lastThinking,
                error: "已停止理解"
            )
            #endif
            return .failure(.cancelled)
        }

        guard let finalCompletion = completion else {
            #if DEBUG
            finishTrace(
                .failed,
                rawOutput: lastAnswer,
                thinking: lastThinking,
                error: "模型流没有给出结束状态"
            )
            #endif
            return .failure(.incompleteOutput(.failed))
        }
        diagLog(
            "AssistantIntentModelClient",
            "模型结束 reason=\(finalCompletion.finishReason.rawValue) "
                + "recovery=\(finalCompletion.recoveryUsed) answer=\(lastAnswer.count)字",
            category: .ai
        )
        if finalCompletion.finishReason == .cancelled {
            #if DEBUG
            finishTrace(
                .cancelled,
                rawOutput: lastAnswer,
                thinking: lastThinking,
                error: "已停止理解"
            )
            #endif
            return .failure(.cancelled)
        }
        guard finalCompletion.finishReason.isComplete else {
            let error = AssistantIntentModelError.incompleteOutput(
                finalCompletion.finishReason
            )
            #if DEBUG
            finishTrace(
                .failed,
                rawOutput: lastAnswer,
                thinking: lastThinking,
                error: error.localizedDescription
            )
            #endif
            return .failure(error)
        }

        let visibleAnswer = lastAnswer
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !visibleAnswer.isEmpty else {
            #if DEBUG
            finishTrace(
                .failed,
                rawOutput: lastAnswer,
                thinking: lastThinking,
                error: "本地模型没有返回内容"
            )
            #endif
            return .failure(.emptyOutput)
        }

        switch AssistantIntentParser.parse(visibleAnswer) {
        case .success(let envelope):
            #if DEBUG
            finishTrace(
                .succeeded,
                rawOutput: visibleAnswer,
                thinking: lastThinking,
                parsedCount: envelope.operations.count
            )
            #endif
            return .success(AssistantModelInterpretation(
                envelope: envelope,
                rawOutput: visibleAnswer,
                thinking: lastThinking
            ))
        case .failure(let error):
            if let fallback = AssistantIntentParser.plainTextReplyFallback(
                rawOutput: visibleAnswer,
                question: question,
                categories: categories
            ) {
                #if DEBUG
                finishTrace(
                    .succeeded,
                    rawOutput: visibleAnswer,
                    thinking: lastThinking,
                    parsedCount: fallback.operations.count
                )
                #endif
                return .success(AssistantModelInterpretation(
                    envelope: fallback,
                    rawOutput: visibleAnswer,
                    thinking: lastThinking
                ))
            }
            #if DEBUG
            finishTrace(
                .failed,
                rawOutput: visibleAnswer,
                thinking: lastThinking,
                error: error.localizedDescription
            )
            #endif
            return .failure(.parseFailed(error: error, rawOutput: visibleAnswer))
        }
    }

    func interpretThrowing(
        question: String,
        currentBookName: String = "",
        categories: [Category] = [],
        accounts: [Account] = [],
        history: [AssistantConversationTurn] = [],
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
}
