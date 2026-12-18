import SwiftUI

// MARK: - 月历卡（热力图式）
/// 参考：侧边抽屉顶部 —— 英文月份标题 + 7 列热力图网格（无日期数字，方格按当日记账笔数深浅着色）+ 底部三栏统计。
/// 数据来自 Store：calendarStats(month:)。
struct CalendarCard: View {
    @Environment(Store.self) private var store

    var body: some View {
        let snapshot = makeSnapshot()
        ContentCard(padding: 12) {
            VStack(alignment: .leading, spacing: 12) {
                header(snapshot)
                dayGrid(snapshot)
                SubtleDivider()
                statsBar(snapshot)
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: 顶部标题 + 本月标记
    private func header(_ snapshot: CalendarSnapshot) -> some View {
        HStack(alignment: .center, spacing: Theme.Spacing.s) {
            Text(snapshot.monthTitle)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Text("本月")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.accent.opacity(0.12), in: Capsule())
                .accessibilityLabel("当前显示本月")
        }
    }

    // MARK: 热力图网格（7 列，无数字，按笔数深浅）
    private func dayGrid(_ snapshot: CalendarSnapshot) -> some View {
        let blankCount = leadingBlankCount(for: snapshot.month)
        let dayCount = daysInCurrentMonth(for: snapshot.month)
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(0..<blankCount, id: \.self) { _ in
                RoundedRectangle(cornerRadius: cellCornerRadius, style: .continuous)
                    .fill(.clear)
                    .frame(height: cellSize)
            }
            ForEach(1...dayCount, id: \.self) { day in
                dayHeatCell(day, snapshot: snapshot)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func dayHeatCell(_ day: Int, snapshot: CalendarSnapshot) -> some View {
        let count = snapshot.counts[day] ?? 0
        let isToday = day == snapshot.todayDay
        return RoundedRectangle(cornerRadius: cellCornerRadius, style: .continuous)
            .fill(heatColor(count: count, maxCount: snapshot.maxCount))
            .frame(height: cellSize)
            .overlay(
                RoundedRectangle(cornerRadius: cellCornerRadius, style: .continuous)
                    .strokeBorder(isToday ? Theme.accent : .clear, lineWidth: 1.5)
            )
            .accessibilityLabel(
                accessibilityLabel(
                    for: day,
                    count: count,
                    isToday: isToday,
                    monthNumber: snapshot.monthNumber
                )
            )
    }

    /// 0 笔 = 浅灰底；1 笔起按笔数分档加深（accent 透明度梯度）
    private func heatColor(count: Int, maxCount: Int) -> Color {
        if count <= 0 { return Color(.secondarySystemFill) }
        let ratio = min(1.0, Double(count) / Double(maxCount))
        // 低保底 0.25，最高 1.0
        let opacity = 0.25 + 0.75 * ratio
        return Theme.accent.opacity(opacity)
    }

    private func accessibilityLabel(
        for day: Int,
        count: Int,
        isToday: Bool,
        monthNumber: Int
    ) -> String {
        var parts = ["\(monthNumber)月\(day)日"]
        if isToday { parts.append("今天") }
        parts.append(count > 0 ? "记账 \(count) 笔" : "无记账")
        return parts.joined(separator: "，")
    }

    // MARK: 底部三栏统计
    private func statsBar(_ snapshot: CalendarSnapshot) -> some View {
        HStack(spacing: 0) {
            statItem(title: "累计天数", value: "\(snapshot.totalRecordDays)")
            statDivider
            statItem(title: "累计笔数", value: "\(snapshot.totalRecordCount)")
            statDivider
            statItem(title: "连续天数", value: "\(snapshot.consecutiveDays)")
        }
    }

    private func statItem(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.weight(.bold))
                .foregroundStyle(.primary)
                .monospacedDigit()
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var statDivider: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.15))
            .frame(width: 1, height: 24)
    }

    // MARK: - 派生数据
    private func makeSnapshot() -> CalendarSnapshot {
        let now = Date()
        let month = AppDate.monthString(now)
        let stats = store.calendarStats(month: month, now: now)
        let parts = month.split(separator: "-")
        let monthNumber: Int
        let monthTitle: String
        if parts.count == 2, let parsedMonth = Int(parts[1]) {
            monthNumber = parsedMonth
            monthTitle = "\(parts[0])年\(parsedMonth)月"
        } else {
            monthNumber = 0
            monthTitle = month
        }
        return CalendarSnapshot(
            month: month,
            monthNumber: monthNumber,
            monthTitle: monthTitle,
            counts: stats.dailyCounts,
            maxCount: max(1, stats.dailyCounts.values.max() ?? 1),
            todayDay: todayDay(in: month, now: now),
            totalRecordDays: stats.totalRecordDays,
            totalRecordCount: stats.totalRecordCount,
            consecutiveDays: stats.consecutiveDays
        )
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.fixed(cellSize), spacing: 4), count: 7)
    }

    /// 方格尺寸；固定列宽与高度一致，保持正方形。
    private var cellSize: CGFloat { 22 }

    private var cellCornerRadius: CGFloat { 5 }

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1 // 周日开头
        return cal
    }

    private func monthDate(for month: String) -> Date {
        AppDate.parseMonth(month) ?? Date()
    }

    private func daysInCurrentMonth(for month: String) -> Int {
        calendar.range(of: .day, in: .month, for: monthDate(for: month))?.count ?? 30
    }

    /// 当月第一天是周几（周日=1），前面需要留的空格数。
    private func leadingBlankCount(for month: String) -> Int {
        let weekday = calendar.component(.weekday, from: monthDate(for: month))
        return (weekday - calendar.firstWeekday + 7) % 7
    }

    private func todayDay(in month: String, now: Date) -> Int {
        guard AppDate.monthString(now) == month else { return -1 }
        return calendar.component(.day, from: now)
    }
}

private struct CalendarSnapshot {
    let month: String
    let monthNumber: Int
    let monthTitle: String
    let counts: [Int: Int]
    let maxCount: Int
    let todayDay: Int
    let totalRecordDays: Int
    let totalRecordCount: Int
    let consecutiveDays: Int
}

#Preview {
    CalendarCard()
        .environment(Store())
        .padding()
}
