import SwiftUI
import UIKit

// MARK: - 记一笔 / 编辑
/// 新建与编辑共用。编辑模式预填全部字段，保存走 store.update；新建走 store.add。
/// 分类网格复用 Components.swift 中的 CategoryChip。
struct AddView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// 传入则为编辑模式；不传为新建。
    private let editing: Transaction?

    @State private var type: TxType = .expense
    @State private var amountText = ""
    @State private var categoryId: String = ""
    @State private var accountId: String = ""
    @State private var toAccountId: String = ""
    @State private var note = ""
    @State private var tagText = ""
    @State private var date = Date()
    /// 只在首次出现/切换类型时定位默认选中，避免覆盖用户手动选择。
    @State private var didLoad = false

    // MARK: Init
    init() {
        self.editing = nil
    }

    init(editing: Transaction?) {
        self.editing = editing
    }

    private var isEditing: Bool { editing != nil }

    // MARK: 派生值（避免在 body 内重算）
    private var typeCategories: [Category] {
        store.categories(of: type)
    }

    private var cents: Int {
        let cleaned = amountText.replacingOccurrences(of: ",", with: "")
        return Int(((Double(cleaned) ?? 0) * 100).rounded())
    }

    private var canSave: Bool {
        guard cents > 0 else { return false }
        if type == .transfer && accountId == toAccountId { return false }
        return true
    }

    private var parsedTags: [String] {
        tagText
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " || $0 == "\t" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var toAccountOptions: [Account] {
        store.accounts.filter { $0.id != accountId }
    }

    private static let gridColumns = Array(
        repeating: GridItem(.flexible(), spacing: Theme.Spacing.s),
        count: 4
    )

    // MARK: Body
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("类型", selection: $type) {
                        ForEach(TxType.allCases) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("交易类型")
                }

                Section("金额") {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
                        Text("¥")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(Theme.accent)
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .font(.system(.largeTitle, design: .rounded).weight(.bold))
                            .monospacedDigit()
                            .accessibilityLabel("金额")
                    }
                    .frame(minHeight: 44)
                }

                Section("分类") {
                    LazyVGrid(columns: Self.gridColumns, spacing: Theme.Spacing.m) {
                        ForEach(typeCategories) { c in
                            CategoryChip(
                                category: c,
                                selected: categoryId == c.id,
                                action: { categoryId = c.id }
                            )
                        }
                    }
                    .padding(.vertical, Theme.Spacing.xs)
                }

                Section("账户") {
                    Picker("账户", selection: $accountId) {
                        ForEach(store.accounts) { acc in
                            Label(acc.name, systemImage: acc.icon).tag(acc.id)
                        }
                    }
                    .accessibilityLabel(type == .transfer ? "转出账户" : "账户")

                    if type == .transfer {
                        Picker("转入账户", selection: $toAccountId) {
                            ForEach(toAccountOptions) { acc in
                                Label(acc.name, systemImage: acc.icon).tag(acc.id)
                            }
                        }
                        .accessibilityLabel("转入账户")
                    }
                }

                Section {
                    TextField("备注（可选）", text: $note)
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel("备注")
                    TextField("标签，逗号或空格分隔（可选）", text: $tagText)
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel("标签")
                    DatePicker("日期", selection: $date, displayedComponents: .date)
                        .accessibilityLabel("日期")
                } footer: {
                    if type == .transfer && accountId == toAccountId {
                        Text("转入账户不能与转出账户相同")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(isEditing ? "编辑" : "记一笔")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityLabel("取消")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                        .accessibilityLabel("保存")
                }
            }
            .onAppear(perform: loadInitial)
            .onChange(of: type) { _, _ in
                syncCategoryForType()
                syncToAccount()
            }
            .onChange(of: accountId) { _, _ in
                syncToAccount()
            }
        }
    }

    // MARK: - 初始化 / 回填
    private func loadInitial() {
        guard !didLoad else { return }
        didLoad = true

        // 账户初始值
        let defaultTo = store.accounts.dropFirst().first?.id
            ?? store.accounts.first?.id
            ?? ""

        if let tx = editing {
            type = tx.type
            amountText = Money.format(tx.amountCents)
            categoryId = tx.categoryId
            accountId = tx.accountId ?? store.accounts.first?.id ?? ""
            toAccountId = tx.toAccountId ?? defaultTo
            note = tx.note ?? ""
            tagText = tx.tags.joined(separator: " ")
            if let d = Self.formatter.date(from: tx.date) { date = d }
        } else {
            type = .expense
            accountId = store.accounts.first?.id ?? ""
            toAccountId = defaultTo
            categoryId = typeCategories.first?.id ?? ""
        }
        syncToAccount()
    }

    /// 切换类型后保证选中分类存在于当前类型池中。
    private func syncCategoryForType() {
        let pool = typeCategories
        if !pool.contains(where: { $0.id == categoryId }) {
            categoryId = pool.first?.id ?? ""
        }
    }

    /// 保证转入账户存在且不等于转出账户。
    private func syncToAccount() {
        guard type == .transfer else { return }
        let options = toAccountOptions
        if !options.contains(where: { $0.id == toAccountId }) {
            toAccountId = options.first?.id ?? ""
        }
    }

    // MARK: - 保存
    private func save() {
        guard canSave else { return }
        let trimmedNote = note.trimmingCharacters(in: .whitespaces)
        let tx = Transaction(
            id: editing?.id ?? UUID().uuidString,
            amountCents: cents,
            type: type,
            categoryId: categoryId,
            bookId: store.currentBookId,
            accountId: accountId.isEmpty ? nil : accountId,
            toAccountId: type == .transfer ? toAccountId : nil,
            note: trimmedNote.isEmpty ? nil : trimmedNote,
            date: Self.formatter.string(from: date),
            tags: parsedTags,
            receiptUri: editing?.receiptUri,
            createdAt: editing?.createdAt ?? Date().timeIntervalSince1970
        )
        if isEditing {
            store.update(tx)
        } else {
            store.add(tx)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
    }

    // MARK: - 日期格式
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}
