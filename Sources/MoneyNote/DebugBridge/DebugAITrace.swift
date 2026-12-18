#if DEBUG
import Foundation

enum DebugAITraceKind: String, Codable, Sendable {
    case imageBill = "image_bill"
    case textBill = "text_bill"
    case assistantIntent = "assistant_intent"
    case assistantAnswer = "assistant_answer"
    case assistantStream = "assistant_stream"
    case modelLoad = "model_load"
}

enum DebugAITraceStage: String, Codable, Sendable {
    case preparing
    case loadingModel = "loading_model"
    case preprocessing
    case inference
    case streaming
    case parsing
    case normalizing
    case completed
    case cancelled
    case failed
}

enum DebugAITraceStatus: String, Codable, Sendable {
    case running
    case succeeded
    case failed
    case cancelled
    case unavailable
}

struct DebugAITraceStageSpan: Codable, Equatable, Sendable {
    var stage: DebugAITraceStage
    var startedAt: Date
    var endedAt: Date?
    var durationMilliseconds: Double?
}

struct DebugAITraceRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let operationID: String
    var sessionID: String?
    let kind: DebugAITraceKind
    var modelID: String?
    let startedAt: Date
    var endedAt: Date?
    var firstTokenAt: Date?
    var durationMilliseconds: Double?
    var stage: DebugAITraceStage
    var status: DebugAITraceStatus
    var stages: [DebugAITraceStageSpan]
    var rawOutput: String?
    var thinking: String?
    var ocrText: String?
    var rawOutputLength: Int?
    var thinkingLength: Int?
    var ocrTextLength: Int?
    var parsedCount: Int?
    var error: String?
    var revision: UInt64
}

struct DebugAITraceSnapshot: Codable, Equatable, Sendable {
    let revision: UInt64
    let records: [DebugAITraceRecord]
}

struct DebugAITraceOperation: Identifiable, Equatable, Sendable {
    let id: UUID
    let operationID: String
    let startedAt: Date
}

struct DebugAITraceRedaction: Equatable, Sendable {
    var sensitiveValues: [String]
    var includeRawContent: Bool

    init(
        sensitiveValues: [String] = [],
        includeRawContent: Bool = false
    ) {
        self.sensitiveValues = sensitiveValues
        self.includeRawContent = includeRawContent
    }
}

/// Debug-only in-memory trace ring. Raw content is kept only in process memory
/// and can be redacted on demand without mutating the stored record.
final class DebugAITraceStore: @unchecked Sendable {
    static let shared = DebugAITraceStore()

    private let maxCount: Int
    private let maxFieldCharacters: Int
    private let lock = NSLock()
    private var records: [DebugAITraceRecord] = []
    private var nextRevision: UInt64 = 1
    private var lastStreamWrite: [UUID: Date] = [:]

    init(
        maxCount: Int = 160,
        maxFieldCharacters: Int = 48_000
    ) {
        self.maxCount = max(1, maxCount)
        self.maxFieldCharacters = max(1_024, maxFieldCharacters)
    }

    @discardableResult
    func begin(
        kind: DebugAITraceKind,
        modelID: String? = nil,
        sessionID: String? = nil,
        stage: DebugAITraceStage = .preparing
    ) -> DebugAITraceOperation {
        let now = Date()
        let id = UUID()
        let operationID = id.uuidString
        let operation = DebugAITraceOperation(
            id: id,
            operationID: operationID,
            startedAt: now
        )

        lock.lock()
        defer { lock.unlock() }
        let revision = takeRevisionLocked()
        records.insert(
            DebugAITraceRecord(
                id: id,
                operationID: operationID,
                sessionID: boundedOptional(sessionID),
                kind: kind,
                modelID: boundedOptional(modelID),
                startedAt: now,
                endedAt: nil,
                firstTokenAt: nil,
                durationMilliseconds: nil,
                stage: stage,
                status: .running,
                stages: [
                    DebugAITraceStageSpan(
                        stage: stage,
                        startedAt: now,
                        endedAt: nil,
                        durationMilliseconds: nil
                    ),
                ],
                rawOutput: nil,
                thinking: nil,
                ocrText: nil,
                rawOutputLength: nil,
                thinkingLength: nil,
                ocrTextLength: nil,
                parsedCount: nil,
                error: nil,
                revision: revision
            ),
            at: 0
        )
        trimLocked()
        return operation
    }

    func transition(
        _ operation: DebugAITraceOperation,
        to stage: DebugAITraceStage,
        at time: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let index = indexLocked(operation.id) else { return }
        guard records[index].stage != stage else { return }
        closeOpenStageLocked(&records[index], at: time)
        records[index].stage = stage
        records[index].stages.append(
            DebugAITraceStageSpan(
                stage: stage,
                startedAt: time,
                endedAt: nil,
                durationMilliseconds: nil
            )
        )
        records[index].revision = takeRevisionLocked()
        moveToFrontLocked(at: index)
    }

    func update(
        _ operation: DebugAITraceOperation,
        rawOutput: String? = nil,
        thinking: String? = nil,
        ocrText: String? = nil,
        parsedCount: Int? = nil,
        at time: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let index = indexLocked(operation.id) else { return }
        applyContentLocked(
            &records[index],
            rawOutput: rawOutput,
            thinking: thinking,
            ocrText: ocrText,
            parsedCount: parsedCount
        )
        records[index].revision = takeRevisionLocked()
        moveToFrontLocked(at: index)
        _ = time
    }

    /// Called by streaming consumers. The first token is timestamped immediately,
    /// while cumulative text is written at most four times per second.
    func recordStreamProgress(
        _ operation: DebugAITraceOperation,
        rawOutput: String,
        thinking: String? = nil,
        phase: DebugAITraceStage = .streaming,
        at time: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let index = indexLocked(operation.id) else { return }

        if records[index].stage != phase {
            closeOpenStageLocked(&records[index], at: time)
            records[index].stage = phase
            records[index].stages.append(
                DebugAITraceStageSpan(
                    stage: phase,
                    startedAt: time,
                    endedAt: nil,
                    durationMilliseconds: nil
                )
            )
        }

        let isFirstToken = records[index].firstTokenAt == nil
        if isFirstToken {
            records[index].firstTokenAt = time
        }
        let lastWrite = lastStreamWrite[operation.id]
        let shouldWrite = isFirstToken
            || lastWrite == nil
            || time.timeIntervalSince(lastWrite ?? .distantPast) >= 0.25
        guard shouldWrite else { return }

        applyContentLocked(
            &records[index],
            rawOutput: rawOutput,
            thinking: thinking,
            ocrText: nil,
            parsedCount: nil
        )
        lastStreamWrite[operation.id] = time
        records[index].revision = takeRevisionLocked()
        moveToFrontLocked(at: index)
    }

    func finish(
        _ operation: DebugAITraceOperation,
        status: DebugAITraceStatus,
        stage: DebugAITraceStage? = nil,
        rawOutput: String? = nil,
        thinking: String? = nil,
        ocrText: String? = nil,
        parsedCount: Int? = nil,
        error: String? = nil,
        at time: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard let index = indexLocked(operation.id) else { return }
        if let stage {
            if records[index].stage != stage {
                closeOpenStageLocked(&records[index], at: time)
                records[index].stage = stage
                records[index].stages.append(
                    DebugAITraceStageSpan(
                        stage: stage,
                        startedAt: time,
                        endedAt: time,
                        durationMilliseconds: 0
                    )
                )
            } else {
                closeOpenStageLocked(&records[index], at: time)
            }
        } else {
            closeOpenStageLocked(&records[index], at: time)
        }
        applyContentLocked(
            &records[index],
            rawOutput: rawOutput,
            thinking: thinking,
            ocrText: ocrText,
            parsedCount: parsedCount
        )
        records[index].status = status
        records[index].endedAt = records[index].endedAt ?? time
        records[index].durationMilliseconds = max(
            0,
            time.timeIntervalSince(records[index].startedAt) * 1_000
        )
        if let error {
            records[index].error = bounded(error, limit: 4_000)
        }
        records[index].revision = takeRevisionLocked()
        lastStreamWrite.removeValue(forKey: operation.id)
        moveToFrontLocked(at: index)
    }

    func finish(
        _ operation: DebugAITraceOperation,
        error: Error,
        stage: DebugAITraceStage? = nil,
        rawOutput: String? = nil,
        thinking: String? = nil,
        ocrText: String? = nil,
        parsedCount: Int? = nil,
        at time: Date = Date()
    ) {
        let cancelled = error is CancellationError || Task.isCancelled
        finish(
            operation,
            status: cancelled ? .cancelled : .failed,
            stage: stage ?? (cancelled ? .cancelled : .failed),
            rawOutput: rawOutput,
            thinking: thinking,
            ocrText: ocrText,
            parsedCount: parsedCount,
            error: error.localizedDescription,
            at: time
        )
    }

    func revisionSnapshot() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return nextRevision - 1
    }

    func snapshot(
        afterRevision: UInt64? = nil,
        redaction: DebugAITraceRedaction? = nil
    ) -> DebugAITraceSnapshot {
        lock.lock()
        let revision = nextRevision - 1
        let selected = records
            .filter { afterRevision == nil || $0.revision > afterRevision! }
            .sorted { $0.revision > $1.revision }
        lock.unlock()

        let output: [DebugAITraceRecord]
        if let redaction {
            output = selected.map { $0.redacted(using: redaction) }
        } else {
            output = selected
        }
        return DebugAITraceSnapshot(revision: revision, records: output)
    }

    @discardableResult
    func clear() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        records.removeAll()
        lastStreamWrite.removeAll()
        return takeRevisionLocked()
    }

    private func takeRevisionLocked() -> UInt64 {
        let current = nextRevision
        nextRevision &+= 1
        return current
    }

    private func indexLocked(_ id: UUID) -> Int? {
        records.firstIndex { $0.id == id }
    }

    private func moveToFrontLocked(at index: Int) {
        guard index > 0 else { return }
        let record = records.remove(at: index)
        records.insert(record, at: 0)
    }

    private func trimLocked() {
        guard records.count > maxCount else { return }
        let removed = records[maxCount...]
        for record in removed {
            lastStreamWrite.removeValue(forKey: record.id)
        }
        records.removeLast(records.count - maxCount)
    }

    private func closeOpenStageLocked(
        _ record: inout DebugAITraceRecord,
        at time: Date
    ) {
        guard let last = record.stages.indices.last,
              record.stages[last].endedAt == nil else { return }
        let startedAt = record.stages[last].startedAt
        record.stages[last].endedAt = time
        record.stages[last].durationMilliseconds = max(
            0,
            time.timeIntervalSince(startedAt) * 1_000
        )
    }

    private func applyContentLocked(
        _ record: inout DebugAITraceRecord,
        rawOutput: String?,
        thinking: String?,
        ocrText: String?,
        parsedCount: Int?
    ) {
        if let rawOutput {
            record.rawOutputLength = rawOutput.count
            record.rawOutput = bounded(rawOutput)
        }
        if let thinking {
            record.thinkingLength = thinking.count
            record.thinking = bounded(thinking)
        }
        if let ocrText {
            record.ocrTextLength = ocrText.count
            record.ocrText = bounded(ocrText)
        }
        if let parsedCount {
            record.parsedCount = max(0, parsedCount)
        }
    }

    private func boundedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        return bounded(value)
    }

    private func bounded(_ value: String, limit: Int? = nil) -> String {
        let maximum = limit ?? maxFieldCharacters
        guard value.count > maximum else { return value }
        let omitted = value.count - maximum
        return String(value.prefix(maximum)) + "\n…[已截断 \(omitted) 字]"
    }
}

private extension DebugAITraceRecord {
    func redacted(using redaction: DebugAITraceRedaction) -> DebugAITraceRecord {
        var copy = self
        copy.sessionID = sanitized(sessionID, using: redaction)
        copy.modelID = sanitized(modelID, using: redaction)
        copy.error = sanitized(error, using: redaction)
        if redaction.includeRawContent {
            copy.rawOutput = sanitized(rawOutput, using: redaction)
            copy.thinking = sanitized(thinking, using: redaction)
            copy.ocrText = sanitized(ocrText, using: redaction)
        } else {
            copy.rawOutput = nil
            copy.thinking = nil
            copy.ocrText = nil
        }
        return copy
    }

    func sanitized(
        _ value: String?,
        using redaction: DebugAITraceRedaction
    ) -> String? {
        guard let value else { return nil }
        return DebugAITraceRedactor.redact(value, sensitiveValues: redaction.sensitiveValues)
    }
}

enum DebugAITraceRedactor {
    private static let rules: [(pattern: String, replacement: String)] = [
        (
            #"(?i)(https?://[^\s?]+)\?[^\s\"'<>]+"#,
            "$1?<redacted-query>"
        ),
        (
            #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+"#,
            "Bearer <redacted-token>"
        ),
        (
            #"(?i)\bsk-[A-Za-z0-9_-]{8,}\b"#,
            "<redacted-api-key>"
        ),
        (
            #"(?i)\b(api[_-]?key|access[_-]?token|authorization|password|secret)\s*[:=]\s*[^\s,;\"']+"#,
            "$1=<redacted>"
        ),
        (
            #"(?i)(?:file://)?/(?:Users|home|private|var|tmp|Volumes|mnt)/[^\s\"'<>，。；）】]+"#,
            "<redacted-path>"
        ),
        (
            #"(?i)\b[A-Za-z]:\\[^\s\"'<>，。；）】]+"#,
            "<redacted-path>"
        ),
    ]

    static func redact(
        _ value: String,
        sensitiveValues: [String]
    ) -> String {
        var output = value
        let literals = Array(
            Set(
                sensitiveValues
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { $0.count >= 3 }
            )
        ).sorted { $0.count > $1.count }
        for literal in literals {
            output = output.replacingOccurrences(of: literal, with: "<redacted>")
        }
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else {
                continue
            }
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(
                in: output,
                options: [],
                range: range,
                withTemplate: rule.replacement
            )
        }
        return output
    }
}

extension VisionRecognitionStage {
    var debugAITraceStage: DebugAITraceStage {
        switch self {
        case .preparingImage:
            return .preprocessing
        case .loadingModel:
            return .loadingModel
        case .understandingImage:
            return .inference
        case .parsingOutput:
            return .parsing
        case .normalizingResult:
            return .normalizing
        case .submittingEntry:
            return .completed
        }
    }
}
#endif
