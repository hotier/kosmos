import SwiftUI

// MARK: - 月历卡
/// 参考图2顶部：当月标题 + 7 列日期网格（有记账的日子带浅色圆点，今天标"今"）
/// + 底部三栏统计（记录天数 / 总记录 / 连续天数）。
/// 数据全部来自 Store：recordedDays(month:)、totalRecordDays、totalRecordCount、consecutiveDays()。
struct CalendarCard: View {
    @Environment(Store.self) private var store

    var body: some View {
        ContentCard(radius: Theme.Radius.card, padding: 16) {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                header
                weekdayRow
                dayGrid
                Divider()
                statsBar
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: 顶部标题
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Image(systemName: "calendar")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.accent)
            Text(monthTitle)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Text("记账日历")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: 星期表头
    private var weekdayRow: some View {
        HStack(spacing: 0) {
            ForEach(weekdaySymbols, id: \.self) { symbol in
                Text(symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: 日期网格
    private var dayGrid: some View {
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(0..<leadingBlankCount, id: \.self) { _ in
                Color.clear.frame(height: cellSize)
            }
            ForEach(1...daysInCurrentMonth, id: \.self) { day in
                dayCell(day)
            }
        }
    }

    private func dayCell(_ day: Int) -> some View {
        let hasRecord = recordedDays.contains(day)
        let isToday = day == todayDay
        return ZStack {
            if hasRecord {
                Circle()
                    .fill(Theme.accent.opacity(0.16))
            }
            if isToday {
                Circle()
                    .strokeBorder(Theme.accent, lineWidth: 1.5)
            }
            Text("\(day)")
                .font(.callout.weight(isToday ? .bold : .regular))
                .foregroundStyle(isToday ? Theme.accent : (hasRecord ? .primary : .secondary))
        }
        .frame(width: cellSize, height: cellSize)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            if hasRecord {
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 4, height: 4)
                    .offset(y: 2)
            }
        }
        .accessibilityLabel(accessibilityLabel(for: day, hasRecord: hasRecord, isToday: isToday))
    }

    private func accessibilityLabel(for day: Int, hasRecord: Bool, isToday: Bool) -> String {
        var parts = ["\(monthNumber)月\(day)日"]
        if isToday { parts.append("今天") }
        if hasRecord { parts.append("有记账") }
        return parts.joined(separator: "，")
    }

    // MARK: 底部三栏统计
    private var statsBar: some View {
        HStack(spacing: 0) {
            statItem(title: "记录天数", value: "\(store.totalRecordDays)", unit: "天")
            statDivider
            statItem(title: "总记录", value: "\(store.totalRecordCount)", unit: "笔")
            statDivider
            statItem(title: "连续天数", value: "\(store.consecutiveDays())", unit: "天")
        }
    }

    private func statItem(title: String, value: String, unit: String) -> some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Theme.accent)
                    .monospacedDigit()
                Text(unit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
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
            .frame(width: 1, height: 28)
    }

    // MARK: - 派生数据（body 外计算）
    private var currentMonth: String { store.currentMonth() }

    private var monthTitle: String { MonthFormatter.display(currentMonth) }

    private var monthNumber: Int {
        Int(currentMonth.split(separator: "-").last ?? "") ?? 1
    }

    private var recordedDays: Set<Int> { store.recordedDays(month: currentMonth) }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
    }

    private var cellSize: CGFloat { 34 }

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1 // 周日开头
        return cal
    }

    private var monthDate: Date {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        return formatter.date(from: currentMonth) ?? Date()
    }

    private var daysInCurrentMonth: Int {
        calendar.range(of: .day, in: .month, for: monthDate)?.count ?? 30
    }

    /// 当月第一天是周几（周日=1），前面需要留的空格数。
    private var leadingBlankCount: Int {
        let weekday = calendar.component(.weekday, from: monthDate)
        return (weekday - calendar.firstWeekday + 7) % 7
    }

    private var todayDay: Int {
        guard store.monthKey(todayString) == currentMonth else { return -1 }
        return calendar.component(.day, from: Date())
    }

    private var todayString: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private var weekdaySymbols: [String] {
        ["日", "一", "二", "三", "四", "五", "六"]
    }
}

#Preview {
    CalendarCard()
        .environment(Store())
        .padding()
}
