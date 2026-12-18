import Foundation

struct AssistantDateExpression: Equatable, Sendable {
    let raw: String
    let location: Int
    let length: Int
    let day: String?
}

enum AssistantDateResolution: Equatable, Sendable {
    case none
    case valid(day: String, raw: String, location: Int, length: Int)
    case invalid([String])
    case multiple([AssistantDateExpression])
}

/// 从用户当前消息中提取“精确到某一天”的日期证据。
/// 无效日期会保留为无效证据，避免调用方忽略后悄悄落到今天。
enum AssistantDatePhraseParser {
    private static let relativeTemporalPatterns: [String] = [
        #"(?:\d+|[零〇一二两三四五六七八九十百千万几半]+)\s*(?:个)?(?:工作日|天|日|周|星期|礼拜|月(?:份)?|年)\s*(?:以后|之后|以前|之前|后|前(?!\s*(?:\d+|[零〇一二两三四五六七八九十百千万几]+)\s*(?:笔|条|个|项|次|名|位|天|日)))"#,
        #"(?:\d+|[零〇一二两三四五六七八九十百千万几半]+)\s*(?:个)?号\s*(?:以后|之后|以前|之前)"#,
        #"\d{4}-\d{1,2}-\d{1,2}\s*(?:以后|之后|以前|之前|后|前)"#,
        #"再过\s*(?:\d+|[零〇一二两三四五六七八九十百千万几半]+)\s*(?:个)?(?:工作日|天|日|周|星期|礼拜|月(?:份)?|年)"#,
    ]

    private static let patterns: [String] = [
        #"(?<!\d)(\d{4})-(\d{2})-(\d{2})(?!\d)"#,
        #"(?<!\d)(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)"#,
        #"(?<!\d)(?:(今年|去年|明年|大前年|前年|大后年|后年)\s*|(\d{4})\s*年\s*)?(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]"#,
        #"(?:(今年|去年|明年|大前年|前年|大后年|后年)\s*|(\d{4})\s*年\s*|((?:[二〇零○一三四五六七八九]{4})\s*年\s*))?([一二两三四五六七八九十]{1,3})\s*月\s*([一二两三四五六七八九十]{1,3})\s*[日号]"#,
        #"(?<!大)(大前天|前天|昨天|昨日|今天|今日)"#,
        #"(?<![\d年月第])(\d{1,2})\s*[日号](?!楼|房|线|店|门|车|单|码|机|池|型|电|衣|鞋|裤|裙|帽|袜)"#,
        #"(?<![\d年月第])([一二两三四五六七八九十]{1,3})\s*[日号](?!楼|房|线|店|门|车|单|码|机|池|型|电|衣|鞋|裤|裙|帽|袜)"#,
    ]

    static func expressions(in raw: String, now: Date = Date()) -> [AssistantDateExpression] {
        let original = raw as NSString
        let masked = NSMutableString(string: raw)
        var result: [AssistantDateExpression] = []

        for pattern in relativeTemporalPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let current = masked as String
            let source = current as NSString
            let matches = regex.matches(
                in: current,
                range: NSRange(location: 0, length: source.length)
            )
            for match in matches {
                let range = match.range(at: 0)
                guard range.location != NSNotFound else { continue }
                result.append(
                    AssistantDateExpression(
                        raw: original.substring(with: range),
                        location: range.location,
                        length: range.length,
                        day: nil
                    )
                )
                masked.replaceCharacters(
                    in: range,
                    with: String(repeating: " ", count: range.length)
                )
            }
        }

        for (patternIndex, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let current = masked as String
            let source = current as NSString
            let matches = regex.matches(
                in: current,
                range: NSRange(location: 0, length: source.length)
            )
            for match in matches {
                let range = match.range(at: 0)
                guard range.location != NSNotFound else { continue }
                let rawExpression = original.substring(with: range)
                let day = resolvedDay(
                    match: match,
                    source: source,
                    patternIndex: patternIndex,
                    now: now
                )
                result.append(
                    AssistantDateExpression(
                        raw: rawExpression,
                        location: range.location,
                        length: range.length,
                        day: day
                    )
                )
                masked.replaceCharacters(
                    in: range,
                    with: String(repeating: " ", count: range.length)
                )
            }
        }

        return result.sorted { $0.location < $1.location }
    }

    static func resolution(in raw: String, now: Date = Date()) -> AssistantDateResolution {
        let expressions = expressions(in: raw, now: now)
        guard !expressions.isEmpty else { return .none }
        let invalid = expressions.filter { $0.day == nil }
        if !invalid.isEmpty {
            return .invalid(invalid.map(\.raw))
        }
        if expressions.count > 1 {
            return .multiple(expressions)
        }
        let expression = expressions[0]
        return .valid(
            day: expression.day ?? "",
            raw: expression.raw,
            location: expression.location,
            length: expression.length
        )
    }

    static func containsExactDateMention(in raw: String) -> Bool {
        !expressions(in: raw).isEmpty
    }

    private static func resolvedDay(
        match: NSTextCheckingResult,
        source: NSString,
        patternIndex: Int,
        now: Date
    ) -> String? {
        switch patternIndex {
        case 0:
            guard let year = integerGroup(match, at: 1, in: source),
                  let month = integerGroup(match, at: 2, in: source),
                  let day = integerGroup(match, at: 3, in: source) else {
                return nil
            }
            return validDay(year: year, month: month, day: day, now: now)

        case 1:
            return nil

        case 2:
            guard let month = integerGroup(match, at: 3, in: source),
                  let day = integerGroup(match, at: 4, in: source),
                  let year = resolvedYear(
                      relative: stringGroup(match, at: 1, in: source),
                      numeric: stringGroup(match, at: 2, in: source),
                      chinese: nil,
                      now: now
                  ) else {
                return nil
            }
            return validDay(year: year, month: month, day: day, now: now)

        case 3:
            guard let monthText = stringGroup(match, at: 4, in: source),
                  let dayText = stringGroup(match, at: 5, in: source),
                  let month = chineseInteger(monthText),
                  let day = chineseInteger(dayText),
                  let year = resolvedYear(
                      relative: stringGroup(match, at: 1, in: source),
                      numeric: stringGroup(match, at: 2, in: source),
                      chinese: stringGroup(match, at: 3, in: source),
                      now: now
                  ) else {
                return nil
            }
            return validDay(year: year, month: month, day: day, now: now)

        case 4:
            guard let value = stringGroup(match, at: 1, in: source) else { return nil }
            let offset: Int
            switch value {
            case "今天", "今日": offset = 0
            case "昨天", "昨日": offset = -1
            case "前天": offset = -2
            case "大前天": offset = -3
            default: return nil
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let today = calendar.startOfDay(for: now)
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else {
                return nil
            }
            return formatDay(date, calendar: calendar)

        case 5:
            guard !hasQualifiedMonthPrefix(match: match, source: source) else {
                return nil
            }
            guard let day = integerGroup(match, at: 1, in: source) else { return nil }
            let parts = calendarParts(now: now)
            return validDay(year: parts.year, month: parts.month, day: day, now: now)

        case 6:
            guard !hasQualifiedMonthPrefix(match: match, source: source) else {
                return nil
            }
            guard let dayText = stringGroup(match, at: 1, in: source),
                  let day = chineseInteger(dayText) else {
                return nil
            }
            let parts = calendarParts(now: now)
            return validDay(year: parts.year, month: parts.month, day: day, now: now)

        default:
            return nil
        }
    }

    private static func hasQualifiedMonthPrefix(
        match: NSTextCheckingResult,
        source: NSString
    ) -> Bool {
        let location = match.range(at: 0).location
        guard location > 0, location <= source.length else { return false }
        let prefix = source.substring(to: location)
        return prefix.range(
            of: #"(?:(?:今年|去年|明年|大前年|前年|大后年|后年)\s*|(?:\d{4}|[二〇零○一三四五六七八九]{4})\s*年\s*|(?:上上个月|上上月|上个月|上月|这个月|本月|下下个月|下下月|下个月|下月))\s*$"#,
            options: .regularExpression
        ) != nil
    }

    private static func validDay(year: Int, month: Int, day: Int, now: Date) -> String? {
        guard (1...9999).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let date = calendar.date(
            from: DateComponents(year: year, month: month, day: day)
        ) else {
            return nil
        }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard parts.year == year, parts.month == month, parts.day == day else {
            return nil
        }
        return formatDay(date, calendar: calendar)
    }

    private static func currentYear(now: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.component(.year, from: now)
    }

    private static func resolvedYear(
        relative: String?,
        numeric: String?,
        chinese: String?,
        now: Date
    ) -> Int? {
        if let relative {
            let current = currentYear(now: now)
            switch relative {
            case "去年": return current - 1
            case "今年": return current
            case "明年": return current + 1
            case "大前年": return current - 3
            case "前年": return current - 2
            case "大后年": return current + 3
            case "后年": return current + 2
            default: return nil
            }
        }
        if let numeric { return Int(numeric) }
        if let chinese { return chineseYear(chinese) }
        return currentYear(now: now)
    }

    private static func calendarParts(now: Date) -> (year: Int, month: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month], from: now)
        return (parts.year ?? 2000, parts.month ?? 1)
    }

    private static func chineseYear(_ raw: String) -> Int? {
        let digits = raw.filter { !$0.isWhitespace && $0 != "年" }
        guard digits.count == 4 else { return nil }
        let map: [Character: String] = [
            "二": "2", "〇": "0", "零": "0", "○": "0", "一": "1",
            "三": "3", "四": "4", "五": "5", "六": "6", "七": "7",
            "八": "8", "九": "9",
        ]
        var text = ""
        for character in digits {
            guard let value = map[character] else { return nil }
            text.append(value)
        }
        return Int(text)
    }

    private static func chineseInteger(_ raw: String) -> Int? {
        guard let value = AssistantChineseNumberParser.integer(raw),
              value.isFinite,
              value.rounded() == value else {
            return nil
        }
        return Int(value)
    }

    private static func integerGroup(
        _ match: NSTextCheckingResult,
        at index: Int,
        in source: NSString
    ) -> Int? {
        numericGroup(match, at: index, in: source)
    }

    private static func numericGroup(
        _ match: NSTextCheckingResult,
        at index: Int,
        in source: NSString
    ) -> Int? {
        guard let value = stringGroup(match, at: index, in: source) else { return nil }
        return Int(value)
    }

    private static func stringGroup(
        _ match: NSTextCheckingResult,
        at index: Int,
        in source: NSString
    ) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return source.substring(with: range)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func formatDay(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0
        )
    }
}
