import Foundation

struct DraftComposer: Sendable {
    struct Configuration: Equatable, Sendable {
        var timeZoneIdentifier: String
        var minimumHistorySamples: Int
        var minimumHistoryConsistency: Double
        var minimumSavedPreferenceConfidence: Double
        var maximumAmountCents: Int
        var minimumExtractionConfidence: Double
        var allowDefaultDate: Bool

        init(
            timeZone: TimeZone = .current,
            minimumHistorySamples: Int = 2,
            minimumHistoryConsistency: Double = 0.8,
            minimumSavedPreferenceConfidence: Double = 0.85,
            maximumAmountCents: Int = 10_000_000_000,
            minimumExtractionConfidence: Double = 0.5,
            allowDefaultDate: Bool = true
        ) {
            self.timeZoneIdentifier = timeZone.identifier
            self.minimumHistorySamples = minimumHistorySamples
            self.minimumHistoryConsistency = minimumHistoryConsistency
            self.minimumSavedPreferenceConfidence = minimumSavedPreferenceConfidence
            self.maximumAmountCents = maximumAmountCents
            self.minimumExtractionConfidence = minimumExtractionConfidence
            self.allowDefaultDate = allowDefaultDate
        }

        var timeZone: TimeZone {
            TimeZone(identifier: timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0) ?? .gmt
        }
    }

    let configuration: Configuration

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    func compose(
        extraction: CaptureExtraction,
        catalog: LedgerCatalog,
        explicitInput: ExplicitEntryInput = ExplicitEntryInput(),
        now: Date
    ) -> TransactionDraft {
        var draft = TransactionDraft()
        draft.captureSource = extraction.source
        draft.extractionConfidence = extraction.confidence

        var warnings: [EntryWarning] = []
        let amountInput = parseRawAmount(extraction: extraction, explicitInput: explicitInput)
        let resolvedType = resolveType(
            extraction: extraction,
            explicitInput: explicitInput,
            amountInput: amountInput,
            catalog: catalog,
            warnings: &warnings
        )
        draft.type = resolvedType.value
        draft.fieldProvenance[.type] = resolvedType.provenance

        let resolvedAmount = resolveAmount(
            amountInput: amountInput,
            type: resolvedType.value,
            extraction: extraction
        )
        draft.amountCents = resolvedAmount.value
        draft.fieldProvenance[.amount] = resolvedAmount.provenance

        let merchantResult = resolveText(
            field: .merchant,
            userValue: explicitInput.merchant,
            extractedValue: extraction.merchant,
            extraction: extraction
        )
        draft.merchant = merchantResult.value
        draft.fieldProvenance[.merchant] = merchantResult.provenance

        let productResult = resolveText(
            field: .productName,
            userValue: explicitInput.productName,
            extractedValue: extraction.productName,
            extraction: extraction
        )
        draft.productName = productResult.value
        draft.fieldProvenance[.productName] = productResult.provenance

        let noteResult = resolveText(
            field: .note,
            userValue: explicitInput.note,
            extractedValue: extraction.note,
            extraction: extraction
        )
        draft.note = noteResult.value
        draft.fieldProvenance[.note] = noteResult.provenance

        draft.location = nonEmpty(explicitInput.location) ?? nonEmpty(extraction.location)

        let tagsResult = resolveTags(
            userValue: explicitInput.tags,
            extractedValue: extraction.tags,
            extraction: extraction
        )
        draft.tags = tagsResult.value ?? []
        draft.fieldProvenance[.tags] = tagsResult.provenance

        let currencyResult = resolveCurrency(
            userValue: explicitInput.currency,
            extractedValue: extraction.currency,
            extraction: extraction
        )
        draft.currency = currencyResult.value
        draft.fieldProvenance[.currency] = currencyResult.provenance

        let dateResult = resolveDate(
            extraction: extraction,
            explicitInput: explicitInput,
            now: now,
            warnings: &warnings
        )
        draft.date = dateResult.value
        draft.fieldProvenance[.date] = dateResult.provenance

        let bookResult = resolveBook(
            extraction: extraction,
            explicitInput: explicitInput,
            catalog: catalog,
            warnings: &warnings
        )
        draft.bookId = bookResult.value
        draft.fieldProvenance[.book] = bookResult.provenance

        let categoryResult = resolveCategory(
            extraction: extraction,
            explicitInput: explicitInput,
            type: resolvedType.value,
            bookId: bookResult.value,
            merchant: merchantResult.value,
            catalog: catalog,
            warnings: &warnings
        )
        draft.categoryId = categoryResult.value
        draft.fieldProvenance[.category] = categoryResult.provenance

        let sourceHint = nonEmpty(extraction.fromAccountHint) ?? nonEmpty(extraction.accountHint)
        let sourceAccountResult = resolveAccount(
            field: .account,
            isDestination: false,
            type: resolvedType.value,
            userValue: explicitInput.accountId,
            extractedHint: sourceHint,
            extraction: extraction,
            bookId: bookResult.value,
            merchant: merchantResult.value,
            catalog: catalog,
            warnings: &warnings
        )
        draft.accountId = sourceAccountResult.value
        draft.fieldProvenance[.account] = sourceAccountResult.provenance

        let destinationAccountResult = resolveDestinationAccount(
            type: resolvedType.value,
            userValue: explicitInput.toAccountId,
            extractedHint: nonEmpty(extraction.toAccountHint),
            extraction: extraction,
            bookId: bookResult.value,
            merchant: merchantResult.value,
            catalog: catalog,
            warnings: &warnings
        )
        draft.toAccountId = destinationAccountResult.value
        draft.fieldProvenance[.toAccount] = destinationAccountResult.provenance

        if resolvedType.value == .transfer {
            var transferEvidence = resolvedType.provenance.evidence.map { item -> CaptureEvidence in
                var copy = item
                if copy.field == .type || copy.field == nil {
                    copy.field = .transfer
                }
                return copy
            }
            if transferEvidence.isEmpty {
                transferEvidence = [CaptureEvidence(
                    source: resolvedType.provenance.source,
                    field: .transfer,
                    captureSource: extraction.source,
                    rawText: resolvedType.provenance.requestedValue ?? resolvedType.value?.rawValue,
                    confidence: extraction.confidence
                )]
            }
            draft.fieldProvenance[.transfer] = FieldProvenance(
                source: resolvedType.provenance.source,
                status: resolvedType.value == nil ? .missing : .resolved,
                requestedValue: resolvedType.provenance.requestedValue,
                evidence: CaptureEvidence.deduplicated(transferEvidence),
                candidates: resolvedType.provenance.candidates,
                failureCode: resolvedType.provenance.failureCode
            )
        } else {
            draft.fieldProvenance[.transfer] = FieldProvenance(source: .missing, status: .missing)
        }

        let fieldEvidence = EntryField.allCases.flatMap { field in
            draft.fieldProvenance[field]?.evidence ?? []
        }
        let hasUserOverride = draft.fieldProvenance.values.contains { $0.source == .userInput }
        let generalEvidence = extraction.evidence.filter { item in
            guard item.field == nil else { return false }
            return !(hasUserOverride && item.source == .extraction)
        }
        draft.evidence = CaptureEvidence.deduplicated(fieldEvidence + generalEvidence)
        appendDerivedWarnings(draft: draft, now: now, warnings: &warnings)
        draft.warnings = deduplicatedWarnings(warnings)
        return draft
    }

    private enum AmountInput {
        case explicit(Int)
        case parsed(ParsedEntryAmount, raw: String)
        case failed(raw: String?, code: EntryValidationErrorCode)
        case missing(raw: String?)
    }

    private struct Resolved<Value> {
        var value: Value?
        var provenance: FieldProvenance
    }

    private enum Lookup<Value> {
        case resolved(Value, isExact: Bool)
        case ambiguous([Value])
        case notFound
    }

    private enum HistoryResolution {
        case none
        case resolved(String)
        case ambiguous([LedgerCandidate])
    }

    private func parseRawAmount(
        extraction: CaptureExtraction,
        explicitInput: ExplicitEntryInput
    ) -> AmountInput {
        if let cents = explicitInput.amountCents {
            return .explicit(cents)
        }
        guard let raw = nonEmpty(extraction.amountYuanText) else {
            return .missing(raw: extraction.amountYuanText)
        }
        switch EntryAmountParser.parse(raw) {
        case .success(let parsed):
            if parsed.magnitudeCents > configuration.maximumAmountCents {
                return .failed(raw: raw, code: .amountOutOfRange)
            }
            return .parsed(parsed, raw: raw)
        case .failure(.malformed):
            return .failed(raw: raw, code: .amountInvalid)
        case .failure(.outOfRange):
            return .failed(raw: raw, code: .amountOutOfRange)
        }
    }

    private func resolveType(
        extraction: CaptureExtraction,
        explicitInput: ExplicitEntryInput,
        amountInput: AmountInput,
        catalog: LedgerCatalog,
        warnings: inout [EntryWarning]
    ) -> Resolved<TxType> {
        if let type = explicitInput.type {
            return Resolved(
                value: type,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .resolved,
                    requestedValue: type.rawValue,
                    evidence: [CaptureEvidence(
                        source: .userInput,
                        field: .type,
                        rawText: type.rawValue
                    )]
                )
            )
        }
        if let type = extraction.type {
            let evidence = extractionEvidence(
                for: .type,
                extraction: extraction,
                rawText: type.rawValue
            )
            return Resolved(
                value: type,
                provenance: FieldProvenance(
                    source: resolvedSource(
                        default: .extraction,
                        field: .type,
                        extraction: extraction,
                        evidence: evidence
                    ),
                    status: .resolved,
                    requestedValue: type.rawValue,
                    evidence: evidence
                )
            )
        }

        var signals: [TxType] = []
        if case .parsed(let parsed, _) = amountInput,
           parsed.isNegative,
           parsed.magnitudeCents > 0 {
            signals.append(.expense)
        }

        if let hint = nonEmpty(extraction.categoryHint) {
            let exactMatches = exactCategoryMatches(hint, categories: catalog.categories)
            let exactTypes = orderedUnique(exactMatches.map(\.type))
            for type in exactTypes where !signals.contains(type) {
                signals.append(type)
            }
        }

        let hasSourceAccountHint = nonEmpty(extraction.fromAccountHint) != nil
            || nonEmpty(extraction.accountHint) != nil
            || nonEmpty(explicitInput.accountId) != nil
        let hasDestinationAccountHint = nonEmpty(extraction.toAccountHint) != nil
            || nonEmpty(explicitInput.toAccountId) != nil
        if nonEmpty(extraction.categoryHint) == nil,
           nonEmpty(explicitInput.categoryId) == nil,
           hasSourceAccountHint,
           hasDestinationAccountHint,
           !signals.contains(.transfer) {
            signals.append(.transfer)
        }

        if signals.count == 1, let type = signals.first {
            warnings.append(EntryWarning(
                code: .typeInferred,
                field: .type,
                message: "交易类型由金额方向、分类或账户提示推断。"
            ))
            let signalRawText = extraction.categoryHint
                ?? extraction.fromAccountHint
                ?? extraction.accountHint
                ?? extraction.amountYuanText
            let evidence = supportingEvidence(
                field: .type,
                hint: nil,
                fallbackRawText: signalRawText,
                source: .derived,
                extraction: extraction
            )
            return Resolved(
                value: type,
                provenance: FieldProvenance(
                    source: resolvedSource(
                        default: .derived,
                        field: .type,
                        extraction: extraction,
                        evidence: evidence
                    ),
                    status: .resolved,
                    requestedValue: signalRawText,
                    evidence: evidence
                )
            )
        }
        if signals.count > 1 {
            let evidence = extractionEvidence(for: .type, extraction: extraction, rawText: nil)
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: resolvedSource(
                        default: .derived,
                        field: .type,
                        extraction: extraction,
                        evidence: evidence
                    ),
                    status: .ambiguous,
                    evidence: evidence,
                    candidates: signals.map(typeCandidate),
                    failureCode: .typeConflict
                )
            )
        }
        return Resolved(
            value: nil,
            provenance: FieldProvenance(
                source: .missing,
                status: .missing,
                failureCode: .typeMissing
            )
        )
    }

    private func resolveAmount(
        amountInput: AmountInput,
        type: TxType?,
        extraction: CaptureExtraction
    ) -> Resolved<Int> {
        switch amountInput {
        case .explicit(let cents):
            let rawText = String(
                format: "%.2f",
                locale: Locale(identifier: "en_US_POSIX"),
                Double(cents) / 100
            )
            return Resolved(
                value: cents,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .resolved,
                    requestedValue: String(cents),
                    evidence: [CaptureEvidence(
                        source: .userInput,
                        field: .amount,
                        rawText: rawText
                    )]
                )
            )
        case .parsed(let parsed, let raw):
            let evidence = extractionEvidence(for: .amount, extraction: extraction, rawText: raw)
            if parsed.isNegative,
               parsed.magnitudeCents > 0,
               type == .income || type == .transfer {
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: resolvedSource(
                            default: .extraction,
                            field: .amount,
                            extraction: extraction,
                            evidence: evidence
                        ),
                        status: .invalid,
                        requestedValue: raw,
                        evidence: evidence,
                        failureCode: .amountSignConflictsWithType
                    )
                )
            }
            return Resolved(
                value: parsed.magnitudeCents,
                provenance: FieldProvenance(
                    source: resolvedSource(
                        default: .extraction,
                        field: .amount,
                        extraction: extraction,
                        evidence: evidence
                    ),
                    status: .resolved,
                    requestedValue: raw,
                    evidence: evidence
                )
            )
        case .failed(let raw, let code):
            let evidence = extractionEvidence(for: .amount, extraction: extraction, rawText: raw)
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: resolvedSource(
                        default: .extraction,
                        field: .amount,
                        extraction: extraction,
                        evidence: evidence
                    ),
                    status: .invalid,
                    requestedValue: raw,
                    evidence: evidence,
                    failureCode: code
                )
            )
        case .missing(let raw):
            let evidence = extractionEvidence(for: .amount, extraction: extraction, rawText: raw)
            let source = resolvedSource(
                default: raw == nil ? .missing : .extraction,
                field: .amount,
                extraction: extraction,
                evidence: evidence
            )
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: source,
                    status: .missing,
                    requestedValue: raw,
                    evidence: evidence,
                    failureCode: .amountMissing
                )
            )
        }
    }

    private func resolveText(
        field: EntryField,
        userValue: String?,
        extractedValue: String?,
        extraction: CaptureExtraction
    ) -> Resolved<String> {
        let userRequested = userInputRequested(for: field, extraction: extraction)
        if let userValue {
            let cleaned = nonEmpty(userValue)
            return Resolved(
                value: cleaned,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: cleaned == nil ? .missing : .resolved,
                    requestedValue: userValue,
                    evidence: cleaned == nil ? [] : [CaptureEvidence(
                        source: .userInput,
                        field: field,
                        rawText: userValue
                    )]
                )
            )
        }
        let cleaned = nonEmpty(extractedValue)
        let evidence = extractionEvidence(for: field, extraction: extraction, rawText: cleaned)
        return Resolved(
            value: cleaned,
            provenance: FieldProvenance(
                source: resolvedSource(
                    default: cleaned == nil ? (userRequested ? .userInput : .missing) : .extraction,
                    field: field,
                    extraction: extraction,
                    evidence: evidence
                ),
                status: cleaned == nil ? .missing : .resolved,
                requestedValue: extractedValue,
                evidence: cleaned == nil ? (userRequested ? evidence : []) : evidence
            )
        )
    }

    private func resolveTags(
        userValue: [String]?,
        extractedValue: [String],
        extraction: CaptureExtraction
    ) -> Resolved<[String]> {
        let userRequested = userInputRequested(for: .tags, extraction: extraction)
        if let userValue {
            let cleaned = cleanTags(userValue)
            return Resolved(
                value: cleaned,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: cleaned.isEmpty ? .missing : .resolved,
                    evidence: cleaned.isEmpty ? [] : [CaptureEvidence(
                        source: .userInput,
                        field: .tags,
                        rawText: cleaned.joined(separator: ",")
                    )]
                )
            )
        }
        let cleaned = cleanTags(extractedValue)
        let evidence = extractionEvidence(
            for: .tags,
            extraction: extraction,
            rawText: cleaned.joined(separator: ",")
        )
        return Resolved(
            value: cleaned,
            provenance: FieldProvenance(
                source: resolvedSource(
                    default: cleaned.isEmpty ? (userRequested ? .userInput : .missing) : .extraction,
                    field: .tags,
                    extraction: extraction,
                    evidence: evidence
                ),
                status: cleaned.isEmpty ? .missing : .resolved,
                evidence: cleaned.isEmpty ? (userRequested ? evidence : []) : evidence
            )
        )
    }

    private func resolveCurrency(
        userValue: String?,
        extractedValue: String?,
        extraction: CaptureExtraction
    ) -> Resolved<String> {
        let userRequested = userInputRequested(for: .currency, extraction: extraction)
        if let userValue {
            let cleaned = normalizeCurrency(userValue)
            return Resolved(
                value: cleaned,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: cleaned == nil ? .missing : .resolved,
                    requestedValue: userValue,
                    evidence: cleaned == nil ? [] : [CaptureEvidence(
                        source: .userInput,
                        field: .currency,
                        rawText: userValue
                    )]
                )
            )
        }
        let cleaned = normalizeCurrency(extractedValue)
        let evidence = extractionEvidence(for: .currency, extraction: extraction, rawText: extractedValue)
        return Resolved(
            value: cleaned,
            provenance: FieldProvenance(
                source: resolvedSource(
                    default: cleaned == nil ? (userRequested ? .userInput : .missing) : .extraction,
                    field: .currency,
                    extraction: extraction,
                    evidence: evidence
                ),
                status: cleaned == nil ? .missing : .resolved,
                requestedValue: extractedValue,
                evidence: cleaned == nil ? (userRequested ? evidence : []) : evidence
            )
        )
    }

    private func resolveDate(
        extraction: CaptureExtraction,
        explicitInput: ExplicitEntryInput,
        now: Date,
        warnings: inout [EntryWarning]
    ) -> Resolved<EntryDate> {
        let userRequested = userInputRequested(for: .date, extraction: extraction)
        if let explicitDate = explicitInput.date {
            return Resolved(
                value: explicitDate,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .resolved,
                    requestedValue: explicitDate.legacyTransactionString(),
                    evidence: [CaptureEvidence(
                        source: .userInput,
                        field: .date,
                        rawText: explicitDate.legacyTransactionString()
                    )]
                )
            )
        }
        if let userText = explicitInput.dateText {
            let cleaned = nonEmpty(userText)
            guard let parsed = EntryDateParser.parse(
                userText,
                now: now,
                timeZone: configuration.timeZone
            ) else {
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: .userInput,
                        status: userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? .missing
                            : .invalid,
                        requestedValue: userText,
                        evidence: cleaned.map {
                            [CaptureEvidence(source: .userInput, field: .date, rawText: $0)]
                        } ?? [],
                        failureCode: .dateInvalid
                    )
                )
            }
            return Resolved(
                value: parsed,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .resolved,
                    requestedValue: userText,
                    evidence: [CaptureEvidence(
                        source: .userInput,
                        field: .date,
                        rawText: userText
                    )]
                )
            )
        }
        if let raw = nonEmpty(extraction.dateText) {
            let evidence = extractionEvidence(for: .date, extraction: extraction, rawText: raw)
            guard let parsed = EntryDateParser.parse(
                raw,
                now: now,
                timeZone: configuration.timeZone
            ) else {
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: resolvedSource(
                            default: .extraction,
                            field: .date,
                            extraction: extraction,
                            evidence: evidence
                        ),
                        status: .invalid,
                        requestedValue: raw,
                        evidence: evidence,
                        failureCode: .dateInvalid
                    )
                )
            }
            if evidence.contains(where: { $0.source == .systemDefault }) {
                warnings.append(EntryWarning(
                    code: .dateDefaulted,
                    field: .date,
                    message: "未识别到交易时间，已使用当前时间。"
                ))
                return Resolved(
                    value: parsed,
                    provenance: FieldProvenance(
                        source: .systemDefault,
                        status: .resolved,
                        requestedValue: raw,
                        evidence: evidence
                    )
                )
            }
            return Resolved(
                value: parsed,
                provenance: FieldProvenance(
                    source: resolvedSource(
                        default: .extraction,
                        field: .date,
                        extraction: extraction,
                        evidence: evidence
                    ),
                    status: .resolved,
                    requestedValue: raw,
                    evidence: evidence
                )
            )
        }
        if userRequested {
            let evidence = extractionEvidence(for: .date, extraction: extraction, rawText: nil)
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .missing,
                    requestedValue: extraction.dateText,
                    evidence: evidence,
                    failureCode: .dateMissing
                )
            )
        }
        if configuration.allowDefaultDate {
            let defaultDate = EntryDate(
                value: now,
                precision: .minute,
                timeZone: configuration.timeZone
            )
            warnings.append(EntryWarning(
                code: .dateDefaulted,
                field: .date,
                message: "未识别到交易时间，已使用当前时间。"
            ))
            return Resolved(
                value: defaultDate,
                provenance: FieldProvenance(
                    source: .systemDefault,
                    status: .resolved,
                    requestedValue: extraction.dateText,
                    evidence: [CaptureEvidence(
                        source: .systemDefault,
                        field: .date
                    )]
                )
            )
        }
        return Resolved(
            value: nil,
            provenance: FieldProvenance(
                source: .missing,
                status: .missing,
                requestedValue: extraction.dateText,
                failureCode: .dateMissing
            )
        )
    }

    private func resolveBook(
        extraction: CaptureExtraction,
        explicitInput: ExplicitEntryInput,
        catalog: LedgerCatalog,
        warnings: inout [EntryWarning]
    ) -> Resolved<String> {
        if let userValue = explicitInput.bookId {
            return resolveExplicitEntity(
                userValue,
                field: .book,
                values: catalog.books,
                candidate: bookCandidate,
                missingCode: .bookMissing,
                notFoundCode: .bookNotFound,
                ambiguousCode: .bookAmbiguous
            )
        }

        let userRequested = userInputRequested(for: .book, extraction: extraction)
        let hint = nonEmpty(extraction.bookHint)
        var hintNotFound = false
        if let hint {
            switch lookupBook(hint, books: catalog.books) {
            case .resolved(let book, let isExact):
                let evidence = extractionEvidence(for: .book, extraction: extraction, rawText: hint)
                return Resolved(
                    value: book.id,
                    provenance: FieldProvenance(
                        source: resolvedSource(
                            default: isExact ? .extraction : .uniqueMatch,
                            field: .book,
                            extraction: extraction,
                            evidence: evidence
                        ),
                        status: .resolved,
                        requestedValue: hint,
                        evidence: evidence
                    )
                )
            case .ambiguous(let books):
                let evidence = extractionEvidence(for: .book, extraction: extraction, rawText: hint)
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: resolvedSource(
                            default: .extraction,
                            field: .book,
                            extraction: extraction,
                            evidence: evidence
                        ),
                        status: .ambiguous,
                        requestedValue: hint,
                        evidence: evidence,
                        candidates: books.map(bookCandidate)
                    )
                )
            case .notFound:
                hintNotFound = true
            }
        }
        if userRequested, hint == nil {
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .missing,
                    requestedValue: extraction.bookHint,
                    evidence: extractionEvidence(for: .book, extraction: extraction, rawText: nil),
                    failureCode: .bookMissing
                )
            )
        }

        let defaultIDs = [
            nonEmpty(catalog.preferences.defaultBookId),
            nonEmpty(catalog.currentBookId),
        ].compactMap { $0 }

        for defaultID in defaultIDs {
            let matches = catalog.books.filter { $0.id == defaultID }
            if matches.count > 1 {
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: .defaultConfiguration,
                        status: .ambiguous,
                        requestedValue: hint,
                        evidence: supportingEvidence(
                            field: .book,
                            hint: hint,
                            source: .defaultConfiguration,
                            extraction: extraction
                        ),
                        candidates: matches.map(bookCandidate)
                    )
                )
            }
            if matches.count == 1 {
                if hintNotFound {
                    warnings.append(EntryWarning(
                        code: .unresolvedBookHint,
                        field: .book,
                        message: "未匹配到提取的账本，已使用默认账本。"
                    ))
                }
                return Resolved(
                    value: matches[0].id,
                    provenance: FieldProvenance(
                        source: .defaultConfiguration,
                        status: .resolved,
                        requestedValue: hint,
                        evidence: supportingEvidence(
                            field: .book,
                            hint: hint,
                            source: .defaultConfiguration,
                            extraction: extraction
                        )
                    )
                )
            }
            warnings.append(EntryWarning(
                code: .ignoredInvalidDefaultPreference,
                field: .book,
                message: "默认账本已不存在，已忽略。"
            ))
        }

        if hintNotFound {
            warnings.append(EntryWarning(
                code: .unresolvedBookHint,
                field: .book,
                message: "没有找到提取的账本。"
            ))
        }
        let evidence = hintEvidence(.book, hint: hint, extraction: extraction)
        return Resolved(
            value: nil,
            provenance: FieldProvenance(
                source: resolvedSource(
                    default: hint == nil ? .missing : .extraction,
                    field: .book,
                    extraction: extraction,
                    evidence: evidence
                ),
                status: .missing,
                requestedValue: hint,
                evidence: evidence,
                failureCode: .bookMissing
            )
        )
    }

    private func resolveCategory(
        extraction: CaptureExtraction,
        explicitInput: ExplicitEntryInput,
        type: TxType?,
        bookId: String?,
        merchant: String?,
        catalog: LedgerCatalog,
        warnings: inout [EntryWarning]
    ) -> Resolved<String> {
        if let userValue = explicitInput.categoryId {
            return resolveExplicitCategory(
                userValue,
                type: type,
                categories: catalog.categories
            )
        }

        let userRequested = userInputRequested(for: .category, extraction: extraction)
        let hint = nonEmpty(extraction.categoryHint)
        var hintNotFound = false
        var implicitTransferCandidates: [Category] = []
        if userRequested, hint == nil {
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .missing,
                    requestedValue: extraction.categoryHint,
                    evidence: extractionEvidence(for: .category, extraction: extraction, rawText: nil),
                    failureCode: .categoryMissing
                )
            )
        }

        if let hint {
            guard let type else {
                let exact = exactCategoryMatches(hint, categories: catalog.categories)
                let evidence = extractionEvidence(for: .category, extraction: extraction, rawText: hint)
                if exact.count == 1 {
                    return Resolved(
                        value: exact[0].id,
                        provenance: FieldProvenance(
                            source: resolvedSource(
                                default: .extraction,
                                field: .category,
                                extraction: extraction,
                                evidence: evidence
                            ),
                            status: .resolved,
                            requestedValue: hint,
                            evidence: evidence
                        )
                    )
                }
                if exact.count > 1 {
                    return Resolved(
                        value: nil,
                        provenance: FieldProvenance(
                            source: resolvedSource(
                                default: .extraction,
                                field: .category,
                                extraction: extraction,
                                evidence: evidence
                            ),
                            status: .ambiguous,
                            requestedValue: hint,
                            evidence: evidence,
                            candidates: exact.map(categoryCandidate)
                        )
                    )
                }
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: resolvedSource(
                            default: .extraction,
                            field: .category,
                            extraction: extraction,
                            evidence: evidence
                        ),
                        status: .missing,
                        requestedValue: hint,
                        evidence: evidence,
                        failureCode: .categoryMissing
                    )
                )
            }

            let evidence = extractionEvidence(for: .category, extraction: extraction, rawText: hint)
            switch LedgerEntityResolver.matchCategory(hint, type: type, categories: catalog.categories) {
            case .resolved(let category):
                return Resolved(
                    value: category.id,
                    provenance: FieldProvenance(
                        source: resolvedSource(
                            default: categoryExactMatch(hint, categories: catalog.categories)
                                ? .extraction
                                : .uniqueMatch,
                            field: .category,
                            extraction: extraction,
                            evidence: evidence
                        ),
                        status: .resolved,
                        requestedValue: hint,
                        evidence: evidence
                    )
                )
            case .ambiguous(let categories):
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: resolvedSource(
                            default: .extraction,
                            field: .category,
                            extraction: extraction,
                            evidence: evidence
                        ),
                        status: .ambiguous,
                        requestedValue: hint,
                        evidence: evidence,
                        candidates: categories.map(categoryCandidate)
                    )
                )
            case .notFound:
                let crossType = exactCategoryMatches(hint, categories: catalog.categories)
                if !crossType.isEmpty {
                    return Resolved(
                        value: nil,
                        provenance: FieldProvenance(
                            source: resolvedSource(
                                default: .extraction,
                                field: .category,
                                extraction: extraction,
                                evidence: evidence
                            ),
                            status: .invalid,
                            requestedValue: hint,
                            evidence: evidence,
                            candidates: crossType.map(categoryCandidate),
                            failureCode: .categoryTypeMismatch
                        )
                    )
                }
                hintNotFound = true
            }
        } else if type == .transfer {
            implicitTransferCandidates = catalog.categories.filter { $0.type == .transfer }
            if implicitTransferCandidates.count == 1 {
                let evidence = supportingEvidence(
                    field: .category,
                    hint: nil,
                    fallbackRawText: extraction.type?.rawValue,
                    source: .uniqueMatch,
                    extraction: extraction
                )
                return Resolved(
                    value: implicitTransferCandidates[0].id,
                    provenance: FieldProvenance(
                        source: .uniqueMatch,
                        status: .resolved,
                        evidence: evidence
                    )
                )
            }
        }

        if let type, let defaultID = nonEmpty(defaultCategoryID(for: type, preferences: catalog.preferences)) {
            let matches = catalog.categories.filter { $0.id == defaultID }
            if matches.count > 1 {
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: .defaultConfiguration,
                        status: .ambiguous,
                        requestedValue: hint,
                        evidence: supportingEvidence(
                            field: .category,
                            hint: hint,
                            source: .defaultConfiguration,
                            extraction: extraction
                        ),
                        candidates: matches.map(categoryCandidate)
                    )
                )
            }
            if matches.count == 1, matches[0].type == type {
                if hintNotFound {
                    warnings.append(EntryWarning(
                        code: .unresolvedCategoryHint,
                        field: .category,
                        message: "未匹配到提取的分类，已使用默认分类。"
                    ))
                }
                return Resolved(
                    value: matches[0].id,
                    provenance: FieldProvenance(
                        source: .defaultConfiguration,
                        status: .resolved,
                        requestedValue: hint,
                        evidence: supportingEvidence(
                            field: .category,
                            hint: hint,
                            source: .defaultConfiguration,
                            extraction: extraction
                        )
                    )
                )
            }
            warnings.append(EntryWarning(
                code: .ignoredInvalidDefaultPreference,
                field: .category,
                message: "默认分类不存在或不适用于当前交易类型，已忽略。"
            ))
        }

        if let type {
            let history = resolveHistoricalCategory(
                type: type,
                bookId: bookId,
                merchant: merchant,
                catalog: catalog,
                warnings: &warnings
            )
            switch history {
            case .resolved(let id):
                if hintNotFound {
                    warnings.append(EntryWarning(
                        code: .unresolvedCategoryHint,
                        field: .category,
                        message: "未匹配到提取的分类，已使用高一致历史分类。"
                    ))
                }
                return Resolved(
                    value: id,
                    provenance: FieldProvenance(
                        source: .history,
                        status: .resolved,
                        requestedValue: hint ?? merchant,
                        evidence: supportingEvidence(
                            field: .category,
                            hint: hint,
                            fallbackRawText: merchant,
                            source: .history,
                            extraction: extraction
                        )
                    )
                )
            case .ambiguous(let candidates):
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: .history,
                        status: .ambiguous,
                        requestedValue: hint ?? merchant,
                        evidence: supportingEvidence(
                            field: .category,
                            hint: hint,
                            fallbackRawText: merchant,
                            source: .history,
                            extraction: extraction
                        ),
                        candidates: candidates
                    )
                )
            case .none:
                break
            }
        }

        if implicitTransferCandidates.count > 1 {
            let evidence = supportingEvidence(
                field: .category,
                hint: nil,
                fallbackRawText: extraction.type?.rawValue,
                source: .uniqueMatch,
                extraction: extraction
            )
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: .uniqueMatch,
                    status: .ambiguous,
                    evidence: evidence,
                    candidates: implicitTransferCandidates.map(categoryCandidate)
                )
            )
        }
        if hintNotFound {
            warnings.append(EntryWarning(
                code: .unresolvedCategoryHint,
                field: .category,
                message: "没有找到提取的分类。"
            ))
        }
        if let type {
            let fallback = catalog.categories.first {
                $0.type == type && ($0.id.hasSuffix("other") || $0.name.hasPrefix("其他"))
            }
            if let fallback {
                warnings.append(EntryWarning(
                    code: .usedDefaultCategory,
                    field: .category,
                    message: "未能确定分类，已归入「\(fallback.name)」。"
                ))
                return Resolved(
                    value: fallback.id,
                    provenance: FieldProvenance(
                        source: .systemDefault,
                        status: .resolved,
                        requestedValue: hint,
                        evidence: supportingEvidence(
                            field: .category,
                            hint: hint,
                            source: .systemDefault,
                            extraction: extraction
                        )
                    )
                )
            }
        }
        let evidence = hintEvidence(.category, hint: hint, extraction: extraction)
        return Resolved(
            value: nil,
            provenance: FieldProvenance(
                source: resolvedSource(
                    default: hint == nil ? .missing : .extraction,
                    field: .category,
                    extraction: extraction,
                    evidence: evidence
                ),
                status: .missing,
                requestedValue: hint,
                evidence: evidence,
                failureCode: .categoryMissing
            )
        )
    }

    private func resolveAccount(
        field: EntryField,
        isDestination: Bool,
        type: TxType?,
        userValue: String?,
        extractedHint: String?,
        extraction: CaptureExtraction,
        bookId: String?,
        merchant: String?,
        catalog: LedgerCatalog,
        warnings: inout [EntryWarning]
    ) -> Resolved<String> {
        if let userValue {
            return resolveExplicitEntity(
                userValue,
                field: field,
                values: catalog.accounts,
                candidate: accountCandidate,
                missingCode: isDestination ? .toAccountMissing : .accountMissing,
                notFoundCode: isDestination ? .toAccountNotFound : .accountNotFound,
                ambiguousCode: isDestination ? .toAccountAmbiguous : .accountAmbiguous
            )
        }

        let userRequested = userInputRequested(for: field, extraction: extraction)
        let hint = extractedHint
        var hintNotFound = false
        if let hint {
            switch lookupAccount(hint, accounts: catalog.accounts) {
            case .resolved(let account, let isExact):
                let evidence = extractionEvidence(for: field, extraction: extraction, rawText: hint)
                return Resolved(
                    value: account.id,
                    provenance: FieldProvenance(
                        source: resolvedSource(
                            default: isExact ? .extraction : .uniqueMatch,
                            field: field,
                            extraction: extraction,
                            evidence: evidence
                        ),
                        status: .resolved,
                        requestedValue: hint,
                        evidence: evidence
                    )
                )
            case .ambiguous(let accounts):
                let evidence = extractionEvidence(for: field, extraction: extraction, rawText: hint)
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: resolvedSource(
                            default: .extraction,
                            field: field,
                            extraction: extraction,
                            evidence: evidence
                        ),
                        status: .ambiguous,
                        requestedValue: hint,
                        evidence: evidence,
                        candidates: accounts.map(accountCandidate)
                    )
                )
            case .notFound:
                hintNotFound = true
            }
        }
        if userRequested, hint == nil {
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .missing,
                    requestedValue: extractedHint,
                    evidence: extractionEvidence(for: field, extraction: extraction, rawText: nil),
                    failureCode: isDestination ? .toAccountMissing : .accountMissing
                )
            )
        }

        let defaultID: String?
        if let type {
            if isDestination {
                defaultID = type == .transfer
                    ? nonEmpty(catalog.preferences.defaultToAccountId)
                    : nil
            } else if type == .transfer {
                defaultID = nonEmpty(catalog.preferences.defaultFromAccountId)
                    ?? nonEmpty(catalog.preferences.defaultAccountId)
            } else {
                defaultID = nonEmpty(catalog.preferences.defaultAccountId)
            }
        } else {
            defaultID = nil
        }

        if let defaultID {
            let matches = catalog.accounts.filter { $0.id == defaultID }
            if matches.count > 1 {
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: .defaultConfiguration,
                        status: .ambiguous,
                        requestedValue: hint,
                        evidence: supportingEvidence(
                            field: field,
                            hint: hint,
                            source: .defaultConfiguration,
                            extraction: extraction
                        ),
                        candidates: matches.map(accountCandidate)
                    )
                )
            }
            if matches.count == 1 {
                if hintNotFound {
                    warnings.append(accountHintWarning(field: field, usedDefault: true))
                }
                return Resolved(
                    value: matches[0].id,
                    provenance: FieldProvenance(
                        source: .defaultConfiguration,
                        status: .resolved,
                        requestedValue: hint,
                        evidence: supportingEvidence(
                            field: field,
                            hint: hint,
                            source: .defaultConfiguration,
                            extraction: extraction
                        )
                    )
                )
            }
            warnings.append(EntryWarning(
                code: .ignoredInvalidDefaultPreference,
                field: field,
                message: "默认账户已不存在，已忽略。"
            ))
        }

        if let type {
            let history = resolveHistoricalAccount(
                type: type,
                isDestination: isDestination,
                bookId: bookId,
                merchant: merchant,
                catalog: catalog,
                warnings: &warnings
            )
            switch history {
            case .resolved(let id):
                if hintNotFound {
                    warnings.append(accountHintWarning(field: field, usedDefault: false))
                }
                return Resolved(
                    value: id,
                    provenance: FieldProvenance(
                        source: .history,
                        status: .resolved,
                        requestedValue: hint ?? merchant,
                        evidence: supportingEvidence(
                            field: field,
                            hint: hint,
                            fallbackRawText: merchant,
                            source: .history,
                            extraction: extraction
                        )
                    )
                )
            case .ambiguous(let candidates):
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: .history,
                        status: .ambiguous,
                        requestedValue: hint ?? merchant,
                        evidence: supportingEvidence(
                            field: field,
                            hint: hint,
                            fallbackRawText: merchant,
                            source: .history,
                            extraction: extraction
                        ),
                        candidates: candidates
                    )
                )
            case .none:
                break
            }
        }

        if hintNotFound {
            warnings.append(accountHintWarning(field: field, usedDefault: false))
        }
        let evidence = hintEvidence(field, hint: hint, extraction: extraction)
        return Resolved(
            value: nil,
            provenance: FieldProvenance(
                source: resolvedSource(
                    default: hint == nil ? .missing : .extraction,
                    field: field,
                    extraction: extraction,
                    evidence: evidence
                ),
                status: .missing,
                requestedValue: hint,
                evidence: evidence,
                failureCode: isDestination ? .toAccountMissing : .accountMissing
            )
        )
    }

    private func resolveDestinationAccount(
        type: TxType?,
        userValue: String?,
        extractedHint: String?,
        extraction: CaptureExtraction,
        bookId: String?,
        merchant: String?,
        catalog: LedgerCatalog,
        warnings: inout [EntryWarning]
    ) -> Resolved<String> {
        if type == .transfer {
            return resolveAccount(
                field: .toAccount,
                isDestination: true,
                type: type,
                userValue: userValue,
                extractedHint: extractedHint,
                extraction: extraction,
                bookId: bookId,
                merchant: merchant,
                catalog: catalog,
                warnings: &warnings
            )
        }

        if let userValue {
            return resolveExplicitEntity(
                userValue,
                field: .toAccount,
                values: catalog.accounts,
                candidate: accountCandidate,
                missingCode: .toAccountMissing,
                notFoundCode: .toAccountNotFound,
                ambiguousCode: .toAccountAmbiguous
            )
        }
        let userRequested = userInputRequested(for: .toAccount, extraction: extraction)
        guard let extractedHint else {
            if userRequested {
                return Resolved(
                    value: nil,
                    provenance: FieldProvenance(
                        source: .userInput,
                        status: .missing,
                        requestedValue: extraction.toAccountHint,
                        evidence: extractionEvidence(for: .toAccount, extraction: extraction, rawText: nil),
                        failureCode: .toAccountMissing
                    )
                )
            }
            return Resolved(
                value: nil,
                provenance: FieldProvenance(source: .missing, status: .missing)
            )
        }
        let evidence = extractionEvidence(for: .toAccount, extraction: extraction, rawText: extractedHint)
        switch lookupAccount(extractedHint, accounts: catalog.accounts) {
        case .resolved(let account, let isExact):
            return Resolved(
                value: account.id,
                provenance: FieldProvenance(
                    source: resolvedSource(
                        default: isExact ? .extraction : .uniqueMatch,
                        field: .toAccount,
                        extraction: extraction,
                        evidence: evidence
                    ),
                    status: .resolved,
                    requestedValue: extractedHint,
                    evidence: evidence
                )
            )
        case .ambiguous(let accounts):
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: resolvedSource(
                        default: .extraction,
                        field: .toAccount,
                        extraction: extraction,
                        evidence: evidence
                    ),
                    status: .ambiguous,
                    requestedValue: extractedHint,
                    evidence: evidence,
                    candidates: accounts.map(accountCandidate)
                )
            )
        case .notFound:
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: resolvedSource(
                        default: .extraction,
                        field: .toAccount,
                        extraction: extraction,
                        evidence: evidence
                    ),
                    status: .invalid,
                    requestedValue: extractedHint,
                    evidence: evidence,
                    failureCode: .toAccountNotFound
                )
            )
        }
    }

    private func resolveHistoricalCategory(
        type: TxType,
        bookId: String?,
        merchant: String?,
        catalog: LedgerCatalog,
        warnings: inout [EntryWarning]
    ) -> HistoryResolution {
        guard let merchantKey = normalized(merchant) else { return .none }
        var candidateIDs: [String] = []
        var ambiguousCandidates: [LedgerCandidate] = []

        let saved = catalog.preferences.savedMerchantPreferences.filter {
            normalized($0.merchant) == merchantKey
                && ($0.type == nil || $0.type == type)
                && $0.confidence.isFinite
                && $0.confidence >= configuration.minimumSavedPreferenceConfidence
        }
        for preference in saved {
            guard let rawID = nonEmpty(preference.categoryId) else { continue }
            let matches = catalog.categories.filter { $0.id == rawID }
            if matches.count > 1 {
                ambiguousCandidates.append(contentsOf: matches.map(categoryCandidate))
            } else if let category = matches.first, category.type == type {
                candidateIDs.append(category.id)
            } else {
                warnings.append(EntryWarning(
                    code: .ignoredInvalidHistoryPreference,
                    field: .category,
                    message: "已保存的历史分类不存在或不适用于当前交易类型，已忽略。"
                ))
            }
        }

        if let bookId {
            let eligible = catalog.transactions.filter {
                $0.bookId == bookId
                    && $0.type == type
                    && normalized($0.merchant) == merchantKey
            }
            var counts: [String: Int] = [:]
            for transaction in eligible {
                guard let category = catalog.categories.first(where: {
                    $0.id == transaction.categoryId && $0.type == type
                }) else {
                    continue
                }
                counts[category.id, default: 0] += 1
            }
            let history = consistentCandidate(
                counts: counts,
                candidates: categoryCandidateByID(catalog.categories)
            )
            switch history {
            case .resolved(let id):
                candidateIDs.append(id)
            case .ambiguous(let candidates):
                ambiguousCandidates.append(contentsOf: candidates)
            case .none:
                break
            }
        }

        return combineHistoricalCandidates(
            candidateIDs: candidateIDs,
            ambiguousCandidates: ambiguousCandidates,
            lookup: categoryCandidateByID(catalog.categories),
            kind: .category
        )
    }

    private func resolveHistoricalAccount(
        type: TxType,
        isDestination: Bool,
        bookId: String?,
        merchant: String?,
        catalog: LedgerCatalog,
        warnings: inout [EntryWarning]
    ) -> HistoryResolution {
        guard let merchantKey = normalized(merchant) else { return .none }
        var candidateIDs: [String] = []
        var ambiguousCandidates: [LedgerCandidate] = []
        let field: EntryField = isDestination ? .toAccount : .account

        let saved = catalog.preferences.savedMerchantPreferences.filter {
            normalized($0.merchant) == merchantKey
                && ($0.type == nil || $0.type == type)
                && $0.confidence.isFinite
                && $0.confidence >= configuration.minimumSavedPreferenceConfidence
        }
        for preference in saved {
            let rawID = isDestination ? preference.toAccountId : preference.accountId
            guard let rawID = nonEmpty(rawID) else { continue }
            let matches = catalog.accounts.filter { $0.id == rawID }
            if matches.count > 1 {
                ambiguousCandidates.append(contentsOf: matches.map(accountCandidate))
            } else if let account = matches.first {
                candidateIDs.append(account.id)
            } else {
                warnings.append(EntryWarning(
                    code: .ignoredInvalidHistoryPreference,
                    field: field,
                    message: "已保存的历史账户已不存在，已忽略。"
                ))
            }
        }

        if let bookId {
            let eligible = catalog.transactions.filter {
                $0.bookId == bookId
                    && $0.type == type
                    && normalized($0.merchant) == merchantKey
            }
            var counts: [String: Int] = [:]
            for transaction in eligible {
                let rawID = isDestination ? transaction.toAccountId : transaction.accountId
                guard let rawID, catalog.accounts.contains(where: { $0.id == rawID }) else {
                    continue
                }
                counts[rawID, default: 0] += 1
            }
            let history = consistentCandidate(
                counts: counts,
                candidates: accountCandidateByID(catalog.accounts)
            )
            switch history {
            case .resolved(let id):
                candidateIDs.append(id)
            case .ambiguous(let candidates):
                ambiguousCandidates.append(contentsOf: candidates)
            case .none:
                break
            }
        }

        return combineHistoricalCandidates(
            candidateIDs: candidateIDs,
            ambiguousCandidates: ambiguousCandidates,
            lookup: accountCandidateByID(catalog.accounts),
            kind: .account
        )
    }

    private func consistentCandidate(
        counts: [String: Int],
        candidates: [String: LedgerCandidate]
    ) -> HistoryResolution {
        let samples = counts.values.reduce(0, +)
        guard samples >= max(1, configuration.minimumHistorySamples),
              let highest = counts.values.max() else {
            return .none
        }
        let topIDs = counts.filter { $0.value == highest }.map(\.key).sorted()
        let consistency = Double(highest) / Double(samples)
        guard consistency >= configuration.minimumHistoryConsistency else {
            return .none
        }
        if topIDs.count == 1, let candidate = candidates[topIDs[0]] {
            return .resolved(candidate.id)
        }
        let ambiguous = topIDs.compactMap { candidates[$0] }
        return ambiguous.count > 1 ? .ambiguous(ambiguous) : .none
    }

    private func combineHistoricalCandidates(
        candidateIDs: [String],
        ambiguousCandidates: [LedgerCandidate],
        lookup: [String: LedgerCandidate],
        kind: LedgerCandidate.Kind
    ) -> HistoryResolution {
        let uniqueIDs = orderedUnique(candidateIDs)
        var combinedCandidates = ambiguousCandidates
        for id in uniqueIDs {
            if let candidate = lookup[id],
               !combinedCandidates.contains(candidate) {
                combinedCandidates.append(candidate)
            }
        }
        if combinedCandidates.count > 1 {
            return .ambiguous(combinedCandidates)
        }
        if let id = uniqueIDs.first, ambiguousCandidates.isEmpty {
            return .resolved(id)
        }
        if let candidate = combinedCandidates.first {
            return kind == .category || kind == .account ? .resolved(candidate.id) : .none
        }
        return .none
    }

    private func resolveExplicitIdentifier<Value>(
        _ rawValue: String,
        field: EntryField,
        values: [Value],
        candidate: (Value) -> LedgerCandidate,
        missingCode: EntryValidationErrorCode,
        notFoundCode: EntryValidationErrorCode,
        ambiguousCode: EntryValidationErrorCode,
        id: (Value) -> String
    ) -> Resolved<String> {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .missing,
                    requestedValue: rawValue,
                    failureCode: missingCode
                )
            )
        }
        let matches = values.filter { id($0) == trimmed }
        if matches.count == 1 {
            return Resolved(
                value: id(matches[0]),
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .resolved,
                    requestedValue: rawValue,
                    evidence: [CaptureEvidence(
                        source: .userInput,
                        field: field,
                        rawText: rawValue
                    )]
                )
            )
        }
        if matches.count > 1 {
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .ambiguous,
                    requestedValue: rawValue,
                    evidence: [CaptureEvidence(
                        source: .userInput,
                        field: field,
                        rawText: rawValue
                    )],
                    candidates: matches.map(candidate),
                    failureCode: ambiguousCode
                )
            )
        }
        return Resolved(
            value: nil,
            provenance: FieldProvenance(
                source: .userInput,
                status: .invalid,
                requestedValue: rawValue,
                evidence: [CaptureEvidence(
                    source: .userInput,
                    field: field,
                    rawText: rawValue
                )],
                failureCode: notFoundCode
            )
        )
    }

    private func resolveExplicitEntity(
        _ rawValue: String,
        field: EntryField,
        values: [Book],
        candidate: (Book) -> LedgerCandidate,
        missingCode: EntryValidationErrorCode,
        notFoundCode: EntryValidationErrorCode,
        ambiguousCode: EntryValidationErrorCode
    ) -> Resolved<String> {
        resolveExplicitIdentifier(
            rawValue,
            field: field,
            values: values,
            candidate: candidate,
            missingCode: missingCode,
            notFoundCode: notFoundCode,
            ambiguousCode: ambiguousCode,
            id: \.id
        )
    }

    private func resolveExplicitEntity(
        _ rawValue: String,
        field: EntryField,
        values: [Account],
        candidate: (Account) -> LedgerCandidate,
        missingCode: EntryValidationErrorCode,
        notFoundCode: EntryValidationErrorCode,
        ambiguousCode: EntryValidationErrorCode
    ) -> Resolved<String> {
        resolveExplicitIdentifier(
            rawValue,
            field: field,
            values: values,
            candidate: candidate,
            missingCode: missingCode,
            notFoundCode: notFoundCode,
            ambiguousCode: ambiguousCode,
            id: \.id
        )
    }

    private func resolveExplicitCategory(
        _ rawValue: String,
        type: TxType?,
        categories: [Category]
    ) -> Resolved<String> {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .missing,
                    requestedValue: rawValue,
                    failureCode: .categoryMissing
                )
            )
        }
        let matches = categories.filter { $0.id == trimmed }
        if matches.count == 1, let type, matches[0].type != type {
            return Resolved(
                value: nil,
                provenance: FieldProvenance(
                    source: .userInput,
                    status: .invalid,
                    requestedValue: rawValue,
                    evidence: [CaptureEvidence(
                        source: .userInput,
                        field: .category,
                        rawText: rawValue
                    )],
                    failureCode: .categoryTypeMismatch
                )
            )
        }
        return resolveExplicitIdentifier(
            rawValue,
            field: .category,
            values: categories,
            candidate: categoryCandidate,
            missingCode: .categoryMissing,
            notFoundCode: .categoryNotFound,
            ambiguousCode: .categoryAmbiguous,
            id: \.id
        )
    }

    private func lookupBook(_ raw: String, books: [Book]) -> Lookup<Book> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = normalized(trimmed)
        guard let query, !query.isEmpty else { return .notFound }

        let rawID = books.filter { $0.id == trimmed }
        if !rawID.isEmpty { return resolution(rawID, isExact: true) }

        let exactID = books.filter { normalized($0.id) == query }
        if !exactID.isEmpty { return resolution(exactID, isExact: true) }

        let exactName = books.filter { normalized($0.name) == query }
        if !exactName.isEmpty { return resolution(exactName, isExact: true) }

        let partial = books.filter { book in
            guard let name = normalized(book.name), !name.isEmpty else { return false }
            return name.contains(query) || query.contains(name)
        }
        return resolution(partial, isExact: false)
    }

    private func lookupAccount(_ raw: String, accounts: [Account]) -> Lookup<Account> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawID = accounts.filter { $0.id == trimmed }
        if rawID.count > 1 {
            return .ambiguous(rawID)
        }
        switch LedgerEntityResolver.matchAccount(raw, accounts: accounts) {
        case .resolved(let account):
            return .resolved(account, isExact: accountExactMatch(raw, account: account))
        case .ambiguous(let accounts):
            return .ambiguous(accounts)
        case .notFound:
            return .notFound
        }
    }

    private func resolution<Value>(_ matches: [Value], isExact: Bool) -> Lookup<Value> {
        switch matches.count {
        case 0: return .notFound
        case 1: return .resolved(matches[0], isExact: isExact)
        default: return .ambiguous(matches)
        }
    }

    private func exactCategoryMatches(_ raw: String, categories: [Category]) -> [Category] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = normalized(trimmed)
        guard let query else { return [] }
        let byID = categories.filter {
            $0.id == trimmed || normalized($0.id) == query
        }
        let exact = byID.isEmpty
            ? categories.filter { normalized($0.name) == query }
            : byID
        return exact
    }

    private func categoryExactMatch(_ raw: String, categories: [Category]) -> Bool {
        !exactCategoryMatches(raw, categories: categories).isEmpty
    }

    private func accountExactMatch(_ raw: String, account: Account) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return account.id == trimmed
            || normalized(account.id) == normalized(trimmed)
            || normalized(account.name) == normalized(trimmed)
    }

    private func extractionEvidence(
        for field: EntryField,
        extraction: CaptureExtraction,
        rawText: String?
    ) -> [CaptureEvidence] {
        let matching = CaptureEvidence.forField(field, in: extraction.evidence)
        if !matching.isEmpty {
            if matching.count == 1,
               matching[0].rawText == nil,
               matching[0].source == .extraction,
               let rawText = nonEmpty(rawText) {
                var filled = matching[0]
                filled.rawText = rawText
                if filled.source == .extraction, filled.confidence == nil {
                    filled.confidence = extraction.confidence
                }
                return CaptureEvidence.deduplicated([filled])
            }
            return matching
        }
        guard let rawText = nonEmpty(rawText) else { return [] }
        return [CaptureEvidence(
            source: .extraction,
            field: field,
            captureSource: extraction.source,
            rawText: rawText,
            confidence: extraction.confidence
        )]
    }

    private func hintEvidence(
        _ field: EntryField,
        hint: String?,
        extraction: CaptureExtraction
    ) -> [CaptureEvidence] {
        guard let hint else { return [] }
        return extractionEvidence(for: field, extraction: extraction, rawText: hint)
    }

    private func userInputRequested(
        for field: EntryField,
        extraction: CaptureExtraction
    ) -> Bool {
        extraction.evidence.contains { $0.field == field && $0.source == .userInput }
    }

    private func resolvedSource(
        default defaultSource: FieldSource,
        field: EntryField,
        extraction: CaptureExtraction,
        evidence: [CaptureEvidence]
    ) -> FieldSource {
        let carriesUserInput = userInputRequested(for: field, extraction: extraction)
            || evidence.contains { ($0.field == field || $0.field == nil) && $0.source == .userInput }
        guard carriesUserInput else { return defaultSource }
        switch defaultSource {
        case .extraction, .uniqueMatch, .missing, .derived:
            return .userInput
        case .userInput, .defaultConfiguration, .history, .systemDefault:
            return defaultSource
        }
    }

    private func supportingEvidence(
        field: EntryField,
        hint: String?,
        fallbackRawText: String? = nil,
        source: FieldSource,
        extraction: CaptureExtraction
    ) -> [CaptureEvidence] {
        let fromHint = hintEvidence(field, hint: hint, extraction: extraction)
        if !fromHint.isEmpty {
            return fromHint
        }
        let rawText = nonEmpty(fallbackRawText)
        return [CaptureEvidence(
            source: source,
            field: field,
            captureSource: rawText == nil ? nil : extraction.source,
            rawText: rawText,
            confidence: rawText == nil ? nil : extraction.confidence
        )]
    }

    private func defaultCategoryID(
        for type: TxType,
        preferences: CapturePreferences
    ) -> String? {
        switch type {
        case .expense: return preferences.defaultExpenseCategoryId
        case .income: return preferences.defaultIncomeCategoryId
        case .transfer: return preferences.defaultTransferCategoryId
        }
    }

    private func appendDerivedWarnings(
        draft: TransactionDraft,
        now: Date,
        warnings: inout [EntryWarning]
    ) {
        if normalized(draft.merchant) == nil {
            warnings.append(EntryWarning(
                code: .missingMerchant,
                field: .merchant,
                message: "未识别到商户名，可补充后再提交。"
            ))
        }
        if normalized(draft.note) == nil {
            warnings.append(EntryWarning(
                code: .missingNote,
                field: .note,
                message: "未填写备注。"
            ))
        }
        if draft.date?.precision == .day {
            warnings.append(EntryWarning(
                code: .dateHasNoTime,
                field: .date,
                message: "交易时间仅精确到日期。"
            ))
        }
        if let confidence = draft.extractionConfidence,
           (!confidence.isFinite || confidence < configuration.minimumExtractionConfidence) {
            warnings.append(EntryWarning(
                code: .lowExtractionConfidence,
                field: nil,
                message: "识别置信度较低，请核对字段。"
            ))
        }
        if draft.categoryId != nil,
           draft.provenance(for: .category).source == .defaultConfiguration {
            warnings.append(EntryWarning(
                code: .usedDefaultCategory,
                field: .category,
                message: "分类使用了默认配置。"
            ))
        }
        if draft.accountId != nil,
           draft.provenance(for: .account).source == .defaultConfiguration {
            warnings.append(EntryWarning(
                code: .usedDefaultAccount,
                field: .account,
                message: "账户使用了默认配置。"
            ))
        }
        for field in [EntryField.category, .account, .toAccount] {
            if draft.provenance(for: field).source == .history {
                warnings.append(EntryWarning(
                    code: .usedHistory,
                    field: field,
                    message: "该字段来自高一致历史。"
                ))
            }
        }
    }

    private func deduplicatedWarnings(_ warnings: [EntryWarning]) -> [EntryWarning] {
        var keys = Set<String>()
        var result: [EntryWarning] = []
        for warning in warnings {
            let key = "\(warning.code.rawValue)|\(warning.field?.rawValue ?? "")"
            if keys.insert(key).inserted {
                result.append(warning)
            }
        }
        return result
    }

    private func accountHintWarning(field: EntryField, usedDefault: Bool) -> EntryWarning {
        EntryWarning(
            code: .unresolvedAccountHint,
            field: field,
            message: usedDefault
                ? "未匹配到提取的账户，已使用默认账户。"
                : "没有找到提取的账户。"
        )
    }

    private func cleanTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for tag in tags {
            guard let value = nonEmpty(tag), seen.insert(value).inserted else { continue }
            result.append(value)
        }
        return result
    }

    private func normalizeCurrency(_ raw: String?) -> String? {
        guard let raw = nonEmpty(raw) else { return nil }
        let value = raw.uppercased()
        switch value {
        case "RMB", "¥", "￥": return "CNY"
        case "美元", "美金", "$": return "USD"
        case "日元": return "JPY"
        case "欧元", "€": return "EUR"
        case "英镑", "£": return "GBP"
        case "港币", "港元": return "HKD"
        case "韩元": return "KRW"
        case "泰铢": return "THB"
        default: return value
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func normalized(_ value: String?) -> String? {
        guard let value = nonEmpty(value) else { return nil }
        return value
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

    private func categoryCandidate(_ category: Category) -> LedgerCandidate {
        LedgerCandidate(kind: .category, id: category.id, name: category.name, type: category.type)
    }

    private func accountCandidate(_ account: Account) -> LedgerCandidate {
        LedgerCandidate(kind: .account, id: account.id, name: account.name)
    }

    private func bookCandidate(_ book: Book) -> LedgerCandidate {
        LedgerCandidate(kind: .book, id: book.id, name: book.name)
    }

    private func typeCandidate(_ type: TxType) -> LedgerCandidate {
        LedgerCandidate(kind: .transactionType, id: type.rawValue, name: type.displayName, type: type)
    }

    private func categoryCandidateByID(_ categories: [Category]) -> [String: LedgerCandidate] {
        var result: [String: LedgerCandidate] = [:]
        for category in categories where result[category.id] == nil {
            result[category.id] = categoryCandidate(category)
        }
        return result
    }

    private func accountCandidateByID(_ accounts: [Account]) -> [String: LedgerCandidate] {
        var result: [String: LedgerCandidate] = [:]
        for account in accounts where result[account.id] == nil {
            result[account.id] = accountCandidate(account)
        }
        return result
    }
}
