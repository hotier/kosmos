import Foundation

enum CaptureSource: String, Codable, CaseIterable, Sendable {
    case text
    case vision
}

enum EntryField: String, Codable, CaseIterable, Hashable, Sendable {
    case amount
    case type
    case date
    case book
    case category
    case account
    case toAccount
    case transfer
    case merchant
    case productName
    case note
    case tags
    case currency
}

enum FieldSource: String, Codable, CaseIterable, Sendable {
    case userInput
    case extraction
    case uniqueMatch
    case defaultConfiguration
    case history
    case systemDefault
    case derived
    case missing
}

enum FieldStatus: String, Codable, CaseIterable, Sendable {
    case resolved
    case missing
    case ambiguous
    case invalid
}

enum CaptureLocator: Equatable, Hashable, Codable, Sendable {
    case textLine(Int)
    case normalizedRegion(x: Double, y: Double, width: Double, height: Double)
}

struct CaptureEvidence: Equatable, Hashable, Codable, Sendable {
    var source: FieldSource
    var field: EntryField?
    var captureSource: CaptureSource?
    var rawText: String?
    var locator: CaptureLocator?
    var confidence: Double?

    init(
        source: FieldSource,
        field: EntryField? = nil,
        captureSource: CaptureSource? = nil,
        rawText: String? = nil,
        locator: CaptureLocator? = nil,
        confidence: Double? = nil
    ) {
        self.source = source
        self.field = field
        self.captureSource = captureSource
        self.rawText = rawText
        self.locator = locator
        self.confidence = confidence
    }
}

extension CaptureEvidence {
    static func deduplicated(_ items: [CaptureEvidence]) -> [CaptureEvidence] {
        struct BaseKey: Hashable {
            let source: FieldSource
            let field: EntryField?
            let rawText: String?
            let locator: CaptureLocator?
        }

        var result: [CaptureEvidence] = []
        var indicesByBaseKey: [BaseKey: [Int]] = [:]
        for item in items {
            var normalized = item
            if let rawText = normalized.rawText {
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                normalized.rawText = trimmed.isEmpty ? nil : trimmed
            }
            if let confidence = normalized.confidence, !confidence.isFinite {
                normalized.confidence = nil
            }
            let key = BaseKey(
                source: normalized.source,
                field: normalized.field,
                rawText: normalized.rawText,
                locator: normalized.locator
            )
            let matchingIndex = indicesByBaseKey[key, default: []].first { index in
                let existingCapture = result[index].captureSource
                let incomingCapture = normalized.captureSource
                return existingCapture == nil
                    || incomingCapture == nil
                    || existingCapture == incomingCapture
            }
            if let matchingIndex {
                if result[matchingIndex].captureSource == nil {
                    result[matchingIndex].captureSource = normalized.captureSource
                }
                if let candidate = normalized.confidence {
                    if let current = result[matchingIndex].confidence {
                        result[matchingIndex].confidence = max(current, candidate)
                    } else {
                        result[matchingIndex].confidence = candidate
                    }
                }
                continue
            }
            indicesByBaseKey[key, default: []].append(result.count)
            result.append(normalized)
        }
        return result
    }

    static func forField(_ field: EntryField, in evidence: [CaptureEvidence]) -> [CaptureEvidence] {
        let exact = deduplicated(evidence.filter { $0.field == field })
        if !exact.isEmpty {
            return exact
        }
        return deduplicated(evidence.filter { $0.field == nil })
    }
}

struct LedgerCandidate: Equatable, Hashable, Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case category
        case account
        case book
        case transactionType
    }

    var kind: Kind
    var id: String
    var name: String
    var type: TxType?

    init(kind: Kind, id: String, name: String, type: TxType? = nil) {
        self.kind = kind
        self.id = id
        self.name = name
        self.type = type
    }
}

struct EntryWarning: Equatable, Hashable, Codable, Sendable {
    enum Code: String, Codable, CaseIterable, Sendable {
        case missingMerchant
        case missingNote
        case dateDefaulted
        case dateHasNoTime
        case lowExtractionConfidence
        case typeInferred
        case usedDefaultCategory
        case usedDefaultAccount
        case usedHistory
        case unresolvedCategoryHint
        case unresolvedAccountHint
        case unresolvedBookHint
        case ignoredInvalidDefaultPreference
        case ignoredInvalidHistoryPreference
    }

    var code: Code
    var field: EntryField?
    var message: String

    init(code: Code, field: EntryField? = nil, message: String) {
        self.code = code
        self.field = field
        self.message = message
    }
}

struct FieldProvenance: Equatable, Hashable, Codable, Sendable {
    var source: FieldSource
    var status: FieldStatus
    var requestedValue: String?
    var evidence: [CaptureEvidence]
    var candidates: [LedgerCandidate]
    var failureCode: EntryValidationErrorCode?

    init(
        source: FieldSource,
        status: FieldStatus,
        requestedValue: String? = nil,
        evidence: [CaptureEvidence] = [],
        candidates: [LedgerCandidate] = [],
        failureCode: EntryValidationErrorCode? = nil
    ) {
        self.source = source
        self.status = status
        self.requestedValue = requestedValue
        self.evidence = evidence
        self.candidates = candidates
        self.failureCode = failureCode
    }
}

struct SavedMerchantPreference: Equatable, Hashable, Codable, Sendable {
    var merchant: String
    var type: TxType?
    var categoryId: String?
    var accountId: String?
    var toAccountId: String?
    var confidence: Double

    init(
        merchant: String,
        type: TxType? = nil,
        categoryId: String? = nil,
        accountId: String? = nil,
        toAccountId: String? = nil,
        confidence: Double = 1
    ) {
        self.merchant = merchant
        self.type = type
        self.categoryId = categoryId
        self.accountId = accountId
        self.toAccountId = toAccountId
        self.confidence = confidence
    }
}

struct CapturePreferences: Equatable, Hashable, Codable, Sendable {
    var defaultBookId: String?
    var defaultExpenseCategoryId: String?
    var defaultIncomeCategoryId: String?
    var defaultTransferCategoryId: String?
    var defaultAccountId: String?
    var defaultFromAccountId: String?
    var defaultToAccountId: String?
    var savedMerchantPreferences: [SavedMerchantPreference]

    init(
        defaultBookId: String? = nil,
        defaultExpenseCategoryId: String? = nil,
        defaultIncomeCategoryId: String? = nil,
        defaultTransferCategoryId: String? = nil,
        defaultAccountId: String? = nil,
        defaultFromAccountId: String? = nil,
        defaultToAccountId: String? = nil,
        savedMerchantPreferences: [SavedMerchantPreference] = []
    ) {
        self.defaultBookId = defaultBookId
        self.defaultExpenseCategoryId = defaultExpenseCategoryId
        self.defaultIncomeCategoryId = defaultIncomeCategoryId
        self.defaultTransferCategoryId = defaultTransferCategoryId
        self.defaultAccountId = defaultAccountId
        self.defaultFromAccountId = defaultFromAccountId
        self.defaultToAccountId = defaultToAccountId
        self.savedMerchantPreferences = savedMerchantPreferences
    }
}

struct LedgerCatalog: Equatable, Hashable, Codable, Sendable {
    var books: [Book]
    var categories: [Category]
    var accounts: [Account]
    var transactions: [Transaction]
    var currentBookId: String?
    var preferences: CapturePreferences

    init(
        books: [Book] = Book.defaults,
        categories: [Category] = Category.defaults,
        accounts: [Account] = Account.defaults,
        transactions: [Transaction] = [],
        currentBookId: String? = Book.defaults.first?.id,
        preferences: CapturePreferences = CapturePreferences()
    ) {
        self.books = books
        self.categories = categories
        self.accounts = accounts
        self.transactions = transactions
        self.currentBookId = currentBookId
        self.preferences = preferences
    }

    static let defaults = LedgerCatalog()
}

struct CaptureExtraction: Equatable, Hashable, Codable, Sendable {
    var source: CaptureSource
    var amountYuanText: String?
    var type: TxType?
    var dateText: String?
    var merchant: String?
    var productName: String?
    var note: String?
    var categoryHint: String?
    var accountHint: String?
    var fromAccountHint: String?
    var toAccountHint: String?
    var bookHint: String?
    var tags: [String]
    var currency: String?
    var confidence: Double?
    var evidence: [CaptureEvidence]
    var location: String?

    init(
        source: CaptureSource,
        amountYuanText: String? = nil,
        type: TxType? = nil,
        dateText: String? = nil,
        merchant: String? = nil,
        productName: String? = nil,
        note: String? = nil,
        categoryHint: String? = nil,
        accountHint: String? = nil,
        fromAccountHint: String? = nil,
        toAccountHint: String? = nil,
        bookHint: String? = nil,
        tags: [String] = [],
        currency: String? = nil,
        confidence: Double? = nil,
        evidence: [CaptureEvidence] = [],
        location: String? = nil
    ) {
        self.source = source
        self.amountYuanText = amountYuanText
        self.type = type
        self.dateText = dateText
        self.merchant = merchant
        self.productName = productName
        self.note = note
        self.categoryHint = categoryHint
        self.accountHint = accountHint
        self.fromAccountHint = fromAccountHint
        self.toAccountHint = toAccountHint
        self.bookHint = bookHint
        self.tags = tags
        self.currency = currency
        self.confidence = confidence
        self.evidence = evidence
        self.location = location
    }
}

extension CaptureExtraction {
    init(
        bill: BillInfo,
        source: CaptureSource,
        bookHint: String? = nil,
        evidence: [CaptureEvidence] = []
    ) {
        let amountText: String?
        if let amount = bill.amount, amount.isFinite {
            amountText = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), amount)
        } else {
            amountText = nil
        }
        let normalizedEvidence = Self.normalizedEvidence(
            bill: bill,
            source: source,
            bookHint: bookHint,
            explicitEvidence: evidence
        )
        self.init(
            source: source,
            amountYuanText: amountText,
            type: bill.type,
            dateText: bill.time,
            merchant: bill.merchant,
            productName: bill.productName,
            note: bill.note,
            categoryHint: bill.category,
            accountHint: bill.account,
            fromAccountHint: bill.fromAccount,
            toAccountHint: bill.toAccount,
            bookHint: bookHint,
            tags: bill.tags,
            currency: bill.currency,
            confidence: bill.confidence,
            evidence: normalizedEvidence,
            location: nil
        )
    }

    private static func normalizedEvidence(
        bill: BillInfo,
        source: CaptureSource,
        bookHint: String?,
        explicitEvidence: [CaptureEvidence]
    ) -> [CaptureEvidence] {
        let confidence = normalizedConfidence(bill.confidence)
        var result: [CaptureEvidence] = []
        for var item in bill.evidence + explicitEvidence {
            if let field = item.field, bill.editedFields.contains(field) {
                continue
            }
            if item.source == .extraction {
                item.captureSource = item.captureSource ?? source
                item.confidence = item.confidence.flatMap(normalizedConfidence) ?? confidence
            }
            result.append(item)
        }

        for field in EntryField.allCases {
            if bill.editedFields.contains(field) {
                result.removeAll { $0.field == field }
                result.append(CaptureEvidence(
                    source: .userInput,
                    field: field,
                    rawText: rawValue(for: field, bill: bill, bookHint: bookHint)
                ))
                continue
            }
            guard !result.contains(where: { $0.field == field }),
                  let rawText = rawValue(for: field, bill: bill, bookHint: bookHint) else {
                continue
            }
            result.append(CaptureEvidence(
                source: .extraction,
                field: field,
                captureSource: source,
                rawText: rawText,
                confidence: confidence
            ))
        }
        return CaptureEvidence.deduplicated(result)
    }

    private static func rawValue(
        for field: EntryField,
        bill: BillInfo,
        bookHint: String?
    ) -> String? {
        let value: String?
        switch field {
        case .amount:
            if let amount = bill.amount, amount.isFinite {
                value = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), amount)
            } else {
                value = nil
            }
        case .type:
            value = bill.type.rawValue
        case .date:
            value = bill.time
        case .book:
            value = bookHint
        case .category:
            value = bill.category
        case .account:
            value = bill.fromAccount ?? bill.account
        case .toAccount:
            value = bill.toAccount
        case .transfer:
            value = nil
        case .merchant:
            value = bill.merchant
        case .productName:
            value = bill.productName
        case .note:
            value = bill.note
        case .tags:
            var seen = Set<String>()
            let cleaned = bill.tags.compactMap { tag -> String? in
                let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
                return trimmed
            }
            value = cleaned.isEmpty ? nil : cleaned.joined(separator: ",")
        case .currency:
            value = bill.currency
        }
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedConfidence(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }
}

struct ExplicitEntryInput: Equatable, Hashable, Codable, Sendable {
    var amountCents: Int?
    var type: TxType?
    var date: EntryDate?
    var dateText: String?
    var bookId: String?
    var categoryId: String?
    var accountId: String?
    var toAccountId: String?
    var merchant: String?
    var productName: String?
    var note: String?
    var tags: [String]?
    var currency: String?
    var location: String? = nil
}

struct TransactionDraft: Equatable, Hashable, Codable, Sendable {
    var amountCents: Int?
    var type: TxType?
    var date: EntryDate?
    var bookId: String?
    var categoryId: String?
    var accountId: String?
    var toAccountId: String?
    var merchant: String?
    var productName: String?
    var note: String?
    var tags: [String]
    var currency: String?
    var location: String?
    var captureSource: CaptureSource?
    var extractionConfidence: Double?
    var fieldProvenance: [EntryField: FieldProvenance]
    var evidence: [CaptureEvidence]
    var warnings: [EntryWarning]

    init(
        amountCents: Int? = nil,
        type: TxType? = nil,
        date: EntryDate? = nil,
        bookId: String? = nil,
        categoryId: String? = nil,
        accountId: String? = nil,
        toAccountId: String? = nil,
        merchant: String? = nil,
        productName: String? = nil,
        note: String? = nil,
        tags: [String] = [],
        currency: String? = nil,
        location: String? = nil,
        captureSource: CaptureSource? = nil,
        extractionConfidence: Double? = nil,
        fieldProvenance: [EntryField: FieldProvenance] = [:],
        evidence: [CaptureEvidence] = [],
        warnings: [EntryWarning] = []
    ) {
        self.amountCents = amountCents
        self.type = type
        self.date = date
        self.bookId = bookId
        self.categoryId = categoryId
        self.accountId = accountId
        self.toAccountId = toAccountId
        self.merchant = merchant
        self.productName = productName
        self.note = note
        self.tags = tags
        self.currency = currency
        self.location = location
        self.captureSource = captureSource
        self.extractionConfidence = extractionConfidence
        self.fieldProvenance = fieldProvenance
        self.evidence = evidence
        self.warnings = warnings
    }

    func provenance(for field: EntryField) -> FieldProvenance {
        fieldProvenance[field] ?? FieldProvenance(source: .missing, status: .missing)
    }
}

