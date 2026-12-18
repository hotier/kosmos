import SwiftUI

// MARK: - 金额详情弹窗（对应截图「金额详情」）
// 原价（计算值）= 实付 + 优惠 + 退款
// 修改退款：原价保持不变；修改实付金额、优惠：原价会自动更新。
struct AmountDetailSheet: View {
    @Environment(\.dismiss) private var dismiss

    let tx: Transaction
    let onSave: (Transaction) -> Void

    @State private var actualText = ""
    @State private var discountText = ""
    @State private var refundText = ""
    @State private var didLoad = false

    private var actualCents: Int { cents(actualText) }
    private var discountCents: Int { cents(discountText) }
    private var refundCents: Int { cents(refundText) }
    /// 原价 = 实付 + 优惠 + 退款
    private var originalCents: Int { actualCents + discountCents + refundCents }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        Text("¥\(Money.grouped(originalCents))").foregroundStyle(.secondary).monospacedDigit()
                    } label: {
                        Text("原价").foregroundStyle(.secondary)
                    }
                    LabeledContent {
                        TextField("0.00", text: $discountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .accessibilityLabel("优惠金额")
                    } label: {
                        Text("优惠").foregroundStyle(.secondary)
                    }
                    LabeledContent {
                        TextField("0.00", text: $refundText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .accessibilityLabel("退款返现金额")
                    } label: {
                        Text("退款/返现").foregroundStyle(.secondary)
                    }
                    LabeledContent {
                        TextField("0.00", text: $actualText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel("实付金额")
                    } label: {
                        Text("实付金额").foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("修改退款时原价保持不变；修改实付金额或优惠时，原价会自动更新。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("金额详情")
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
            actualText = Money.format(tx.amountCents)
            discountText = tx.discountCents > 0 ? Money.format(tx.discountCents) : ""
            refundText = tx.refundCents > 0 ? Money.format(tx.refundCents) : ""
        }
    }

    private func save() {
        var t = tx
        t.amountCents = max(actualCents, 0)
        t.discountCents = max(discountCents, 0)
        t.refundCents = max(refundCents, 0)
        onSave(t)
        dismiss()
    }

    private func cents(_ s: String) -> Int {
        let cleaned = s.replacingOccurrences(of: ",", with: "")
        return Int(((Double(cleaned.trimmingCharacters(in: .whitespaces)) ?? 0) * 100).rounded())
    }
}
