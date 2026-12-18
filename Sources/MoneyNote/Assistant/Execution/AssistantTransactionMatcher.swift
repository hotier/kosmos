import Foundation

/// 已由上层解析完成的日期窗口。匹配器只接受确定的 yyyy-MM-dd 边界。
struct AssistantDateWindow: Equatable, Sendable {
    let start: String
    let end: String

    init(start: String, end: String) {
        self.start = start
        self.end = end
    }
}

enum AssistantTransactionMatch: Equatable, Sendable {
    case none
    case single(Transaction)
    case ambiguous([Transaction])

    var transaction: Transaction? {
        guard case .single(let transaction) = self else { return nil }
        return transaction
    }

    var candidates: [Transaction] {
        switch self {
        case .none: return []
        case .single(let transaction): return [transaction]
        case .ambiguous(let transactions): return transactions
        }
    }
}

/// 按当前账本和显式目标查找交易。所有条件取交集，0 笔返回 none，多笔返回完整歧义集合。
enum AssistantTransactionMatcher {
    /// 简化入口：调用方传入的 transactions 已限定为当前账本，且不启用分类名搜索。
    static func match(_ target: AssistantTargetDTO,
                      transactions: [Transaction]) -> AssistantTransactionMatch {
        matchInPool(target: target, transactions: transactions, categories: [], dateWindow: nil)
    }

    static func match(_ target: AssistantTargetDTO,
                      transactions: [Transaction],
                      categories: [Category],
                      dateWindow: AssistantDateWindow? = nil) -> AssistantTransactionMatch {
        matchInPool(target: target, transactions: transactions,
                    categories: categories, dateWindow: dateWindow)
    }

    static func match(target: AssistantTargetDTO?, in model: LedgerReadModel,
                      dateWindow: AssistantDateWindow? = nil) -> AssistantTransactionMatch {
        match(target: target,
              transactions: model.transactions,
              currentBookId: model.currentBookId,
              categories: model.categories,
              dateWindow: dateWindow)
    }

    static func match(target: AssistantTargetDTO?,
                      transactions: [Transaction],
                      currentBookId: String,
                      categories: [Category],
                      dateWindow: AssistantDateWindow? = nil) -> AssistantTransactionMatch {
        let currentBook = transactions.filter { $0.bookId == currentBookId }
        return matchInPool(target: target, transactions: currentBook,
                           categories: categories, dateWindow: dateWindow)
    }

    private static func matchInPool(
        target: AssistantTargetDTO?,
        transactions: [Transaction],
        categories: [Category],
        dateWindow: AssistantDateWindow?
    ) -> AssistantTransactionMatch {
        if let rawID = target?.id?.trimmingCharacters(in: .whitespacesAndNewlines), !rawID.isEmpty {
            let byID = transactions.filter { $0.id == rawID }
            return outcome(from: byID)
        }

        let dateConstraint = resolvedDateConstraint(targetDate: target?.date, dateWindow: dateWindow)
        if case .invalid = dateConstraint { return .none }

        var hasConstraint = dateConstraint != .unbounded
        var candidates = transactions

        if let rawAmount = target?.amount {
            guard let cents = LedgerEntityResolver.cents(fromYuan: rawAmount) else { return .none }
            hasConstraint = true
            let expected = abs(cents)
            candidates = candidates.filter { abs($0.amountCents) == expected }
        }

        if let rawMerchant = nonEmpty(target?.merchant) {
            hasConstraint = true
            let needle = normalizedText(rawMerchant)
            candidates = candidates.filter { transaction in
                let fields = [transaction.merchant, transaction.productName ?? "", transaction.note ?? ""]
                return fields.contains { normalizedText($0).contains(needle) }
            }
        }

        if let rawQuery = nonEmpty(target?.query) {
            hasConstraint = true
            let needle = normalizedText(rawQuery)
            candidates = candidates.filter {
                matchesQuery($0, needle: needle, categories: categories)
            }
        }

        switch dateConstraint {
        case .unbounded:
            break
        case .invalid:
            return .none
        case .day(let day):
            candidates = candidates.filter { AppDate.dayPart($0.date) == day }
        case .month(let month):
            candidates = candidates.filter { String(AppDate.dayPart($0.date).prefix(7)) == month }
        case .range(let start, let end):
            candidates = candidates.filter {
                let day = AppDate.dayPart($0.date)
                return day >= start && day <= end
            }
        }

        guard hasConstraint else { return .none }
        return outcome(from: candidates)
    }

    private enum DateConstraint: Equatable {
        case unbounded
        case invalid
        case day(String)
        case month(String)
        case range(String, String)
    }

    private static func resolvedDateConstraint(
        targetDate: String?, dateWindow: AssistantDateWindow?
    ) -> DateConstraint {
        if let dateWindow {
            guard validDay(dateWindow.start), validDay(dateWindow.end),
                  dateWindow.start <= dateWindow.end else {
                return .invalid
            }
            return .range(dateWindow.start, dateWindow.end)
        }
        guard let raw = nonEmpty(targetDate) else { return .unbounded }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if validDay(value) {
            return .day(value)
        }
        if value.count == 7, AppDate.parseMonth(value) != nil {
            return .month(value)
        }
        return .invalid
    }

    private static func validDay(_ value: String) -> Bool {
        value.count == 10 && AppDate.parseDay(value) != nil
    }

    private static func matchesQuery(_ transaction: Transaction,
                                     needle: String,
                                     categories: [Category]) -> Bool {
        var haystacks = [
            transaction.merchant,
            transaction.productName ?? "",
            transaction.note ?? "",
            Money.display(abs(transaction.amountCents)),
            Money.format(abs(transaction.amountCents)),
        ]
        haystacks.append(contentsOf: transaction.tags)
        if let category = categories.first(where: { $0.id == transaction.categoryId }) {
            haystacks.append(category.name)
        }
        return haystacks.contains { normalizedText($0).contains(needle) }
    }

    private static func outcome(from transactions: [Transaction]) -> AssistantTransactionMatch {
        let sorted = transactions.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id < rhs.id
        }
        switch sorted.count {
        case 0: return .none
        case 1: return .single(sorted[0])
        default: return .ambiguous(sorted)
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedText(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "zh_CN"))
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .lowercased()
    }
}
