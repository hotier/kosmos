import Foundation

enum ModelOutputChannel: Equatable, Sendable {
    case reasoning
    case answer
}

struct ModelOutputChannelChunk: Equatable, Sendable {
    let channel: ModelOutputChannel
    let text: String
}

enum ModelGenerationFinishReason: String, Equatable, Sendable {
    case endOfGeneration
    case maxTokens
    case reasoningBudgetExceeded
    case contextExhausted
    case outputLimit
    case cancelled
    case failed

    var isComplete: Bool {
        self == .endOfGeneration
    }

    var needsCompactRetry: Bool {
        switch self {
        case .maxTokens, .reasoningBudgetExceeded, .contextExhausted, .outputLimit:
            return true
        case .endOfGeneration, .cancelled, .failed:
            return false
        }
    }
}

struct ModelGenerationUsage: Equatable, Sendable {
    var promptTokens: Int = 0
    var generatedTokens: Int = 0
    var reasoningTokens: Int = 0
    var effectiveMaxTokens: Int = 0

    static let zero = ModelGenerationUsage()

    func merged(with other: ModelGenerationUsage) -> ModelGenerationUsage {
        ModelGenerationUsage(
            promptTokens: promptTokens + other.promptTokens,
            generatedTokens: generatedTokens + other.generatedTokens,
            reasoningTokens: reasoningTokens + other.reasoningTokens,
            effectiveMaxTokens: effectiveMaxTokens + other.effectiveMaxTokens
        )
    }
}

struct ModelGenerationCompletion: Equatable, Sendable {
    var finishReason: ModelGenerationFinishReason
    var usage: ModelGenerationUsage
    var recoveryUsed: Bool = false
}

enum ModelStreamEvent: Equatable, Sendable {
    case reasoningDelta(String)
    case answerDelta(String)
    case resetAnswer
    case completed(ModelGenerationCompletion)
}

struct ModelGenerationBudget: Equatable, Sendable {
    let maxOutputTokens: Int
    let reasoningMaxTokens: Int
    let answerMaxTokens: Int

    static let structured = ModelGenerationBudget(
        maxOutputTokens: 384,
        reasoningMaxTokens: 0,
        answerMaxTokens: 384
    )

    static let fastAnswer = ModelGenerationBudget(
        maxOutputTokens: 640,
        reasoningMaxTokens: 0,
        answerMaxTokens: 640
    )

    static let deepAnswer = ModelGenerationBudget(
        maxOutputTokens: 1_024,
        reasoningMaxTokens: 384,
        answerMaxTokens: 640
    )

    /// 截断后的一次性短回答恢复：不再分配思考预算，只保留正文额度。
    static let compactRecovery = ModelGenerationBudget(
        maxOutputTokens: 448,
        reasoningMaxTokens: 0,
        answerMaxTokens: 448
    )

    static func modelDefault(_ maxTokens: Int) -> ModelGenerationBudget {
        let clean = max(1, maxTokens)
        return ModelGenerationBudget(
            maxOutputTokens: clean,
            reasoningMaxTokens: 0,
            answerMaxTokens: clean
        )
    }

    func resolved(effectiveThinking: Bool) -> ModelGenerationBudget {
        let total = max(1, maxOutputTokens)
        guard effectiveThinking else {
            let compactTotal = reasoningMaxTokens > 0
                ? min(total, Self.fastAnswer.maxOutputTokens)
                : total
            let compactAnswer = answerMaxTokens > 0
                ? min(answerMaxTokens, compactTotal)
                : compactTotal
            return ModelGenerationBudget(
                maxOutputTokens: compactTotal,
                reasoningMaxTokens: 0,
                answerMaxTokens: compactAnswer
            )
        }
        let reasoning = min(max(0, reasoningMaxTokens), total)
        let answer = answerMaxTokens > 0
            ? min(answerMaxTokens, max(1, total - reasoning))
            : 0
        return ModelGenerationBudget(
            maxOutputTokens: total,
            reasoningMaxTokens: reasoning,
            answerMaxTokens: answer
        )
    }
}

/// 模型无关的流式通道解码器。
///
/// 关键约束：请求开启思考时，从第一个 token 就进入 reasoning 通道，而不是等待
/// 模型输出 `<think>`。这样 Qwen 漏掉起始标签、MiniCPM 在提示词中预填起始标签，
/// 都不会把思考内容泄漏到回答正文。
struct ModelOutputChannelDecoder: Sendable {
    private let reasoningStartMarkers: [String]
    private let reasoningEndMarkers: [String]

    private var buffer = ""
    private(set) var channel: ModelOutputChannel
    private var atReasoningStart: Bool
    private var atAnswerStart: Bool

    static let defaultReasoningStartMarkers = ["<think>", "<thinking>"]
    static let defaultReasoningEndMarkers = ["</think>", "</thinking>"]

    init(
        initialChannel: ModelOutputChannel,
        reasoningStartMarkers: [String] = Self.defaultReasoningStartMarkers,
        reasoningEndMarkers: [String] = Self.defaultReasoningEndMarkers
    ) {
        channel = initialChannel
        self.reasoningStartMarkers = reasoningStartMarkers
        self.reasoningEndMarkers = reasoningEndMarkers
        atReasoningStart = initialChannel == .reasoning
        atAnswerStart = initialChannel == .answer
    }

    mutating func consume(_ delta: String) -> [ModelOutputChannelChunk] {
        guard !delta.isEmpty else { return [] }
        buffer += delta
        return processBufferedText()
    }

    mutating func finish() -> [ModelOutputChannelChunk] {
        var output = processBufferedText()
        guard !buffer.isEmpty else { return output }

        if channel == .reasoning {
            if !Self.isWholeMarkerPrefix(buffer, of: reasoningStartMarkers)
                && !Self.isWholeMarkerPrefix(buffer, of: reasoningEndMarkers) {
                output.append(ModelOutputChannelChunk(channel: .reasoning, text: buffer))
            }
        } else if !atAnswerStart,
                  !Self.isWholeMarkerPrefix(
                    buffer,
                    of: reasoningStartMarkers + reasoningEndMarkers
                  ) {
            output.append(ModelOutputChannelChunk(channel: .answer, text: buffer))
        }
        buffer = ""
        return output
    }

    static func decodeComplete(
        _ raw: String,
        initialChannel: ModelOutputChannel
    ) -> (thinking: String, answer: String) {
        var decoder = ModelOutputChannelDecoder(initialChannel: initialChannel)
        var thinking = ""
        var answer = ""
        for chunk in decoder.consume(raw) + decoder.finish() {
            switch chunk.channel {
            case .reasoning:
                thinking += chunk.text
            case .answer:
                answer += chunk.text
            }
        }
        return (
            thinking.trimmingCharacters(in: .whitespacesAndNewlines),
            answer.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// 兼容只拿到整段原始文本、不知道请求是否开启思考的旧入口。
    static func compatibilitySplit(_ raw: String) -> (thinking: String, answer: String) {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if let close = normalized.range(of: "</think>", options: .caseInsensitive)
            ?? normalized.range(of: "</thinking>", options: .caseInsensitive) {
            let prefix = normalized[..<close.lowerBound]
            let thinking: Substring
            if let open = prefix.range(of: "<think>", options: .caseInsensitive)
                ?? prefix.range(of: "<thinking>", options: .caseInsensitive) {
                thinking = prefix[open.upperBound...]
            } else {
                thinking = prefix
            }
            return (
                thinking.trimmingCharacters(in: .whitespacesAndNewlines),
                normalized[close.upperBound...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        if let open = normalized.range(of: "<think>", options: .caseInsensitive)
            ?? normalized.range(of: "<thinking>", options: .caseInsensitive) {
            return (
                normalized[open.upperBound...]
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                ""
            )
        }
        return ("", normalized.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func compatibilityVisibleContent(
        _ content: String
    ) -> (text: String, unclosedThinking: Bool) {
        let normalized = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if let close = normalized.range(
            of: "</think>",
            options: [.caseInsensitive, .backwards]
        ) ?? normalized.range(
            of: "</thinking>",
            options: [.caseInsensitive, .backwards]
        ) {
            return (String(normalized[close.upperBound...]), false)
        }
        for tag in ["<think>", "<thinking>"] {
            if let open = normalized.range(of: tag, options: .caseInsensitive) {
                return (String(normalized[open.upperBound...]), true)
            }
        }
        return (normalized, false)
    }

    private mutating func processBufferedText() -> [ModelOutputChannelChunk] {
        var output: [ModelOutputChannelChunk] = []
        var madeProgress = true
        while madeProgress, !buffer.isEmpty {
            madeProgress = false
            if channel == .reasoning {
                if atReasoningStart {
                    let trimmed = String(buffer.drop(while: \.isWhitespace))
                    if trimmed.isEmpty {
                        buffer = ""
                        break
                    }
                    buffer = trimmed
                    if let marker = reasoningStartMarkers.first(where: {
                        buffer.lowercased().hasPrefix($0.lowercased())
                    }) {
                        buffer.removeFirst(marker.count)
                        atReasoningStart = false
                        madeProgress = true
                        continue
                    }
                    if reasoningStartMarkers.contains(where: {
                        $0.lowercased().hasPrefix(buffer.lowercased())
                    }) {
                        break
                    }
                    atReasoningStart = false
                    madeProgress = true
                    continue
                }

                if let hit = Self.firstMarker(in: buffer, markers: reasoningEndMarkers) {
                    if hit.range.lowerBound > buffer.startIndex {
                        output.append(ModelOutputChannelChunk(
                            channel: .reasoning,
                            text: String(buffer[..<hit.range.lowerBound])
                        ))
                    }
                    buffer.removeSubrange(..<hit.range.upperBound)
                    channel = .answer
                    atAnswerStart = true
                    madeProgress = true
                    continue
                }

                let holdCount = Self.partialMarkerSuffixLength(
                    in: buffer,
                    markers: reasoningEndMarkers
                )
                let safeCount = buffer.count - holdCount
                if safeCount > 0 {
                    let split = buffer.index(buffer.startIndex, offsetBy: safeCount)
                    output.append(ModelOutputChannelChunk(
                        channel: .reasoning,
                        text: String(buffer[..<split])
                    ))
                    buffer.removeSubrange(..<split)
                }
                break
            }

            if atAnswerStart {
                let trimmed = String(buffer.drop(while: \.isWhitespace))
                if trimmed.isEmpty {
                    buffer = ""
                    break
                }
                buffer = trimmed
                atAnswerStart = false
                madeProgress = true
                continue
            }

            let allMarkers = reasoningStartMarkers + reasoningEndMarkers
            if let hit = Self.firstMarker(in: buffer, markers: allMarkers) {
                let prefix = String(buffer[..<hit.range.lowerBound])
                if reasoningStartMarkers.contains(hit.marker) {
                    if !prefix.isEmpty {
                        output.append(ModelOutputChannelChunk(channel: .answer, text: prefix))
                    }
                    buffer.removeSubrange(..<hit.range.upperBound)
                    channel = .reasoning
                    atReasoningStart = true
                } else {
                    if !prefix.isEmpty {
                        output.append(ModelOutputChannelChunk(
                            channel: .reasoning,
                            text: prefix
                        ))
                    }
                    buffer.removeSubrange(..<hit.range.upperBound)
                    channel = .answer
                    atAnswerStart = true
                }
                madeProgress = true
                continue
            }

            let holdCount = Self.partialMarkerSuffixLength(
                in: buffer,
                markers: allMarkers
            )
            let safeCount = buffer.count - holdCount
            if safeCount > 0 {
                let split = buffer.index(buffer.startIndex, offsetBy: safeCount)
                output.append(ModelOutputChannelChunk(
                    channel: .answer,
                    text: String(buffer[..<split])
                ))
                buffer.removeSubrange(..<split)
            }
            break
        }
        return output
    }

    private static func firstMarker(
        in text: String,
        markers: [String]
    ) -> (range: Range<String.Index>, marker: String)? {
        var hit: (range: Range<String.Index>, marker: String)?
        for marker in markers {
            guard let range = text.range(of: marker, options: .caseInsensitive) else {
                continue
            }
            if hit == nil || range.lowerBound < hit!.range.lowerBound {
                hit = (range, marker)
            }
        }
        return hit
    }

    private static func partialMarkerSuffixLength(
        in text: String,
        markers: [String]
    ) -> Int {
        let maxLength = (markers.map(\.count).max() ?? 1) - 1
        guard maxLength > 0, !text.isEmpty else { return 0 }
        let lower = text.lowercased()
        for length in stride(
            from: min(maxLength, lower.count),
            through: 1,
            by: -1
        ) {
            let suffix = String(lower.suffix(length))
            if markers.contains(where: { $0.lowercased().hasPrefix(suffix) }) {
                return length
            }
        }
        return 0
    }

    private static func isWholeMarkerPrefix(
        _ text: String,
        of markers: [String]
    ) -> Bool {
        let lower = text.lowercased()
        guard !lower.isEmpty else { return false }
        return markers.contains { $0.lowercased().hasPrefix(lower) }
    }
}

/// 模型无关的思考通道复读检测。
///
/// 只观察 reasoning 通道，发现周期性复读或重复行时立即报告，
/// 由调用方结束本次思考并转入关闭思考的短回答恢复。
struct ModelReasoningLoopDetector: Sendable {
    private var recent = ""
    private var pendingCharacters = 0
    private(set) var isTripped = false

    mutating func consume(_ delta: String) -> Bool {
        guard !isTripped, !delta.isEmpty else { return isTripped }
        recent += delta
        if recent.count > 2_400 {
            recent = String(recent.suffix(2_400))
        }
        pendingCharacters += delta.count
        guard recent.count >= 220, pendingCharacters >= 32 else { return false }
        pendingCharacters = 0
        if Self.hasRepeatedCycle(recent) || Self.hasRepeatedLines(recent) {
            isTripped = true
        }
        return isTripped
    }

    private static func hasRepeatedCycle(_ text: String) -> Bool {
        let compact = Array(text.lowercased().filter { !$0.isWhitespace })
        guard compact.count >= 220 else { return false }
        for period in [8, 12, 16, 24, 32, 48, 64, 96, 128] {
            let minimumRepeats = period >= 64 ? 3 : 4
            let span = period * minimumRepeats
            guard span >= 96, compact.count >= span else { continue }
            let tail = compact.suffix(span)
            let block = tail.prefix(period)
            var offset = period
            var repeated = true
            while offset < span {
                if !tail.dropFirst(offset).prefix(period).elementsEqual(block) {
                    repeated = false
                    break
                }
                offset += period
            }
            if repeated { return true }
        }
        return false
    }

    private static func hasRepeatedLines(_ text: String) -> Bool {
        let lines = text
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 12 }
        guard lines.count >= 2 else { return false }
        let last = lines[lines.count - 1]
        let previous = lines[lines.count - 2]
        if last == previous, last.count >= 24 { return true }
        guard lines.count >= 3 else { return false }
        return last == previous && previous == lines[lines.count - 3]
    }
}

/// 模型无关的正文质量闸门。
///
/// 部分模型（尤其是开启思考的小参数模型）会忽略聊天模板，把
/// “Thinking Process / Analyze the Request / Role / Constraints” 之类的
/// 内部提示词或思考大纲直接写进正文。这里只在回答开头观察一小段内容，
/// 命中后由调用方清空正文并转入关闭思考的短回答恢复，绝不当成正式回答展示。
struct ModelAnswerQualityGate: Sendable {
    private var opening = ""
    private let scanLimit: Int
    private(set) var isTripped = false

    init(scanLimit: Int = 1_600) {
        self.scanLimit = scanLimit
    }

    mutating func consume(_ delta: String) -> Bool {
        guard !isTripped, !delta.isEmpty else { return isTripped }
        if opening.count < scanLimit {
            opening += delta
            if opening.count > scanLimit {
                opening = String(opening.prefix(scanLimit))
            }
        }
        let normalized = Self.normalizedOpening(opening)
        if Self.openingMarkers.contains(where: { normalized.hasPrefix($0) }) {
            isTripped = true
            return true
        }
        let lowered = opening.lowercased()
        let echoHits = Self.echoSignatures.filter { lowered.contains($0) }.count
        if echoHits >= 2 {
            isTripped = true
        }
        return isTripped
    }

    private static let openingMarkers: [String] = [
        "thinking process:",
        "thinking process：",
        "thinking process\n",
        "thinking process\r",
        "analyze the request",
        "analyse the request",
        "let's think step by step",
        "let me think step by step",
        "analysis:",
        "思考过程：",
        "思考过程:",
        "思考过程\n",
        "分析请求",
    ]

    private static let echoSignatures: [String] = [
        "thinking process",
        "analyze the request",
        "role: money",
        "role：money",
        "constraints:",
        "current user input:",
    ]

    private static func normalizedOpening(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ignored = CharacterSet(
            charactersIn: "#*>-\"'` \n\t\r0123456789.、)）(（"
        )
        while let first = value.unicodeScalars.first, ignored.contains(first) {
            value.removeFirst()
        }
        return value.lowercased()
    }
}

final class ModelStreamEventEmitter: @unchecked Sendable {
    private var decoder: ModelOutputChannelDecoder
    private let continuation: AsyncStream<ModelStreamEvent>.Continuation
    private(set) var rawText = ""

    init(
        initialChannel: ModelOutputChannel,
        continuation: AsyncStream<ModelStreamEvent>.Continuation
    ) {
        decoder = ModelOutputChannelDecoder(initialChannel: initialChannel)
        self.continuation = continuation
    }

    func consume(_ delta: String) {
        guard !delta.isEmpty else { return }
        rawText += delta
        for chunk in decoder.consume(delta) {
            switch chunk.channel {
            case .reasoning:
                continuation.yield(.reasoningDelta(chunk.text))
            case .answer:
                continuation.yield(.answerDelta(chunk.text))
            }
        }
    }

    func finish(_ completion: ModelGenerationCompletion) {
        for chunk in decoder.finish() {
            switch chunk.channel {
            case .reasoning:
                continuation.yield(.reasoningDelta(chunk.text))
            case .answer:
                continuation.yield(.answerDelta(chunk.text))
            }
        }
        continuation.yield(.completed(completion))
        continuation.finish()
    }
}
