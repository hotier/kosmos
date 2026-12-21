import SwiftUI

// MARK: - 资产管理
/// 账户资产总览：顶部净资产卡 + 账户列表，可新建并编辑账户信息。
struct AssetsView: View {
    @Environment(Store.self) private var store
    @State private var editorMode: AccountEditorMode?

    var body: some View {
        Group {
            if store.accounts.isEmpty {
                ContentUnavailableView {
                    Label("暂无账户", systemImage: "creditcard")
                } description: {
                    Text("新建账户后，即可记录余额与收支。")
                } actions: {
                    Button("新建账户") {
                        editorMode = .create
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .frame(minHeight: 44)
                }
            } else {
                List {
                    Section {
                        netWorthCard
                            .listRowInsets(EdgeInsets(top: Theme.Spacing.s, leading: Theme.Spacing.m, bottom: Theme.Spacing.s, trailing: Theme.Spacing.m))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    Section("账户") {
                        ForEach(store.accountAssets, id: \.account.id) { item in
                            Button {
                                editorMode = .edit(item.account)
                            } label: {
                                accountRow(account: item.account, balance: item.balance)
                            }
                            .buttonStyle(.plain)
                            .contentShape(Rectangle())
                            .accessibilityLabel("\(item.account.name)，余额 \(Money.currency(item.balance))")
                            .accessibilityHint("轻点编辑账户")
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("资产管理")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editorMode = .create
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("新建账户")
            }
        }
        .sheet(item: $editorMode) { mode in
            AccountEditSheet(mode: mode) { updated in
                switch mode {
                case .create:
                    store.addAccount(updated)
                case .edit(_):
                    store.updateAccount(updated)
                }
            }
        }
    }

    // MARK: 净资产卡
    private var netWorthCard: some View {
        ContentCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("净资产")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(Money.currency(store.netWorth))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(store.netWorth < 0 ? Theme.expense : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityLabel("净资产 \(Money.currency(store.netWorth))")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func accountSubtitle(_ account: Account) -> String {
        let code = account.currency.uppercased()
        if code == "CNY" {
            return "CNY"
        }
        return "\(code) · 按汇率折算为 CNY"
    }

    // MARK: 账户行
    private func accountRow(account: Account, balance: Int) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: account.icon)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 32, height: 32)
                .background(Theme.accent.opacity(0.12), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(account.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(accountSubtitle(account))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer(minLength: 12)

            Text(Money.currency(balance))
                .font(.body)
                .monospacedDigit()
                .foregroundStyle(balance < 0 ? Theme.expense : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2)
    }
}

private enum AccountEditorMode: Identifiable {
    case create
    case edit(Account)

    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let account): return account.id
        }
    }
}

// MARK: - 账户编辑弹层
/// 新建或编辑账户名称 / 初始余额 / 币种 / 汇率。
private struct AccountEditSheet: View {
    let account: Account
    let isNew: Bool
    let onSave: (Account) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var balanceText: String
    @State private var currency: String
    @State private var rateText: String

    init(mode: AccountEditorMode, onSave: @escaping (Account) -> Void) {
        let account: Account
        let isNew: Bool
        switch mode {
        case .create:
            isNew = true
            account = Account(
                id: "acc_\(UUID().uuidString.prefix(8))",
                name: "",
                icon: "banknote",
                initialBalanceCents: 0,
                currency: "CNY",
                exchangeRate: 1
            )
        case .edit(let existing):
            isNew = false
            account = existing
        }
        self.account = account
        self.isNew = isNew
        self.onSave = onSave
        _name = State(initialValue: account.name)
        _balanceText = State(initialValue: (Double(account.initialBalanceCents) / 100).formatted(.number.precision(.fractionLength(2))))
        _currency = State(initialValue: account.currency)
        _rateText = State(initialValue: account.exchangeRate.formatted(.number.precision(.significantDigits(4))))
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedCurrency: String {
        currency.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var normalizedBalanceText: String {
        Self.normalizedNumber(balanceText)
    }

    private var normalizedRateText: String {
        Self.normalizedNumber(rateText)
    }

    private var balanceCents: Int? {
        guard !normalizedBalanceText.isEmpty else { return 0 }
        guard let yuan = Double(normalizedBalanceText), yuan.isFinite else { return nil }
        let cents = (yuan * 100).rounded()
        guard cents.isFinite, cents >= Double(Int.min), cents < Double(Int.max) else { return nil }
        return Int(cents)
    }

    private var rateValue: Double? {
        guard !normalizedRateText.isEmpty,
              let value = Double(normalizedRateText),
              value.isFinite,
              value > 0 else { return nil }
        return value
    }

    private var basicInfoError: String? {
        if trimmedName.isEmpty && trimmedCurrency.isEmpty {
            return "请填写账户名称和币种。"
        }
        if trimmedName.isEmpty {
            return "请填写账户名称。"
        }
        if trimmedCurrency.isEmpty {
            return "请填写币种（如 CNY / USD）。"
        }
        return nil
    }

    private var balanceError: String? {
        guard !normalizedBalanceText.isEmpty else { return nil }
        return balanceCents == nil ? "请输入有效的初始余额数字，例如 0 或 -120.50。" : nil
    }

    private var rateError: String? {
        rateValue == nil ? "请输入大于 0 的有效汇率。" : nil
    }

    private var canSave: Bool {
        basicInfoError == nil && balanceCents != nil && rateValue != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("账户名称", text: $name)
                    TextField("币种（如 CNY / USD）", text: $currency)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                } header: {
                    Text("基本信息")
                } footer: {
                    if let basicInfoError {
                        Text(basicInfoError)
                            .foregroundStyle(Theme.danger)
                    }
                }

                Section {
                    HStack {
                        Text("¥")
                            .foregroundStyle(.secondary)
                        TextField("初始余额", text: $balanceText)
                            .keyboardType(.decimalPad)
                            .monospacedDigit()
                    }
                } header: {
                    Text("初始余额")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("账户最终余额 = 初始余额 + 关联交易累计；可填写负数。")
                        if let balanceError {
                            Text(balanceError)
                                .foregroundStyle(Theme.danger)
                        }
                    }
                }

                Section {
                    HStack {
                        TextField("汇率", text: $rateText)
                            .keyboardType(.decimalPad)
                            .monospacedDigit()
                        Text("→ CNY")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("汇率")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("1 单位本币折算为多少 CNY，默认 1。")
                        if let rateError {
                            Text(rateError)
                                .foregroundStyle(Theme.danger)
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "新建账户" : "编辑账户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minHeight: 44)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!canSave)
                        .frame(minHeight: 44)
                }
            }
        }
    }

    private func save() {
        guard basicInfoError == nil, let balanceCents, let rateValue else { return }
        var updated = account
        updated.name = trimmedName
        updated.currency = trimmedCurrency.uppercased()
        updated.initialBalanceCents = balanceCents
        updated.exchangeRate = rateValue
        onSave(updated)
        dismiss()
    }

    private static func normalizedNumber(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
    }
}
