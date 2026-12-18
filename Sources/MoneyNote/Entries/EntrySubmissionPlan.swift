import Foundation

struct PreparedEntry: Equatable, Hashable, Codable, Sendable {
    let amountCents: Int
    let type: TxType
    let date: EntryDate
    let bookId: String
    let categoryId: String
    let accountId: String
    let toAccountId: String?
    let merchant: String
    let productName: String?
    let note: String?
    let location: String?
    let tags: [String]
    let currency: String?
    let captureSource: CaptureSource?
    let extractionConfidence: Double?

    fileprivate init?(
        draft: TransactionDraft,
        catalog: LedgerCatalog
    ) {
        guard let amountCents = draft.amountCents,
              amountCents > 0,
              let type = draft.type,
              let date = draft.date,
              let bookId = draft.bookId,
              catalog.books.contains(where: { $0.id == bookId }),
              let categoryId = draft.categoryId,
              catalog.categories.contains(where: {
                  $0.id == categoryId && $0.type == type
              }),
              let accountId = draft.accountId,
              catalog.accounts.contains(where: { $0.id == accountId }) else {
            return nil
        }
        if type == .transfer {
            guard let toAccountId = draft.toAccountId,
                  toAccountId != accountId,
                  catalog.accounts.contains(where: { $0.id == toAccountId }) else {
                return nil
            }
            self.toAccountId = toAccountId
        } else if let toAccountId = draft.toAccountId, !toAccountId.isEmpty {
            return nil
        } else {
            self.toAccountId = nil
        }
        self.amountCents = amountCents
        self.type = type
        self.date = date
        self.bookId = bookId
        self.categoryId = categoryId
        self.accountId = accountId
        self.merchant = draft.merchant ?? ""
        self.productName = draft.productName
        self.note = draft.note
        self.location = draft.location
        self.tags = draft.tags
        self.currency = draft.currency
        self.captureSource = draft.captureSource
        self.extractionConfidence = draft.extractionConfidence
    }

    func makeTransaction(
        createdAt: Date = Date(),
        receiptUri: String? = nil
    ) -> Transaction {
        Transaction(
            amountCents: amountCents,
            type: type,
            categoryId: categoryId,
            bookId: bookId,
            accountId: accountId,
            toAccountId: toAccountId,
            merchant: merchant,
            productName: productName,
            note: note,
            date: date.legacyTransactionString(),
            tags: tags,
            receiptUri: receiptUri,
            createdAt: createdAt.timeIntervalSince1970,
            location: location
        )
    }
}

enum EntrySubmissionPlan: Equatable, Sendable {
    case autoPost(
        draft: TransactionDraft,
        entry: PreparedEntry,
        warnings: [EntryWarning]
    )
    case requiresReview(
        draft: TransactionDraft,
        entry: PreparedEntry,
        reasons: [EntryReviewReason],
        warnings: [EntryWarning]
    )
    case needsCorrection(
        draft: TransactionDraft,
        validation: EntryValidationResult
    )

    var draft: TransactionDraft {
        switch self {
        case .autoPost(let draft, _, _),
             .requiresReview(let draft, _, _, _),
             .needsCorrection(let draft, _):
            return draft
        }
    }

    var preparedEntry: PreparedEntry? {
        switch self {
        case .autoPost(_, let entry, _),
             .requiresReview(_, let entry, _, _):
            return entry
        case .needsCorrection:
            return nil
        }
    }

    var warnings: [EntryWarning] {
        switch self {
        case .autoPost(_, _, let warnings),
             .requiresReview(_, _, _, let warnings):
            return warnings
        case .needsCorrection(_, let validation):
            return validation.warnings
        }
    }

    var isAutoPostable: Bool {
        if case .autoPost = self { return true }
        return false
    }
}

struct EntryPipeline: Sendable {
    let composer: DraftComposer
    let validator: EntryValidator
    let policy: AutoPostPolicy

    init(configuration: DraftComposer.Configuration = DraftComposer.Configuration()) {
        let composer = DraftComposer(configuration: configuration)
        let validator = EntryValidator(
            maximumAmountCents: configuration.maximumAmountCents,
            minimumExtractionConfidence: configuration.minimumExtractionConfidence
        )
        self.composer = composer
        self.validator = validator
        self.policy = AutoPostPolicy(validator: validator)
    }

    init(
        composer: DraftComposer,
        validator: EntryValidator,
        policy: AutoPostPolicy
    ) {
        self.composer = composer
        self.validator = validator
        self.policy = policy
    }

    func plan(
        extraction: CaptureExtraction,
        catalog: LedgerCatalog,
        explicitInput: ExplicitEntryInput = ExplicitEntryInput(),
        now: Date
    ) -> EntrySubmissionPlan {
        let draft = composer.compose(
            extraction: extraction,
            catalog: catalog,
            explicitInput: explicitInput,
            now: now
        )
        return plan(draft: draft, catalog: catalog, now: now)
    }

    func plan(
        draft: TransactionDraft,
        catalog: LedgerCatalog,
        now: Date
    ) -> EntrySubmissionPlan {
        let validation = validator.validate(draft, catalog: catalog, now: now)
        guard validation.isValid,
              let entry = PreparedEntry(draft: draft, catalog: catalog) else {
            return .needsCorrection(draft: draft, validation: validation)
        }

        let decision = policy.evaluate(
            draft,
            validation: validation,
            catalog: catalog,
            now: now
        )
        switch decision {
        case .autoPost:
            return .autoPost(
                draft: draft,
                entry: entry,
                warnings: validation.warnings
            )
        case .manualReview(let reasons):
            return .requiresReview(
                draft: draft,
                entry: entry,
                reasons: reasons,
                warnings: validation.warnings
            )
        }
    }
}
