import SwiftUI

// MARK: - 预算页
// 当月总预算进度环（Circle().trim，超支变红）+ 设置总预算 sheet
// + 分类预算（核心新增：所有支出分类可编辑，含支出/预算/占比/进度条）。
// 所有计算走 computed property，body 内无重计算。
struct BudgetView: View {
    @Environment(Store.self) private var store
    @State private var selectedMonth: String
    @State private var showingTotalEditor = false
    @State private var totalInput: String = ""
    @State private var categoryEditing: Category?
    @State private var categoryInput: String = ""

    init() {
        _selectedMonth = State(initialValue: {
            return AppDate.monthString(Date())
        }())
    }

    // MARK: - 派生数据（computed）

    private var months: [String] { store.allMonths() }

    /// 当月预算（精确或通用）。
    private var budget: Budget? { store.budget(month: selectedMonth) }

    private var budgetTotalCents: Int { budget.map { max(0, $0.totalCents) } ?? 0 }

    private var hasBudget: Bool { budgetTotalCents > 0 }

    /// 当月支出（分）。
    private var spentCents: Int { store.summary(month: selectedMonth).expense }

    /// 已用比例（0...1，超支时 >1，绘制时裁剪）。
    private var progress: Double {
        guard budgetTotalCents > 0 else { return 0 }
        return Double(spentCents) / Double(budgetTotalCents)
    }

    private var isOverspent: Bool { hasBudget && spentCents > budgetTotalCents }

    private var remainingCents: Int { budgetTotalCents - spentCents }

    private var progressTint: Color { isOverspent ? Theme.danger : Theme.accent }

    /// 进度百分比文本。
    private var progressPercentText: String { "\(Int((progress * 100).rounded()))%" }

    /// 全部支出分类。
    private var expenseCategories: [Category] { store.categories(of: .expense) }

    // MARK: - 月份菜单项

    private var monthMenuItems: [GlassMenuItem] {
        months.map { month in
            GlassMenuItem(
                title: MonthFormatter.display(month),
                systemImage: month == selectedMonth ? "checkmark.circle.fill" : "calendar",
                isSelected: month == selectedMonth
            ) {
                selectedMonth = month
            }
        }
    }

    var body: some View {
        Group {
            List {
                totalSection
                categorySection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("预算")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    GlassMenuButton(items: monthMenuItems, showsBackground: false) {
                        label_monthButton
                    }
                    .accessibilityLabel("切换月份，当前 \(MonthFormatter.display(selectedMonth))")

                    Button {
                        presentTotalEditor()
                    } label: {
                        Image(systemName: "target")
                            .font(.body)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(hasBudget ? "修改月度总预算" : "设置月度总预算")
                }
            }
            .sheet(isPresented: $showingTotalEditor) {
                totalBudgetEditor
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $categoryEditing) { category in
                categoryBudgetEditor(for: category)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: - 月份按钮标签

    private var label_monthButton: some View {
        HStack(spacing: 4) {
            Image(systemName: "calendar")
                .font(.caption)
            Text(MonthFormatter.display(selectedMonth))
                .font(.subheadline.weight(.medium))
            Image(systemName: "chevron.down")
                .font(.caption2)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    // MARK: - 总预算区块

    private var totalSection: some View {
        Section {
            budgetCard
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var budgetCard: some View {
        if hasBudget {
            ContentCard {
                VStack(spacing: 16) {
                    progressRing

                    HStack(spacing: 0) {
                        statColumn(
                            title: "已用",
                            value: spentCents,
                            color: isOverspent ? Theme.danger : .primary
                        )
                        Divider().frame(height: 32)
                        statColumn(title: "预算", value: budgetTotalCents, color: .secondary)
                        Divider().frame(height: 32)
                        statColumn(
                            title: isOverspent ? "超支" : "剩余",
                            value: abs(remainingCents),
                            color: isOverspent ? Theme.danger : Theme.accent
                        )
                    }

                    Button {
                        presentTotalEditor()
                    } label: {
                        Text("修改总预算")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("修改月度总预算")
                }
            }
        } else {
            ContentCard {
                VStack(spacing: 12) {
                    Image(systemName: "target")
                        .font(.system(size: 40))
                        .foregroundStyle(.tertiary)
                    Text("尚未设置本月预算")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("设定月度总预算，跟踪当月支出进度")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                    Button {
                        presentTotalEditor()
                    } label: {
                        Text("设置预算")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .accessibilityLabel("设置月度总预算")
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var progressRing: some View {
        ZStack {
            Circle()
                .stroke(
                    (isOverspent ? Theme.danger : Theme.expense).opacity(0.12),
                    lineWidth: 18
                )

            Circle()
                .trim(from: 0, to: min(progress, 1.0))
                .stroke(progressTint, style: StrokeStyle(lineWidth: 18, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.4), value: progress)

            VStack(spacing: 2) {
                Text(progressPercentText)
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .foregroundStyle(progressTint)
                    .monospacedDigit()
                Text("已用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 160, height: 160)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("预算进度 \(progressPercentText)，\(isOverspent ? "已超支" : "未超支")")
    }

    private func statColumn(title: String, value: Int, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("¥\(Money.grouped(value))")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
                .monospacedDigit()
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 分类预算区块

    private var categorySection: some View {
        Section {
            if expenseCategories.isEmpty {
                Text("暂无支出分类")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(expenseCategories) { category in
                    Button {
                        presentCategoryEditor(category)
                    } label: {
                        categoryRow(category)
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("分类预算")
        } footer: {
            Text("点按分类设置预算，0 或清空可取消该分类预算。")
        }
    }

    private func categoryRow(_ category: Category) -> some View {
        let spent = store.categoryExpense(categoryId: category.id, month: selectedMonth)
        let limit = budget?.categoryCents[category.id]
        let hasLimit = (limit ?? 0) > 0
        let over = hasLimit && spent > (limit ?? 0)
        let ratio: Double = hasLimit ? min(1.0, Double(spent) / Double(limit ?? 1)) : 0
        let tint: Color = over ? Theme.danger : Theme.categoryColor(category.id)
        let percentText = "\(Int((Double(spent) / Double(limit ?? 1) * 100).rounded()))%"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: category.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.categoryColor(category.id))
                    .frame(width: 28, height: 28)
                    .background(Theme.categoryColor(category.id).opacity(0.15))
                    .clipShape(Circle())
                    .accessibilityHidden(true)

                Text(category.name)
                    .font(.body)
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                Text("¥\(Money.grouped(spent))")
                    .font(.body.weight(.medium))
                    .foregroundStyle(over ? Theme.danger : .primary)
                    .monospacedDigit()

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }

            if hasLimit {
                progressBar(ratio: ratio, tint: tint)
                HStack {
                    Text("预算 ¥\(Money.grouped(limit ?? 0))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Text(over ? "超支 \(percentText)" : percentText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(over ? Theme.danger : Theme.accent)
                        .monospacedDigit()
                }
            } else {
                Text("未设置预算")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(categoryAccessibilityLabel(
            name: category.name,
            spent: spent,
            hasLimit: hasLimit,
            limit: limit ?? 0,
            over: over
        ))
    }

    /// Capsule 宽度比例进度条。
    private func progressBar(ratio: Double, tint: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(0.15))
                Capsule()
                    .fill(tint)
                    .frame(width: max(0, geo.size.width * ratio))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private func categoryAccessibilityLabel(
        name: String,
        spent: Int,
        hasLimit: Bool,
        limit: Int,
        over: Bool
    ) -> String {
        var label = "\(name)，本月支出 \(Money.grouped(spent)) 元"
        if hasLimit {
            label += "，预算 \(Money.grouped(limit)) 元"
            if over { label += "，已超支" }
        } else {
            label += "，未设置预算"
        }
        return label + "，点按设置预算"
    }

    // MARK: - 总预算编辑器

    private var totalBudgetEditor: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("¥")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("0.00", text: $totalInput)
                            .keyboardType(.decimalPad)
                            .font(.title2.monospacedDigit())
                            .accessibilityLabel("月度总预算金额，单位元")
                    }
                } header: {
                    Text("月度总预算")
                } footer: {
                    if let totalInputError {
                        Label(totalInputError, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(Theme.danger)
                    } else {
                        Text("为\(MonthFormatter.display(selectedMonth))设定总预算，超支时进度环会变红。")
                    }
                }
            }
            .navigationTitle("设置总预算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showingTotalEditor = false }
                        .accessibilityLabel("取消设置总预算")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveTotalBudget() }
                        .disabled(parseCents(totalInput) == nil)
                        .accessibilityLabel("保存总预算")
                }
            }
        }
    }

    // MARK: - 分类预算编辑器

    private func categoryBudgetEditor(for category: Category) -> some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("¥")
                            .font(.title2.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("0.00（留空/0 清除）", text: $categoryInput)
                            .keyboardType(.decimalPad)
                            .font(.title2.monospacedDigit())
                            .accessibilityLabel("\(category.name)预算金额，单位元")
                    }
                } header: {
                    Text("\(category.name) 预算")
                } footer: {
                    if let categoryInputError {
                        Label(categoryInputError, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(Theme.danger)
                    } else {
                        let spent = store.categoryExpense(categoryId: category.id, month: selectedMonth)
                        Text("为\(MonthFormatter.display(selectedMonth))的「\(category.name)」设定预算，本月已支出 ¥\(Money.grouped(spent))。填 0 或清空即取消该分类预算。")
                    }
                }
            }
            .navigationTitle(category.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { categoryEditing = nil }
                        .accessibilityLabel("取消设置分类预算")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveCategoryBudget(category) }
                        .disabled(parsedCategoryInput == nil)
                        .accessibilityLabel("保存分类预算")
                }
            }
        }
    }

    // MARK: - Actions

    /// 输入文本按记账金额规则精确解析为分；负数或格式无效返回 nil。
    private func parseCents(_ text: String) -> Int? {
        guard case .success(let parsed) = EntryAmountParser.parse(text),
              !parsed.isNegative else {
            return nil
        }
        return parsed.magnitudeCents
    }

    private var totalInputError: String? {
        guard !totalInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return parseCents(totalInput) == nil ? "请输入非负金额，最多保留两位小数。" : nil
    }

    private var parsedCategoryInput: Int? {
        let trimmed = categoryInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        return parseCents(trimmed)
    }

    private var categoryInputError: String? {
        let trimmed = categoryInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, parseCents(trimmed) == nil else { return nil }
        return "请输入非负金额，最多保留两位小数，或留空清除预算。"
    }

    private func presentTotalEditor() {
        totalInput = hasBudget ? Money.format(budgetTotalCents) : ""
        showingTotalEditor = true
    }

    private func saveTotalBudget() {
        guard let cents = parseCents(totalInput) else { return }
        let newBudget = Budget(
            bookId: store.currentBookId,
            month: selectedMonth,
            totalCents: cents,
            categoryCents: budget?.categoryCents ?? [:]
        )
        store.setBudget(newBudget)
        showingTotalEditor = false
    }

    private func presentCategoryEditor(_ category: Category) {
        if let existing = budget?.categoryCents[category.id], existing > 0 {
            categoryInput = Money.format(existing)
        } else {
            categoryInput = ""
        }
        categoryEditing = category
    }

    private func saveCategoryBudget(_ category: Category) {
        guard let cents = parsedCategoryInput else { return }
        store.setCategoryBudget(categoryId: category.id, cents: cents, month: selectedMonth)
        categoryEditing = nil
    }
}
