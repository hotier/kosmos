import SwiftUI

// MARK: - 资产管理
/// 账户资产总览：顶部净资产卡 + 账户列表，可编辑账户信息。
struct AssetsView: View {
    @Environment(Store.self) private var store
    @State private var editingAccount: Account?

    var body: some View {
        Group {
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
                            editingAccount = item.account
                        } label: {
                            accountRow(account: item.account, balance: item.balance)
                        }
                        .buttonStyle(.plain)
                        .contentShape(Rectangle())
                        .accessibilityLabel("\(item.account.name)，余额 \(Money.grouped(item.balance))")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("资产管理")
            .navigationBarTitleDisplayMode(.large)
            .sheet(item: $editingAccount) { account in
                AccountEditSheet(account: account) { updated in
                    store.updateAccount(updated)
                }
            }
        }
    }

    // MARK: 净资产卡
    private var netWorthCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("净资产")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("¥" + Money.grouped(store.netWorth))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
                Text(account.currency)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Text("¥" + Money.grouped(balance))
                .font(.body)
                .monospacedDigit()
                .foregroundStyle(balance < 0 ? Theme.expense : .primary)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .frame(minHeight: 44)
        .padding(.vertical, 2)
    }
}

// MARK: - 账户编辑弹层
/// 编辑账户名称 / 初始余额 / 币种 / 汇率。
private struct AccountEditSheet: View {
    let account: Account
    let onSave: (Account) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var balanceText: String
    @State private var currency: String
    @State private var rateText: String

    init(account: Account, onSave: @escaping (Account) -> Void) {
        self.account = account
        self.onSave = onSave
        _name = State(initialValue: account.name)
        _balanceText = State(initialValue: String(format: "%.2f", Double(account.initialBalanceCents) / 100))
        _currency = State(initialValue: account.currency)
        _rateText = State(initialValue: String(format: "%.4g", account.exchangeRate))
    }

    private var rateValue: Double { Double(rateText.trimmingCharacters(in: .whitespaces)) ?? account.exchangeRate }
    private var canSave: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("账户名称", text: $name)
                    TextField("币种（如 CNY / USD）", text: $currency)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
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
                    Text("账户最终余额 = 初始余额 + 关联交易累计")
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
                    Text("1 单位本币折算为多少 CNY，默认 1")
                }
            }
            .navigationTitle("编辑账户")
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
        var updated = account
        updated.name = name.trimmingCharacters(in: .whitespaces)
        updated.currency = currency.trimmingCharacters(in: .whitespaces).uppercased()
        if let yuan = Double(balanceText.trimmingCharacters(in: .whitespaces)) {
            updated.initialBalanceCents = Int((yuan * 100).rounded())
        }
        updated.exchangeRate = rateValue > 0 ? rateValue : 1.0
        onSave(updated)
        dismiss()
    }
}
