import Foundation

struct AgentDateRange: Equatable, Sendable {
    let start: String
    let end: String
}

/// Assistant 日期区间解析：把明确的时间说法或 period 枚举转换为确定起止日期。
enum AgentDateResolver {
    private enum Period: Hashable {
        case today
        case yesterday
        case thisWeek
        case lastWeek
        case thisMonth
        case lastMonth
        case nextMonth
        case thisYear
        case lastYear
        case last7Days
        case last30Days
        case last90Days
        case last3Months
        case last6Months
        case last12Months
    }

    static func range(inQuestion question: String, now: Date = Date()) -> AgentDateRange? {
        guard let period = singlePeriod(in: question) else { return nil }
        return resolve(period, now: now)
    }

    static func range(period: String?, start: String?, end: String?,
                      now: Date = Date()) -> AgentDateRange? {
        if let period, let resolved = self.period(from: period) {
            return resolve(resolved, now: now)
        }
        guard let start, let end, start.count == 10, end.count == 10,
              AppDate.parseDay(start) != nil, AppDate.parseDay(end) != nil,
              start <= end else {
            return nil
        }
        return AgentDateRange(start: start, end: end)
    }

    private static func period(from raw: String) -> Period? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "today": return .today
        case "yesterday": return .yesterday
        case "this_week": return .thisWeek
        case "last_week": return .lastWeek
        case "this_month": return .thisMonth
        case "last_month": return .lastMonth
        case "next_month": return .nextMonth
        case "this_year": return .thisYear
        case "last_year": return .lastYear
        case "last_7_days": return .last7Days
        case "last_30_days": return .last30Days
        case "last_90_days": return .last90Days
        case "last_3_months": return .last3Months
        case "last_6_months": return .last6Months
        case "last_12_months": return .last12Months
        default: return nil
        }
    }

    private static func singlePeriod(in question: String) -> Period? {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }

        var found = Set<Period>()
        let hasSpecificDay = q.range(of: #"([0-9]+|[一二三四五六七八九十]+)[号日]"#,
                                     options: .regularExpression) != nil
        let hasPartialMonth = hasSpecificDay || ["底", "初", "上旬", "中旬", "下旬", "上半月", "下半月", "以来", "至今"]
            .contains(where: q.contains)
        let hasSpecificWeekday = q.range(of: #"(周|星期)[一二三四五六日天]"#,
                                         options: .regularExpression) != nil
            || q.contains("周末")
        let hasPartialYear = q.contains("月")
            || ["底", "初", "上旬", "中旬", "下旬", "以来", "至今", "之前", "以后"]
                .contains(where: q.contains)

        if !hasPartialMonth, !q.contains("上上个月"), !q.contains("上上月"),
           q.contains("上个月") || q.contains("上月") { found.insert(.lastMonth) }
        if !hasPartialMonth, q.contains("这个月") || q.contains("本月") { found.insert(.thisMonth) }
        if !hasPartialMonth, q.contains("下个月") || q.contains("下月") { found.insert(.nextMonth) }
        if !hasPartialYear, q.contains("去年") { found.insert(.lastYear) }
        if !hasPartialYear, q.contains("今年") || q.contains("本年") { found.insert(.thisYear) }
        if !hasSpecificWeekday,
           q.contains("上周") || q.contains("上星期") || q.contains("上个星期") { found.insert(.lastWeek) }
        if !hasSpecificWeekday,
           q.contains("本周") || q.contains("这周") || q.contains("本星期") || q.contains("这个星期") {
            found.insert(.thisWeek)
        }
        if q.contains("昨天") || q.contains("昨日") { found.insert(.yesterday) }
        if q.contains("今天") || q.contains("今日") { found.insert(.today) }
        if q.contains("最近7天") || q.contains("最近七天") || q.contains("近7天") || q.contains("近七天") {
            found.insert(.last7Days)
        }
        if q.contains("最近30天") || q.contains("最近三十天") || q.contains("近30天") || q.contains("近三十天") {
            found.insert(.last30Days)
        }
        if q.contains("最近90天") || q.contains("最近九十天") || q.contains("近90天") || q.contains("近九十天") {
            found.insert(.last90Days)
        }
        if q.contains("最近3个月") || q.contains("最近三个月") || q.contains("近3个月")
            || q.contains("近三个月") {
            found.insert(.last3Months)
        }
        if q.contains("最近6个月") || q.contains("最近六个月") || q.contains("近6个月")
            || q.contains("近六个月") {
            found.insert(.last6Months)
        }
        if q.contains("最近12个月") || q.contains("最近十二个月") || q.contains("近12个月")
            || q.contains("近十二个月") {
            found.insert(.last12Months)
        }
        return found.count == 1 ? found.first : nil
    }

    private static func resolve(_ period: Period, now: Date) -> AgentDateRange {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        calendar.firstWeekday = 2
        let today = calendar.startOfDay(for: now)

        switch period {
        case .today:
            return sameDay(today, calendar: calendar)
        case .yesterday:
            let date = calendar.date(byAdding: .day, value: -1, to: today) ?? today
            return sameDay(date, calendar: calendar)
        case .thisWeek:
            let monday = startOfWeek(containing: today, calendar: calendar)
            return AgentDateRange(start: format(monday, calendar: calendar),
                                  end: format(today, calendar: calendar))
        case .lastWeek:
            let thisMonday = startOfWeek(containing: today, calendar: calendar)
            let lastMonday = calendar.date(byAdding: .day, value: -7, to: thisMonday) ?? thisMonday
            let lastSunday = calendar.date(byAdding: .day, value: 6, to: lastMonday) ?? lastMonday
            return AgentDateRange(start: format(lastMonday, calendar: calendar),
                                  end: format(lastSunday, calendar: calendar))
        case .thisMonth:
            let start = startOfMonth(containing: today, calendar: calendar)
            return AgentDateRange(start: format(start, calendar: calendar),
                                  end: format(today, calendar: calendar))
        case .lastMonth:
            let thisStart = startOfMonth(containing: today, calendar: calendar)
            let start = calendar.date(byAdding: .month, value: -1, to: thisStart) ?? thisStart
            let end = calendar.date(byAdding: .day, value: -1, to: thisStart) ?? thisStart
            return AgentDateRange(start: format(start, calendar: calendar),
                                  end: format(end, calendar: calendar))
        case .nextMonth:
            let thisStart = startOfMonth(containing: today, calendar: calendar)
            let start = calendar.date(byAdding: .month, value: 1, to: thisStart) ?? thisStart
            let afterNext = calendar.date(byAdding: .month, value: 2, to: thisStart) ?? thisStart
            let end = calendar.date(byAdding: .day, value: -1, to: afterNext) ?? start
            return AgentDateRange(start: format(start, calendar: calendar),
                                  end: format(end, calendar: calendar))
        case .thisYear:
            let start = startOfYear(containing: today, calendar: calendar)
            return AgentDateRange(start: format(start, calendar: calendar),
                                  end: format(today, calendar: calendar))
        case .lastYear:
            let thisStart = startOfYear(containing: today, calendar: calendar)
            let start = calendar.date(byAdding: .year, value: -1, to: thisStart) ?? thisStart
            let end = calendar.date(byAdding: .day, value: -1, to: thisStart) ?? thisStart
            return AgentDateRange(start: format(start, calendar: calendar),
                                  end: format(end, calendar: calendar))
        case .last7Days:
            return rollingDays(7, endingAt: today, calendar: calendar)
        case .last30Days:
            return rollingDays(30, endingAt: today, calendar: calendar)
        case .last90Days:
            return rollingDays(90, endingAt: today, calendar: calendar)
        case .last3Months:
            return rollingMonths(3, endingAt: today, calendar: calendar)
        case .last6Months:
            return rollingMonths(6, endingAt: today, calendar: calendar)
        case .last12Months:
            return rollingMonths(12, endingAt: today, calendar: calendar)
        }
    }

    private static func rollingDays(
        _ dayCount: Int,
        endingAt today: Date,
        calendar: Calendar
    ) -> AgentDateRange {
        let start = calendar.date(byAdding: .day, value: -(dayCount - 1), to: today) ?? today
        return AgentDateRange(start: format(start, calendar: calendar),
                              end: format(today, calendar: calendar))
    }

    private static func rollingMonths(
        _ monthCount: Int,
        endingAt today: Date,
        calendar: Calendar
    ) -> AgentDateRange {
        let currentMonth = startOfMonth(containing: today, calendar: calendar)
        let start = calendar.date(byAdding: .month, value: -(monthCount - 1), to: currentMonth)
            ?? currentMonth
        return AgentDateRange(start: format(start, calendar: calendar),
                              end: format(today, calendar: calendar))
    }

    private static func sameDay(_ date: Date, calendar: Calendar) -> AgentDateRange {
        let text = format(date, calendar: calendar)
        return AgentDateRange(start: text, end: text)
    }

    private static func startOfWeek(containing date: Date, calendar: Calendar) -> Date {
        let weekday = calendar.component(.weekday, from: date)
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: date) ?? date
    }

    private static func startOfMonth(containing date: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: 1)) ?? date
    }

    private static func startOfYear(containing date: Date, calendar: Calendar) -> Date {
        let year = calendar.component(.year, from: date)
        return calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? date
    }

    private static func format(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
