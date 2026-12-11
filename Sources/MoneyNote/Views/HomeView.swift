import SwiftUI

// MARK: - 主页
// 结构：顶部行（侧边栏玻璃钮 / 标题 / 账本玻璃切换）→ 统计栏（每日预算圆环 + 统计入口）
//      → 记录明细（按天分组）→ 底部悬浮胶囊（搜索玻璃钮 + 记一笔｜语音 合并玻璃胶囊）。
// 搜索为独立页面（SearchView）。
struct HomeView: View {
    let onOpenSidebar: () -> Void

    @Environment(Store.self) private var store

    @State private var hideAmount = false
    @State private var editingTx: Transaction?
    @State private var showAdd = false
    @State private var showSearch = false
    @State private var showStats = false
    @State private var showBudgetSheet = false
    @State private var budgetInput = ""

    private var month: String { store.currentMonth() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                headerRow
                statBar
                detailSection
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.top, Theme.Spacing.s)
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
        .background(Theme.pageBackground.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            bottomBar
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.bottom, Theme.Spacing.s)
        }
        .sheet(isPresented: $showAdd) { AddView() }
        .sheet(item: $editingTx) { tx in AddView(editing: tx) }
        .sheet(isPresented: $showSearch) {
            SearchView()
        }
        .fullScreenCover(isPresented: $showStats) {
            NavigationStack {
                StatsView()
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                showStats = false
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.body.weight(.semibold))
                            }
                            .accessibilityLabel("关闭")
                        }
                    }
            }
        }
        .sheet(isPresented: $showBudgetSheet) {
            budgetSheet
                .presentationDetents([.height(240)])
                .presentationDragIndicator(.visible)
                .presentationSizing(.fitted)
        }
    }

    // MARK: - 顶部行
    private var headerRow: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.s) {
            GlassCircleButton(systemImage: "line.3.horizontal", size: 44, label: "打开侧边栏") {
                onOpenSidebar()
            }

            Text("记录")
                .font(.largeTitle.bold())
                .foregroundStyle(.primary)

            Button {
                onOpenSidebar()
            } label: {
                Text("AI助手")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("AI助手")

            Spacer(minLength: Theme.Spacing.s)

            bookMenu
        }
    }

    // 账本切换：原生 Menu + 玻璃胶囊 label
    private var bookMenu: some View {
        GlassMenuButton(items: bookMenuItems) {
            HStack(spacing: 4) {
                Image(systemName: store.currentBook.icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                Text(store.currentBook.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("切换账本，当前 \(store.currentBook.name)")
    }

    private var bookMenuItems: [GlassMenuItem] {
        store.books.map { book in
            GlassMenuItem(
                title: book.name,
                systemImage: book.icon,
                isSelected: book.id == store.currentBookId
            ) {
                store.switchBook(book.id)
            }
        }
    }

    // MARK: - 统计栏（每日预算圆环 + 统计入口）
    private var statBar: some View {
        GlassCard(radius: Theme.Radius.card, padding: Theme.Spacing.m) {
            HStack(alignment: .center, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    monthTitle
                    expenseAmount
                    incomeBalanceRow
                }

                Spacer(minLength: Theme.Spacing.s)

                // 圆环上方：记账统计入口按钮
                VStack(spacing: 6) {
                    Button {
                        showStats = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chart.pie")
                                .font(.caption.weight(.semibold))
                            Text("统计")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(GlassCapsuleShape(interactive: true))
                        .clipShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("查看统计")

                    dailyBudgetRing
                }
            }
        }
    }

    private var monthTitle: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(monthTitleText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                withAnimation(.snappy(duration: 0.2)) { hideAmount.toggle() }
            } label: {
                Image(systemName: hideAmount ? "eye.slash" : "eye")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(hideAmount ? "显示金额" : "隐藏金额")
        }
    }

    private var monthTitleText: String {
        let parts = month.split(separator: "-")
        let monthNumber = parts.count == 2 ? (Int(parts[1]) ?? 0) : 0
        return "\(monthNumber)月支出"
    }

    private var expenseAmount: some View {
        Text(hideAmount ? "¥••••" : "¥\(Money.grouped(currentSummary.expense))")
            .font(.system(.title, design: .rounded).weight(.bold))
            .foregroundStyle(Theme.expense)
            .monospacedDigit()
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .accessibilityLabel(hideAmount ? "支出金额已隐藏" : "本月支出 \(Money.display(currentSummary.expense)) 元")
    }

    private var incomeBalanceRow: some View {
        HStack(spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text("收入").font(.caption).foregroundStyle(.secondary)
                Text(hideAmount ? "¥••••" : "¥\(Money.grouped(currentSummary.income))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.income)
                    .monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("结余").font(.caption).foregroundStyle(.secondary)
                Text(hideAmount ? "¥••••" : "¥\(Money.grouped(currentSummary.income - currentSummary.expense))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
            }
            Spacer()
        }
    }

    // 每日预算圆环：有月度预算则有进度，否则空态（仅底环 + 提示）
    @ViewBuilder private var dailyBudgetRing: some View {
        if let daily = dailyBudgetCents, daily > 0 {
            let ratio = min(Double(todayExpense) / Double(daily), 1.0)
            let over = todayExpense > daily
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 7)
                Circle()
                    .trim(from: 0, to: ratio)
                    .stroke(over ? Color.red : Theme.accent, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text("\(Int((ratio * 100).rounded()))%")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(over ? Color.red : .primary)
                        .monospacedDigit()
                    Text("今日")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 66, height: 66)
            .onTapGesture {
                budgetInput = (totalBudgetCents.map { Money.format($0) }) ?? ""
                showBudgetSheet = true
            }
            .accessibilityLabel("今日预算已用 \(Int((ratio * 100).rounded()))%，点击设置月预算")
        } else {
            // 空态：仅显示空环 + 提示（未设置月预算）
            Button {
                budgetInput = ""
                showBudgetSheet = true
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.18), lineWidth: 7)
                    Text("未设预算")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(width: 66, height: 66)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("未设置预算，点击设置")
        }
    }

    // MARK: - 记录明细
    private var detailSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text("记录明细")
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                Spacer()
            }

            if displayTransactions.isEmpty {
                EmptyStateView(
                    icon: "tray",
                    title: "本月还没有记录",
                    message: "点击下方按钮，记下第一笔"
                )
            } else {
                ForEach(dayGroups) { group in
                    daySection(group)
                }
            }
        }
    }

    @ViewBuilder private func daySection(_ group: DayGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DaySectionHeader(
                day: group.day,
                weekday: group.weekday,
                expense: group.expense,
                income: group.income
            )
            .padding(.vertical, Theme.Spacing.s)

            VStack(spacing: 0) {
                ForEach(Array(group.transactions.enumerated()), id: \.element.id) { index, tx in
                    transactionRow(tx)
                    if index < group.transactions.count - 1 {
                        Divider().padding(.leading, 56)
                    }
                }
            }
            .padding(.vertical, 4)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
    }

    private func transactionRow(_ tx: Transaction) -> some View {
        TransactionRow(
            tx: tx,
            category: store.category(tx.categoryId),
            account: store.account(tx.accountId),
            toAccount: store.account(tx.toAccountId)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { editingTx = tx }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                withAnimation { store.delete(tx.id) }
            } label: {
                Label("删除", systemImage: "trash")
            }
            .accessibilityLabel("删除这笔记录")
        }
    }

    // MARK: - 底部悬浮胶囊（搜索玻璃钮 + 记一笔｜语音 合并玻璃胶囊）
    private var bottomBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            // 独立搜索玻璃圆钮
            GlassCircleButton(systemImage: "magnifyingglass", size: 50, label: "搜索") {
                showSearch = true
            }

            // 「记一笔 | 语音」合并为一个无底色玻璃胶囊，语音在右
            HStack(spacing: 0) {
                Button {
                    showAdd = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                            .font(.body.weight(.semibold))
                        Text("点击这里记一笔")
                            .font(.body.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("记一笔")

                Divider()
                    .frame(height: 24)

                Button {
                    // 语音记账占位：后续接入语音识别
                } label: {
                    Image(systemName: "waveform")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 54, height: 50)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("语音记账")
            }
            .background(GlassCapsuleShape())
            .clipShape(Capsule(style: .continuous))
        }
    }

    // MARK: - 预算设置 Sheet
    private var budgetSheet: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("设置\(monthTitleText)预算")
                .font(.headline)
                .foregroundStyle(.primary)

            HStack(spacing: 8) {
                Text("¥")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("0.00", text: $budgetInput)
                    .font(.title2)
                    .keyboardType(.decimalPad)
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))

            HStack(spacing: Theme.Spacing.m) {
                Button("取消") { showBudgetSheet = false }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity, minHeight: 44)
                Button("保存") { saveBudget() }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(Theme.Spacing.m)
    }

    // MARK: - 派生数据
    private var currentSummary: (income: Int, expense: Int) {
        store.summary(month: month)
    }

    private var todayExpense: Int {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let today = formatter.string(from: Date())
        return store.currentTransactions
            .filter { $0.date == today && $0.type == .expense }
            .reduce(0) { $0 + abs($1.amountCents) }
    }

    private var totalBudgetCents: Int? {
        guard let budget = store.budget(month: month), budget.totalCents > 0 else { return nil }
        return budget.totalCents
    }

    /// 每日预算 = 月度预算 / 当月天数；无月预算则 nil（圆环空态）。
    private var dailyBudgetCents: Int? {
        guard let total = totalBudgetCents else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        guard let date = formatter.date(from: month) else { return total / 30 }
        let days = Calendar(identifier: .gregorian).range(of: .day, in: .month, for: date)?.count ?? 30
        return total / max(days, 1)
    }

    private var displayTransactions: [Transaction] {
        store.currentTransactions.filter { store.monthKey($0.date) == month }
    }

    private var dayGroups: [DayGroup] {
        Dictionary(grouping: displayTransactions) { $0.date }
            .map { key, txs -> DayGroup in
                let expense = txs.filter { $0.type == .expense }.reduce(0) { $0 + abs($1.amountCents) }
                let income = txs.filter { $0.type == .income }.reduce(0) { $0 + abs($1.amountCents) }
                return DayGroup(
                    day: key,
                    weekday: DaySectionHeader.weekdayLabel(for: key),
                    expense: expense,
                    income: income,
                    transactions: txs.sorted { $0.createdAt > $1.createdAt }
                )
            }
            .sorted { $0.day > $1.day }
    }

    // MARK: - 动作
    private func saveBudget() {
        let yuan = Double(budgetInput.replacingOccurrences(of: ",", with: "")) ?? 0
        let cents = Int((yuan * 100).rounded())
        store.setBudget(Budget(bookId: store.currentBookId, month: month, totalCents: max(cents, 0)))
        showBudgetSheet = false
        budgetInput = ""
    }
}

// MARK: - 按天分组模型
private struct DayGroup: Identifiable {
    let day: String
    let weekday: String
    let expense: Int
    let income: Int
    let transactions: [Transaction]
    var id: String { day }
}

// MARK: - 日分组标题
private struct DaySectionHeader: View {
    let day: String
    let weekday: String
    let expense: Int
    let income: Int

    var body: some View {
        HStack(spacing: 6) {
            Text("\(dayLabel) \(weekday)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: Theme.Spacing.s)
            Text("支¥\(Money.display(expense))")
                .font(.caption).foregroundStyle(Theme.expense).monospacedDigit()
            Text("|").font(.caption).foregroundStyle(.tertiary)
            Text("收¥\(Money.display(income))")
                .font(.caption).foregroundStyle(Theme.income).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(dayLabel) \(weekday)，支出 \(Money.display(expense)) 元，收入 \(Money.display(income)) 元")
    }

    private var dayLabel: String {
        let parts = day.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return day }
        return "\(parts[0])年\(m)月\(d)日"
    }

    static func weekdayLabel(for day: String) -> String {
        guard let date = parse(day) else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "EEE"
        return formatter.string(from: date).replacingOccurrences(of: "星期", with: "周")
    }

    static func parse(_ day: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: day)
    }
}

#Preview {
    HomeView(onOpenSidebar: {})
        .environment(Store())
}
