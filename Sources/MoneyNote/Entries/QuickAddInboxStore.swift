import Foundation

enum QuickAddInboxOrigin: String, Codable, Sendable {
    case appIntent
    case inApp
}

enum QuickAddInboxStatus: String, Codable, CaseIterable, Sendable {
    case pendingReview
    case processing
    case committed
    case failed
    case conflict
    case undone
    case superseded
}

struct QuickAddInboxRequest: Codable, Equatable, Sendable {
    let id: String
    let idempotencyKey: String
    let createdAt: Date
    let origin: QuickAddInboxOrigin
    let note: String
    let amountText: String
    let type: TxType

    static func make(
        note: String,
        amountText: String,
        type: TxType,
        origin: QuickAddInboxOrigin,
        now: Date = Date()
    ) -> QuickAddInboxRequest {
        let id = "quickadd_" + UUID().uuidString.lowercased()
        return QuickAddInboxRequest(
            id: id,
            idempotencyKey: "quickadd:\(id)",
            createdAt: now,
            origin: origin,
            note: note,
            amountText: amountText,
            type: type
        )
    }

    var extraction: CaptureExtraction {
        let cleanedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return CaptureExtraction(
            source: .text,
            amountYuanText: amountText,
            type: type,
            merchant: cleanedNote.isEmpty ? nil : cleanedNote,
            note: cleanedNote.isEmpty ? nil : cleanedNote
        )
    }
}

private extension QuickAddInboxRequest {
    func hasSameIdentity(as other: QuickAddInboxRequest) -> Bool {
        id == other.id
            && idempotencyKey == other.idempotencyKey
            && origin == other.origin
            && note == other.note
            && amountText == other.amountText
            && type == other.type
            && abs(
                createdAt.timeIntervalSince1970
                    - other.createdAt.timeIntervalSince1970
            ) <= 0.001
    }
}

struct QuickAddInboxRecord: Codable, Equatable, Identifiable, Sendable {
    var request: QuickAddInboxRequest
    var explicitInput: ExplicitEntryInput
    var status: QuickAddInboxStatus
    var reasons: [String]
    var warnings: [String]
    var receipt: EntryCommitReceipt?
    var lastError: String?
    var attempts: Int
    var updatedAt: Date
    var lastAttemptAt: Date?
    var revision: Int
    var processingToken: String?
    var processingStartedAt: Date?
    var postingWasReplay: Bool
    var forkedFrom: String?
    var supersededBy: String?

    var id: String { request.id }
    var idempotencyKey: String { request.idempotencyKey }

    var isOpen: Bool {
        switch status {
        case .pendingReview, .processing, .failed, .conflict:
            return true
        case .committed, .undone, .superseded:
            return false
        }
    }

    func processingIsActive(
        at now: Date,
        leaseDuration: TimeInterval
    ) -> Bool {
        guard status == .processing, let started = processingStartedAt else {
            return false
        }
        return started.addingTimeInterval(max(0, leaseDuration)) > now
    }
}

enum QuickAddInboxLoadState: Equatable, Sendable {
    case loaded([QuickAddInboxRecord])
    case corrupted(path: String, detail: String)
}

enum QuickAddInboxClaimResult: Equatable, Sendable {
    case claimed(record: QuickAddInboxRecord, token: String)
    case alreadyCompleted(QuickAddInboxRecord)
    case busy(QuickAddInboxRecord)
    case stale(QuickAddInboxRecord)
    case notFound
}

enum QuickAddInboxCompletion: Equatable, Sendable {
    case posted(
        receipt: EntryCommitReceipt,
        replayed: Bool,
        warnings: [String]
    )
    case pendingReview(reasons: [String], warnings: [String])
    case failed(errors: [String], warnings: [String])
    case conflict(message: String, reasons: [String], warnings: [String])
}

enum QuickAddInboxUpdateResult: Equatable, Sendable {
    case updated(QuickAddInboxRecord)
    case alreadyCompleted(QuickAddInboxRecord)
    case stale(QuickAddInboxRecord)
    case notFound
}

enum QuickAddInboxStoreError: Error, LocalizedError, Equatable {
    case corruptInbox(path: String, detail: String)
    case invalidDocument(String)
    case duplicateIdempotencyKey(String)
    case requestIdentityConflict(id: String)
    case invalidTransition(String)

    var errorDescription: String? {
        switch self {
        case .corruptInbox(let path, let detail):
            return "QuickAdd 收件箱 \(path) 无法安全读取：\(detail)。原文件已保留，不会被覆盖。"
        case .invalidDocument(let detail):
            return "QuickAdd 收件箱数据不符合校验规则：\(detail)。"
        case .duplicateIdempotencyKey(let key):
            return "QuickAdd 收件箱中已存在相同的幂等键：\(key)。"
        case .requestIdentityConflict(let id):
            return "QuickAdd 请求标识 \(id) 已用于不同内容，未覆盖原记录。"
        case .invalidTransition(let detail):
            return "QuickAdd 收件箱状态转换无效：\(detail)。"
        }
    }
}

private struct QuickAddInboxDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    var records: [QuickAddInboxRecord]

    static let empty = QuickAddInboxDocument(
        schemaVersion: currentSchemaVersion,
        records: []
    )

    func validationError() -> String? {
        guard schemaVersion == Self.currentSchemaVersion else {
            return "不支持的 schemaVersion \(schemaVersion)"
        }
        guard records.count <= 5_000 else {
            return "记录数量超过上限"
        }

        var ids = Set<String>()
        var keys = Set<String>()
        for record in records {
            if let error = record.validationError() {
                return error
            }
            guard ids.insert(record.id).inserted else {
                return "存在重复请求 id：\(record.id)"
            }
            guard keys.insert(record.idempotencyKey).inserted else {
                return "存在重复幂等键：\(record.idempotencyKey)"
            }
        }
        return nil
    }
}

private extension QuickAddInboxRecord {
    func validationError() -> String? {
        guard !request.id.isEmpty, request.id.count <= 128 else {
            return "请求 id 无效"
        }
        guard !request.idempotencyKey.isEmpty, request.idempotencyKey.count <= 256 else {
            return "幂等键无效"
        }
        guard request.createdAt.timeIntervalSince1970.isFinite,
              updatedAt.timeIntervalSince1970.isFinite,
              (lastAttemptAt?.timeIntervalSince1970.isFinite ?? true),
              (processingStartedAt?.timeIntervalSince1970.isFinite ?? true) else {
            return "记录时间戳无效"
        }
        guard request.note.count <= 4_096, request.amountText.count <= 128 else {
            return "原始请求文本过长"
        }
        guard attempts >= 0, revision >= 0 else {
            return "尝试次数或版本号无效"
        }
        guard reasons.count <= 32, warnings.count <= 32,
              reasons.allSatisfy({ $0.count <= 1_024 }),
              warnings.allSatisfy({ $0.count <= 1_024 }),
              (lastError?.count ?? 0) <= 2_048 else {
            return "状态消息过多或过长"
        }
        if let error = explicitInput.validationError() {
            return error
        }

        if status == .processing {
            guard let token = processingToken, !token.isEmpty, token.count <= 128,
                  processingStartedAt != nil else {
                return "处理中记录缺少领取令牌"
            }
        } else if processingToken != nil || processingStartedAt != nil {
            return "非处理中记录仍保留领取令牌"
        }

        switch status {
        case .committed, .undone:
            guard let receipt else {
                return "已结束记录缺少提交回执"
            }
            guard receipt.idempotencyKey == request.idempotencyKey,
                  !receipt.commitID.isEmpty,
                  !receipt.transactionId.isEmpty,
                  receipt.origin == .quickAdd,
                  receipt.entry.amountCents > 0,
                  receipt.entry.date.value.timeIntervalSinceReferenceDate.isFinite,
                  receipt.createdAt.timeIntervalSince1970.isFinite,
                  receipt.committedAt.timeIntervalSince1970.isFinite,
                  (receipt.undoneAt?.timeIntervalSince1970.isFinite ?? true) else {
                return "提交回执与请求不匹配或字段无效"
            }
            if status == .undone, receipt.undoneAt == nil {
                return "已撤销记录缺少撤销时间"
            }
            if status == .committed, receipt.undoneAt != nil {
                return "已入账记录带有撤销时间"
            }
        default:
            guard receipt == nil else {
                return "未完成记录不应携带提交回执"
            }
        }

        if let supersededBy {
            guard status == .superseded,
                  !supersededBy.isEmpty,
                  supersededBy != request.id else {
                return "替代关系无效"
            }
        } else if status == .superseded {
            return "已另存记录缺少新请求 id"
        }
        if let forkedFrom, forkedFrom.isEmpty || forkedFrom == request.id {
            return "来源请求 id 无效"
        }
        return nil
    }
}

private extension ExplicitEntryInput {
    func validationError() -> String? {
        if let amountCents, amountCents <= 0 {
            return "明确输入金额无效"
        }
        if let date {
            guard date.value.timeIntervalSinceReferenceDate.isFinite,
                  !date.timeZoneIdentifier.isEmpty else {
                return "明确输入日期无效"
            }
        }
        let strings = [
            dateText,
            bookId,
            categoryId,
            accountId,
            toAccountId,
            merchant,
            productName,
            note,
            currency,
            location,
        ]
        if strings.compactMap({ $0 }).contains(where: { $0.count > 4_096 }) {
            return "明确输入文本过长"
        }
        if let tags, tags.count > 64 || tags.contains(where: { $0.count > 256 }) {
            return "明确输入标签无效"
        }
        return nil
    }
}

final class QuickAddInboxStore: @unchecked Sendable {
    static let shared = QuickAddInboxStore()
    static let defaultProcessingLeaseDuration: TimeInterval = 120
    static let defaultMaxTerminalHistory = 200

    let fileURL: URL
    private let fileLock: CrossProcessFileLock
    private let lock = NSLock()
    private let maxTerminalHistory: Int

    init(
        fileURL: URL? = nil,
        maxTerminalHistory: Int = QuickAddInboxStore.defaultMaxTerminalHistory
    ) {
        let resolvedURL = fileURL ?? Self.defaultFileURL()
        self.fileURL = resolvedURL
        self.fileLock = CrossProcessFileLock(protectedFileURL: resolvedURL)
        self.maxTerminalHistory = max(0, maxTerminalHistory)
    }

    func loadState() -> QuickAddInboxLoadState {
        lock.lock()
        defer { lock.unlock() }
        do {
            return try fileLock.withLock {
                guard let document = try readDocumentFromDisk() else {
                    return .loaded([])
                }
                return .loaded(document.records)
            }
        } catch {
            return .corrupted(
                path: fileURL.path,
                detail: error.localizedDescription
            )
        }
    }

    func record(id: String) throws -> QuickAddInboxRecord? {
        lock.lock()
        defer { lock.unlock() }
        return try fileLock.withLock {
            try readDocumentFromDisk()?.records.first(where: { $0.id == id })
        }
    }

    @discardableResult
    func enqueue(
        _ request: QuickAddInboxRequest,
        now: Date = Date()
    ) throws -> (record: QuickAddInboxRecord, inserted: Bool) {
        try withLockedDocument { document in
            if let existing = document.records.first(where: { $0.id == request.id }) {
                guard existing.request.hasSameIdentity(as: request) else {
                    throw QuickAddInboxStoreError.requestIdentityConflict(id: request.id)
                }
                return (existing, false)
            }
            guard !document.records.contains(where: {
                $0.idempotencyKey == request.idempotencyKey
            }) else {
                throw QuickAddInboxStoreError.duplicateIdempotencyKey(request.idempotencyKey)
            }

            let record = QuickAddInboxRecord(
                request: request,
                explicitInput: ExplicitEntryInput(),
                status: .pendingReview,
                reasons: [],
                warnings: [],
                receipt: nil,
                lastError: nil,
                attempts: 0,
                updatedAt: now,
                lastAttemptAt: nil,
                revision: 0,
                processingToken: nil,
                processingStartedAt: nil,
                postingWasReplay: false,
                forkedFrom: nil,
                supersededBy: nil
            )
            document.records.insert(record, at: 0)
            return (record, true)
        }
    }

    func claim(
        id: String,
        expectedRevision: Int,
        explicitInput: ExplicitEntryInput,
        now: Date = Date(),
        leaseDuration: TimeInterval = QuickAddInboxStore.defaultProcessingLeaseDuration
    ) throws -> QuickAddInboxClaimResult {
        try withLockedDocument { document in
            guard let index = document.records.firstIndex(where: { $0.id == id }) else {
                return .notFound
            }
            let current = document.records[index]
            switch current.status {
            case .committed, .undone:
                return .alreadyCompleted(current)
            case .superseded:
                return .stale(current)
            case .pendingReview, .processing, .failed, .conflict:
                break
            }
            if current.status == .processing,
               let started = current.processingStartedAt,
               started.addingTimeInterval(max(0, leaseDuration)) > now {
                return .busy(current)
            }
            guard current.revision == expectedRevision else {
                return .stale(current)
            }

            let token = UUID().uuidString.lowercased()
            var updated = current
            updated.explicitInput = explicitInput
            updated.status = .processing
            updated.reasons = []
            updated.warnings = []
            updated.receipt = nil
            updated.lastError = nil
            updated.attempts += 1
            updated.lastAttemptAt = now
            updated.updatedAt = now
            updated.revision += 1
            updated.processingToken = token
            updated.processingStartedAt = now
            updated.postingWasReplay = false
            document.records[index] = updated
            return .claimed(record: updated, token: token)
        }
    }

    func finish(
        id: String,
        claimToken: String,
        completion: QuickAddInboxCompletion,
        now: Date = Date()
    ) throws -> QuickAddInboxUpdateResult {
        try withLockedDocument { document in
            guard let index = document.records.firstIndex(where: { $0.id == id }) else {
                return .notFound
            }
            let current = document.records[index]
            if current.status == .committed || current.status == .undone {
                return .alreadyCompleted(current)
            }
            guard current.status == .processing,
                  current.processingToken == claimToken else {
                return .stale(current)
            }

            var updated = current
            updated.status = completion.status
            updated.reasons = completion.reasons
            updated.warnings = completion.warnings
            updated.receipt = completion.receipt
            updated.lastError = completion.lastError
            updated.postingWasReplay = completion.replayed
            updated.processingToken = nil
            updated.processingStartedAt = nil
            updated.updatedAt = now
            updated.revision += 1
            document.records[index] = updated
            return .updated(updated)
        }
    }

    func markUndone(
        id: String,
        receipt: EntryCommitReceipt,
        now: Date = Date()
    ) throws -> QuickAddInboxUpdateResult {
        guard receipt.undoneAt != nil else {
            throw QuickAddInboxStoreError.invalidTransition("撤销回执缺少 undoneAt")
        }
        return try withLockedDocument { document in
            guard let index = document.records.firstIndex(where: { $0.id == id }) else {
                return .notFound
            }
            let current = document.records[index]
            if current.status == .undone,
               current.receipt?.commitID == receipt.commitID {
                return .alreadyCompleted(current)
            }
            guard current.status == .committed,
                  current.receipt?.commitID == receipt.commitID,
                  receipt.idempotencyKey == current.idempotencyKey else {
                return .stale(current)
            }

            var updated = current
            updated.status = .undone
            updated.receipt = receipt
            updated.lastError = nil
            updated.updatedAt = now
            updated.revision += 1
            document.records[index] = updated
            return .updated(updated)
        }
    }

    func recordError(
        id: String,
        expectedRevision: Int? = nil,
        message: String,
        now: Date = Date()
    ) throws -> QuickAddInboxUpdateResult {
        try withLockedDocument { document in
            guard let index = document.records.firstIndex(where: { $0.id == id }) else {
                return .notFound
            }
            let current = document.records[index]
            if let expectedRevision, current.revision != expectedRevision {
                return .stale(current)
            }
            guard current.status == .committed || current.isOpen else {
                return .stale(current)
            }

            var updated = current
            let cleaned = Self.boundedStrings([message]).first ?? "处理失败"
            updated.lastError = cleaned
            updated.updatedAt = now
            updated.revision += 1
            document.records[index] = updated
            return .updated(updated)
        }
    }

    func forkAsNew(
        from sourceID: String,
        explicitInput: ExplicitEntryInput,
        now: Date = Date()
    ) throws -> QuickAddInboxRecord {
        try withLockedDocument { document in
            guard let index = document.records.firstIndex(where: { $0.id == sourceID }) else {
                throw QuickAddInboxStoreError.invalidTransition("找不到来源请求 \(sourceID)")
            }
            let source = document.records[index]
            guard source.status == .pendingReview
                    || source.status == .failed
                    || source.status == .conflict else {
                throw QuickAddInboxStoreError.invalidTransition(
                    "只有待核对、失败或冲突项可以另存为新请求"
                )
            }

            let newID = "quickadd_" + UUID().uuidString.lowercased()
            let request = QuickAddInboxRequest(
                id: newID,
                idempotencyKey: "quickadd:\(newID)",
                createdAt: now,
                origin: source.request.origin,
                note: source.request.note,
                amountText: source.request.amountText,
                type: source.request.type
            )
            let replacement = QuickAddInboxRecord(
                request: request,
                explicitInput: explicitInput,
                status: .pendingReview,
                reasons: source.reasons,
                warnings: source.warnings,
                receipt: nil,
                lastError: nil,
                attempts: 0,
                updatedAt: now,
                lastAttemptAt: nil,
                revision: 0,
                processingToken: nil,
                processingStartedAt: nil,
                postingWasReplay: false,
                forkedFrom: source.id,
                supersededBy: nil
            )

            var superseded = source
            superseded.status = .superseded
            superseded.supersededBy = newID
            superseded.processingToken = nil
            superseded.processingStartedAt = nil
            superseded.lastError = source.lastError ?? "已按当前内容另存为新请求"
            superseded.updatedAt = now
            superseded.revision += 1
            document.records[index] = superseded
            document.records.insert(replacement, at: 0)
            return replacement
        }
    }

    private func withLockedDocument<T>(
        _ operation: (inout QuickAddInboxDocument) throws -> T
    ) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        return try fileLock.withLock {
            var document = try loadDocumentForMutation()
            let before = document
            let output = try operation(&document)
            if document != before {
                trimTerminalHistory(in: &document)
                if let validation = document.validationError() {
                    throw QuickAddInboxStoreError.invalidDocument(validation)
                }
                try write(document)
            }
            return output
        }
    }

    private func loadDocumentForMutation() throws -> QuickAddInboxDocument {
        do {
            return try readDocumentFromDisk() ?? .empty
        } catch let error as QuickAddInboxStoreError {
            throw error
        } catch {
            throw QuickAddInboxStoreError.corruptInbox(
                path: fileURL.path,
                detail: error.localizedDescription
            )
        }
    }

    private func readDocumentFromDisk() throws -> QuickAddInboxDocument? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            decoder.nonConformingFloatDecodingStrategy = .throw
            let document = try decoder.decode(QuickAddInboxDocument.self, from: data)
            if let validation = document.validationError() {
                throw QuickAddInboxStoreError.invalidDocument(validation)
            }
            return document
        } catch let error as QuickAddInboxStoreError {
            throw error
        } catch {
            throw QuickAddInboxStoreError.corruptInbox(
                path: fileURL.path,
                detail: error.localizedDescription
            )
        }
    }

    private func write(_ document: QuickAddInboxDocument) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        try data.write(to: fileURL, options: .atomic)
    }

    private func trimTerminalHistory(in document: inout QuickAddInboxDocument) {
        let terminalStatuses: Set<QuickAddInboxStatus> = [
            .committed, .undone, .superseded,
        ]
        let terminal = document.records
            .filter { terminalStatuses.contains($0.status) }
            .sorted { $0.updatedAt < $1.updatedAt }
        let overflow = terminal.count - maxTerminalHistory
        guard overflow > 0 else { return }
        let removedIDs = Set(terminal.prefix(overflow).map(\.id))
        document.records.removeAll { removedIDs.contains($0.id) }
    }

    private static func boundedStrings(_ values: [String]) -> [String] {
        values
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1_024)) }
            .filter { !$0.isEmpty }
            .prefix(32)
            .map { $0 }
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("MoneyNote", isDirectory: true)
            .appendingPathComponent("quickadd-inbox.json")
    }
}

extension QuickAddInboxCompletion {
    var status: QuickAddInboxStatus {
        switch self {
        case .posted:
            return .committed
        case .pendingReview:
            return .pendingReview
        case .failed:
            return .failed
        case .conflict:
            return .conflict
        }
    }

    var reasons: [String] {
        switch self {
        case .posted:
            return []
        case .pendingReview(let reasons, _), .failed(let reasons, _):
            return QuickAddInboxStore.boundedMessages(reasons)
        case .conflict(let message, let reasons, _):
            let cleaned = QuickAddInboxStore.boundedMessages(reasons)
            return cleaned.isEmpty
                ? QuickAddInboxStore.boundedMessages([message])
                : cleaned
        }
    }

    var warnings: [String] {
        switch self {
        case .posted(_, _, let warnings),
             .pendingReview(_, let warnings),
             .failed(_, let warnings),
             .conflict(_, _, let warnings):
            return QuickAddInboxStore.boundedMessages(warnings)
        }
    }

    var receipt: EntryCommitReceipt? {
        if case .posted(let receipt, _, _) = self {
            return receipt
        }
        return nil
    }

    var replayed: Bool {
        if case .posted(_, let replayed, _) = self {
            return replayed
        }
        return false
    }

    var lastError: String? {
        switch self {
        case .posted:
            return nil
        case .pendingReview:
            return nil
        case .failed(let errors, _):
            let cleaned = QuickAddInboxStore.boundedMessages(errors)
            return cleaned.isEmpty ? "处理失败" : cleaned.joined(separator: "\n")
        case .conflict(let message, let reasons, _):
            if let first = QuickAddInboxStore.boundedMessages(reasons).first {
                return first
            }
            return QuickAddInboxStore.boundedMessages([message]).first ?? "提交发生冲突"
        }
    }
}

extension QuickAddInboxStore {
    static func boundedMessages(_ values: [String]) -> [String] {
        boundedStrings(values)
    }
}
