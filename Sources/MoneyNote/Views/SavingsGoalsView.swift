import SwiftUI

// MARK: - 攒钱计划
/// 攒钱目标列表：进度展示、存入/取出、新建、删除。
struct SavingsGoalsView: View {
    @Environment(Store.self) private var store

    @State private var showingNew = false
    @State private var contributingGoal: SavingsGoal?
    @State private var pendingDelete: SavingsGoal?

    var body: some View {
        Group {
            Group {
                if store.currentSavingsGoals.isEmpty {
                    ContentUnavailableView {
                        Label("还没有攒钱计划", systemImage: "target")
                    } description: {
                        Text("设定一个目标，一点点攒起来吧")
                    } actions: {
                        Button("新建计划") { showingNew = true }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            .frame(minHeight: 44)
                    }
                } else {
                    List {
                        ForEach(store.currentSavingsGoals) { goal in
                            goalCard(goal)
                                .listRowInsets(EdgeInsets(top: Theme.Spacing.xs, leading: Theme.Spacing.m, bottom: Theme.Spacing.xs, trailing: Theme.Spacing.m))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        pendingDelete = goal
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("攒钱计划")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingNew = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建攒钱计划")
                    .frame(minWidth: 44, minHeight: 44)
                }
            }
            .sheet(isPresented: $showingNew) {
                NewSavingsGoalSheet { goal in
                    store.addSavingsGoal(goal)
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(item: $contributingGoal) { goal in
                ContributeSheet(goal: goal) { cents in
                    store.contributeSavingsGoal(goal.id, cents: cents)
                }
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
            .alert("删除攒钱计划", isPresented: deleteAlertBinding, presenting: pendingDelete) { goal in
                Button("删除", role: .destructive) {
                    store.deleteSavingsGoal(goal.id)
                    pendingDelete = nil
                }
                Button("取消", role: .cancel) { pendingDelete = nil }
            } message: { goal in
                Text("确定删除「\(goal.name)」吗？此操作不可撤销。")
            }
        }
    }

    private var deleteAlertBinding: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }

    // MARK: 目标卡片
    private func goalCard(_ goal: SavingsGoal) -> some View {
        GlassCard {
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                progressRing(goal)
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: goal.icon)
                            .foregroundStyle(Theme.accent)
                        Text(goal.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if goal.isCompleted {
                            completedBadge
                        }
                    }

                    Text("已攒 ¥\(Money.grouped(goal.savedCents)) / 目标 ¥\(Money.grouped(goal.targetCents))")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    HStack(spacing: Theme.Spacing.m) {
                        if let deadline = goal.deadline, !deadline.isEmpty {
                            Label(deadline, systemImage: "calendar")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button {
                            contributingGoal = goal
                        } label: {
                            Label("存入", systemImage: "plus.circle.fill")
                                .font(.subheadline.weight(.medium))
                                .frame(minHeight: 44)
                                .padding(.horizontal, Theme.Spacing.s)
                        }
                        .buttonStyle(.bordered)
                        .tint(Theme.accent)
                        .accessibilityLabel("向\(goal.name)存入或取出")
                    }
                }
            }
        }
    }

    private func progressRing(_ goal: SavingsGoal) -> some View {
        ZStack {
            Circle()
                .stroke(Theme.accent.opacity(0.15), lineWidth: 6)
            Circle()
                .trim(from: 0, to: goal.progress)
                .stroke(
                    goal.isCompleted ? Theme.income : Theme.accent,
                    style: StrokeStyle(lineWidth: 6, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            Text("\(Int((goal.progress * 100).rounded()))%")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private var completedBadge: some View {
        Text("已达成")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.income, in: Capsule())
    }
}

// MARK: - 存入 / 取出弹层
/// 选择存入或取出并输入正数金额；确认时转换为带符号分值。
private enum ContributionAction: String, CaseIterable, Identifiable {
    case deposit = "存入"
    case withdrawal = "取出"

    var id: String { rawValue }
}

private struct ContributeSheet: View {
    let goal: SavingsGoal
    let onConfirm: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var action: ContributionAction = .deposit
    @State private var amountText = ""

    private var cents: Int? {
        EntryAmountParser.positiveCents(fromYuanText: amountText)
    }

    private var validationMessage: String? {
        let trimmed = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let cents else {
            return "请输入大于 0 的金额，最多保留两位小数。"
        }
        if action == .withdrawal, cents > goal.savedCents {
            return "取出金额不能超过已攒的 ¥\(Money.grouped(goal.savedCents))。"
        }
        return nil
    }

    private var canConfirm: Bool {
        guard cents != nil else { return false }
        return validationMessage == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("操作", selection: $action) {
                        ForEach(ContributionAction.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("为「\(goal.name)」调整")
                }

                Section {
                    HStack {
                        Text("¥")
                            .foregroundStyle(.secondary)
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .monospacedDigit()
                            .accessibilityLabel("\(action.rawValue)金额，单位元")
                    }
                } header: {
                    Text("\(action.rawValue)金额")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let validationMessage {
                            Label(validationMessage, systemImage: "exclamationmark.circle.fill")
                                .foregroundStyle(Theme.danger)
                        }
                        Text("已攒 ¥\(Money.grouped(goal.savedCents)) / 目标 ¥\(Money.grouped(goal.targetCents))")
                    }
                }
            }
            .navigationTitle("存入 / 取出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minHeight: 44)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        guard canConfirm, let cents else { return }
                        onConfirm(action == .deposit ? cents : -cents)
                        dismiss()
                    }
                    .disabled(!canConfirm)
                    .frame(minHeight: 44)
                }
            }
        }
    }
}

// MARK: - 新建攒钱计划弹层
/// 新建：名称、目标金额、截止日（可选）、图标。
private struct NewSavingsGoalSheet: View {
    let onSave: (SavingsGoal) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(Store.self) private var store

    @State private var name = ""
    @State private var targetText = ""
    @State private var hasDeadline = false
    @State private var deadlineDate = Date()
    @State private var icon = "target"

    private let iconChoices = [
        "target", "airplane", "house.fill", "car.fill",
        "gift.fill", "heart.fill", "graduationcap.fill", "bag.fill"
    ]

    private var targetCents: Int? {
        EntryAmountParser.positiveCents(fromYuanText: targetText)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && targetCents != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("计划信息") {
                    TextField("计划名称", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    HStack {
                        Text("¥")
                            .foregroundStyle(.secondary)
                        TextField("目标金额", text: $targetText)
                            .keyboardType(.decimalPad)
                            .monospacedDigit()
                    }
                } header: {
                    Text("目标金额")
                }

                Section {
                    Toggle("设置截止日", isOn: $hasDeadline.animation())
                    if hasDeadline {
                        DatePicker("截止日期", selection: $deadlineDate, displayedComponents: .date)
                    }
                } header: {
                    Text("截止日")
                }

                Section("图标") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.s), count: 4), spacing: Theme.Spacing.s) {
                        ForEach(Array(iconChoices.enumerated()), id: \.element) { _, symbol in
                            Button {
                                icon = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .foregroundStyle(icon == symbol ? .white : Theme.accent)
                                    .frame(width: 44, height: 44)
                                    .background(
                                        RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
                                            .fill(icon == symbol ? Theme.accent : Theme.accent.opacity(0.12))
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(iconLabel(for: symbol))
                            .accessibilityAddTraits(icon == symbol ? [.isSelected] : [])
                        }
                    }
                    .padding(.vertical, Theme.Spacing.xs)
                }
            }
            .navigationTitle("新建攒钱计划")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .frame(minHeight: 44)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!canSave)
                        .frame(minHeight: 44)
                }
            }
            .onAppear {
                // 初始化默认截止日为 3 个月后，仅在进入时计算一次
                deadlineDate = Calendar(identifier: .gregorian).date(byAdding: .month, value: 3, to: Date()) ?? Date()
            }
        }
    }

    private func save() {
        guard let targetCents else { return }
        let goal = SavingsGoal(
            bookId: store.currentBookId,
            name: name.trimmingCharacters(in: .whitespaces),
            icon: icon,
            targetCents: targetCents,
            deadline: hasDeadline ? AppDate.dayString(deadlineDate) : nil
        )
        onSave(goal)
        dismiss()
    }

    private func iconLabel(for symbol: String) -> String {
        switch symbol {
        case "target": "目标"
        case "airplane": "旅行"
        case "house.fill": "住房"
        case "car.fill": "购车"
        case "gift.fill": "礼物"
        case "heart.fill": "心愿"
        case "graduationcap.fill": "学业"
        case "bag.fill": "购物"
        default: "图标"
        }
    }
}
