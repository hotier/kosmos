import Foundation

struct EntryDate: Equatable, Hashable, Codable, Sendable {
    enum Precision: String, Codable, CaseIterable, Sendable {
        case day
        case minute
    }

    let value: Date
    let precision: Precision
    let timeZoneIdentifier: String

    init(value: Date, precision: Precision, timeZone: TimeZone) {
        self.timeZoneIdentifier = timeZone.identifier
        self.precision = precision
        guard value.timeIntervalSinceReferenceDate.isFinite else {
            self.value = value
            return
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        switch precision {
        case .day:
            self.value = calendar.startOfDay(for: value)
        case .minute:
            self.value = calendar.dateInterval(of: .minute, for: value)?.start ?? value
        }
    }

    init(day: Date, timeZone: TimeZone) {
        self.init(value: day, precision: .day, timeZone: timeZone)
    }

    var timeZone: TimeZone {
        TimeZone(identifier: timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0) ?? .gmt
    }

    func legacyTransactionString() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = precision == .day ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: value)
    }
}

enum EntryDateParser {
    static func parse(_ raw: String, now: Date, timeZone: TimeZone) -> EntryDate? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let normalized = trimmed.lowercased()

        switch normalized {
        case "today", "今天", "今日":
            return EntryDate(day: now, timeZone: timeZone)
        case "yesterday", "昨天", "昨日":
            guard let day = calendar.date(byAdding: .day, value: -1, to: now) else { return nil }
            return EntryDate(day: day, timeZone: timeZone)
        case "day before yesterday", "前天":
            guard let day = calendar.date(byAdding: .day, value: -2, to: now) else { return nil }
            return EntryDate(day: day, timeZone: timeZone)
        case "tomorrow", "明天", "明日":
            guard let day = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
            return EntryDate(day: day, timeZone: timeZone)
        case "now", "刚刚":
            return EntryDate(value: now, precision: .minute, timeZone: timeZone)
        default:
            break
        }

        guard let parsed = AppDate.parseAbsolute(trimmed, timeZone: timeZone) else { return nil }
        return entryDate(from: parsed, timeZone: timeZone)
    }

    static func parseExistingTransactionDate(_ raw: String, timeZone: TimeZone) -> EntryDate? {
        guard let parsed = AppDate.parseAbsolute(raw, timeZone: timeZone) else { return nil }
        return entryDate(from: parsed, timeZone: timeZone)
    }

    private static func entryDate(
        from parsed: ParsedAppDate,
        timeZone: TimeZone
    ) -> EntryDate {
        switch parsed.precision {
        case .day:
            return EntryDate(day: parsed.date, timeZone: timeZone)
        case .minute:
            return EntryDate(value: parsed.date, precision: .minute, timeZone: timeZone)
        }
    }
}

struct ParsedEntryAmount: Equatable, Sendable {
    let magnitudeCents: Int
    let isNegative: Bool
}

enum EntryAmountParseError: Error, Equatable, Sendable {
    case malformed
    case outOfRange
}

enum EntryAmountParser {
    static func parse(_ raw: String) -> Result<ParsedEntryAmount, EntryAmountParseError> {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return .failure(.malformed) }

        var negative = false
        if value.hasPrefix("("), value.hasSuffix(")") {
            negative = true
            value.removeFirst()
            value.removeLast()
        }

        let removablePrefixes = ["¥", "￥", "$", "€", "£"]
        let removableSuffixes = ["元", "人民币"]
        var changed = true
        while changed {
            changed = false
            for prefix in removablePrefixes where value.hasPrefix(prefix) {
                value.removeFirst(prefix.count)
                changed = true
            }
            for suffix in removableSuffixes where value.hasSuffix(suffix) {
                value.removeLast(suffix.count)
                changed = true
            }
            value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if value.hasPrefix("-") {
            negative.toggle()
            value.removeFirst()
        } else if value.hasPrefix("+") {
            value.removeFirst()
        }

        value = value
            .replacingOccurrences(of: ",", with: "")
            .filter { !$0.isWhitespace }
        guard !value.isEmpty else { return .failure(.malformed) }

        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return .failure(.malformed) }
        let wholePart = String(parts[0])
        let fractionalPart = parts.count == 2 ? String(parts[1]) : ""
        guard wholePart.allSatisfy(isASCIIDigit) else { return .failure(.malformed) }
        guard fractionalPart.count <= 2, fractionalPart.allSatisfy(isASCIIDigit) else {
            return .failure(.malformed)
        }
        guard !wholePart.isEmpty || !fractionalPart.isEmpty else { return .failure(.malformed) }

        let wholeDigits = wholePart.isEmpty ? "0" : wholePart
        guard let whole = Int(wholeDigits) else { return .failure(.outOfRange) }
        let fraction = fractionalPart.isEmpty
            ? 0
            : (Int(fractionalPart) ?? 0) * (fractionalPart.count == 1 ? 10 : 1)
        guard whole <= (Int.max - fraction) / 100 else { return .failure(.outOfRange) }
        return .success(ParsedEntryAmount(
            magnitudeCents: whole * 100 + fraction,
            isNegative: negative
        ))
    }

    static func positiveCents(fromYuanText raw: String) -> Int? {
        guard case .success(let parsed) = parse(raw),
              !parsed.isNegative,
              parsed.magnitudeCents > 0 else {
            return nil
        }
        return parsed.magnitudeCents
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        return scalar.value >= 48 && scalar.value <= 57
    }
}
