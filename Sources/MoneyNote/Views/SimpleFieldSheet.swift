import SwiftUI

// MARK: - 多行备注编辑弹窗
struct SimpleFieldSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let placeholder: String
    let initial: String
    let onSave: (String) -> Void

    @State private var text = ""
    @State private var didLoad = false
    @FocusState private var inputFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($inputFocused)
                        .accessibilityLabel(title)
                        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") {
                        onSave(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            text = initial
            Task { @MainActor in
                await Task.yield()
                inputFocused = true
            }
        }
    }
}

// MARK: - 分期弹窗（分几个月）
struct InstallmentSheet: View {
    @Environment(\.dismiss) private var dismiss

    let tx: Transaction
    let onSave: (Transaction) -> Void

    @State private var text = ""
    @State private var didLoad = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        TextField("不分期", text: $text)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("分期月数")
                    } label: {
                        Text("分期月数").foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("填 0 或清空 = 不分期。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("分期")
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
            text = tx.installmentMonths.map(String.init) ?? ""
        }
    }

    private func save() {
        var t = tx
        let n = Int(text.trimmingCharacters(in: .whitespaces)) ?? 0
        t.installmentMonths = n > 0 ? n : nil
        onSave(t)
        dismiss()
    }
}
