import SwiftUI

// MARK: - 周期记账
/// 展示当前账本的周期规则，支持启停、新建、左滑删除。
struct RecurringRulesView: View {
    @Environment(Store.self) private var store

    @State private var showEditor = false

    var body: some View {
        Group {
            List {
                if store.currentRecurringRules.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "暂无周期规则",
                            systemImage: "arrow.clockwise",
                            description: Text("为房租、订阅、工资等固定收支设置周期记账，到期自动生成流水。")
                        )
                    }
                } else {
                    Section {
                        ForEach(store.currentRecurringRules) { rule in
                            RecurringRuleRow(rule: rule) { updated in
                                store.updateRecurringRule(updated)
                            }
                        }
                        .onDelete { indexSet in
                            let ids = indexSet.map { store.currentRecurringRules[$0].id }
                            for id in ids {
                                store.deleteRecurringRule(id)
                            }
                        }
                    } footer: {
                        Text("左滑可删除规则。关闭开关会暂停该规则的下次生成。")
                    }
                }
            }
            .navigationTitle("周期记账")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showEditor = true
                    } label: {
                        Image(systemName: "plus")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("新建周期规则")
                }
            }
            .sheet(isPresented: $showEditor) {
                RecurringRuleEditor { newRule in
                    store.addRecurringRule(newRule)
                }
            }
        }
    }
}

// MARK: - 单条规则行
private struct RecurringRuleRow: View {
    @Environment(Store.self) private var store
    let rule: RecurringRule
    let onToggle: (RecurringRule) -> Void

    private var categoryName: String {
        store.category(rule.categoryId)?.name ?? "未分类"
    }

    private var categoryIcon: String {
        store.category(rule.categoryId)?.icon ?? "circle"
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: categoryIcon)
                .foregroundStyle(Theme.categoryColor(rule.categoryId))
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(rule.note?.isEmpty == false ? (rule.note ?? "") : categoryName)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(rule.type == .income ? "+" : "-")¥\(Money.grouped(rule.amountCents))")
                        .monospacedDigit()
                        .foregroundStyle(Theme.amountColor(for: rule.type))
                }
                HStack(spacing: 8) {
                    Text(categoryName)
                    Text(rule.frequency.rawValue)
                    Text("起 \(rule.startDate)")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Toggle("启用", isOn: Binding(
                get: { rule.enabled },
                set: { enabled in
                    var updated = rule
                    updated.enabled = enabled
                    onToggle(updated)
                }
            ))
            .labelsHidden()
            .tint(Theme.accent)
            .accessibilityLabel("\(rule.note ?? categoryName) 启用开关")
        }
        .frame(minHeight: 44)
    }
}

// MARK: - 新建规则弹层
private struct RecurringRuleEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    let onSave: (RecurringRule) -> Void

    @State private var amountText = ""
    @State private var type: TxType = .expense
    @State private var categoryId: String = ""
    @State private var accountId: String = ""
    @State private var note = ""
    @State private var frequency: RecurrenceFrequency = .monthly
    @State private var startDate: Date = Date()
    @State private var enabled = true

    private var availableCategories: [Category] { store.categories(of: type) }

    private var parsedCents: Int {
        let cleaned = amountText.replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Double(cleaned) else { return 0 }
        return Int((abs(value) * 100).rounded())
    }

    private var canSave: Bool { parsedCents > 0 && !categoryId.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("金额", text: $amountText)
                        .keyboardType(.decimalPad)
                        .monospacedDigit()
                    Picker("类型", selection: $type) {
                        Text("支出").tag(TxType.expense)
                        Text("收入").tag(TxType.income)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: type) { _, _ in
                        // 类型切换后分类集合变化，修正选择
                        if !availableCategories.contains(where: { $0.id == categoryId }) {
                            categoryId = availableCategories.first?.id ?? ""
                        }
                    }
                } header: {
                    Text("金额与类型")
                }

                Section {
                    Picker("分类", selection: $categoryId) {
                        ForEach(availableCategories) { category in
                            Label(category.name, systemImage: category.icon).tag(category.id)
                        }
                    }
                    Picker("账户", selection: $accountId) {
                        Text("不指定").tag("")
                        ForEach(store.accounts) { account in
                            Text(account.name).tag(account.id)
                        }
                    }
                    TextField("备注（可选）", text: $note)
                } header: {
                    Text("分类与账户")
                }

                Section {
                    Picker("频率", selection: $frequency) {
                        ForEach(RecurrenceFrequency.allCases) { freq in
                            Text(freq.rawValue).tag(freq)
                        }
                    }
                    DatePicker("起始日期", selection: $startDate, displayedComponents: .date)
                    Toggle("启用", isOn: $enabled)
                        .tint(Theme.accent)
                } header: {
                    Text("周期")
                }
            }
            .navigationTitle("新建周期规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear(perform: initializeDefaults)
        }
    }

    private func initializeDefaults() {
        if categoryId.isEmpty { categoryId = availableCategories.first?.id ?? "" }
        if accountId.isEmpty { accountId = store.accounts.first?.id ?? "" }
    }

    private func save() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let rule = RecurringRule(
            bookId: store.currentBookId,
            amountCents: parsedCents,
            type: type,
            categoryId: categoryId,
            accountId: accountId.isEmpty ? nil : accountId,
            toAccountId: nil,
            note: note.trimmingCharacters(in: .whitespaces).isEmpty ? nil : note,
            tags: [],
            frequency: frequency,
            startDate: formatter.string(from: startDate),
            enabled: enabled,
            lastGeneratedMonth: nil
        )
        onSave(rule)
        dismiss()
    }
}

#Preview {
    RecurringRulesView()
        .environment(Store(fileURL: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("preview-recurring.json")))
}
