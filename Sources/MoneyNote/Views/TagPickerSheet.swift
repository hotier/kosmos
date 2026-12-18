import SwiftUI

// MARK: - 选择标签弹窗（对应截图「选择标签」）
// 搜索或创建标签 + 全部标签(N) + 空态 + 确认
struct TagPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let tx: Transaction
    let onSave: (Transaction) -> Void

    @State private var query = ""
    @State private var selected: Set<String> = []
    @State private var didLoad = false

    private let allTags = ["餐饮", "外卖", "通勤", "旅行", "购物", "家用", "学习", "运动"]

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filtered: [String] {
        guard !trimmedQuery.isEmpty else { return allTags }
        return allTags.filter { $0.localizedStandardContains(trimmedQuery) }
    }

    private var customSelectedTags: [String] {
        selected.subtracting(Set(allTags)).sorted()
    }

    private var canCreateTag: Bool {
        guard !trimmedQuery.isEmpty else { return false }
        return !(allTags + customSelectedTags).contains {
            $0.localizedCaseInsensitiveCompare(trimmedQuery) == .orderedSame
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !customSelectedTags.isEmpty {
                    Section("已添加的标签") {
                        ForEach(customSelectedTags, id: \.self) { tag in
                            Button {
                                selected.remove(tag)
                            } label: {
                                HStack {
                                    Text(tag).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                            .accessibilityAddTraits([.isSelected])
                            .accessibilityHint("点按取消选择")
                        }
                    }
                }

                Section {
                    ForEach(filtered, id: \.self) { tag in
                        Button {
                            if selected.contains(tag) {
                                selected.remove(tag)
                            } else {
                                selected.insert(tag)
                            }
                        } label: {
                            HStack {
                                Text(tag).foregroundStyle(.primary)
                                Spacer()
                                if selected.contains(tag) {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                }
                            }
                        }
                        .accessibilityAddTraits(selected.contains(tag) ? [.isSelected] : [])
                    }

                    if canCreateTag {
                        Button {
                            selected.insert(trimmedQuery)
                            query = ""
                        } label: {
                            Label("创建标签「\(trimmedQuery)」", systemImage: "plus.circle.fill")
                                .foregroundStyle(Theme.accent)
                        }
                        .accessibilityHint("将新标签加入已选标签")
                    } else if filtered.isEmpty {
                        ContentUnavailableView(
                            "没有匹配的标签",
                            systemImage: "tag.slash",
                            description: Text("换个关键词试试，或输入新标签名称创建。")
                        )
                        .listRowBackground(Color.clear)
                    }
                } header: {
                    Text(trimmedQuery.isEmpty ? "全部标签 (\(allTags.count))" : "匹配标签 (\(filtered.count))")
                } footer: {
                    Text("* 标签按使用频次从高到低排序")
                }
            }
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "搜索或创建标签"
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("选择标签")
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
                selected = Set(tx.tags)
            }
        }
    }

    private func save() {
        var t = tx
        t.tags = Array(selected).sorted()
        onSave(t)
        dismiss()
    }
}
