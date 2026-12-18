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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var period: StatsPeriod = .month
    @State private var anchorMonth: String = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"; return f.string(from: Date())
    }()
    @State private var anchorYear: Int = Calendar(identifier: .gregorian).component(.year, from: Date())
    @State private var anchorWeek: Date = Date()
    @State private var customStart: Date = Date()
    @State private var customEnd: Date = Date()
    @State private var draftCustomStart: Date = Date()
    @State private var draftCustomEnd: Date = Date()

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
    private var dailyPoints: [(date: Date, amount: Int)] {
        dailySeries.compactMap { item in
            guard let date = AppDate.parseDay(item.day) else { return nil }
            return (date, item.amount)
        }
    }
    private var trendTickDates: [Date] {
        let points = dailyPoints
        let maximum = dynamicTypeSize.isAccessibilitySize
            ? 4
            : (points.count <= 7 ? 7 : 6)
        return StatsTrendAxis.tickIndices(
            count: points.count,
            maximum: maximum
        ).compactMap { index in
            points.indices.contains(index) ? points[index].date : nil
        }
    }
    private var trendDomain: ClosedRange<Date> {
        let points = dailyPoints
        guard let start = points.first?.date else {
            let now = Date()
            return now...now
        }
        let end = points.last?.date ?? start
        let calendar = Calendar(identifier: .gregorian)
        let upperBound = calendar.date(byAdding: .day, value: 1, to: end) ?? end
        return start...upperBound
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
                .sharedBackgroundVisibility(.hidden)
        }
        .sheet(isPresented: $showCustomPicker) { customPicker }
    }

    // MARK: - 账本选择（右上角）
    private var bookMenu: some View {
        BookSwitcherButton()
    }

    // MARK: - 周期 Tab
    private var periodBar: some View {
        Picker("统计周期", selection: periodSelection) {
            ForEach(StatsPeriod.allCases) { p in
                Text(p.rawValue).tag(p)
            }
        }
        .pickerStyle(.segmented)
        .padding(.top, Theme.Spacing.s)
    }

    private var periodSelection: Binding<StatsPeriod> {
        Binding(
            get: { period },
            set: { newValue in
                if newValue == .custom {
                    presentCustomPicker()
                } else {
                    period = newValue
                }
            }
        )
    }

    // MARK: - 日期翻页
    private var datePager: some View {
        HStack {
            if period != .custom {
                Button { step(-1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("上一个")
            }

            Spacer()
            if period == .custom {
                Button {
                    presentCustomPicker()
                } label: {
                    HStack(spacing: 6) {
                        Text(range.label)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Image(systemName: "calendar")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("修改自定义日期范围，当前 \(range.label)")
            } else {
                Text(range.label)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .frame(minHeight: 44)
            }
            Spacer()

            if period != .custom {
                Button { step(1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("下一个")
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - 三栏汇总
    private var summaryCard: some View {
        ContentCard {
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
        ContentCard {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.Spacing.s) {
                        Text("分类构成").font(.headline)
                        Spacer(minLength: Theme.Spacing.s)
                        typePicker
                            .frame(width: 160)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("分类构成").font(.headline)
                        typePicker
                            .frame(maxWidth: .infinity)
                    }
                }

                if total <= 0 {
                    emptyDonut
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 18) {
                            compositionChart
                            compositionLegend
                        }

                        VStack(alignment: .leading, spacing: 16) {
                            compositionChart
                                .frame(maxWidth: .infinity)
                            compositionLegend
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
    }

    private var typePicker: some View {
        Picker("类型", selection: $type) {
            Text("支出").tag(TxType.expense)
            Text("收入").tag(TxType.income)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var compositionChart: some View {
        Chart(byCategory.indices, id: \.self) { index in
            SectorMark(
                angle: .value("金额", byCategory[index].amount),
                innerRadius: .ratio(0.64),
                angularInset: 2
            )
            .cornerRadius(4)
            .foregroundStyle(Theme.categoryColor(byCategory[index].category?.id ?? "other"))
        }
        .frame(width: 140, height: 140)
        .chartLegend(.hidden)
        .overlay {
            VStack(spacing: 2) {
                Text(type.displayName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("¥\(Money.display(total))")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(type.displayName)合计 \(Money.grouped(total)) 元")
    }

    private var compositionLegend: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(byCategory.prefix(5), id: \.category) { item in
                HStack(spacing: 6) {
                    Circle()
                        .fill(Theme.categoryColor(item.category?.id ?? "other"))
                        .frame(width: 8, height: 8)
                    Text(item.category?.name ?? "未分类")
                        .font(.caption)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("¥\(Money.display(item.amount))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(minWidth: 140, alignment: .leading)
    }

    private var emptyDonut: some View {
        HStack {
            Spacer()
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.15), lineWidth: 22).frame(width: 140, height: 140)
                VStack(spacing: 2) {
                    Text(type.displayName).font(.caption2).foregroundStyle(.secondary)
                    Text("暂无记录").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("暂无\(type.displayName)记录")
    }

    // MARK: - 每日趋势柱状
    private var trendCard: some View {
        ContentCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("每日\(type.displayName)趋势").font(.headline)
                if dailySeries.allSatisfy({ $0.amount == 0 }) {
                    ContentUnavailableView {
                        Label("暂无\(type.displayName)趋势", systemImage: "chart.bar.xaxis")
                    } description: {
                        Text("当前区间内还没有\(type.displayName)记录")
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)
                } else {
                    Chart(dailyPoints, id: \.date) { item in
                        BarMark(
                            x: .value("日期", item.date),
                            y: .value("金额", Double(item.amount) / 100)
                        )
                        .foregroundStyle(type == .expense ? Theme.expense.gradient : Theme.income.gradient)
                        .cornerRadius(3)
                    }
                    .frame(height: 160)
                    .chartXScale(domain: trendDomain)
                    .chartXAxis {
                        AxisMarks(values: trendTickDates) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let date = value.as(Date.self) {
                                    Text(trendAxisLabel(date))
                                        .font(.caption2)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 单笔排行
    private var topCard: some View {
        ContentCard {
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
                            let m = tx.merchantOrNote
                            if !m.isEmpty {
                                Text(m).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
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
        ContentCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("账单汇总").font(.headline)
                if byCategory.isEmpty {
                    ContentUnavailableView {
                        Label("暂无账单明细", systemImage: "list.bullet.rectangle")
                    } description: {
                        Text("当前区间内还没有可汇总的\(type.displayName)记录")
                    }
                    .frame(maxWidth: .infinity)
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
                DatePicker("开始", selection: $draftCustomStart, displayedComponents: .date)
                DatePicker("结束", selection: $draftCustomEnd, displayedComponents: .date)
            }
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .navigationTitle("自定义区间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { cancelCustomPicker() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { confirmCustomPicker() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 逻辑
    private func presentCustomPicker() {
        draftCustomStart = customStart
        draftCustomEnd = customEnd
        showCustomPicker = true
    }

    private func cancelCustomPicker() {
        draftCustomStart = customStart
        draftCustomEnd = customEnd
        showCustomPicker = false
    }

    private func confirmCustomPicker() {
        customStart = draftCustomStart
        customEnd = draftCustomEnd
        period = .custom
        showCustomPicker = false
    }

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

    private func trendAxisLabel(_ date: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let month = components.month ?? 0
        let day = components.day ?? 0

        switch period {
        case .month, .week:
            return "\(day)日"
        case .year:
            return "\(month)月"
        case .custom:
            let startYear = AppDate.parseDay(range.start).map { calendar.component(.year, from: $0) }
            let endYear = AppDate.parseDay(range.end).map { calendar.component(.year, from: $0) }
            if startYear != endYear {
                return String(format: "%02d/%02d", (components.year ?? 0) % 100, month)
            }
            return "\(month)/\(day)"
        }
    }
}
