import SwiftUI

// MARK: - 分类管理（独立页）
/// 独立的分类管理页面：展示全部分类，支持新增自定义分类、删除自定义分类（内置分类带锁不可删）。
struct CategoryManageView: View {
    @Environment(Store.self) private var store

    @State private var showAddSheet = false
    @State private var newName = ""
    @State private var newType: TxType = .expense
    @State private var newIcon = "tag.fill"
    @State private var pendingDelete: Category?

    private var deleteConfirmationPresented: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { isPresented in
                if !isPresented { pendingDelete = nil }
            }
        )
    }

    /// 常用可选图标。
    private let iconChoices = [
        "tag.fill", "fork.knife", "car.fill", "bag.fill", "house.fill",
        "gamecontroller.fill", "cross.case.fill", "book.fill", "gift.fill",
        "banknote.fill", "cup.and.saucer.fill", "airplane", "cart.fill",
    ]

    private var groupedCategories: [(type: TxType, items: [Category])] {
        [TxType.expense, .income, .transfer].compactMap { type in
            let items = store.categories(of: type)
            return items.isEmpty ? nil : (type, items)
        }
    }

    var body: some View {
        List {
            ForEach(groupedCategories, id: \.type) { group in
                Section(group.type.displayName) {
                    ForEach(group.items) { category in
                        HStack(spacing: Theme.Spacing.s) {
                            Image(systemName: category.icon)
                                .foregroundStyle(Theme.categoryColor(category.id))
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            Text(category.name)
                            Spacer()
                            if category.builtin {
                                Image(systemName: "lock.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .accessibilityLabel("内置分类，不可删除")
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !category.builtin {
                                Button(role: .destructive) {
                                    pendingDelete = category
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("分类管理")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    newName = ""
                    newType = .expense
                    newIcon = "tag.fill"
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("新建分类")
            }
        }
        .confirmationDialog(
            "删除分类？",
            isPresented: deleteConfirmationPresented,
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { category in
            Button("删除", role: .destructive) {
                pendingDelete = nil
                store.deleteCategory(category.id)
            }
            Button("取消", role: .cancel) {
                pendingDelete = nil
            }
        } message: { category in
            Text("删除「\(category.name)」后，使用该分类的流水会归入对应类型的默认分类（如「其他」或「其他收入」）。此操作不可撤销。")
        }
        .sheet(isPresented: $showAddSheet) { addSheet }
    }

    // MARK: - 新建分类
    private var addSheet: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField("分类名称", text: $newName)
                }
                Section("类型") {
                    Picker("类型", selection: $newType) {
                        Text("支出").tag(TxType.expense)
                        Text("收入").tag(TxType.income)
                    }
                    .pickerStyle(.segmented)
                }
                Section("图标") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
                        ForEach(iconChoices, id: \.self) { icon in
                            Button {
                                newIcon = icon
                            } label: {
                                Image(systemName: icon)
                                    .font(.system(size: 18))
                                    .foregroundStyle(newIcon == icon ? .white : Theme.accent)
                                    .frame(width: 44, height: 44)
                                    .background(newIcon == icon ? Theme.accent : Theme.accent.opacity(0.12))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(icon)
                            .accessibilityAddTraits(newIcon == icon ? [.isSelected] : [])
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("新建分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        showAddSheet = false
                    }
                    .frame(minHeight: 44)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认") { save() }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .frame(minHeight: 44)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func save() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let category = Category(
            id: "custom_\(UUID().uuidString.prefix(8))",
            name: name,
            type: newType,
            icon: newIcon,
            builtin: false
        )
        store.addCategory(category)
        showAddSheet = false
    }
}
