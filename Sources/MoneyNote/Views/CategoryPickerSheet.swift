import SwiftUI

// MARK: - 分类选择弹窗（对应截图「默认分类」）
// 支出/收入 segmented + 分类网格（CategoryChip）
struct CategoryPickerSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    let tx: Transaction
    let onSave: (Transaction) -> Void

    @State private var selectedType: TxType = .expense
    @State private var selectedId = ""

    private let gridColumns = Array(
        repeating: GridItem(.flexible(), spacing: Theme.Spacing.s),
        count: 4
    )

    private var pool: [Category] {
        store.categories(of: selectedType == .income ? .income : .expense)
    }

    private var selectedCategory: Category? {
        guard !selectedId.isEmpty else { return nil }
        return pool.first { $0.id == selectedId }
    }

    private var canSave: Bool {
        selectedCategory != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("类型", selection: $selectedType) {
                    Text("支出").tag(TxType.expense)
                    Text("收入").tag(TxType.income)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.top, Theme.Spacing.s)

                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: Theme.Spacing.m) {
                        ForEach(pool) { c in
                            CategoryChip(category: c, selected: selectedId == c.id) {
                                selectedId = c.id
                            }
                        }
                    }
                    .padding(Theme.Spacing.m)
                }
            }
            .navigationTitle("默认分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") { save() }.fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .onAppear {
                let initialType: TxType = tx.type == .income ? .income : .expense
                let candidates = store.categories(of: initialType)
                selectedType = initialType
                selectedId = candidates.contains(where: { $0.id == tx.categoryId })
                    ? tx.categoryId
                    : ""
            }
            .onChange(of: selectedType) { _, _ in
                selectedId = ""
            }
        }
    }

    private func save() {
        guard let selectedCategory else { return }
        var t = tx
        t.categoryId = selectedCategory.id
        onSave(t)
        dismiss()
    }
}
