import SwiftUI
import Charts

// MARK: - 统计周期
enum StatsPeriod: String, CaseIterable, Identifiable, Hashable {
    case week = "周"
    case month = "月"
    case year = "年"
    case custom = "自定义"
    var id: String { rawValue }
}

// MARK: - 统计页（蓝白布局，参考「咔皮记账」统计）
// 周期 Tab（周/月/年/自定义）→ 日期翻页 → 支出/收入/结余三栏 → 分类构成环形 → 每日趋势柱状
// → 单笔排行 → 账单汇总。右上角为账本选择菜单。
// 注意：本视图不自带 NavigationStack，由外部（fullScreenCover）统一提供，避免双层玻璃/导航。
struct StatsView: View {
    @Environment(Store.self) private var store

    @State private var period: StatsPeriod = .month
    @State private var anchorMonth: String = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"; return f.string(from: Date())
    }()
    @State private var anchorYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())
    @State private var anchorWeek: Date = Date()
    @State private var customStart: Date = Date()
    @State private var customEnd: Date = Date()

    @State private var type: TxType = .expense
    @State private var showCustomPicker = false

    // MARK: - 区间计算
    private var range: (start: String, end: String, label: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let cal = Calendar(identifier: .gregorian)
        switch period {
        case .month:
            let mf = DateFormatter(); mf.dateFormat = "yyyy-MM"
            let label = MonthFormatter.display(anchorMonth)
            let start = anchorMonth + "-01"
            let days = cal.range(of: .day, in: .month, for: mf.date(from: anchorMonth) ?? Date())?.count ?? 28
            let end = String(format: "\(anchorMonth)-%02d", days)
            return (start, end, label)
        case .year:
            return ("\(anchorYear)-01-01", "\(anchorYear)-12-31", "\(anchorYear)年")
        case .week:
            let interval = cal.dateInterval(of: .weekOfYear, for: anchorWeek) ?? DateInterval(start: anchorWeek, duration: 0)
            let start = f.string(from: interval.start)
            let end = f.string(from: interval.end.addingTimeInterval(-1))
            let mf = DateFormatter(); mf.dateFormat = "M月d日"; mf.locale = Locale(identifier: "zh_CN")
            return (start, end, "\(mf.string(from: interval.start)) - \(mf.string(from: interval.end.addingTimeInterval(-1)))")
        case .custom:
            let start = min(customStart, customEnd)
            let end = max(customStart, customEnd)
            let df = DateFormatter(); df.dateFormat = "M月d日"; df.locale = Locale(identifier: "zh_CN")
            return (f.string(from: start), f.string(from: end), "\(df.string(from: start)) - \(df.string(from: end))")
        }
    }

    private var summary: (income: Int, expense: Int) { store.summary(start: range.start, end: range.end) }
    private var byCategory: [(category: Category?, amount: Int)] {
        store.categoryBreakdown(start: range.start, end: range.end, type: type)
    }
    private var total: Int { byCategory.reduce(0) { $0 + $1.amount } }
    private var dailySeries: [(day: String, amount: Int)] {
        store.dailySeries(start: range.start, end: range.end, type: type)
    }
    private var topItems: [Transaction] {
        store.topTransactions(start: range.start, end: range.end, type: type, limit: 5)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                periodBar
                datePager
                summaryCard
                compositionCard
                trendCard
                if !topItems.isEmpty { topCard }
                breakdownCard
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.xl)
        }
        .scrollIndicators(.hidden)
        .background(Theme.pageBackground.ignoresSafeArea())
        .navigationTitle("统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { bookMenu }
        }
        .sheet(isPresented: $showCustomPicker) { customPicker }
        .onChange(of: period) { _, newValue in
            if newValue == .custom { showCustomPicker = true }
        }
    }

    // MARK: - 账本选择（右上角）
    private var bookMenu: some View {
        GlassMenuButton(items: store.books.map { book in
            GlassMenuItem(title: book.name, systemImage: book.icon, isSelected: book.id == store.currentBookId) {
                store.switchBook(book.id)
            }
        }, showsBackground: false) {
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

    // MARK: - 周期 Tab
    private var periodBar: some View {
        Picker("统计周期", selection: $period) {
            ForEach(StatsPeriod.allCases) { p in
                Text(p.rawValue).tag(p)
            }
        }
        .pickerStyle(.segmented)
        .padding(.top, Theme.Spacing.s)
    }

    // MARK: - 日期翻页
    private var datePager: some View {
        HStack {
            Button { step(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上一个")

            Spacer()
            Text(range.label)
                .font(.headline)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .contentTransition(.numericText())
            Spacer()

            Button { step(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下一个")
        }
        .padding(.vertical, 4)
    }

    // MARK: - 三栏汇总
    private var summaryCard: some View {
        ContentCard(radius: 18, padding: 18) {
            HStack(spacing: 0) {
                sumColumn("支出", summary.expense, Theme.expense)
                dividerLine
                sumColumn("收入", summary.income, Theme.income)
                dividerLine
                sumColumn("结余", summary.income - summary.expense, Theme.accent)
            }
        }
    }

    private func sumColumn(_ title: String, _ cents: Int, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text("¥\(Money.grouped(cents))")
                .font(.headline.weight(.bold))
                .foregroundStyle(color)
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(Money.grouped(cents)) 元")
    }

    private var dividerLine: some View {
        Rectangle().fill(Color.secondary.opacity(0.18)).frame(width: 0.6, height: 32)
    }

    // MARK: - 分类构成（环形 + 支出/收入切换）
    private var compositionCard: some View {
        ContentCard(radius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("分类构成").font(.headline)
                    Spacer()
                    Picker("类型", selection: $type) {
                        Text("支出").tag(TxType.expense)
                        Text("收入").tag(TxType.income)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 140)
                }

                if total <= 0 {
                    emptyDonut
                } else {
                    HStack(spacing: 18) {
                        Chart(byCategory.indices, id: \.self) { i in
                            SectorMark(
                                angle: .value("金额", byCategory[i].amount),
                                innerRadius: .ratio(0.64),
                                angularInset: 2
                            )
                            .cornerRadius(4)
                            .foregroundStyle(Theme.categoryColor(byCategory[i].category?.id ?? "other"))
                        }
                        .frame(width: 140, height: 140)
                        .chartLegend(.hidden)
                        .overlay {
                            VStack(spacing: 2) {
                                Text(type == .expense ? "支出" : "收入").font(.caption2).foregroundStyle(.secondary)
                                Text("¥\(Money.display(total))").font(.caption.weight(.bold)).monospacedDigit()
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(byCategory.prefix(5), id: \.category) { item in
                                HStack(spacing: 6) {
                                    Circle().fill(Theme.categoryColor(item.category?.id ?? "other")).frame(width: 8, height: 8)
                                    Text(item.category?.name ?? "未分类").font(.caption).lineLimit(1)
                                    Spacer()
                                    Text("¥\(Money.display(item.amount))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var emptyDonut: some View {
        HStack {
            Spacer()
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.15), lineWidth: 22).frame(width: 140, height: 140)
                VStack(spacing: 2) {
                    Text(type == .expense ? "支出" : "收入").font(.caption2).foregroundStyle(.secondary)
                    Text("暂无数据").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 10)
    }

    // MARK: - 每日趋势柱状
    private var trendCard: some View {
        ContentCard(radius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("每日\(type.displayName)趋势").font(.headline)
                if dailySeries.allSatisfy({ $0.amount == 0 }) {
                    Text("暂无数据").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Chart(dailySeries, id: \.day) { item in
                        BarMark(
                            x: .value("日", shortDay(item.day)),
                            y: .value("金额", Double(item.amount) / 100)
                        )
                        .foregroundStyle(type == .expense ? Theme.expense.gradient : Theme.income.gradient)
                        .cornerRadius(3)
                    }
                    .frame(height: 160)
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 5)) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let s = value.as(String.self) { Text(s).font(.caption2) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 单笔排行
    private var topCard: some View {
        ContentCard(radius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("单笔\(type.displayName)排行").font(.headline)
                ForEach(Array(topItems.enumerated()), id: \.element.id) { index, tx in
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.category(tx.categoryId)?.name ?? "未分类").font(.subheadline)
                            if let note = tx.note, !note.isEmpty {
                                Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("¥\(Money.display(tx.amountCents))")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.color(for: tx.type))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: - 账单汇总（分类明细）
    private var breakdownCard: some View {
        ContentCard(radius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text("账单汇总").font(.headline)
                if byCategory.isEmpty {
                    Text("暂无数据").font(.caption).foregroundStyle(.secondary).padding(.vertical, 20)
                } else {
                    ForEach(Array(byCategory.enumerated()), id: \.offset) { _, item in
                        let ratio = total > 0 ? Int((Double(item.amount) / Double(total) * 100).rounded()) : 0
                        HStack(spacing: 10) {
                            Circle().fill(Theme.categoryColor(item.category?.id ?? "other")).frame(width: 10, height: 10)
                            Text(item.category?.name ?? "未分类")
                            Spacer()
                            Text("¥\(Money.grouped(item.amount))").monospacedDigit().foregroundStyle(.secondary)
                            Text("\(ratio)%").font(.caption).foregroundStyle(.tertiary).frame(width: 44, alignment: .trailing).monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    // MARK: - 自定义区间选择
    private var customPicker: some View {
        NavigationStack {
            Form {
                DatePicker("开始", selection: $customStart, displayedComponents: .date)
                DatePicker("结束", selection: $customEnd, displayedComponents: .date)
            }
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .navigationTitle("自定义区间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showCustomPicker = false }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - 逻辑
    private func step(_ direction: Int) {
        let cal = Calendar(identifier: .gregorian)
        switch period {
        case .month:
            let f = DateFormatter(); f.dateFormat = "yyyy-MM"
            if let d = f.date(from: anchorMonth),
               let next = cal.date(byAdding: .month, value: direction, to: d) {
                anchorMonth = f.string(from: next)
            }
        case .year:
            anchorYear += direction
        case .week:
            anchorWeek = cal.date(byAdding: .weekOfYear, value: direction, to: anchorWeek) ?? anchorWeek
        case .custom:
            break
        }
    }

    private func shortDay(_ day: String) -> String {
        let parts = day.split(separator: "-")
        guard parts.count == 3, let d = Int(parts[2]) else { return day }
        return "\(d)日"
    }
}
