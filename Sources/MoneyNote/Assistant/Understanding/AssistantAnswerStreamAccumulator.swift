import Foundation

enum AssistantStreamChunkMerge {
    static func merge(accumulated: String, chunk: String) -> String {
        guard !chunk.isEmpty else { return accumulated }
        guard !accumulated.isEmpty else { return chunk }
        if chunk.hasPrefix(accumulated) { return chunk }
        if accumulated.hasSuffix(chunk) { return accumulated }
        return accumulated + chunk
    }
}

struct AssistantAnswerStreamSnapshot: Equatable, Sendable {
    var rawOutput = ""
    var visibleAnswer = ""
    var thinking = ""
    var completion: ModelGenerationCompletion?
}

struct AssistantAnswerStreamUpdate: Equatable, Sendable {
    let snapshot: AssistantAnswerStreamSnapshot
    let thinkingChanged: Bool
    let visibleAnswerChanged: Bool
    let answerReset: Bool
    let completionChanged: Bool
}

/// 把任意形状的模型 chunk 归并为稳定快照：
/// 增量、整段重发和重复尾部都只产生一份连续文本；
/// `<think>` 永不进入可见回答，内部字段清洗也随每个增量同步执行。
struct AssistantAnswerStreamAccumulator: Sendable {
    private(set) var snapshot = AssistantAnswerStreamSnapshot()
    private var rawReasoning = ""
    private var rawAnswer = ""
    private var lastNotifiedThinking = ""
    private var lastNotifiedAnswer = ""

    mutating func consume(_ event: ModelStreamEvent) -> AssistantAnswerStreamUpdate? {
        switch event {
        case .reasoningDelta(let delta):
            guard !delta.isEmpty else { return nil }
            let next = snapshot.thinking + delta
            guard next != snapshot.thinking else { return nil }
            snapshot.thinking = next
            rawReasoning += delta
            snapshot.rawOutput = rawReasoning + rawAnswer
            let thinkingChanged = next != lastNotifiedThinking
            if thinkingChanged {
                lastNotifiedThinking = next
            }
            return AssistantAnswerStreamUpdate(
                snapshot: snapshot,
                thinkingChanged: thinkingChanged,
                visibleAnswerChanged: false,
                answerReset: false,
                completionChanged: false
            )

        case .answerDelta(let delta):
            guard !delta.isEmpty else { return nil }
            rawAnswer += delta
            snapshot.rawOutput = rawReasoning + rawAnswer
            let visibleAnswer = AssistantAnswerOutputSanitizer.sanitize(rawAnswer)
            let changed = visibleAnswer != lastNotifiedAnswer
            if changed {
                lastNotifiedAnswer = visibleAnswer
            }
            snapshot.visibleAnswer = visibleAnswer
            return AssistantAnswerStreamUpdate(
                snapshot: snapshot,
                thinkingChanged: false,
                visibleAnswerChanged: changed,
                answerReset: false,
                completionChanged: false
            )

        case .resetAnswer:
            let hadAnswer = !rawAnswer.isEmpty || !snapshot.visibleAnswer.isEmpty
            rawAnswer = ""
            lastNotifiedAnswer = ""
            snapshot.visibleAnswer = ""
            snapshot.rawOutput = rawReasoning
            guard hadAnswer else { return nil }
            return AssistantAnswerStreamUpdate(
                snapshot: snapshot,
                thinkingChanged: false,
                visibleAnswerChanged: true,
                answerReset: true,
                completionChanged: false
            )

        case .completed(let completion):
            guard snapshot.completion != completion else { return nil }
            snapshot.completion = completion
            return AssistantAnswerStreamUpdate(
                snapshot: snapshot,
                thinkingChanged: false,
                visibleAnswerChanged: false,
                answerReset: false,
                completionChanged: true
            )
        }
    }

    /// 兼容整段重发式字符串流；真实模型流统一走结构化事件入口。
    mutating func consume(_ chunk: String) -> AssistantAnswerStreamUpdate? {
        let merged = AssistantStreamChunkMerge.merge(
            accumulated: snapshot.rawOutput,
            chunk: chunk
        )
        guard merged != snapshot.rawOutput else { return nil }

        let split = AssistantIntentParser.splitThink(merged)
        let thinking = split.thinking
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleAnswer = AssistantAnswerOutputSanitizer.sanitize(split.answer)
        let thinkingChanged = !thinking.isEmpty
            && thinking != lastNotifiedThinking
        let visibleAnswerChanged = !visibleAnswer.isEmpty
            && visibleAnswer != lastNotifiedAnswer

        if thinkingChanged {
            lastNotifiedThinking = thinking
        }
        if visibleAnswerChanged {
            lastNotifiedAnswer = visibleAnswer
        }
        snapshot = AssistantAnswerStreamSnapshot(
            rawOutput: merged,
            visibleAnswer: visibleAnswer,
            thinking: thinking
        )
        return AssistantAnswerStreamUpdate(
            snapshot: snapshot,
            thinkingChanged: thinkingChanged,
            visibleAnswerChanged: visibleAnswerChanged,
            answerReset: false,
            completionChanged: false
        )
    }
}
