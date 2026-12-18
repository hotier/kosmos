import Foundation

enum EntryReviewReason: Equatable, Sendable {
    case hardErrors([EntryValidationErrorCode])
    case ambiguity([EntryField])
    case duplicate([String])
    case conflict([String])
}

enum AutoPostDecision: Equatable, Sendable {
    case autoPost
    case manualReview([EntryReviewReason])

    var isAutoPost: Bool {
        if case .autoPost = self { return true }
        return false
    }
}

struct AutoPostPolicy: Sendable {
    let validator: EntryValidator
    let duplicateWindow: TimeInterval

    init(
        validator: EntryValidator = EntryValidator(),
        duplicateWindow: TimeInterval = 600
    ) {
        self.validator = validator
        self.duplicateWindow = max(0, duplicateWindow)
    }

    func evaluate(
        _ draft: TransactionDraft,
        catalog: LedgerCatalog,
        now: Date
    ) -> AutoPostDecision {
        evaluate(
            draft,
            validation: validator.validate(draft, catalog: catalog, now: now),
            catalog: catalog,
            now: now
        )
    }

    func evaluate(
        _ draft: TransactionDraft,
        validation: EntryValidationResult,
        catalog: LedgerCatalog,
        now: Date
    ) -> AutoPostDecision {
        var reasons: [EntryReviewReason] = []

        if !validation.errors.isEmpty {
            reasons.append(.hardErrors(orderedUnique(validation.errors.map(\.code))))
        }

        let ambiguousFields = orderedUnique(
            validation.ambiguousFields
                + EntryField.allCases.filter { draft.provenance(for: $0).status == .ambiguous }
        )
        if !ambiguousFields.isEmpty {
            reasons.append(.ambiguity(ambiguousFields))
        }

        if validation.isValid {
            let matched = duplicateMatches(draft: draft, catalog: catalog)
            let duplicates = matched.filter { $0.kind == .duplicate }.map(\.transactionId)
            let conflicts = matched.filter { $0.kind == .conflict }.map(\.transactionId)
            if !duplicates.isEmpty {
                reasons.append(.duplicate(orderedUnique(duplicates)))
            }
            if !conflicts.isEmpty {
                reasons.append(.conflict(orderedUnique(conflicts)))
            }
        }

        return reasons.isEmpty ? .autoPost : .manualReview(reasons)
    }

    private enum MatchKind {
        case duplicate
        case conflict
    }

    private struct ExistingMatch {
        var kind: MatchKind
        var transactionId: String
    }

    private func duplicateMatches(
        draft: TransactionDraft,
        catalog: LedgerCatalog
    ) -> [ExistingMatch] {
        guard let amountCents = draft.amountCents,
              amountCents > 0,
              let type = draft.type,
              let bookId = draft.bookId,
              let date = draft.date,
              let draftSourceAccount = draft.accountId,
              !draftSourceAccount.isEmpty else {
            return []
        }
        let draftMerchant = normalized(draft.merchant)
        let draftCategory = draft.categoryId
        let draftDestination = draft.toAccountId
        let calendar = calendar(for: date.timeZone)

        var matches: [ExistingMatch] = []
        for transaction in catalog.transactions {
            guard transaction.bookId == bookId,
                  transaction.type == type,
                  transaction.amountCents > 0,
                  transaction.amountCents == amountCents else {
                continue
            }
            guard let existingDate = EntryDateParser.parseExistingTransactionDate(
                transaction.date,
                timeZone: date.timeZone
            ),
            timeMatches(
                draftDate: date,
                existingDate: existingDate,
                calendar: calendar
            ) else {
                continue
            }

            let existingMerchant = normalized(transaction.merchant)
            let merchantsMatch: Bool
            if let draftMerchant, let existingMerchant {
                merchantsMatch = draftMerchant == existingMerchant
            } else {
                merchantsMatch = draftMerchant == nil && existingMerchant == nil
            }
            let categoriesMatch = draftCategory == transaction.categoryId
            let accountChainMatches = draftSourceAccount == transaction.accountId
                && draftDestination == transaction.toAccountId

            if merchantsMatch {
                if categoriesMatch && accountChainMatches {
                    matches.append(ExistingMatch(
                        kind: .duplicate,
                        transactionId: transaction.id
                    ))
                } else if draftMerchant != nil || existingMerchant != nil
                    || categoriesMatch || accountChainMatches {
                    matches.append(ExistingMatch(
                        kind: .conflict,
                        transactionId: transaction.id
                    ))
                }
            } else if accountChainMatches {
                matches.append(ExistingMatch(
                    kind: .conflict,
                    transactionId: transaction.id
                ))
            } else if (draftMerchant == nil || existingMerchant == nil),
                      categoriesMatch,
                      type == .transfer {
                matches.append(ExistingMatch(
                    kind: .conflict,
                    transactionId: transaction.id
                ))
            }
        }
        return matches
    }

    private func timeMatches(
        draftDate: EntryDate,
        existingDate: EntryDate,
        calendar: Calendar
    ) -> Bool {
        if draftDate.precision == .day || existingDate.precision == .day {
            return calendar.isDate(
                draftDate.value,
                inSameDayAs: existingDate.value
            )
        }
        return abs(draftDate.value.timeIntervalSince(existingDate.value)) <= duplicateWindow
    }

    private func calendar(for timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "zh_CN")
            )
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
    }

    private func orderedUnique<Value: Hashable>(_ values: [Value]) -> [Value] {
        var seen = Set<Value>()
        return values.filter { seen.insert($0).inserted }
    }
}
