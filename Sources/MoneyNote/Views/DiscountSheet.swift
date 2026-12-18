import SwiftUI

// MARK: - 优惠详情弹窗（对应截图「优惠详情」）
// 优惠金额 / 优惠类型 / 优惠时间 / 备注
struct DiscountSheet: View {
    @Environment(\.dismiss) private var dismiss

    let tx: Transaction
    let onSave: (Transaction) -> Void

    @State private var amountText = ""
    @State private var typeText = ""
    @State private var time = Date()
    @State private var noteText = ""
    @State private var didLoad = false

    private static let typeOptions = ["满减", "优惠券", "折扣", "红包", "其他"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .accessibilityLabel("优惠金额")
                    } label: {
                        Text("优惠金额").foregroundStyle(.secondary)
                    }
                    Picker(selection: $typeText) {
                        Text("未选择").tag("")
                        ForEach(Self.typeOptions, id: \.self) { t in
                            Text(t).tag(t)
                        }
                    } label: {
                        Text("优惠类型").foregroundStyle(.secondary)
                    }
                    .pickerStyle(.menu)
                    .tint(.primary)
                    DatePicker(
                        selection: $time,
                        displayedComponents: .date
                    ) {
                        Text("优惠日期").foregroundStyle(.secondary)
                    }
                    .datePickerStyle(.compact)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    DatePicker(
                        selection: $time,
                        displayedComponents: .hourAndMinute
                    ) {
                        Text("优惠时间").foregroundStyle(.secondary)
                    }
                    .datePickerStyle(.compact)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    LabeledContent {
                        TextField("请输入优惠备注", text: $noteText)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("优惠备注")
                    } label: {
                        Text("备注").foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("优惠详情")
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
            amountText = tx.discountCents > 0 ? Money.format(tx.discountCents) : ""
            typeText = tx.discountType ?? ""
            time = AppDate.parseDay(tx.discountTime ?? "") ?? AppDate.parseDay(tx.date) ?? Date()
            noteText = tx.discountNote ?? ""
        }
    }

    private func save() {
        var t = tx
        let cleaned = amountText.replacingOccurrences(of: ",", with: "")
        t.discountCents = max(Int(((Double(cleaned.trimmingCharacters(in: .whitespaces)) ?? 0) * 100).rounded()), 0)
        t.discountType = typeText.isEmpty ? nil : typeText
        t.discountTime = AppDate.minuteString(time)
        t.discountNote = noteText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : noteText
        onSave(t)
        dismiss()
    }
}
