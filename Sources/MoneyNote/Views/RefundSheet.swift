import SwiftUI

// MARK: - 新增退款/返现弹窗（对应截图「新增退款/返现」）
// 退款/返现金额 / 退款/返现账户 / 退款/返现时间 / 备注
struct RefundSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    let tx: Transaction
    let onSave: (Transaction) -> Void

    @State private var amountText = ""
    @State private var accountId = ""
    @State private var time = Date()
    @State private var noteText = ""
    @State private var didLoad = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .accessibilityLabel("退款返现金额")
                    } label: {
                        Text("退款/返现金额").foregroundStyle(.secondary)
                    }
                    Picker(selection: $accountId) {
                        Text("请选择").tag("")
                        ForEach(store.accounts) { acc in
                            Label(acc.name, systemImage: acc.icon).tag(acc.id)
                        }
                    } label: {
                        Text("退款/返现账户").foregroundStyle(.secondary)
                    }
                    .pickerStyle(.menu)
                    .tint(.primary)
                    DatePicker(
                        selection: $time,
                        displayedComponents: .date
                    ) {
                        Text("退款/返现日期").foregroundStyle(.secondary)
                    }
                    .datePickerStyle(.compact)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    DatePicker(
                        selection: $time,
                        displayedComponents: .hourAndMinute
                    ) {
                        Text("退款/返现时间").foregroundStyle(.secondary)
                    }
                    .datePickerStyle(.compact)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    LabeledContent {
                        TextField("请输入退款/返现备注", text: $noteText)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("退款返现备注")
                    } label: {
                        Text("备注").foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("退款币种与原支付币种一致，不可切换。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("新增退款/返现")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") { save() }
                        .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            amountText = tx.refundCents > 0 ? Money.format(tx.refundCents) : ""
            accountId = tx.refundAccountId ?? ""
            time = AppDate.parseDay(tx.refundTime ?? "") ?? AppDate.parseDay(tx.date) ?? Date()
            noteText = tx.refundNote ?? ""
        }
    }

    private func save() {
        var t = tx
        let cleaned = amountText.replacingOccurrences(of: ",", with: "")
        t.refundCents = max(Int(((Double(cleaned.trimmingCharacters(in: .whitespaces)) ?? 0) * 100).rounded()), 0)
        t.refundAccountId = accountId.isEmpty ? nil : accountId
        t.refundTime = AppDate.minuteString(time)
        t.refundNote = noteText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : noteText
        onSave(t)
        dismiss()
    }
}
