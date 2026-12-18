import SwiftUI

// MARK: - 转账账户匹配规则
/// 与 EntryValidator 的币种规范化语义保持一致，供转账账户选择与截图账单卡片共用。
enum TransferAccountRules {
    static func normalizedCurrency(_ value: String?) -> String? {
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

    static func account(matching hint: String?, in accounts: [Account]) -> Account? {
        guard let hint else { return nil }
        let trimmed = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if case .resolved(let account) = LedgerEntityResolver.resolveAccount(trimmed, accounts: accounts) {
            return account
        }
        return nil
    }

    static func candidates(
        from accounts: [Account],
        excluding otherAccountID: String?,
        matchingCurrencyOf otherAccount: Account?
    ) -> [Account] {
        accounts.filter { account in
            if let otherAccountID, account.id == otherAccountID { return false }
            guard let otherAccount else { return true }
            return normalizedCurrency(account.currency) == normalizedCurrency(otherAccount.currency)
        }
    }

    static func currencyLabel(_ value: String?) -> String {
        normalizedCurrency(value) ?? "未设置币种"
    }
}

// MARK: - 付款账户选择弹窗
struct AccountPickerSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    enum Purpose {
        case primary
        case transferSource
        case transferDestination
    }

    let tx: Transaction
    let purpose: Purpose
    let onSave: (Transaction) -> Void

    init(
        tx: Transaction,
        purpose: Purpose = .primary,
        onSave: @escaping (Transaction) -> Void
    ) {
        self.tx = tx
        self.purpose = purpose
        self.onSave = onSave
    }

    private var title: String {
        switch purpose {
        case .primary:
            switch tx.type {
            case .expense: return "付款账户"
            case .income: return "收款账户"
            case .transfer: return "转出账户"
            }
        case .transferSource: return "转出账户"
        case .transferDestination: return "转入账户"
        }
    }

    private var selectedAccountID: String? {
        switch purpose {
        case .transferDestination:
            return tx.toAccountId
        case .primary, .transferSource:
            return tx.accountId
        }
    }

    private var isTransferContext: Bool {
        switch purpose {
        case .primary:
            return tx.type == .transfer
        case .transferSource, .transferDestination:
            return true
        }
    }

    private var isDestinationContext: Bool {
        if case .transferDestination = purpose { return true }
        return false
    }

    private var otherAccountID: String? {
        guard isTransferContext else { return nil }
        return isDestinationContext ? tx.accountId : tx.toAccountId
    }

    private var otherAccount: Account? {
        store.account(otherAccountID)
    }

    private var availableAccounts: [Account] {
        guard isTransferContext else { return store.accounts }
        return TransferAccountRules.candidates(
            from: store.accounts,
            excluding: otherAccountID,
            matchingCurrencyOf: otherAccount
        )
    }

    private var emptyStateTitle: String {
        guard isTransferContext else { return "暂无可用账户" }
        return isDestinationContext ? "没有可选的转入账户" : "没有可选的转出账户"
    }

    private var emptyStateDescription: String {
        guard isTransferContext else {
            return "请先在资产页创建账户后再选择。"
        }
        guard let otherAccount else {
            return "请先在资产页创建账户后再选择。"
        }
        let currency = TransferAccountRules.currencyLabel(otherAccount.currency)
        if isDestinationContext {
            return "仅可选择与转出账户「\(otherAccount.name)」同币种（\(currency)）的其他账户。请先在资产页新增同币种账户。"
        }
        return "仅可选择与转入账户「\(otherAccount.name)」同币种（\(currency)）的其他账户。请先在资产页新增同币种账户。"
    }

    private var filterFooter: String {
        isDestinationContext
            ? "仅显示与转出账户同币种、且不是同一账户的候选。"
            : "仅显示与转入账户同币种、且不是同一账户的候选。"
    }

    private func accountSubtitle(_ account: Account) -> String {
        let sign = account.initialBalanceCents < 0 ? "-" : ""
        let currency = TransferAccountRules.currencyLabel(account.currency)
        return "\(currency) · 初始余额 \(sign)\(Money.grouped(account.initialBalanceCents))"
    }

    var body: some View {
        NavigationStack {
            List {
                if availableAccounts.isEmpty {
                    Section {
                        ContentUnavailableView(
                            emptyStateTitle,
                            systemImage: "banknote",
                            description: Text(emptyStateDescription)
                        )
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        ForEach(availableAccounts) { acc in
                            Button {
                                var t = tx
                                switch purpose {
                                case .primary, .transferSource:
                                    t.accountId = acc.id
                                case .transferDestination:
                                    t.toAccountId = acc.id
                                }
                                onSave(t)
                                dismiss()
                            } label: {
                                HStack(spacing: Theme.Spacing.s) {
                                    Image(systemName: acc.icon)
                                        .foregroundStyle(Theme.accent)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(acc.name)
                                        Text(accountSubtitle(acc))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if acc.id == selectedAccountID {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Theme.accent)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .foregroundStyle(.primary)
                        }
                    } footer: {
                        if isTransferContext {
                            Text(filterFooter)
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - 所属账本选择弹窗
struct BookPickerSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    let tx: Transaction
    let onSave: (Transaction) -> Void

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.books) { book in
                    Button {
                        var t = tx
                        t.bookId = book.id
                        onSave(t)
                        dismiss()
                    } label: {
                        HStack {
                            Label(book.name, systemImage: book.icon)
                            Spacer()
                            if book.id == tx.bookId {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
            .navigationTitle("所属账本")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
