import Foundation

enum EntrySubmissionOutcome {
    case posted(receipt: EntryCommitReceipt, replayed: Bool)
    case needsReview(
        draft: TransactionDraft,
        reasons: [String],
        warnings: [String]
    )
    case rejected(errors: [String], warnings: [String])
}

struct EntryReviewItem: Identifiable {
    let id: String
    let index: Int
    let bill: BillInfo
    let draft: TransactionDraft
    let location: String?
    let reasons: [String]
    let warnings: [String]
}

struct EntryCaptureResult {
    let posted: [EntryCommitReceipt]
    let review: [EntryReviewItem]
    let rejected: [EntrySubmissionOutcome]
    let replayedCommitIDs: Set<String>

    init(
        posted: [EntryCommitReceipt],
        review: [EntryReviewItem],
        rejected: [EntrySubmissionOutcome],
        replayedCommitIDs: Set<String> = []
    ) {
        self.posted = posted
        self.review = review
        self.rejected = rejected
        self.replayedCommitIDs = replayedCommitIDs
    }

    var hasPendingReview: Bool { !review.isEmpty }
    var wasReplayed: Bool { !replayedCommitIDs.isEmpty }
}

@MainActor
final class EntryCoordinator {
    private static var coordinators: [ObjectIdentifier: EntryCoordinator] = [:]

    let store: any EntryCatalogAccess
    private let committer: EntryCommitter

    static func shared(for store: any EntryCatalogAccess) -> EntryCoordinator {
        let key = ObjectIdentifier(store)
        if let existing = coordinators[key] {
            return existing
        }
        let coordinator = EntryCoordinator(store: store)
        coordinators[key] = coordinator
        return coordinator
    }

    init(store: any EntryCatalogAccess, journalURL: URL? = nil) {
        self.store = store
        self.committer = EntryCommitter(store: store, journalURL: journalURL)
    }

    func submit(
        extraction: CaptureExtraction,
        origin: EntryCommitOrigin,
        idempotencyKey: String,
        sourceFingerprint: String? = nil,
        receiptUri: String? = nil,
        explicitInput: ExplicitEntryInput = ExplicitEntryInput(),
        reviewed: Bool = false,
        forceReview: Bool = false,
        now: Date = Date()
    ) async -> EntrySubmissionOutcome {
        if let sourceFingerprint,
           let existing = committer.activeReceipt(forSourceFingerprint: sourceFingerprint) {
            return .posted(receipt: existing, replayed: true)
        }
        let catalog = store.entryCatalog
        let expectedRevision = store.revision
        let plan = EntryPipeline().plan(
            extraction: extraction,
            catalog: catalog,
            explicitInput: explicitInput,
            now: now
        )
        return await apply(
            plan: plan,
            origin: origin,
            idempotencyKey: idempotencyKey,
            sourceFingerprint: sourceFingerprint,
            receiptUri: receiptUri,
            expectedRevision: expectedRevision,
            reviewed: reviewed,
            forceReview: forceReview,
            now: now
        )
    }

    func captureImageBills(
        _ bills: [BillInfo],
        billsChanged: ((BillInfo) -> BillInfo)? = nil,
        origin: EntryCommitOrigin,
        imageFingerprint: String?,
        receiptUri: String?,
        reviewed: Bool = false,
        startingIndex: Int = 0,
        location: String? = nil,
        now: Date = Date()
    ) async -> EntryCaptureResult {
        var posted: [EntryCommitReceipt] = []
        var review: [EntryReviewItem] = []
        var rejected: [EntrySubmissionOutcome] = []
        var replayedCommitIDs: Set<String> = []
        let captureToken = imageFingerprint ?? UUID().uuidString
        let captureLocation = normalizedLocation(location)

        for (offset, originalBill) in bills.enumerated() {
            let index = startingIndex + offset
            let bill = billsChanged?(originalBill) ?? originalBill
            var extraction = CaptureExtraction(bill: bill, source: .vision)
            extraction.location = captureLocation
            let key = "image:\(captureToken):\(index)"
            let source = imageFingerprint.map { "\($0)#\(index)" }
            let outcome = await submit(
                extraction: extraction,
                origin: origin,
                idempotencyKey: key,
                sourceFingerprint: source,
                receiptUri: receiptUri,
                reviewed: reviewed,
                forceReview: bills.count > 1 && !reviewed,
                now: now
            )
            switch outcome {
            case .posted(let receipt, let replayed):
                posted.append(receipt)
                if replayed {
                    replayedCommitIDs.insert(receipt.commitID)
                }
            case .needsReview(let draft, let reasons, let warnings):
                review.append(EntryReviewItem(
                    id: "\(captureToken)-\(index)",
                    index: index,
                    bill: bill,
                    draft: draft,
                    location: captureLocation,
                    reasons: reasons,
                    warnings: warnings
                ))
            case .rejected:
                rejected.append(outcome)
            }
        }
        return EntryCaptureResult(
            posted: posted,
            review: review,
            rejected: rejected,
            replayedCommitIDs: replayedCommitIDs
        )
    }

    func undo(commitID: String) async -> EntryUndoOutcome {
        await committer.undo(commitID: commitID)
    }

    func submitQuickAdd(
        note: String,
        amountCents: Int,
        type: TxType,
        idempotencyKey: String? = nil,
        now: Date = Date()
    ) async -> EntrySubmissionOutcome {
        let key = idempotencyKey
            ?? stableQuickAddKey(note: note, amountCents: amountCents, type: type, now: now)
        let amountText = String(
            format: "%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            Double(max(0, amountCents)) / 100
        )
        return await submitQuickAdd(
            note: note,
            amountText: amountText,
            type: type,
            explicitInput: ExplicitEntryInput(),
            idempotencyKey: key,
            reviewed: false,
            now: now
        )
    }

    /// 收件箱使用稳定 idempotencyKey 提交 QuickAdd；用户核对后的补全通过 explicitInput 覆盖。
    func submitQuickAdd(
        note: String,
        amountText: String,
        type: TxType,
        explicitInput: ExplicitEntryInput,
        idempotencyKey: String,
        reviewed: Bool,
        now: Date = Date()
    ) async -> EntrySubmissionOutcome {
        let cleanedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let extraction = CaptureExtraction(
            source: .text,
            amountYuanText: amountText,
            type: type,
            merchant: cleanedNote.isEmpty ? nil : cleanedNote,
            note: cleanedNote.isEmpty ? nil : cleanedNote
        )
        return await submit(
            extraction: extraction,
            origin: .quickAdd,
            idempotencyKey: idempotencyKey,
            explicitInput: explicitInput,
            reviewed: reviewed,
            now: now
        )
    }

    private func stableQuickAddKey(
        note: String,
        amountCents: Int,
        type: TxType,
        now: Date
    ) -> String {
        let normalizedNote = note
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "zh_CN"))
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
        return "quickadd:\(type.rawValue):\(amountCents):\(normalizedNote):\(AppDate.minuteString(now))"
    }

    private func apply(
        plan: EntrySubmissionPlan,
        origin: EntryCommitOrigin,
        idempotencyKey: String,
        sourceFingerprint: String?,
        receiptUri: String?,
        expectedRevision: Int,
        reviewed: Bool,
        forceReview: Bool,
        now: Date
    ) async -> EntrySubmissionOutcome {
        switch plan {
        case .autoPost(let draft, let entry, let warnings):
            if forceReview {
                return .needsReview(
                    draft: draft,
                    reasons: ["单张图片识别出多笔账目，请逐笔核对后再提交。"],
                    warnings: warningMessages(warnings)
                )
            }
            return await commit(
                entry: entry,
                draft: draft,
                warnings: warnings,
                origin: origin,
                idempotencyKey: idempotencyKey,
                sourceFingerprint: sourceFingerprint,
                receiptUri: receiptUri,
                expectedRevision: expectedRevision,
                reviewedByUser: reviewed,
                now: now
            )
        case .requiresReview(let draft, let entry, let reasons, let warnings):
            guard reviewed else {
                return .needsReview(
                    draft: draft,
                    reasons: reviewMessages(reasons),
                    warnings: warningMessages(warnings)
                )
            }
            return await commit(
                entry: entry,
                draft: draft,
                warnings: warnings,
                origin: origin,
                idempotencyKey: idempotencyKey,
                sourceFingerprint: sourceFingerprint,
                receiptUri: receiptUri,
                expectedRevision: expectedRevision,
                reviewedByUser: reviewed,
                now: now
            )
        case .needsCorrection(let draft, let validation):
            if reviewed {
                return .rejected(
                    errors: validation.errors.map(\.message),
                    warnings: warningMessages(validation.warnings)
                )
            }
            return .needsReview(
                draft: draft,
                reasons: validation.errors.map(\.message),
                warnings: warningMessages(validation.warnings)
            )
        }
    }

    private func commit(
        entry: PreparedEntry,
        draft: TransactionDraft,
        warnings: [EntryWarning],
        origin: EntryCommitOrigin,
        idempotencyKey: String,
        sourceFingerprint: String?,
        receiptUri: String?,
        expectedRevision: Int,
        reviewedByUser: Bool,
        now: Date
    ) async -> EntrySubmissionOutcome {
        let outcome = await committer.commit(
            EntryCommitRequest(
                idempotencyKey: idempotencyKey,
                sourceFingerprint: sourceFingerprint,
                origin: origin,
                expectedRevision: expectedRevision,
                entry: entry,
                receiptUri: receiptUri,
                createdAt: now
            ),
            reviewedByUser: reviewedByUser
        )
        switch outcome {
        case .committed(let receipt):
            return .posted(receipt: receipt, replayed: false)
        case .replayed(let receipt):
            if receipt.undoneAt != nil {
                return .needsReview(
                    draft: draft,
                    reasons: ["这次提交此前已入账并被撤销；为避免重复自动恢复，请用「手动记账」重新创建。"],
                    warnings: warningMessages(warnings)
                )
            }
            return .posted(receipt: receipt, replayed: true)
        case .conflict(let conflict):
            if conflict.reason == .duplicateSourceFingerprint,
               let existing = conflict.existingReceipt {
                if existing.undoneAt != nil {
                    return .needsReview(
                        draft: draft,
                        reasons: ["这张图片对应的账目已入账后又被撤销；为避免重复自动恢复，请手动重新创建。"],
                        warnings: warningMessages(warnings)
                    )
                }
                return .posted(receipt: existing, replayed: true)
            }
            return .needsReview(
                draft: draft,
                reasons: [conflict.message],
                warnings: warningMessages(warnings)
            )
        case .rejected(let rejection):
            return .rejected(
                errors: [rejection.message],
                warnings: warningMessages(warnings)
            )
        }
    }

    private func reviewMessages(_ reasons: [EntryReviewReason]) -> [String] {
        reasons.flatMap { reason -> [String] in
            switch reason {
            case .hardErrors(let codes):
                return codes.map(EntryValidationErrorCode.messageForUser)
            case .ambiguity(let fields):
                return fields.map { field in
                    let name: String
                    switch field {
                    case .category: name = "分类"
                    case .account: name = "账户"
                    case .toAccount: name = "转入账户"
                    case .book: name = "账本"
                    case .type: name = "交易类型"
                    default: name = field.rawValue
                    }
                    return "\(name)存在多个候选，请明确选择。"
                }
            case .duplicate:
                return ["检测到可能重复的账目，请核对后再提交。"]
            case .conflict:
                return ["与已有账目存在冲突，请核对后再提交。"]
            }
        }
    }

    private func warningMessages(_ warnings: [EntryWarning]) -> [String] {
        warnings.map(\.message)
    }

    private func normalizedLocation(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private extension EntryValidationErrorCode {
    static func messageForUser(_ code: EntryValidationErrorCode) -> String {
        switch code {
        case .amountMissing: return "请填写金额。"
        case .amountInvalid: return "金额格式无效，请填写最多两位小数的数字。"
        case .amountMustBePositive: return "金额必须大于 0。"
        case .amountOutOfRange: return "金额超出允许范围。"
        case .amountSignConflictsWithType: return "金额方向与交易类型冲突。"
        case .dateMissing: return "请填写交易时间。"
        case .dateInvalid: return "交易时间格式无效。"
        case .dateOutOfRange: return "交易时间超出支持范围。"
        case .dateInFuture: return "交易时间不能晚于今天。"
        case .typeMissing: return "请明确交易类型。"
        case .typeAmbiguous, .typeConflict: return "交易类型存在歧义。"
        case .bookMissing, .bookNotFound, .bookAmbiguous: return "当前账本无效或存在歧义。"
        case .categoryMissing, .categoryNotFound: return "请选择有效分类。"
        case .categoryAmbiguous: return "分类存在多个候选，请明确选择。"
        case .categoryTypeMismatch: return "分类与交易类型不匹配。"
        case .accountMissing, .accountNotFound: return "请选择有效账户。"
        case .accountAmbiguous: return "账户存在多个候选，请明确选择。"
        case .toAccountMissing, .toAccountNotFound: return "转账需要选择有效的转入账户。"
        case .toAccountAmbiguous: return "转入账户存在多个候选，请明确选择。"
        case .sameTransferAccount: return "转出与转入账户不能相同。"
        case .unexpectedDestinationAccount: return "非转账交易不能填写转入账户。"
        case .currencyMismatch, .transferCurrencyMismatch: return "账户或交易币种不一致。"
        }
    }
}
