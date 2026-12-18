import Foundation

enum EntryValidationErrorCode: String, Codable, CaseIterable, Sendable {
    case amountMissing
    case amountInvalid
    case amountMustBePositive
    case amountOutOfRange
    case amountSignConflictsWithType
    case dateMissing
    case dateInvalid
    case dateOutOfRange
    case dateInFuture
    case typeMissing
    case typeAmbiguous
    case typeConflict
    case bookMissing
    case bookNotFound
    case bookAmbiguous
    case categoryMissing
    case categoryNotFound
    case categoryAmbiguous
    case categoryTypeMismatch
    case accountMissing
    case accountNotFound
    case accountAmbiguous
    case toAccountMissing
    case toAccountNotFound
    case toAccountAmbiguous
    case sameTransferAccount
    case unexpectedDestinationAccount
    case currencyMismatch
    case transferCurrencyMismatch
}

struct EntryValidationError: Equatable, Hashable, Codable, Sendable {
    var code: EntryValidationErrorCode
    var field: EntryField?
    var message: String
    var candidates: [LedgerCandidate]

    init(
        code: EntryValidationErrorCode,
        field: EntryField?,
        message: String,
        candidates: [LedgerCandidate] = []
    ) {
        self.code = code
        self.field = field
        self.message = message
        self.candidates = candidates
    }
}

struct EntryValidationResult: Equatable, Sendable {
    var errors: [EntryValidationError]
    var warnings: [EntryWarning]

    var isValid: Bool {
        errors.isEmpty
    }

    var errorCodes: [EntryValidationErrorCode] {
        errors.map(\.code)
    }

    var ambiguousFields: [EntryField] {
        var seen = Set<EntryField>()
        var result: [EntryField] = []
        for error in errors {
            let field: EntryField?
            switch error.code {
            case .typeAmbiguous, .typeConflict:
                field = .type
            case .bookAmbiguous:
                field = .book
            case .categoryAmbiguous:
                field = .category
            case .accountAmbiguous:
                field = .account
            case .toAccountAmbiguous:
                field = .toAccount
            default:
                field = nil
            }
            if let field, seen.insert(field).inserted {
                result.append(field)
            }
        }
        return result
    }
}

struct EntryValidator: Sendable {
    let maximumAmountCents: Int
    let minimumExtractionConfidence: Double

    init(
        maximumAmountCents: Int = 10_000_000_000,
        minimumExtractionConfidence: Double = 0.5
    ) {
        self.maximumAmountCents = maximumAmountCents
        self.minimumExtractionConfidence = minimumExtractionConfidence
    }

    func validate(
        _ draft: TransactionDraft,
        catalog: LedgerCatalog,
        now: Date
    ) -> EntryValidationResult {
        var errors: [EntryValidationError] = []
        var errorKeys = Set<String>()

        func appendError(
            _ code: EntryValidationErrorCode,
            field: EntryField?,
            message: String,
            candidates: [LedgerCandidate] = []
        ) {
            let key = "\(code.rawValue)|\(field?.rawValue ?? "")"
            guard errorKeys.insert(key).inserted else { return }
            errors.append(EntryValidationError(
                code: code,
                field: field,
                message: message,
                candidates: candidates
            ))
        }

        if let amountCents = draft.amountCents {
            if amountCents <= 0 {
                appendError(
                    .amountMustBePositive,
                    field: .amount,
                    message: "金额必须大于 0。"
                )
            } else if amountCents > maximumAmountCents {
                appendError(
                    .amountOutOfRange,
                    field: .amount,
                    message: "金额超出允许范围。"
                )
            }
        } else {
            let provenance = draft.provenance(for: .amount)
            let code: EntryValidationErrorCode
            if let failureCode = provenance.failureCode {
                code = failureCode
            } else if provenance.status == .invalid {
                code = .amountInvalid
            } else {
                code = .amountMissing
            }
            appendError(
                code,
                field: .amount,
                message: amountErrorMessage(code),
                candidates: provenance.candidates
            )
        }

        if let date = draft.date {
            validateDate(date, now: now) { code in
                appendError(code, field: .date, message: dateErrorMessage(code))
            }
        } else {
            let provenance = draft.provenance(for: .date)
            let code: EntryValidationErrorCode
            if let failureCode = provenance.failureCode {
                code = failureCode
            } else if provenance.status == .invalid {
                code = .dateInvalid
            } else {
                code = .dateMissing
            }
            appendError(
                code,
                field: .date,
                message: dateErrorMessage(code),
                candidates: provenance.candidates
            )
        }

        let resolvedType: TxType?
        if let type = draft.type {
            resolvedType = type
        } else {
            resolvedType = nil
            let provenance = draft.provenance(for: .type)
            let code: EntryValidationErrorCode
            if let failureCode = provenance.failureCode,
               failureCode == .typeMissing || failureCode == .typeAmbiguous || failureCode == .typeConflict {
                code = failureCode
            } else if provenance.status == .ambiguous {
                code = .typeAmbiguous
            } else {
                code = .typeMissing
            }
            appendError(
                code,
                field: .type,
                message: typeErrorMessage(code),
                candidates: provenance.candidates
            )
        }

        if let bookId = draft.bookId, !bookId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let matches = catalog.books.filter { $0.id == bookId }
            if matches.isEmpty {
                appendError(
                    .bookNotFound,
                    field: .book,
                    message: "账本“\(bookId)”不存在。"
                )
            } else if matches.count > 1 {
                appendError(
                    .bookAmbiguous,
                    field: .book,
                    message: "账本“\(bookId)”对应多个结果。",
                    candidates: matches.map(bookCandidate)
                )
            }
        } else {
            let provenance = draft.provenance(for: .book)
            if provenance.status == .ambiguous {
                appendError(
                    .bookAmbiguous,
                    field: .book,
                    message: "账本存在歧义，请明确选择。",
                    candidates: provenance.candidates
                )
            } else {
                let code = provenance.failureCode ?? .bookMissing
                appendError(
                    code,
                    field: .book,
                    message: code == .bookMissing ? "请选择账本。" : "账本无效。",
                    candidates: provenance.candidates
                )
            }
        }

        let resolvedCategory: Category?
        if let categoryId = draft.categoryId,
           !categoryId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let matches = catalog.categories.filter { $0.id == categoryId }
            if matches.isEmpty {
                resolvedCategory = nil
                appendError(
                    .categoryNotFound,
                    field: .category,
                    message: "分类“\(categoryId)”不存在。"
                )
            } else if matches.count > 1 {
                resolvedCategory = nil
                appendError(
                    .categoryAmbiguous,
                    field: .category,
                    message: "分类“\(categoryId)”对应多个结果。",
                    candidates: matches.map(categoryCandidate)
                )
            } else if let type = resolvedType, matches[0].type != type {
                resolvedCategory = nil
                appendError(
                    .categoryTypeMismatch,
                    field: .category,
                    message: "分类“\(matches[0].name)”不适用于\(type.displayName)。"
                )
            } else {
                resolvedCategory = matches[0]
            }
        } else {
            resolvedCategory = nil
            let provenance = draft.provenance(for: .category)
            if provenance.status == .ambiguous {
                appendError(
                    .categoryAmbiguous,
                    field: .category,
                    message: "分类存在歧义，请选择其中一个。",
                    candidates: provenance.candidates
                )
            } else {
                let code: EntryValidationErrorCode
                if let failureCode = provenance.failureCode {
                    code = failureCode
                } else if provenance.status == .invalid {
                    code = .categoryNotFound
                } else {
                    code = .categoryMissing
                }
                appendError(
                    code,
                    field: .category,
                    message: categoryErrorMessage(code),
                    candidates: provenance.candidates
                )
            }
        }

        let resolvedAccount: Account?
        if let accountId = draft.accountId,
           !accountId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let matches = catalog.accounts.filter { $0.id == accountId }
            if matches.isEmpty {
                resolvedAccount = nil
                appendError(
                    .accountNotFound,
                    field: .account,
                    message: "账户“\(accountId)”不存在。"
                )
            } else if matches.count > 1 {
                resolvedAccount = nil
                appendError(
                    .accountAmbiguous,
                    field: .account,
                    message: "账户“\(accountId)”对应多个结果。",
                    candidates: matches.map(accountCandidate)
                )
            } else {
                resolvedAccount = matches[0]
            }
        } else {
            resolvedAccount = nil
            let provenance = draft.provenance(for: .account)
            if provenance.status == .ambiguous {
                appendError(
                    .accountAmbiguous,
                    field: .account,
                    message: "账户存在歧义，请选择其中一个。",
                    candidates: provenance.candidates
                )
            } else {
                let code: EntryValidationErrorCode
                if let failureCode = provenance.failureCode {
                    code = failureCode
                } else if provenance.status == .invalid {
                    code = .accountNotFound
                } else {
                    code = .accountMissing
                }
                appendError(
                    code,
                    field: .account,
                    message: accountErrorMessage(code),
                    candidates: provenance.candidates
                )
            }
        }

        var resolvedDestination: Account?
        if resolvedType == .transfer {
            if let toAccountId = draft.toAccountId,
               !toAccountId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let matches = catalog.accounts.filter { $0.id == toAccountId }
                if matches.isEmpty {
                    appendError(
                        .toAccountNotFound,
                        field: .toAccount,
                        message: "转入账户“\(toAccountId)”不存在。"
                    )
                } else if matches.count > 1 {
                    appendError(
                        .toAccountAmbiguous,
                        field: .toAccount,
                        message: "转入账户“\(toAccountId)”对应多个结果。",
                        candidates: matches.map(accountCandidate)
                    )
                } else {
                    resolvedDestination = matches[0]
                }
            } else {
                let provenance = draft.provenance(for: .toAccount)
                if provenance.status == .ambiguous {
                    appendError(
                        .toAccountAmbiguous,
                        field: .toAccount,
                        message: "转入账户存在歧义，请选择其中一个。",
                        candidates: provenance.candidates
                    )
                } else {
                    let code: EntryValidationErrorCode
                    if let failureCode = provenance.failureCode,
                       failureCode == .toAccountNotFound || failureCode == .toAccountAmbiguous {
                        code = failureCode
                    } else if provenance.status == .invalid {
                        code = .toAccountNotFound
                    } else {
                        code = .toAccountMissing
                    }
                    appendError(
                        code,
                        field: .toAccount,
                        message: destinationErrorMessage(code),
                        candidates: provenance.candidates
                    )
                }
            }

            if let accountId = draft.accountId,
               let toAccountId = draft.toAccountId,
               !accountId.isEmpty,
               accountId == toAccountId {
                appendError(
                    .sameTransferAccount,
                    field: .transfer,
                    message: "转出账户与转入账户不能相同。"
                )
            }
        } else if let toAccountId = draft.toAccountId,
                  !toAccountId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || draft.provenance(for: .toAccount).requestedValue
                        .map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) == true {
            appendError(
                .unexpectedDestinationAccount,
                field: .toAccount,
                message: "非转账交易不能设置转入账户。"
            )
        }

        let normalizedDraftCurrency = normalizedCurrency(draft.currency)
        if let normalizedDraftCurrency,
           let resolvedAccount,
           normalizedCurrency(resolvedAccount.currency) != normalizedDraftCurrency {
            appendError(
                .currencyMismatch,
                field: .currency,
                message: "交易币种与账户币种不一致。"
            )
        }

        if resolvedType == .transfer,
           let resolvedAccount,
           let resolvedDestination,
           normalizedCurrency(resolvedAccount.currency) != normalizedCurrency(resolvedDestination.currency) {
            appendError(
                .transferCurrencyMismatch,
                field: .transfer,
                message: "转出账户与转入账户币种不一致。"
            )
        }

        let warnings = mergedWarnings(
            draft: draft,
            dateWasResolved: draft.date != nil,
            category: resolvedCategory,
            account: resolvedAccount
        )
        return EntryValidationResult(errors: errors, warnings: warnings)
    }

    private func validateDate(
        _ date: EntryDate,
        now: Date,
        report: (EntryValidationErrorCode) -> Void
    ) {
        guard date.value.timeIntervalSinceReferenceDate.isFinite,
              let timeZone = TimeZone(identifier: date.timeZoneIdentifier) else {
            report(.dateInvalid)
            return
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let year = calendar.component(.year, from: date.value)
        guard year >= 1900, year <= 2100 else {
            report(.dateOutOfRange)
            return
        }
        let today = calendar.startOfDay(for: now)
        let entryDay = calendar.startOfDay(for: date.value)
        if entryDay > today {
            report(.dateInFuture)
        }
    }

    private func mergedWarnings(
        draft: TransactionDraft,
        dateWasResolved: Bool,
        category: Category?,
        account: Account?
    ) -> [EntryWarning] {
        var warnings: [EntryWarning] = []
        var keys = Set<String>()

        func append(_ warning: EntryWarning) {
            let key = "\(warning.code.rawValue)|\(warning.field?.rawValue ?? "")"
            guard keys.insert(key).inserted else { return }
            warnings.append(warning)
        }

        for warning in draft.warnings {
            append(warning)
        }

        if normalizedText(draft.merchant) == nil {
            append(EntryWarning(
                code: .missingMerchant,
                field: .merchant,
                message: "未识别到商户名，可补充后再提交。"
            ))
        }
        if normalizedText(draft.note) == nil {
            append(EntryWarning(
                code: .missingNote,
                field: .note,
                message: "未填写备注。"
            ))
        }
        if dateWasResolved, draft.provenance(for: .date).source == .systemDefault {
            append(EntryWarning(
                code: .dateDefaulted,
                field: .date,
                message: "未识别到交易时间，已使用当前时间。"
            ))
        }
        if dateWasResolved, draft.date?.precision == .day {
            append(EntryWarning(
                code: .dateHasNoTime,
                field: .date,
                message: "交易时间仅精确到日期。"
            ))
        }
        if let confidence = draft.extractionConfidence,
           (!confidence.isFinite || confidence < minimumExtractionConfidence) {
            append(EntryWarning(
                code: .lowExtractionConfidence,
                field: nil,
                message: "识别置信度较低，请核对字段。"
            ))
        }
        if draft.type != nil, draft.provenance(for: .type).source == .derived {
            append(EntryWarning(
                code: .typeInferred,
                field: .type,
                message: "交易类型由识别内容推断。"
            ))
        }
        if category != nil,
           draft.provenance(for: .category).source == .defaultConfiguration {
            append(EntryWarning(
                code: .usedDefaultCategory,
                field: .category,
                message: "分类使用了默认配置。"
            ))
        }
        if account != nil,
           draft.provenance(for: .account).source == .defaultConfiguration {
            append(EntryWarning(
                code: .usedDefaultAccount,
                field: .account,
                message: "账户使用了默认配置。"
            ))
        }
        for field in [EntryField.category, .account, .toAccount] {
            if draft.provenance(for: field).source == .history {
                append(EntryWarning(
                    code: .usedHistory,
                    field: field,
                    message: "该字段来自高一致历史。"
                ))
            }
        }
        return warnings
    }

    private func normalizedText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private func normalizedCurrency(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return nil }
        switch trimmed {
        case "RMB", "¥", "￥", "CNY": return "CNY"
        case "美元", "美金", "$", "USD": return "USD"
        case "日元", "JPY": return "JPY"
        case "欧元", "€", "EUR": return "EUR"
        case "英镑", "£", "GBP": return "GBP"
        case "港币", "港元", "HKD": return "HKD"
        case "韩元", "KRW": return "KRW"
        case "泰铢", "THB": return "THB"
        default: return trimmed
        }
    }

    private func amountErrorMessage(_ code: EntryValidationErrorCode) -> String {
        switch code {
        case .amountMissing: return "请填写金额。"
        case .amountInvalid: return "金额格式无效，请填写最多两位小数的数字。"
        case .amountOutOfRange: return "金额超出允许范围。"
        case .amountSignConflictsWithType: return "金额正负方向与交易类型冲突。"
        case .amountMustBePositive: return "金额必须大于 0。"
        default: return "金额无效。"
        }
    }

    private func dateErrorMessage(_ code: EntryValidationErrorCode) -> String {
        switch code {
        case .dateMissing: return "请填写交易时间。"
        case .dateInvalid: return "交易时间格式无效。"
        case .dateOutOfRange: return "交易时间超出支持范围。"
        case .dateInFuture: return "交易时间不能晚于今天。"
        default: return "交易时间无效。"
        }
    }

    private func typeErrorMessage(_ code: EntryValidationErrorCode) -> String {
        switch code {
        case .typeMissing: return "请明确交易类型。"
        case .typeAmbiguous: return "交易类型存在歧义，请明确选择。"
        case .typeConflict: return "金额、分类或账户提示指向不同交易类型。"
        default: return "交易类型无效。"
        }
    }

    private func categoryErrorMessage(_ code: EntryValidationErrorCode) -> String {
        switch code {
        case .categoryMissing: return "请选择分类。"
        case .categoryNotFound: return "没有找到对应分类。"
        case .categoryAmbiguous: return "分类存在歧义，请选择其中一个。"
        case .categoryTypeMismatch: return "分类与交易类型不匹配。"
        default: return "分类无效。"
        }
    }

    private func accountErrorMessage(_ code: EntryValidationErrorCode) -> String {
        switch code {
        case .accountMissing: return "请选择账户。"
        case .accountNotFound: return "没有找到对应账户。"
        case .accountAmbiguous: return "账户存在歧义，请选择其中一个。"
        default: return "账户无效。"
        }
    }

    private func destinationErrorMessage(_ code: EntryValidationErrorCode) -> String {
        switch code {
        case .toAccountMissing: return "转账需要选择转入账户。"
        case .toAccountNotFound: return "没有找到对应转入账户。"
        case .toAccountAmbiguous: return "转入账户存在歧义，请选择其中一个。"
        default: return "转入账户无效。"
        }
    }

    private func bookCandidate(_ book: Book) -> LedgerCandidate {
        LedgerCandidate(kind: .book, id: book.id, name: book.name)
    }

    private func categoryCandidate(_ category: Category) -> LedgerCandidate {
        LedgerCandidate(kind: .category, id: category.id, name: category.name, type: category.type)
    }

    private func accountCandidate(_ account: Account) -> LedgerCandidate {
        LedgerCandidate(kind: .account, id: account.id, name: account.name)
    }
}
