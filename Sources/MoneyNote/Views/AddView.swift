import SwiftUI
import UIKit

// MARK: - 记一笔 / 编辑
/// 新建与编辑共用。编辑模式预填全部字段，保存走 store.update；新建走 store.add。
/// 分类网格复用 Components.swift 中的 CategoryChip。
struct AddView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 传入则为编辑模式；不传为新建。
    private let editing: Transaction?
    /// 点「⇄ AI 记账」→ 回 AI 聊天面板
    private let onSwitchToAI: (() -> Void)?

    @State private var type: TxType = .expense
    @State private var amountText = ""
    @State private var categoryId: String = ""
    @State private var accountId: String = ""
    @State private var toAccountId: String = ""
    @State private var merchant = ""
    @State private var productName = ""
    @State private var note = ""
    @State private var tagText = ""
    @State private var date = Date()
    // 对齐「账单详情」的扩展字段
    @State private var discountText = ""
    @State private var refundText = ""
    @State private var installmentText = ""
    @State private var location = ""
    @State private var isReimbursable = false
    @State private var excludeFromIncome = false
    @State private var excludeFromBudget = false
    @State private var isSaving = false
    @State private var showAdvanced = false
    /// 只在首次出现/切换类型时定位默认选中，避免覆盖用户手动选择。
    @State private var didLoad = false

    // MARK: Init
    init(onSwitchToAI: (() -> Void)? = nil) {
        self.editing = nil
        self.onSwitchToAI = onSwitchToAI
    }

    init(editing: Transaction?, onSwitchToAI: (() -> Void)? = nil) {
        self.editing = editing
        self.onSwitchToAI = onSwitchToAI
    }

    private var isEditing: Bool { editing != nil }

    // MARK: 派生值（避免在 body 内重算）
    private var typeCategories: [Category] {
        store.categories(of: type)
    }

    private var cents: Int {
        EntryAmountParser.positiveCents(fromYuanText: amountText) ?? 0
    }

    private var canSave: Bool {
        guard cents > 0 else { return false }
        // 商户名必填
        guard merchant.trimmingCharacters(in: .whitespaces).isEmpty == false else { return false }
        guard !categoryId.isEmpty, !accountId.isEmpty else { return false }
        if type == .transfer {
            guard let sourceCurrency = selectedAccountCurrency,
                  let destinationCurrency = destinationAccountCurrency else {
                return false
            }
            guard !toAccountId.isEmpty,
                  accountId != toAccountId,
                  sourceCurrency == destinationCurrency else {
                return false
            }
        }
        guard validationMessage == nil else { return false }
        return true
    }

    private func optionalCents(from text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        guard case .success(let parsed) = EntryAmountParser.parse(trimmed),
              !parsed.isNegative else {
            return nil
        }
        return parsed.magnitudeCents
    }

    private var parsedInstallmentMonths: Int? {
        let trimmed = installmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        guard let months = Int(trimmed), months > 0 else { return -1 }
        return months
    }

    private var validationMessage: String? {
        if !amountText.trimmingCharacters(in: .whitespaces).isEmpty, cents == 0 {
            return "请输入大于 0 的金额，最多保留两位小数。"
        }
        if cents > 0, merchant.trimmingCharacters(in: .whitespaces).isEmpty {
            return "请填写交易方名称。"
        }
        if optionalCents(from: discountText) == nil {
            return "优惠金额格式不正确，请输入非负金额并最多保留两位小数。"
        }
        if optionalCents(from: refundText) == nil {
            return "退款/返现金额格式不正确，请输入非负金额并最多保留两位小数。"
        }
        if parsedInstallmentMonths == -1 {
            return "分期月数需要是大于 0 的整数，或留空表示不分期。"
        }
        if type == .transfer {
            if accountId.isEmpty || toAccountId.isEmpty {
                return "请选择有效的转出账户和转入账户。"
            }
            if accountId == toAccountId {
                return "转入账户不能与转出账户相同。"
            }
            guard let sourceCurrency = selectedAccountCurrency,
                  let destinationCurrency = destinationAccountCurrency else {
                return "请选择有效的转出账户和转入账户。"
            }
            if sourceCurrency != destinationCurrency {
                return "转账双方的账户币种必须一致。"
            }
        }
        return nil
    }

    private var parsedTags: [String] {
        tagText
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " || $0 == "\t" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var toAccountOptions: [Account] {
        TransferAccountRules.candidates(
            from: store.accounts,
            excluding: accountId,
            matchingCurrencyOf: store.account(accountId)
        )
    }

    private var selectedAccountCurrency: String? {
        TransferAccountRules.normalizedCurrency(store.account(accountId)?.currency)
    }

    private var destinationAccountCurrency: String? {
        TransferAccountRules.normalizedCurrency(store.account(toAccountId)?.currency)
    }

    private var categoryColumnCount: Int {
        if dynamicTypeSize.isAccessibilitySize { return 2 }
        switch dynamicTypeSize {
        case .xxLarge, .xxxLarge:
            return 3
        default:
            return 4
        }
    }

    private var categoryColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: Theme.Spacing.s),
            count: categoryColumnCount
        )
    }

    // MARK: Body
    var body: some View {
        NavigationStack {
            Form {
                if let onSwitchToAI {
                    Section {
                        Button {
                            dismiss()
                            onSwitchToAI()
                        } label: {
                            Label("切换回 AI 记账", systemImage: "arrow.left.arrow.right")
                                .font(.subheadline)
                        }
                        .accessibilityLabel("切换回 AI 记账")
                    }
                }

                Section {
                    Picker("类型", selection: $type) {
                        ForEach(TxType.allCases) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("交易类型")
                }

                Section {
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

                    TextField("交易方（必填）", text: $merchant)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("交易方")
                } header: {
                    Text("金额与交易方")
                } footer: {
                    if let validationMessage {
                        Label(validationMessage, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(Theme.warning)
                            .accessibilityLabel(validationMessage)
                    } else {
                        Text("金额必须大于 0；交易方用于后续按商户自动回填。")
                    }
                }

                Section("分类") {
                    LazyVGrid(columns: categoryColumns, spacing: Theme.Spacing.m) {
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
                        if toAccountOptions.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("暂无可选的转入账户")
                                    .font(.subheadline.weight(.medium))
                                Text(
                                    selectedAccountCurrency.map {
                                        "请先在资产页新增一个同币种（\($0)）的其他账户。"
                                    } ?? "请先选择有效的转出账户。"
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        } else {
                            Picker("转入账户", selection: $toAccountId) {
                                ForEach(toAccountOptions) { acc in
                                    Label(acc.name, systemImage: acc.icon).tag(acc.id)
                                }
                            }
                            .accessibilityLabel("转入账户")
                        }
                    }
                }

                Section {
                    TextField("商品名（可选）", text: $productName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("商品名")
                    TextField("备注（可选）", text: $note)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("备注")
                    TextField("标签，逗号或空格分隔（可选）", text: $tagText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("标签")
                    DatePicker("时间", selection: $date, displayedComponents: [.date, .hourAndMinute])
                        .accessibilityLabel("时间")
                }

                Section {
                    DisclosureGroup(isExpanded: $showAdvanced) {
                        HStack {
                            Text("优惠")
                            Spacer()
                            TextField("0.00", text: $discountText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .accessibilityLabel("优惠金额")
                        }
                        HStack {
                            Text("退款/返现")
                            Spacer()
                            TextField("0.00", text: $refundText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .accessibilityLabel("退款返现金额")
                        }
                        HStack {
                            Text("分期（月）")
                            Spacer()
                            TextField("不分期", text: $installmentText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .accessibilityLabel("分期月数")
                        }
                        TextField("记录地点（可选）", text: $location)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityLabel("记录地点")
                        Toggle("是否报销", isOn: $isReimbursable)
                        Toggle("不计收支", isOn: $excludeFromIncome)
                        Toggle("不计预算", isOn: $excludeFromBudget)
                    } label: {
                        Label("更多设置", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .disabled(isSaving)
            .navigationTitle(isEditing ? "编辑" : "记一笔")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                        .accessibilityLabel("取消")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("保存").fontWeight(.semibold)
                        }
                    }
                    .disabled(!canSave || isSaving)
                    .accessibilityLabel(isSaving ? "正在保存" : "保存")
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
        .overlay {
            if isSaving {
                ZStack {
                    Color.black.opacity(0.08)
                        .ignoresSafeArea()
                    ProgressView("正在保存…")
                        .padding(.horizontal, Theme.Spacing.l)
                        .padding(.vertical, Theme.Spacing.m)
                        .background(.regularMaterial, in: RoundedRectangle(
                            cornerRadius: Theme.Radius.card,
                            style: .continuous
                        ))
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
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
            merchant = tx.merchantOrNote   // 旧数据 merchant 为空 → 退 note
            productName = tx.productName ?? ""
            note = tx.note ?? ""
            tagText = tx.tags.joined(separator: " ")
            if let d = AppDate.parseDay(tx.date) { date = d }
            discountText = tx.discountCents > 0 ? Money.format(tx.discountCents) : ""
            refundText = tx.refundCents > 0 ? Money.format(tx.refundCents) : ""
            installmentText = tx.installmentMonths.map(String.init) ?? ""
            location = tx.location ?? ""
            isReimbursable = tx.isReimbursable
            excludeFromIncome = tx.excludeFromIncome
            excludeFromBudget = tx.excludeFromBudget
            showAdvanced = tx.discountCents > 0
                || tx.refundCents > 0
                || tx.installmentMonths != nil
                || tx.location?.isEmpty == false
                || tx.isReimbursable
                || tx.excludeFromIncome
                || tx.excludeFromBudget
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
        guard canSave, !isSaving else { return }
        isSaving = true
        let trimmedNote = note.trimmingCharacters(in: .whitespaces)
        let trimmedMerchant = merchant.trimmingCharacters(in: .whitespaces)
        let trimmedProduct = productName.trimmingCharacters(in: .whitespaces)
        let trimmedLocation = location.trimmingCharacters(in: .whitespaces)
        var tx = Transaction(
            id: editing?.id ?? UUID().uuidString,
            amountCents: cents,
            type: type,
            categoryId: categoryId,
            bookId: store.currentBookId,
            accountId: accountId.isEmpty ? nil : accountId,
            toAccountId: type == .transfer ? toAccountId : nil,
            merchant: trimmedMerchant,
            productName: trimmedProduct.isEmpty ? nil : trimmedProduct,
            note: trimmedNote.isEmpty ? nil : trimmedNote,
            date: AppDate.minuteString(date),
            tags: parsedTags,
            receiptUri: editing?.receiptUri,
            createdAt: editing?.createdAt ?? Date().timeIntervalSince1970,
            discountCents: optionalCents(from: discountText) ?? 0,
            refundCents: optionalCents(from: refundText) ?? 0,
            installmentMonths: parsedInstallmentMonths.flatMap { $0 > 0 ? $0 : nil },
            recurringRuleId: editing?.recurringRuleId,
            location: trimmedLocation.isEmpty ? nil : trimmedLocation,
            isReimbursable: isReimbursable,
            excludeFromIncome: excludeFromIncome,
            excludeFromBudget: excludeFromBudget
        )
        // 开了「记账时自动记录地点」且用户没手填 → 取一次手机定位补到 location
        if store.settings.locationEnabled && trimmedLocation.isEmpty {
            Task { @MainActor in
                if let name = await LocationService.shared.currentPlaceName() {
                    tx.location = name
                }
                commit(tx)
            }
        } else {
            commit(tx)
        }
    }

    private func commit(_ tx: Transaction) {
        if isEditing {
            store.update(tx)
        } else {
            store.add(tx)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismiss()
    }

    // MARK: - 日期格式（用 AppDate）
}
