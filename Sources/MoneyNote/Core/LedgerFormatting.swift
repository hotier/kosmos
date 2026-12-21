import Foundation

enum Money {
    static func format(_ cents: Int) -> String {
        String(format: "%.2f", Double(cents) / 100)
    }

    static func display(_ cents: Int) -> String {
        let yuan = abs(cents) / 100
        let frac = abs(cents) % 100
        return "\(yuan).\(frac < 10 ? "0" : "")\(frac)"
    }

    static func grouped(_ cents: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter.string(from: NSNumber(value: Double(abs(cents)) / 100)) ?? display(cents)
    }

    /// 带正负号的人民币展示，例如 `-¥1,234.50`；余额、净资产、结余等可为负的金额使用。
    static func currency(_ cents: Int) -> String {
        "\(cents < 0 ? "-" : "")¥\(grouped(cents))"
    }
}

enum MonthFormatter {
    static func display(_ month: String) -> String {
        let parts = month.split(separator: "-")
        guard parts.count == 2, let m = Int(parts[1]) else { return month }
        return "\(parts[0])年\(m)月"
    }
}

enum AppDatePrecision: Equatable, Sendable {
    case day
    case minute
}

struct ParsedAppDate: Equatable, Sendable {
    let date: Date
    let precision: AppDatePrecision
}

enum AppDate {
    private static let transactionDateFormats: [(format: String, precision: AppDatePrecision)] = [
        ("yyyy-M-d H:mm", .minute),
        ("yyyy-M-d", .day),
        ("yyyy/M/d", .day),
        ("yyyy年M月d日", .day),
        ("yyyy-M-d H:mm:ss", .minute),
        ("yyyy/M/d H:mm", .minute),
        ("yyyy/M/d H:mm:ss", .minute),
        ("yyyy年M月d日 H:mm", .minute),
        ("yyyy年M月d日 H:mm:ss", .minute),
        ("yyyy-M-d'T'HH:mm", .minute),
        ("yyyy-M-d'T'HH:mm:ss", .minute),
        ("yyyy-M-d'T'HH:mm:ss.SSS", .minute),
        ("yyyy-M-d'T'HH:mm:ssXXXX", .minute),
        ("yyyy-M-d'T'HH:mm:ss.SSSXXXX", .minute),
        ("yyyy-M-d'T'HH:mm:ssXXXXX", .minute),
        ("yyyy-M-d'T'HH:mm:ss.SSSXXXXX", .minute),
    ]

    static func dayString(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        format("yyyy-MM-dd", date, timeZone: timeZone)
    }

    static func monthString(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        format("yyyy-MM", date, timeZone: timeZone)
    }

    static func minuteString(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        format("yyyy-MM-dd HH:mm", date, timeZone: timeZone)
    }

    static func dayPart(_ dateTime: String) -> String { String(dateTime.prefix(10)) }

    static func timePart(_ dateTime: String) -> String {
        dateTime.count >= 16 ? String(dateTime.suffix(5)) : ""
    }

    /// 严格解析账本中的绝对日期；日期级保留日精度，带时间或时区的输入统一归到分钟。
    static func parseAbsolute(
        _ value: String,
        timeZone: TimeZone = .current
    ) -> ParsedAppDate? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for candidate in transactionDateFormats {
            let formatter = makeFormatter(candidate.format, timeZone: timeZone)
            if let date = formatter.date(from: trimmed) {
                return ParsedAppDate(date: date, precision: candidate.precision)
            }
        }
        return nil
    }

    static func calendarDay(
        from value: String,
        timeZone: TimeZone = .current
    ) -> String? {
        guard let parsed = parseAbsolute(value, timeZone: timeZone) else { return nil }
        return dayString(parsed.date, timeZone: timeZone)
    }

    static func canonicalTransactionString(
        from value: String,
        timeZone: TimeZone = .current
    ) -> String? {
        guard let parsed = parseAbsolute(value, timeZone: timeZone) else { return nil }
        switch parsed.precision {
        case .day:
            return dayString(parsed.date, timeZone: timeZone)
        case .minute:
            return minuteString(parsed.date, timeZone: timeZone)
        }
    }

    static func parseDay(_ value: String) -> Date? {
        parseAbsolute(value)?.date
    }

    static func parseMonth(_ value: String) -> Date? {
        let formatter = makeFormatter("yyyy-MM")
        return formatter.date(from: value)
    }

    static func minute(fromISO iso: String?) -> String? {
        guard let iso, !iso.isEmpty, let date = ISO8601DateFormatter().date(from: iso) else { return nil }
        return minuteString(date)
    }

    private static func makeFormatter(
        _ format: String,
        timeZone: TimeZone = .current
    ) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        formatter.isLenient = false
        return formatter
    }

    private static func format(
        _ format: String,
        _ date: Date,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = makeFormatter(format, timeZone: timeZone)
        return formatter.string(from: date)
    }
}
