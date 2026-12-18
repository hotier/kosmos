import Foundation

enum QuickAddInboxRunResult: Equatable, Sendable {
    case completed(record: QuickAddInboxRecord, replayed: Bool)
    case pendingReview(record: QuickAddInboxRecord)
    case failed(record: QuickAddInboxRecord)
    case conflict(record: QuickAddInboxRecord)
    case busy(record: QuickAddInboxRecord)
    case stale(record: QuickAddInboxRecord)
    case superseded(record: QuickAddInboxRecord)

    var record: QuickAddInboxRecord {
        switch self {
        case .completed(let record, _),
             .pendingReview(let record),
             .failed(let record),
             .conflict(let record),
             .busy(let record),
             .stale(let record),
             .superseded(let record):
            return record
        }
    }
}

enum QuickAddInboxUndoResult: Equatable, Sendable {
    case undone(record: QuickAddInboxRecord)
    case failed(record: QuickAddInboxRecord, message: String)
}

enum QuickAddInboxProcessorError: Error, LocalizedError, Equatable {
    case recordNotFound(String)
    case completedButInboxUpdateFailed(commitID: String, detail: String)
    case undoneButInboxUpdateFailed(commitID: String, detail: String)

    var errorDescription: String? {
        switch self {
        case .recordNotFound(let id):
            return "找不到 QuickAdd 请求 \(id)。"
        case .completedButInboxUpdateFailed(let commitID, let detail):
            return "账本已提交（回执 \(commitID)），但收件箱状态保存失败：\(detail)。请刷新后重试核对，系统会按同一幂等键重放确认。"
        case .undoneButInboxUpdateFailed(let commitID, let detail):
            return "账本已撤销（回执 \(commitID)），但收件箱状态保存失败：\(detail)。请刷新后重试撤销，系统会按原回执确认。"
        }
    }
}

@MainActor
final class QuickAddInboxProcessor {
    private let ledger: any EntryCatalogAccess
    private let inbox: QuickAddInboxStore
    private let coordinatorOverride: EntryCoordinator?

    init(
        ledger: any EntryCatalogAccess,
        inbox: QuickAddInboxStore = .shared,
        coordinator: EntryCoordinator? = nil
    ) {
        self.ledger = ledger
        self.inbox = inbox
        self.coordinatorOverride = coordinator
    }

    func submitNew(
        note: String,
        amountText: String,
        type: TxType,
        origin: QuickAddInboxOrigin,
        now: Date = Date()
    ) async throws -> QuickAddInboxRunResult {
        let request = QuickAddInboxRequest.make(
            note: note,
            amountText: amountText,
            type: type,
            origin: origin,
            now: now
        )
        let queued = try inbox.enqueue(request, now: now)
        return try await run(
            recordID: request.id,
            expectedRevision: queued.record.revision,
            explicitInput: queued.record.explicitInput,
            reviewed: false,
            now: now
        )
    }

    /// AppIntent 在进入 EntryPipeline 前就能判定为非法的输入，同样保存为可编辑失败项。
    func recordRejectedNew(
        note: String,
        amountText: String,
        type: TxType,
        origin: QuickAddInboxOrigin,
        reasons: [String],
        warnings: [String] = [],
        now: Date = Date()
    ) throws -> QuickAddInboxRunResult {
        let request = QuickAddInboxRequest.make(
            note: note,
            amountText: amountText,
            type: type,
            origin: origin,
            now: now
        )
        let queued = try inbox.enqueue(request, now: now)
        let claim = try inbox.claim(
            id: request.id,
            expectedRevision: queued.record.revision,
            explicitInput: queued.record.explicitInput,
            now: now
        )
        switch claim {
        case .claimed(_, let token):
            let finished = try inbox.finish(
                id: request.id,
                claimToken: token,
                completion: .failed(errors: reasons, warnings: warnings),
                now: now
            )
            return try runResult(from: finished, recordID: request.id)
        case .alreadyCompleted(let record):
            return .completed(record: record, replayed: true)
        case .busy(let record):
            return .busy(record: record)
        case .stale(let record):
            return .stale(record: record)
        case .notFound:
            throw QuickAddInboxProcessorError.recordNotFound(request.id)
        }
    }

    func processExisting(
        recordID: String,
        expectedRevision: Int,
        explicitInput: ExplicitEntryInput,
        now: Date = Date()
    ) async throws -> QuickAddInboxRunResult {
        try await run(
            recordID: recordID,
            expectedRevision: expectedRevision,
            explicitInput: explicitInput,
            reviewed: true,
            now: now
        )
    }

    func forkAndProcess(
        recordID: String,
        explicitInput: ExplicitEntryInput,
        now: Date = Date()
    ) async throws -> QuickAddInboxRunResult {
        let replacement = try inbox.forkAsNew(
            from: recordID,
            explicitInput: explicitInput,
            now: now
        )
        return try await processExisting(
            recordID: replacement.id,
            expectedRevision: replacement.revision,
            explicitInput: explicitInput,
            now: now
        )
    }

    func undo(
        recordID: String,
        now: Date = Date()
    ) async throws -> QuickAddInboxUndoResult {
        guard let record = try inbox.record(id: recordID) else {
            throw QuickAddInboxProcessorError.recordNotFound(recordID)
        }
        if record.status == .undone {
            return .undone(record: record)
        }
        guard record.status == .committed, let receipt = record.receipt else {
            return .failed(record: record, message: "当前请求没有可撤销的入账回执。")
        }

        let outcome = await coordinator.undo(commitID: receipt.commitID)
        switch outcome {
        case .undone(let undoneReceipt), .replayed(let undoneReceipt):
            let update: QuickAddInboxUpdateResult
            do {
                update = try inbox.markUndone(
                    id: recordID,
                    receipt: undoneReceipt,
                    now: now
                )
            } catch {
                throw QuickAddInboxProcessorError.undoneButInboxUpdateFailed(
                    commitID: undoneReceipt.commitID,
                    detail: error.localizedDescription
                )
            }
            switch update {
            case .updated(let updated), .alreadyCompleted(let updated):
                return .undone(record: updated)
            case .stale(let latest):
                return .failed(
                    record: latest,
                    message: "收件箱记录已发生变化，未写入撤销状态，请刷新确认。"
                )
            case .notFound:
                throw QuickAddInboxProcessorError.recordNotFound(recordID)
            }
        case .conflict(let conflict):
            let latest = try recordAfterError(
                id: recordID,
                expectedRevision: record.revision,
                message: conflict.message,
                now: now
            )
            return .failed(record: latest, message: conflict.message)
        case .notFound:
            let message = "没有找到对应的入账提交记录，无法撤销。"
            let latest = try recordAfterError(
                id: recordID,
                expectedRevision: record.revision,
                message: message,
                now: now
            )
            return .failed(record: latest, message: message)
        }
    }

    private var coordinator: EntryCoordinator {
        coordinatorOverride ?? EntryCoordinator.shared(for: ledger)
    }

    private func run(
        recordID: String,
        expectedRevision: Int,
        explicitInput: ExplicitEntryInput,
        reviewed: Bool,
        now: Date
    ) async throws -> QuickAddInboxRunResult {
        let claim = try inbox.claim(
            id: recordID,
            expectedRevision: expectedRevision,
            explicitInput: explicitInput,
            now: now
        )
        switch claim {
        case .notFound:
            throw QuickAddInboxProcessorError.recordNotFound(recordID)
        case .alreadyCompleted(let record):
            return .completed(record: record, replayed: true)
        case .busy(let record):
            return .busy(record: record)
        case .stale(let record):
            return record.status == .superseded
                ? .superseded(record: record)
                : .stale(record: record)
        case .claimed(let claimed, let token):
            let outcome = await coordinator.submitQuickAdd(
                note: claimed.request.note,
                amountText: claimed.request.amountText,
                type: claimed.request.type,
                explicitInput: explicitInput,
                idempotencyKey: claimed.idempotencyKey,
                reviewed: reviewed,
                now: now
            )
            let completion = makeCompletion(
                from: outcome,
                reviewed: reviewed,
                request: claimed.request,
                explicitInput: explicitInput,
                now: now
            )
            do {
                let finished = try inbox.finish(
                    id: recordID,
                    claimToken: token,
                    completion: completion,
                    now: now
                )
                return try runResult(
                    from: finished,
                    recordID: recordID,
                    fallbackReplayed: completion.replayed
                )
            } catch {
                if case .posted(let receipt, _, _) = completion {
                    throw QuickAddInboxProcessorError.completedButInboxUpdateFailed(
                        commitID: receipt.commitID,
                        detail: error.localizedDescription
                    )
                }
                throw error
            }
        }
    }

    private func makeCompletion(
        from outcome: EntrySubmissionOutcome,
        reviewed: Bool,
        request: QuickAddInboxRequest,
        explicitInput: ExplicitEntryInput,
        now: Date
    ) -> QuickAddInboxCompletion {
        switch outcome {
        case .posted(let receipt, let replayed):
            let warnings = EntryPipeline()
                .plan(
                    extraction: request.extraction,
                    catalog: ledger.entryCatalog,
                    explicitInput: explicitInput,
                    now: now
                )
                .warnings
                .map(\.message)
            return .posted(
                receipt: receipt,
                replayed: replayed,
                warnings: warnings
            )
        case .needsReview(_, let reasons, let warnings):
            if reviewed {
                return .conflict(
                    message: reasons.first ?? "提交发生冲突，请核对后重试。",
                    reasons: reasons,
                    warnings: warnings
                )
            }
            return .pendingReview(reasons: reasons, warnings: warnings)
        case .rejected(let errors, let warnings):
            return .failed(errors: errors, warnings: warnings)
        }
    }

    private func runResult(
        from update: QuickAddInboxUpdateResult,
        recordID: String,
        fallbackReplayed: Bool = false
    ) throws -> QuickAddInboxRunResult {
        switch update {
        case .updated(let record):
            return runResult(from: record, replayed: fallbackReplayed || record.postingWasReplay)
        case .alreadyCompleted(let record):
            return .completed(record: record, replayed: true)
        case .stale(let record):
            return record.status == .superseded
                ? .superseded(record: record)
                : .stale(record: record)
        case .notFound:
            throw QuickAddInboxProcessorError.recordNotFound(recordID)
        }
    }

    private func runResult(
        from record: QuickAddInboxRecord,
        replayed: Bool
    ) -> QuickAddInboxRunResult {
        switch record.status {
        case .committed:
            return .completed(record: record, replayed: replayed)
        case .pendingReview, .processing:
            return .pendingReview(record: record)
        case .failed:
            return .failed(record: record)
        case .conflict:
            return .conflict(record: record)
        case .undone:
            return .completed(record: record, replayed: true)
        case .superseded:
            return .superseded(record: record)
        }
    }

    private func recordAfterError(
        id: String,
        expectedRevision: Int,
        message: String,
        now: Date
    ) throws -> QuickAddInboxRecord {
        let update = try inbox.recordError(
            id: id,
            expectedRevision: expectedRevision,
            message: message,
            now: now
        )
        switch update {
        case .updated(let record), .alreadyCompleted(let record), .stale(let record):
            return record
        case .notFound:
            throw QuickAddInboxProcessorError.recordNotFound(id)
        }
    }
}
