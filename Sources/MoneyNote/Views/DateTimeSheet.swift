import SwiftUI

// MARK: - 日期 / 时间弹窗（对应截图「日期」）
// 月历（‹ 2026年11月 ›）+ 「回今天」+ 底部时间 HH:mm + 确认
struct DateTimeSheet: View {
    @Environment(\.dismiss) private var dismiss

    let tx: Transaction
    let onSave: (Transaction) -> Void

    @State private var date = Date()
    @State private var didLoad = false

    private let cal = Calendar(identifier: .gregorian)

    var body: some View {
        NavigationStack {
            VStack(spacing: Theme.Spacing.m) {
                DatePicker(
                    "日期",
                    selection: $date,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .datePickerStyle(.graphical)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .padding(.horizontal, Theme.Spacing.m)
            }
            .navigationTitle("日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") { save() }.fontWeight(.semibold)
                }
            }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                date = AppDate.parseDay(tx.date) ?? Date()
            }
        }
    }

    private func save() {
        var t = tx
        t.date = AppDate.minuteString(date)
        onSave(t)
        dismiss()
    }
}
