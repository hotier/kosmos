import Foundation

/// 图片识别结果归一化：一张图片最终只输出一笔订单；模型返回多笔时按最终金额合并。
enum ImageBillNormalizer {
    private struct AmountMerge {
        let amount: Double?
        let type: TxType
        let signedCents: Int64?
        let typesDiffer: Bool
        let failure: AmountMergeFailure?
    }

    private enum AmountMergeFailure {
        case currencyConflict([String])
        case missing(Int)
        case incompatibleTransfer
        case overflow

        var rawText: String {
            switch self {
            case .currencyConflict(let currencies):
                let names = currencies.joined(separator: "、")
                return "图片包含多种币种（\(names)），未自动合并金额，请补充统一币种的最终金额。"
            case .missing(let count):
                return "有 \(count) 笔未识别到有效金额，未自动合并最终金额。"
            case .incompatibleTransfer:
                return "转账与其他交易类型混合，未自动合并最终金额，请补充最终金额。"
            case .overflow:
                return "合并后的金额超出支持范围，请手动填写最终金额。"
            }
        }
    }

    static func normalize(_ bills: [BillInfo]) -> [BillInfo] {
        guard bills.count > 1 else { return bills }
        let count = bills.count

        let rawCurrencies = bills.map { normalizedCurrency($0.currency) }
        let currencies = uniqueNonEmpty(rawCurrencies)
        let hasMissingCurrency = rawCurrencies.contains { $0 == nil }
        let currencyConflict: [String]?
        if currencies.count > 1 || (hasMissingCurrency && !currencies.isEmpty) {
            currencyConflict = uniqueNonEmpty(rawCurrencies.map { $0 ?? "未注明" })
        } else {
            currencyConflict = nil
        }
        let resolvedCurrency = currencyConflict == nil ? currencies.first : nil
        let amountMerge = mergeAmounts(for: bills, currencyConflict: currencyConflict)

        let merchants = uniqueNonEmpty(bills.map(\.merchant))
        let products = uniqueNonEmpty(bills.map(\.productName))
        let categories = uniqueNonEmpty(bills.map(\.category))
        let accounts = uniqueNonEmpty(bills.map(\.account))
        let fromAccounts = uniqueNonEmpty(bills.map(\.fromAccount))
        let toAccounts = uniqueNonEmpty(bills.map(\.toAccount))
        let notes = uniqueNonEmpty(bills.map(\.note))
        let summaries = uniqueNonEmpty(bills.map {
            nonEmpty($0.note) ?? nonEmpty($0.productName) ?? nonEmpty($0.merchant)
        })
        let time = bills.compactMap { nonEmpty($0.time) }.first
        let mergedTags = mergeTags(bills)
        let confidence = mergedConfidence(bills)
        let editedFields = bills.reduce(into: Set<EntryField>()) {
            $0.formUnion($1.editedFields)
        }

        let merchant: String?
        if merchants.count == 1 {
            merchant = merchants[0]
        } else if merchants.count > 1 {
            merchant = "多商户合并（\(count)笔）"
        } else {
            merchant = nil
        }
        let note: String
        let noteIsSynthesized: Bool
        if summaries.isEmpty {
            note = "图片内 \(count) 笔合并"
            noteIsSynthesized = true
        } else {
            note = summaries.joined(separator: "；")
            noteIsSynthesized = notes.count != 1 || summaries.count != 1
        }

        var merged = BillInfo(
            amount: amountMerge.amount,
            time: time,
            merchant: merchant,
            productName: singleValue(products),
            note: note,
            category: singleValue(categories),
            type: amountMerge.type,
            account: singleValue(accounts),
            fromAccount: singleValue(fromAccounts),
            toAccount: singleValue(toAccounts),
            tags: mergedTags,
            currency: resolvedCurrency,
            confidence: confidence,
            evidence: [],
            editedFields: editedFields
        )

        let retainedEvidence = bills.flatMap(\.evidence).filter { item in
            guard let field = item.field else { return true }
            switch field {
            case .amount:
                return amountMerge.signedCents == nil
            case .type, .transfer:
                return !amountMerge.typesDiffer
            case .date:
                return time != nil
            case .category:
                return merged.category != nil
            case .account:
                return merged.account != nil || merged.fromAccount != nil
            case .toAccount:
                return merged.toAccount != nil
            case .merchant:
                return merchants.count == 1
            case .productName:
                return merged.productName != nil
            case .note:
                return !noteIsSynthesized
            case .tags:
                return !merged.tags.isEmpty
            case .currency:
                return currencyConflict == nil
            case .book:
                return true
            }
        }

        var derivedEvidence: [CaptureEvidence] = []
        if let signedCents = amountMerge.signedCents {
            derivedEvidence.append(CaptureEvidence(
                source: .derived,
                field: .amount,
                captureSource: .vision,
                rawText: mergedAmountText(
                    bills: bills,
                    signedCents: signedCents,
                    sameType: !amountMerge.typesDiffer
                ),
                confidence: confidence
            ))
        }
        if amountMerge.typesDiffer {
            let originalTypes = orderedUniqueTypes(in: bills)
                .map(\.displayName)
                .joined(separator: " + ")
            derivedEvidence.append(CaptureEvidence(
                source: .derived,
                field: .type,
                captureSource: .vision,
                rawText: "\(originalTypes)合并为\(amountMerge.type.displayName)",
                confidence: confidence
            ))
        }
        if merchants.count > 1 {
            derivedEvidence.append(CaptureEvidence(
                source: .derived,
                field: .merchant,
                captureSource: .vision,
                rawText: merchants.joined(separator: "、"),
                confidence: confidence
            ))
        }
        if noteIsSynthesized {
            derivedEvidence.append(CaptureEvidence(
                source: .derived,
                field: .note,
                captureSource: .vision,
                rawText: note,
                confidence: confidence
            ))
        }
        if let failure = amountMerge.failure {
            derivedEvidence.append(CaptureEvidence(
                source: .derived,
                captureSource: .vision,
                rawText: failure.rawText,
                confidence: confidence
            ))
        }

        merged.evidence = CaptureEvidence.deduplicated(derivedEvidence + retainedEvidence)
        return [merged]
    }

    private static func mergeAmounts(
        for bills: [BillInfo],
        currencyConflict: [String]?
    ) -> AmountMerge {
        let typesDiffer = bills.contains { $0.type != bills[0].type }
        let sameType = bills[0].type
        let dominant = typesDiffer ? dominantType(in: bills) : sameType
        let missingCount = bills.filter {
            guard let amount = $0.amount, amount.isFinite else { return true }
            guard let cents = magnitudeCents(amount) else { return false }
            return cents == 0
        }.count

        if let currencyConflict {
            return AmountMerge(
                amount: nil,
                type: dominant,
                signedCents: nil,
                typesDiffer: typesDiffer,
                failure: .currencyConflict(currencyConflict)
            )
        }
        if missingCount > 0 {
            return AmountMerge(
                amount: nil,
                type: dominant,
                signedCents: nil,
                typesDiffer: typesDiffer,
                failure: .missing(missingCount)
            )
        }
        if typesDiffer, bills.contains(where: { $0.type == .transfer }) {
            return AmountMerge(
                amount: nil,
                type: dominant,
                signedCents: nil,
                typesDiffer: typesDiffer,
                failure: .incompatibleTransfer
            )
        }

        let cents = bills.compactMap { $0.amount.flatMap(magnitudeCents) }
        guard cents.count == bills.count else {
            return AmountMerge(
                amount: nil,
                type: dominant,
                signedCents: nil,
                typesDiffer: typesDiffer,
                failure: .overflow
            )
        }

        let result: (type: TxType, signedCents: Int64)?
        if !typesDiffer {
            guard let total = safeSum(cents) else {
                return AmountMerge(
                    amount: nil,
                    type: dominant,
                    signedCents: nil,
                    typesDiffer: typesDiffer,
                    failure: .overflow
                )
            }
            let signed = sameType == .expense ? -total : total
            result = (sameType, signed)
        } else if bills.allSatisfy({ $0.type == .expense || $0.type == .income }) {
            let expenseCents = bills.enumerated().compactMap {
                $0.element.type == .expense ? cents[$0.offset] : nil
            }
            let incomeCents = bills.enumerated().compactMap {
                $0.element.type == .income ? cents[$0.offset] : nil
            }
            guard let expenseTotal = safeSum(expenseCents),
                  let incomeTotal = safeSum(incomeCents) else {
                return AmountMerge(
                    amount: nil,
                    type: dominant,
                    signedCents: nil,
                    typesDiffer: typesDiffer,
                    failure: .overflow
                )
            }
            let (net, overflow) = incomeTotal.subtractingReportingOverflow(expenseTotal)
            guard !overflow else {
                return AmountMerge(
                    amount: nil,
                    type: dominant,
                    signedCents: nil,
                    typesDiffer: typesDiffer,
                    failure: .overflow
                )
            }
            result = (net > 0 ? .income : .expense, net)
        } else {
            guard let total = safeSum(cents) else {
                return AmountMerge(
                    amount: nil,
                    type: dominant,
                    signedCents: nil,
                    typesDiffer: typesDiffer,
                    failure: .overflow
                )
            }
            let signed = dominant == .expense ? -total : total
            result = (dominant, signed)
        }

        guard let result else {
            return AmountMerge(
                amount: nil,
                type: dominant,
                signedCents: nil,
                typesDiffer: typesDiffer,
                failure: .overflow
            )
        }
        return AmountMerge(
            amount: Double(result.signedCents) / 100,
            type: result.type,
            signedCents: result.signedCents,
            typesDiffer: typesDiffer,
            failure: nil
        )
    }

    private static func dominantType(in bills: [BillInfo]) -> TxType {
        let types = orderedUniqueTypes(in: bills)
        var bestType = types[0]
        var bestMagnitude = 0.0
        for type in types {
            let magnitude = bills
                .filter { $0.type == type }
                .compactMap(\.amount)
                .filter(\.isFinite)
                .reduce(0.0) { $0 + abs($1) }
            if magnitude > bestMagnitude {
                bestMagnitude = magnitude
                bestType = type
            }
        }
        return bestType
    }

    private static func orderedUniqueTypes(in bills: [BillInfo]) -> [TxType] {
        var types: [TxType] = []
        for bill in bills where !types.contains(bill.type) {
            types.append(bill.type)
        }
        return types
    }

    private static func magnitudeCents(_ amount: Double) -> Int64? {
        let scaled = (abs(amount) * 100).rounded()
        guard amount.isFinite, scaled.isFinite, scaled >= 0, scaled < Double(Int64.max) else {
            return nil
        }
        return Int64(scaled)
    }

    private static func safeSum(_ values: [Int64]) -> Int64? {
        var total: Int64 = 0
        for value in values {
            let (next, overflow) = total.addingReportingOverflow(value)
            guard !overflow else { return nil }
            total = next
        }
        return total
    }

    private static func mergedAmountText(
        bills: [BillInfo],
        signedCents: Int64,
        sameType: Bool
    ) -> String {
        let parts = bills.compactMap { bill -> String? in
            guard let amount = bill.amount, amount.isFinite else { return nil }
            let signedAmount = sameType
                ? abs(amount)
                : (bill.type == .expense ? -abs(amount) : abs(amount))
            return formatAmount(signedAmount)
        }
        let total = formatAmount(Double(signedCents) / 100)
        return "合并\(bills.count)笔最终金额：\(parts.joined(separator: " + ")) = \(total)"
    }

    private static func formatAmount(_ amount: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), amount)
    }

    private static func mergedConfidence(_ bills: [BillInfo]) -> Double {
        let values = bills
            .map(\.confidence)
            .filter(\.isFinite)
            .map { min(max($0, 0), 1) }
        return values.min() ?? 0.8
    }

    private static func mergeTags(_ bills: [BillInfo]) -> [String] {
        var result: [String] = []
        for bill in bills {
            for tag in bill.tags {
                guard let cleaned = nonEmpty(tag), !result.contains(cleaned) else { continue }
                result.append(cleaned)
            }
        }
        return result
    }

    private static func uniqueNonEmpty(_ values: [String?]) -> [String] {
        var result: [String] = []
        for value in values {
            guard let value = nonEmpty(value), !result.contains(value) else { continue }
            result.append(value)
        }
        return result
    }

    private static func singleValue(_ values: [String]) -> String? {
        values.count == 1 ? values[0] : nil
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedCurrency(_ value: String?) -> String? {
        guard let value = nonEmpty(value)?.uppercased() else { return nil }
        switch value {
        case "RMB", "人民币", "人民币元":
            return "CNY"
        default:
            return value
        }
    }
}
