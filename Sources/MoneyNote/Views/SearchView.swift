import SwiftUI

// MARK: - 独立搜索页
/// 从首页搜索按钮打开的独立搜索界面：独立输入框 + 结果列表（按天分组）。
/// 不复用首页明细区，避免"插入式"搜索框。
struct SearchView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""

    private var results: [Transaction] {
        let list = query.trimmingCharacters(in: .whitespaces).isEmpty
            ? store.currentTransactions
            : store.search(query, allBooks: false)
        return list
    }

    private var dayGroups: [(day: String, items: [Transaction])] {
        Dictionary(grouping: results) { AppDate.dayPart($0.date) }
            .map { (day: $0.key, items: $0.value.sorted { $0.createdAt > $1.createdAt }) }
            .sorted { $0.day > $1.day }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if results.isEmpty {
                    ContentUnavailableView(
                        query.trimmingCharacters(in: .whitespaces).isEmpty
                            ? "当前账本还没有记录"
                            : "没有匹配的记录",
                        systemImage: "magnifyingglass",
                        description: Text(
                            query.trimmingCharacters(in: .whitespaces).isEmpty
                                ? "记一笔后即可按备注、分类或金额搜索"
                                : "换个关键词试试"
                        )
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    List {
                        ForEach(dayGroups, id: \.day) { group in
                            Section {
                                ForEach(group.items) { tx in
                                    NavigationLink {
                                        TransactionDetailView(tx: tx, showsDismissButton: false)
                                    } label: {
                                        TransactionRow(
                                            tx: tx,
                                            category: store.category(tx.categoryId),
                                            account: store.account(tx.accountId),
                                            toAccount: store.account(tx.toAccountId)
                                        )
                                    }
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
            .persistenceStatusBanner()
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索备注、分类、金额"
            )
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
        }
    }

    private func dayLabel(_ day: String) -> String {
        guard let date = AppDate.parseDay(day) else { return day }
        let out = DateFormatter()
        out.locale = Locale(identifier: "zh_CN")
        out.dateFormat = "M月d日 EEEE"
        return out.string(from: date)
    }
}
