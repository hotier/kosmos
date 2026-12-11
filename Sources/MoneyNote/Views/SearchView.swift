import SwiftUI

// MARK: - 独立搜索页
/// 从首页搜索按钮打开的独立搜索界面：独立输入框 + 结果列表（按天分组）。
/// 不复用首页明细区，避免"插入式"搜索框。
struct SearchView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var editingTx: Transaction?
    @FocusState private var focused: Bool

    private var results: [Transaction] {
        let list = query.trimmingCharacters(in: .whitespaces).isEmpty
            ? store.currentTransactions
            : store.search(query, allBooks: false)
        return list
    }

    private var dayGroups: [(day: String, items: [Transaction])] {
        Dictionary(grouping: results) { $0.date }
            .map { (day: $0.key, items: $0.value.sorted { $0.createdAt > $1.createdAt }) }
            .sorted { $0.day > $1.day }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                if results.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: query.isEmpty ? "开始输入以搜索" : "没有匹配的记录",
                        message: query.isEmpty ? "可按备注、分类、金额搜索" : "换个关键词试试"
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    List {
                        ForEach(dayGroups, id: \.day) { group in
                            Section {
                                ForEach(group.items) { tx in
                                    TransactionRow(
                                        tx: tx,
                                        category: store.category(tx.categoryId),
                                        account: store.account(tx.accountId),
                                        toAccount: store.account(tx.toAccountId)
                                    )
                                    .contentShape(Rectangle())
                                    .onTapGesture { editingTx = tx }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            store.delete(tx.id)
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                                }
                            } header: {
                                Text(dayLabel(group.day))
                                    .textCase(nil)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("关闭")
                }
            }
            .sheet(item: $editingTx) { tx in
                AddView(editing: tx)
            }
            .onAppear { focused = true }
        }
    }

    private var searchBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索备注、分类、金额", text: $query)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(GlassCapsuleShape())
        .clipShape(Capsule(style: .continuous))
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
    }

    private func dayLabel(_ day: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: day) else { return day }
        let out = DateFormatter()
        out.locale = Locale(identifier: "zh_CN")
        out.dateFormat = "M月d日 EEEE"
        return out.string(from: date)
    }
}
