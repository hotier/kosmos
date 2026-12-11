import SwiftUI

// MARK: - 分类管理（独立页）
/// 独立的分类管理页面：展示全部分类，支持新增自定义分类、删除自定义分类（内置分类带锁不可删）。
struct CategoryManageView: View {
    @Environment(Store.self) private var store

    @State private var showAddSheet = false
    @State private var newName = ""
    @State private var newType: TxType = .expense
    @State private var newIcon = "tag.fill"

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
                    }
                    .onDelete { indexSet in
                        let ids = indexSet.map { group.items[$0].id }
                        for id in ids { store.deleteCategory(id) }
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
                }
                .accessibilityLabel("新建分类")
            }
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
                    Button {
                        showAddSheet = false
                    } label: {
                        Image(systemName: "xmark").font(.body.weight(.semibold))
                    }
                    .accessibilityLabel("关闭")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func save() {
        let name = newName.trimmingCharacters(in: .whitespaces)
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
