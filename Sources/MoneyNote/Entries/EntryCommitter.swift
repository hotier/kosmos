import Foundation

enum EntryCommitOrigin: String, Codable, CaseIterable, Sendable {
    case manual
    case assistant
    case text
    case vision
    case scan
    case quickAdd
}

@MainActor
protocol EntryCommitLedgerAccess: AnyObject {
    var revision: Int { get }
    var transactions: [Transaction] { get }

    func add(_ transaction: Transaction)
    func delete(_ id: String)
    func flush() async -> Bool
    func synchronizeExternalChanges() -> Bool
}

extension Store: EntryCommitLedgerAccess {}

struct EntryCommitRequest: Equatable, Hashable, Codable, Sendable {
    let idempotencyKey: String
    let sourceFingerprint: String?
    let origin: EntryCommitOrigin
    let expectedRevision: Int?
    let entry: PreparedEntry
    let receiptUri: String?
    let createdAt: Date

    init(
        idempotencyKey: String,
        sourceFingerprint: String? = nil,
        origin: EntryCommitOrigin,
        expectedRevision: Int? = nil,
        entry: PreparedEntry,
        receiptUri: String? = nil,
        createdAt: Date = Date()
    ) {
        self.idempotencyKey = idempotencyKey
        self.sourceFingerprint = sourceFingerprint
        self.origin = origin
        self.expectedRevision = expectedRevision
        self.entry = entry
        self.receiptUri = receiptUri
        self.createdAt = createdAt
    }

    var preparedEntry: PreparedEntry { entry }

    var contentFingerprint: String {
        EntryContentFingerprint.digest(
            entry: entry,
            origin: origin,
            sourceFingerprint: Self.normalizedSourceFingerprint(sourceFingerprint),
            receiptUri: receiptUri
        )
    }

    static func normalizedSourceFingerprint(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct EntryCommitReceipt: Equatable, Codable, Sendable {
    let commitID: String
    let transactionId: String
    let idempotencyKey: String
    let sourceFingerprint: String?
    let origin: EntryCommitOrigin
    let entry: PreparedEntry
    let receiptUri: String?
    let createdAt: Date
    let committedAt: Date
    let revisionAfterCommit: Int?
    let undoneAt: Date?

    init(
        commitID: String,
        transactionId: String,
        idempotencyKey: String,
        sourceFingerprint: String?,
        origin: EntryCommitOrigin,
        entry: PreparedEntry,
        receiptUri: String?,
        createdAt: Date,
        committedAt: Date,
        revisionAfterCommit: Int?,
        undoneAt: Date? = nil
    ) {
        self.commitID = commitID
        self.transactionId = transactionId
        self.idempotencyKey = idempotencyKey
        self.sourceFingerprint = sourceFingerprint
        self.origin = origin
        self.entry = entry
        self.receiptUri = receiptUri
        self.createdAt = createdAt
        self.committedAt = committedAt
        self.revisionAfterCommit = revisionAfterCommit
        self.undoneAt = undoneAt
    }

    var transaction: Transaction {
        var transaction = entry.makeTransaction(createdAt: createdAt, receiptUri: receiptUri)
        transaction.id = transactionId
        return transaction
    }
}

struct EntryCommitConflict: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case idempotencyKeyReused
        case duplicateSourceFingerprint
        case committedTransactionMissing
        case revisionMismatch(expected: Int, actual: Int)
    }

    let reason: Reason
    let message: String
    let existingReceipt: EntryCommitReceipt?
}

struct EntryCommitRejection: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case invalidRequest
        case journalFailure
        case transactionIDCollision
    }

    let reason: Reason
    let message: String
}

enum EntryCommitOutcome: Equatable, Sendable {
    case committed(EntryCommitReceipt)
    case replayed(EntryCommitReceipt)
    case conflict(EntryCommitConflict)
    case rejected(EntryCommitRejection)

    var receipt: EntryCommitReceipt? {
        switch self {
        case .committed(let receipt), .replayed(let receipt):
            return receipt
        case .conflict, .rejected:
            return nil
        }
    }
}

struct EntryUndoConflict: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case commitNotCompleted
        case transactionModified
        case journalFailure
    }

    let reason: Reason
    let message: String
    let receipt: EntryCommitReceipt?
}

enum EntryUndoOutcome: Equatable, Sendable {
    case undone(EntryCommitReceipt)
    case replayed(EntryCommitReceipt)
    case conflict(EntryUndoConflict)
    case notFound

    var receipt: EntryCommitReceipt? {
        switch self {
        case .undone(let receipt), .replayed(let receipt):
            return receipt
        case .conflict, .notFound:
            return nil
        }
    }
}

@MainActor
final class EntryCommitter {
    private let store: any EntryCommitLedgerAccess
    private let journal: EntryJournalStore
    private var isSerializingOperation = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(store: any EntryCommitLedgerAccess, journalURL: URL? = nil) {
        self.store = store
        self.journal = EntryJournalStore(fileURL: journalURL ?? Self.defaultJournalURL())
        recoverInterruptedOperations()
    }

    func commit(
        _ request: EntryCommitRequest,
        reviewedByUser: Bool = false
    ) async -> EntryCommitOutcome {
        await acquireSerialization()
        defer { releaseSerialization() }
        return await performCommit(request, reviewedByUser: reviewedByUser)
    }

    func undo(commitID: String) async -> EntryUndoOutcome {
        await acquireSerialization()
        defer { releaseSerialization() }
        return await performUndo(commitID: commitID)
    }

    func activeReceipt(forSourceFingerprint rawValue: String) -> EntryCommitReceipt? {
        let source = EntryCommitRequest.normalizedSourceFingerprint(rawValue)
        guard let source else { return nil }
        guard store.synchronizeExternalChanges() else { return nil }
        do {
            return try journal.records(
                matchingSourceFingerprint: source
            ).first { record in
                record.sourceFingerprint == source
                    && record.status == .committed
                    && record.receipt.undoneAt == nil
                    && store.transactions.contains(where: {
                        $0.id == record.transactionId
                    })
            }?.receipt
        } catch {
            diagLog(
                "EntryCommitter",
                "读取来源提交回执失败：\(error.localizedDescription)",
                category: .error,
                level: .error
            )
            return nil
        }
    }

    private func performCommit(
        _ request: EntryCommitRequest,
        reviewedByUser: Bool
    ) async -> EntryCommitOutcome {
        guard let normalized = normalize(request) else {
            return .rejected(EntryCommitRejection(
                reason: .invalidRequest,
                message: "提交请求缺少有效的幂等键、日期或金额。"
            ))
        }
        guard store.synchronizeExternalChanges() else {
            return .conflict(EntryCommitConflict(
                reason: .revisionMismatch(
                    expected: request.expectedRevision ?? store.revision,
                    actual: store.revision
                ),
                message: "检测到其他进程写入了账本，且当前实例仍有未保存修改；请回到 App 刷新后再试。",
                existingReceipt: nil
            ))
        }

        let now = Date()
        var records: [EntryJournalRecord]
        do {
            records = try journal.recordsForCommitLookup(
                key: normalized.key,
                sourceFingerprint: normalized.sourceFingerprint
            )
        } catch {
            return .rejected(EntryCommitRejection(
                reason: .journalFailure,
                message: "读取提交日志失败：\(error.localizedDescription)"
            ))
        }
        if reviewedByUser {
            let candidates = missingCommittedRecords(
                for: normalized,
                in: records
            )
            if !candidates.isEmpty {
                if let conflict = retirementPreflightConflict(
                    request: request,
                    normalized: normalized,
                    candidates: candidates,
                    records: records
                ) {
                    return .conflict(conflict)
                }
                if !retireMissingCommittedRecords(
                    candidates,
                    now: now
                ) {
                    return .rejected(EntryCommitRejection(
                        reason: .journalFailure,
                        message: "更新失效提交记录失败，未重新入账。"
                    ))
                }
                do {
                    records = try journal.recordsForCommitLookup(
                        key: normalized.key,
                        sourceFingerprint: normalized.sourceFingerprint
                    )
                } catch {
                    return .rejected(EntryCommitRejection(
                        reason: .journalFailure,
                        message: "重新读取提交日志失败：\(error.localizedDescription)"
                    ))
                }
            }
        }
        if let existing = bestRecord(forKey: normalized.key, in: records) {
            let contentMatches = existing.contentFingerprint == normalized.fingerprint
            let sharesConsumedSource = existing.sourceFingerprint != nil
                && existing.sourceFingerprint == normalized.sourceFingerprint
            if !contentMatches && !sharesConsumedSource {
                return .conflict(EntryCommitConflict(
                    reason: .idempotencyKeyReused,
                    message: "该幂等键已用于另一笔不同内容的提交。",
                    existingReceipt: existing.settledReceipt
                ))
            }

            switch existing.status {
            case .committed:
                guard store.transactions.contains(where: {
                    $0.id == existing.transactionId
                }) else {
                    return .conflict(EntryCommitConflict(
                        reason: .committedTransactionMissing,
                        message: "此前提交对应的交易已不在账本中，请核对后再确认是否重新入账。",
                        existingReceipt: nil
                    ))
                }
                return .replayed(existing.receipt)
            case .undone:
                return .replayed(existing.receipt)
            case .undoing:
                return replayReconciledUndoing(existing, now: now)
            case .pending:
                if store.transactions.contains(where: { $0.id == existing.transactionId }) {
                    return replayReconciledCommitted(existing, now: now)
                }
                return await retryCommit(
                    request: request,
                    normalized: normalized,
                    record: existing,
                    allRecords: records,
                    now: now
                )
            case .failed:
                if store.transactions.contains(where: { $0.id == existing.transactionId }) {
                    return replayReconciledCommitted(existing, now: now)
                }
                return await retryCommit(
                    request: request,
                    normalized: normalized,
                    record: existing,
                    allRecords: records,
                    now: now
                )
            }
        }

        if let conflict = preconditionConflict(
            request: request,
            sourceFingerprint: normalized.sourceFingerprint,
            excludingCommitID: nil,
            records: records
        ) {
            return .conflict(conflict)
        }

        let identifiers: (commitID: String, transactionId: String)
        do {
            identifiers = try makeUniqueIdentifiers(records: records)
        } catch {
            return .rejected(EntryCommitRejection(
                reason: .transactionIDCollision,
                message: "无法生成唯一交易标识，提交已拒绝。"
            ))
        }

        let record = EntryJournalRecord(
            commitID: identifiers.commitID,
            transactionId: identifiers.transactionId,
            idempotencyKey: normalized.key,
            contentFingerprint: normalized.fingerprint,
            sourceFingerprint: normalized.sourceFingerprint,
            origin: request.origin,
            entry: request.entry,
            receiptUri: request.receiptUri,
            createdAt: request.createdAt,
            expectedRevision: request.expectedRevision,
            status: .pending,
            updatedAt: now
        )
        do {
            try persist(record)
        } catch {
            return .rejected(EntryCommitRejection(
                reason: .journalFailure,
                message: "写入待提交日志失败：\(error.localizedDescription)"
            ))
        }

        return await commitPending(record)
    }

    private func retryCommit(
        request: EntryCommitRequest,
        normalized: NormalizedRequest,
        record existing: EntryJournalRecord,
        allRecords: [EntryJournalRecord],
        now: Date
    ) async -> EntryCommitOutcome {
        if let conflict = preconditionConflict(
            request: request,
            sourceFingerprint: normalized.sourceFingerprint,
            excludingCommitID: existing.commitID,
            records: allRecords
        ) {
            return .conflict(conflict)
        }

        var pending = existing
        pending.status = .pending
        pending.updatedAt = now
        pending.committedAt = nil
        pending.revisionAfterCommit = nil
        pending.failureMessage = nil
        pending.undoneAt = nil
        pending.contentFingerprint = normalized.fingerprint
        pending.sourceFingerprint = normalized.sourceFingerprint
        pending.origin = request.origin
        pending.entry = request.entry
        pending.receiptUri = request.receiptUri
        pending.createdAt = request.createdAt
        pending.expectedRevision = request.expectedRevision
        do {
            try persist(pending)
        } catch {
            return .rejected(EntryCommitRejection(
                reason: .journalFailure,
                message: "更新待提交日志失败：\(error.localizedDescription)"
            ))
        }

        return await commitPending(pending)
    }

    private func commitPending(_ pendingRecord: EntryJournalRecord) async -> EntryCommitOutcome {
        let transaction = pendingRecord.expectedTransaction
        guard !store.transactions.contains(where: { $0.id == transaction.id }) else {
            var failed = pendingRecord
            failed.status = .failed
            failed.updatedAt = Date()
            failed.failureMessage = "账本中已存在相同交易标识，未写入。"
            _ = try? persist(failed)
            return .rejected(EntryCommitRejection(
                reason: .transactionIDCollision,
                message: "账本中已存在相同交易标识，未写入。"
            ))
        }

        store.add(transaction)
        let revisionAfterCommit = store.revision
        guard await store.flush() else {
            store.delete(transaction.id)
            var failed = pendingRecord
            failed.status = .failed
            failed.updatedAt = Date()
            failed.failureMessage = "账本写入磁盘失败，交易已从内存回滚。"
            _ = try? persist(failed)
            return .rejected(EntryCommitRejection(
                reason: .journalFailure,
                message: failed.failureMessage ?? "账本写入磁盘失败。"
            ))
        }

        let committedAt = Date()
        var committed = pendingRecord
        committed.status = .committed
        committed.updatedAt = committedAt
        committed.committedAt = committedAt
        committed.revisionAfterCommit = revisionAfterCommit
        committed.failureMessage = nil
        do {
            try persist(committed)
        } catch {
            store.delete(transaction.id)
            let rollbackSucceeded = await store.flush()
            if !rollbackSucceeded {
                if !store.transactions.contains(where: { $0.id == transaction.id }) {
                    store.add(transaction)
                }
                return .rejected(EntryCommitRejection(
                    reason: .journalFailure,
                    message: "交易已写入，但提交日志与回滚均失败；请先核对账本，避免重复记账。"
                ))
            }
            var failed = pendingRecord
            failed.status = .failed
            failed.updatedAt = Date()
            failed.failureMessage = "提交日志写入失败，交易已从账本回滚。"
            _ = try? persist(failed)
            return .rejected(EntryCommitRejection(
                reason: .journalFailure,
                message: failed.failureMessage ?? "提交日志写入失败。"
            ))
        }
        return .committed(committed.receipt)
    }

    private func replayReconciledCommitted(
        _ existing: EntryJournalRecord,
        now: Date
    ) -> EntryCommitOutcome {
        var committed = existing
        committed.status = .committed
        committed.updatedAt = now
        committed.committedAt = existing.committedAt ?? now
        committed.revisionAfterCommit = existing.revisionAfterCommit ?? store.revision
        committed.failureMessage = nil
        committed.undoneAt = nil
        do {
            try persist(committed)
        } catch {
            return .rejected(EntryCommitRejection(
                reason: .journalFailure,
                message: "交易已在账本中，但提交日志尚未确认；请先核对账本，避免重复记账。"
            ))
        }
        return .replayed(committed.receipt)
    }

    private func replayReconciledUndoing(
        _ existing: EntryJournalRecord,
        now: Date
    ) -> EntryCommitOutcome {
        let transactionStillExists = store.transactions.contains {
            $0.id == existing.transactionId
        }
        var reconciled = existing
        reconciled.updatedAt = now
        reconciled.failureMessage = nil
        if transactionStillExists {
            reconciled.status = .committed
            reconciled.committedAt = existing.committedAt ?? now
            reconciled.undoneAt = nil
        } else {
            reconciled.status = .undone
            reconciled.committedAt = existing.committedAt ?? now
            reconciled.undoneAt = existing.undoneAt ?? now
        }
        _ = try? persist(reconciled)
        return .replayed(reconciled.receipt)
    }

    private func performUndo(commitID rawCommitID: String) async -> EntryUndoOutcome {
        let commitID = rawCommitID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !commitID.isEmpty else {
            return .notFound
        }
        guard store.synchronizeExternalChanges() else {
            return .conflict(EntryUndoConflict(
                reason: .transactionModified,
                message: "检测到其他进程写入了账本，且当前实例仍有未保存修改；请刷新后再撤销。",
                receipt: nil
            ))
        }

        let existing: EntryJournalRecord?
        do {
            existing = try journal.record(forCommitID: commitID)
        } catch {
            return .conflict(EntryUndoConflict(
                reason: .journalFailure,
                message: "读取提交日志失败：\(error.localizedDescription)",
                receipt: nil
            ))
        }
        guard let existing else {
            return .notFound
        }

        switch existing.status {
        case .undone:
            return .replayed(existing.receipt)
        case .failed:
            return .conflict(EntryUndoConflict(
                reason: .commitNotCompleted,
                message: "原提交尚未完成，未执行撤销。",
                receipt: nil
            ))
        case .undoing:
            if !store.transactions.contains(where: { $0.id == existing.transactionId }) {
                let now = Date()
                var undone = existing
                undone.status = .undone
                undone.updatedAt = now
                undone.undoneAt = existing.undoneAt ?? now
                undone.committedAt = existing.committedAt ?? now
                undone.failureMessage = nil
                _ = try? persist(undone)
                return .replayed(undone.receipt)
            }
        case .pending:
            guard store.transactions.contains(where: { $0.id == existing.transactionId }) else {
                return .conflict(EntryUndoConflict(
                    reason: .commitNotCompleted,
                    message: "原提交尚未完成，未执行撤销。",
                    receipt: nil
                ))
            }
        case .committed:
            break
        }

        guard let current = store.transactions.first(where: { $0.id == existing.transactionId }) else {
            return .notFound
        }
        guard EntryCommitTransactionMatcher.matches(
            current,
            existing.expectedTransaction
        ) else {
            return .conflict(EntryUndoConflict(
                reason: .transactionModified,
                message: "账本中的交易与提交记录不一致，为避免误删未执行撤销。",
                receipt: existing.settledReceipt
            ))
        }

        let now = Date()
        var undoing = existing
        undoing.status = .undoing
        undoing.updatedAt = now
        undoing.committedAt = existing.committedAt ?? now
        undoing.failureMessage = nil
        undoing.undoneAt = nil
        if existing.status != .undoing {
            do {
                try persist(undoing)
            } catch {
                return .conflict(EntryUndoConflict(
                    reason: .journalFailure,
                    message: "写入撤销日志失败：\(error.localizedDescription)",
                    receipt: existing.settledReceipt
                ))
            }
        }

        store.delete(existing.transactionId)
        guard await store.flush() else {
            store.add(current)
            var reconciled = undoing
            reconciled.status = existing.status == .pending ? .committed : existing.status
            reconciled.updatedAt = Date()
            reconciled.failureMessage = "撤销写入磁盘失败，交易已恢复到内存。"
            _ = try? persist(reconciled)
            return .conflict(EntryUndoConflict(
                reason: .journalFailure,
                message: reconciled.failureMessage ?? "撤销写入磁盘失败。",
                receipt: reconciled.settledReceipt
            ))
        }

        let undoneAt = Date()
        var undone = undoing
        undone.status = .undone
        undone.updatedAt = undoneAt
        undone.undoneAt = undoneAt
        _ = try? persist(undone)
        return .undone(undone.receipt)
    }

    private func recoverInterruptedOperations() {
        let records = journal.snapshot()
        guard records.contains(where: {
            $0.status == .pending || $0.status == .undoing
        }) else {
            return
        }

        let now = Date()
        _ = try? journal.update { records in
            for index in records.indices {
                switch records[index].status {
                case .pending:
                    if store.transactions.contains(where: {
                        $0.id == records[index].transactionId
                    }) {
                        records[index].status = .committed
                        records[index].committedAt = records[index].committedAt ?? now
                        records[index].revisionAfterCommit = records[index].revisionAfterCommit
                            ?? store.revision
                        records[index].failureMessage = nil
                    } else {
                        records[index].status = .failed
                        records[index].failureMessage = "恢复时未在账本中找到该交易，可重试同一幂等键。"
                    }
                    records[index].updatedAt = now
                case .undoing:
                    if store.transactions.contains(where: {
                        $0.id == records[index].transactionId
                    }) {
                        records[index].status = .committed
                        records[index].committedAt = records[index].committedAt ?? now
                        records[index].undoneAt = nil
                    } else {
                        records[index].status = .undone
                        records[index].committedAt = records[index].committedAt ?? now
                        records[index].undoneAt = records[index].undoneAt ?? now
                    }
                    records[index].updatedAt = now
                case .committed, .failed, .undone:
                    break
                }
            }
        }
    }

    private func missingCommittedRecords(
        for normalized: NormalizedRequest,
        in records: [EntryJournalRecord]
    ) -> [EntryJournalRecord] {
        records.filter { record in
            guard record.status == .committed,
                  !store.transactions.contains(where: {
                      $0.id == record.transactionId
                  }) else {
                return false
            }
            let sharesKey = record.idempotencyKey == normalized.key
            let sharesSource = normalized.sourceFingerprint != nil
                && record.sourceFingerprint == normalized.sourceFingerprint
            return sharesKey || sharesSource
        }
    }

    private func retirementPreflightConflict(
        request: EntryCommitRequest,
        normalized: NormalizedRequest,
        candidates: [EntryJournalRecord],
        records: [EntryJournalRecord]
    ) -> EntryCommitConflict? {
        let candidateIDs = Set(candidates.map(\.commitID))
        var projected = records
        for index in projected.indices where candidateIDs.contains(projected[index].commitID) {
            projected[index].status = .failed
        }

        if let existing = bestRecord(forKey: normalized.key, in: projected) {
            let contentMatches = existing.contentFingerprint == normalized.fingerprint
            let sharesConsumedSource = existing.sourceFingerprint != nil
                && existing.sourceFingerprint == normalized.sourceFingerprint
            if !contentMatches && !sharesConsumedSource {
                return EntryCommitConflict(
                    reason: .idempotencyKeyReused,
                    message: "该幂等键已用于另一笔不同内容的提交。",
                    existingReceipt: existing.settledReceipt
                )
            }
        }

        return preconditionConflict(
            request: request,
            sourceFingerprint: normalized.sourceFingerprint,
            excludingCommitID: nil,
            records: projected
        )
    }

    private func retireMissingCommittedRecords(
        _ candidates: [EntryJournalRecord],
        now: Date
    ) -> Bool {
        guard !candidates.isEmpty else { return true }
        do {
            for candidate in candidates {
                guard let current = try journal.record(
                    forCommitID: candidate.commitID
                ),
                current.status == .committed,
                !store.transactions.contains(where: {
                    $0.id == current.transactionId
                }) else {
                    continue
                }
                var retired = current
                retired.status = .failed
                retired.updatedAt = now
                retired.failureMessage = "原交易已不在账本中，用户核对确认后重新提交。"
                retired.undoneAt = nil
                try journal.upsert(retired)
            }
            return true
        } catch {
            return false
        }
    }

    private func preconditionConflict(
        request: EntryCommitRequest,
        sourceFingerprint: String?,
        excludingCommitID: String?,
        records: [EntryJournalRecord]
    ) -> EntryCommitConflict? {
        if let expectedRevision = request.expectedRevision,
           expectedRevision != store.revision {
            return EntryCommitConflict(
                reason: .revisionMismatch(expected: expectedRevision, actual: store.revision),
                message: "账本版本已变化，未写入本次提交。",
                existingReceipt: nil
            )
        }

        guard let sourceFingerprint else { return nil }
        if let consumed = records.first(where: {
            $0.commitID != excludingCommitID
                && $0.sourceFingerprint == sourceFingerprint
                && $0.status != .failed
        }) {
            if consumed.status == .committed,
               !store.transactions.contains(where: {
                   $0.id == consumed.transactionId
               }) {
                return EntryCommitConflict(
                    reason: .committedTransactionMissing,
                    message: "该来源此前对应的交易已不在账本中，请核对后再确认是否重新入账。",
                    existingReceipt: nil
                )
            }
            return EntryCommitConflict(
                reason: .duplicateSourceFingerprint,
                message: "该来源指纹已被消费，不能重复自动入账。",
                existingReceipt: consumed.settledReceipt
            )
        }
        return nil
    }

    private func normalize(_ request: EntryCommitRequest) -> NormalizedRequest? {
        let key = request.idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty,
              request.entry.amountCents > 0,
              request.createdAt.timeIntervalSince1970.isFinite,
              request.entry.date.value.timeIntervalSinceReferenceDate.isFinite,
              (request.entry.extractionConfidence?.isFinite ?? true) else {
            return nil
        }
        return NormalizedRequest(
            key: key,
            sourceFingerprint: EntryCommitRequest.normalizedSourceFingerprint(
                request.sourceFingerprint
            ),
            fingerprint: request.contentFingerprint
        )
    }

    private func makeUniqueIdentifiers(
        records: [EntryJournalRecord]
    ) throws -> (commitID: String, transactionId: String) {
        let existingCommitIDs = Set(records.map(\.commitID))
        let existingTransactionIDs = Set(records.map(\.transactionId))
        let storeTransactionIDs = Set(store.transactions.map(\.id))

        for _ in 0..<8 {
            let commitID = UUID().uuidString.lowercased()
            let transactionId = UUID().uuidString.lowercased()
            guard !existingCommitIDs.contains(commitID),
                  !existingTransactionIDs.contains(transactionId),
                  !storeTransactionIDs.contains(transactionId) else {
                continue
            }
            return (commitID, transactionId)
        }
        throw EntryJournalStoreError.invalidRecord
    }

    private func persist(_ record: EntryJournalRecord) throws {
        try journal.upsert(record)
    }

    private func bestRecord(
        forKey key: String,
        in records: [EntryJournalRecord]
    ) -> EntryJournalRecord? {
        records
            .filter { $0.idempotencyKey == key }
            .max { lhs, rhs in
                recordRank(lhs) < recordRank(rhs)
            }
    }

    private func bestRecord(
        forCommitID commitID: String,
        in records: [EntryJournalRecord]
    ) -> EntryJournalRecord? {
        records
            .filter { $0.commitID == commitID }
            .max { lhs, rhs in
                recordRank(lhs) < recordRank(rhs)
            }
    }

    private func recordRank(_ record: EntryJournalRecord) -> (Int, Date) {
        let statusRank: Int
        switch record.status {
        case .undone: statusRank = 4
        case .committed: statusRank = 3
        case .undoing: statusRank = 2
        case .pending: statusRank = 1
        case .failed: statusRank = 0
        }
        return (statusRank, record.updatedAt)
    }

    private func acquireSerialization() async {
        if !isSerializingOperation {
            isSerializingOperation = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseSerialization() {
        if waiters.isEmpty {
            isSerializingOperation = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }

    private static func defaultJournalURL() -> URL {
        let directory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return directory.appendingPathComponent("entry-journal.json")
    }
}

private struct NormalizedRequest {
    let key: String
    let sourceFingerprint: String?
    let fingerprint: String
}

private extension EntryJournalRecord {
    var receipt: EntryCommitReceipt {
        EntryCommitReceipt(
            commitID: commitID,
            transactionId: transactionId,
            idempotencyKey: idempotencyKey,
            sourceFingerprint: sourceFingerprint,
            origin: origin,
            entry: entry,
            receiptUri: receiptUri,
            createdAt: createdAt,
            committedAt: committedAt ?? updatedAt,
            revisionAfterCommit: revisionAfterCommit,
            undoneAt: undoneAt
        )
    }

    var settledReceipt: EntryCommitReceipt? {
        switch status {
        case .committed, .undone:
            return receipt
        case .pending, .failed, .undoing:
            return nil
        }
    }
}

private enum EntryCommitTransactionMatcher {
    static func matches(_ existing: Transaction, _ expected: Transaction) -> Bool {
        existing.id == expected.id
            && existing.amountCents == expected.amountCents
            && existing.type == expected.type
            && existing.categoryId == expected.categoryId
            && existing.bookId == expected.bookId
            && existing.accountId == expected.accountId
            && existing.toAccountId == expected.toAccountId
            && existing.merchant == expected.merchant
            && existing.productName == expected.productName
            && existing.note == expected.note
            && existing.date == expected.date
            && existing.tags == expected.tags
            && existing.receiptUri == expected.receiptUri
            && abs(existing.createdAt - expected.createdAt) <= 0.000_001
            && existing.discountCents == expected.discountCents
            && existing.discountType == expected.discountType
            && existing.discountTime == expected.discountTime
            && existing.discountNote == expected.discountNote
            && existing.refundCents == expected.refundCents
            && existing.refundAccountId == expected.refundAccountId
            && existing.refundTime == expected.refundTime
            && existing.refundNote == expected.refundNote
            && existing.installmentMonths == expected.installmentMonths
            && existing.recurringRuleId == expected.recurringRuleId
            && existing.location == expected.location
            && existing.isReimbursable == expected.isReimbursable
            && existing.excludeFromIncome == expected.excludeFromIncome
            && existing.excludeFromBudget == expected.excludeFromBudget
    }
}

enum EntryContentFingerprint {
    static func digest(
        entry: PreparedEntry,
        origin: EntryCommitOrigin,
        sourceFingerprint: String?,
        receiptUri: String?
    ) -> String {
        var writer = CanonicalWriter()
        let hasLocation = entry.location != nil
        let fingerprintVersion = hasLocation
            ? "moneynote.entry-commit.content.v2"
            : "moneynote.entry-commit.content.v1"
        writer.append(fingerprintVersion)
        writer.append(entry.amountCents)
        writer.append(entry.type.rawValue)
        writer.append(entry.date.value.timeIntervalSinceReferenceDate)
        writer.append(entry.date.precision.rawValue)
        writer.append(entry.date.timeZoneIdentifier)
        writer.append(entry.bookId)
        writer.append(entry.categoryId)
        writer.append(entry.accountId)
        writer.append(entry.toAccountId)
        writer.append(entry.merchant)
        writer.append(entry.productName)
        writer.append(entry.note)
        writer.append(entry.tags.count)
        for tag in entry.tags {
            writer.append(tag)
        }
        writer.append(entry.currency)
        writer.append(entry.captureSource?.rawValue)
        writer.append(entry.extractionConfidence)
        writer.append(receiptUri)
        writer.append(origin.rawValue)
        writer.append(sourceFingerprint)
        if hasLocation {
            writer.append(entry.location)
        }
        return EntrySHA256.hexDigest(writer.bytes)
    }
}

private struct CanonicalWriter {
    var bytes: [UInt8] = []

    mutating func append(_ value: String) {
        let utf8 = Array(value.utf8)
        append(UInt64(utf8.count))
        bytes.append(contentsOf: utf8)
    }

    mutating func append(_ value: String?) {
        guard let value else {
            append(UInt8(0))
            return
        }
        append(UInt8(1))
        append(value)
    }

    mutating func append(_ value: Int) {
        append(String(value))
    }

    mutating func append(_ value: Double?) {
        guard let value else {
            append(UInt8(0))
            return
        }
        append(UInt8(1))
        let normalized = value == 0 ? 0.0 : value
        append(normalized.bitPattern)
    }

    mutating func append(_ value: UInt8) {
        bytes.append(value)
    }

    mutating func append(_ value: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
    }
}

private enum EntrySHA256 {
    private static let initialHash: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
        0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]

    private static let constants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5,
        0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
        0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc,
        0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
        0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
        0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3,
        0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5,
        0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
        0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    static func hexDigest(_ input: [UInt8]) -> String {
        var message = input
        let bitLength = UInt64(message.count) &* 8
        message.append(0x80)
        while message.count % 64 != 56 {
            message.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
        }

        var hash = initialHash
        var words = [UInt32](repeating: 0, count: 64)

        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            for index in 0..<16 {
                let offset = chunkStart + index * 4
                words[index] = (UInt32(message[offset]) << 24)
                    | (UInt32(message[offset + 1]) << 16)
                    | (UInt32(message[offset + 2]) << 8)
                    | UInt32(message[offset + 3])
            }
            for index in 16..<64 {
                let word15 = words[index - 15]
                let word2 = words[index - 2]
                let sigma0 = rotateRight(word15, by: 7)
                    ^ rotateRight(word15, by: 18)
                    ^ (word15 >> 3)
                let sigma1 = rotateRight(word2, by: 17)
                    ^ rotateRight(word2, by: 19)
                    ^ (word2 >> 10)
                words[index] = words[index - 16]
                    &+ sigma0
                    &+ words[index - 7]
                    &+ sigma1
            }

            var a = hash[0]
            var b = hash[1]
            var c = hash[2]
            var d = hash[3]
            var e = hash[4]
            var f = hash[5]
            var g = hash[6]
            var h = hash[7]

            for index in 0..<64 {
                let sum1 = rotateRight(e, by: 6)
                    ^ rotateRight(e, by: 11)
                    ^ rotateRight(e, by: 25)
                let choice = (e & f) ^ ((~e) & g)
                let temporary1 = h
                    &+ sum1
                    &+ choice
                    &+ constants[index]
                    &+ words[index]
                let sum0 = rotateRight(a, by: 2)
                    ^ rotateRight(a, by: 13)
                    ^ rotateRight(a, by: 22)
                let majority = (a & b) ^ (a & c) ^ (b & c)
                let temporary2 = sum0 &+ majority

                h = g
                g = f
                f = e
                e = d &+ temporary1
                d = c
                c = b
                b = a
                a = temporary1 &+ temporary2
            }

            hash[0] = hash[0] &+ a
            hash[1] = hash[1] &+ b
            hash[2] = hash[2] &+ c
            hash[3] = hash[3] &+ d
            hash[4] = hash[4] &+ e
            hash[5] = hash[5] &+ f
            hash[6] = hash[6] &+ g
            hash[7] = hash[7] &+ h
        }

        let hexDigits = Array("0123456789abcdef".utf8)
        var output = [UInt8]()
        output.reserveCapacity(64)
        for word in hash {
            for shift in stride(from: 28, through: 0, by: -4) {
                output.append(hexDigits[Int((word >> UInt32(shift)) & 0x0f)])
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func rotateRight(_ value: UInt32, by amount: UInt32) -> UInt32 {
        (value >> amount) | (value << (32 - amount))
    }
}
