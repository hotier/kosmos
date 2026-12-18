import Foundation

/// 生成给模型 Prompt 使用的日期速查目录。
enum AssistantPromptBuilder {
    static func makeDateCatalog(now: Date) -> String {
        let ranges = [
            ("today", "今天"),
            ("yesterday", "昨天"),
            ("this_week", "本周"),
            ("last_week", "上周"),
            ("this_month", "本月"),
            ("last_month", "上个月"),
            ("next_month", "下个月"),
            ("this_year", "今年"),
            ("last_year", "去年"),
        ].compactMap { code, label -> String? in
            guard let range = AgentDateResolver.range(
                period: code,
                start: nil,
                end: nil,
                now: now
            ) else {
                return nil
            }
            return "\(label)=\(code):\(range.start)~\(range.end)"
        }.joined(separator: "；")
        let twoMonthsAgo = monthRange(offset: -2, now: now).map { range in
            "；上上个月:\(range.start)~\(range.end)"
        } ?? ""
        let twoMonthsLater = monthRange(offset: 2, now: now).map { range in
            "；下下个月:\(range.start)~\(range.end)"
        } ?? ""
        let rollingPeriods = "最近7天=last_7_days；最近30天=last_30_days；"
            + "最近90天=last_90_days；最近3个月=last_3_months；"
            + "最近6个月=last_6_months；最近12个月=last_12_months"
        return "\(ranges)\(twoMonthsAgo)\(twoMonthsLater)\n"
            + "\(rollingPeriods)"
    }

    private static func monthRange(offset: Int, now: Date) -> (start: String, end: String)? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let currentMonth = calendar.date(
            from: DateComponents(year: components.year, month: components.month, day: 1)
        ), let target = calendar.date(byAdding: .month, value: offset, to: currentMonth),
            let days = calendar.range(of: .day, in: .month, for: target)?.count else {
            return nil
        }
        let year = calendar.component(.year, from: target)
        let month = calendar.component(.month, from: target)
        return (
            String(format: "%04d-%02d-01", year, month),
            String(format: "%04d-%02d-%02d", year, month, days)
        )
    }
}
