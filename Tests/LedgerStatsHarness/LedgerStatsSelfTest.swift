import Foundation

enum LedgerStatsSelfTest {
    struct Result: CustomStringConvertible {
        var passed = 0
        var failed = 0
        var details: [String] = []

        var succeeded: Bool { failed == 0 }

        var description: String {
            "Ledger stats self-test: \(passed) passed, \(failed) failed"
                + (details.isEmpty ? "" : "\n" + details.joined(separator: "\n"))
        }
    }

    static func run() -> Result {
        var result = Result()
        checkBasicStats(result: &result)
        checkTodayMissingContinuesFromYesterday(result: &result)
        checkMissingYesterdayBreaksStreak(result: &result)
        checkFutureAndInvalidOnlyProduceEmptyStats(result: &result)
        checkSupportedDateFormatsAndTimezone(result: &result)
        checkTrendAxisTickIndices(result: &result)
        return result
    }

    private static func checkBasicStats(result: inout Result) {
        let timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = date("2026-12-17 12:00", timeZone: timeZone)
        let model = LedgerReadModel(
            transactions: [
                transaction("2026-12-17 09:00"),
                transaction("2026-12-17 13:00", type: .income),
                transaction("2026-12-16 08:00", type: .transfer),
                transaction("2026-12-14 20:00", excludeFromIncome: true),
                transaction("2025-12-31 10:00"),
                transaction("2026-12-18 09:00"),
                transaction("2026-02-30 10:00"),
                transaction(""),
                transaction("2026-12-17 08:00", bookId: "book_other"),
            ],
            categories: [],
            accounts: [],
            budgets: [],
            currentBookId: "book_a"
        )

        let stats = LedgerQueries.calendarStats(
            month: "2026-12",
            now: now,
            timeZone: timeZone,
            model: model
        )
        pass(&result, stats.dailyCounts == [17: 2, 16: 1, 14: 1], "month heatmap counts valid current-book days")
        pass(&result, stats.totalRecordDays == 4, "total days deduplicate dates and exclude future/invalid/other books")
        pass(&result, stats.totalRecordCount == 5, "total records count every eligible transaction type")
        pass(&result, stats.consecutiveDays == 2, "streak counts today and yesterday")
    }

    private static func checkTodayMissingContinuesFromYesterday(result: inout Result) {
        let timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let model = LedgerReadModel(
            transactions: [
                transaction("2026-12-17 09:00"),
                transaction("2026-12-16 09:00"),
                transaction("2026-12-14 09:00"),
            ],
            categories: [],
            accounts: [],
            budgets: [],
            currentBookId: "book_a"
        )
        let stats = LedgerQueries.calendarStats(
            month: "2026-12",
            now: date("2026-12-18 10:00", timeZone: timeZone),
            timeZone: timeZone,
            model: model
        )
        pass(&result, stats.consecutiveDays == 2, "unrecorded today keeps streak through yesterday")
        pass(&result, stats.totalRecordDays == 3, "day totals remain stable before today is recorded")
    }

    private static func checkMissingYesterdayBreaksStreak(result: inout Result) {
        let timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let model = LedgerReadModel(
            transactions: [
                transaction("2026-12-17 09:00"),
                transaction("2026-12-16 09:00"),
                transaction("2026-12-14 09:00"),
            ],
            categories: [],
            accounts: [],
            budgets: [],
            currentBookId: "book_a"
        )
        let stats = LedgerQueries.calendarStats(
            month: "2026-12",
            now: date("2026-12-19 10:00", timeZone: timeZone),
            timeZone: timeZone,
            model: model
        )
        pass(&result, stats.consecutiveDays == 0, "missing yesterday breaks the active streak")
    }

    private static func checkFutureAndInvalidOnlyProduceEmptyStats(result: inout Result) {
        let timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let model = LedgerReadModel(
            transactions: [
                transaction("2026-12-18 09:00"),
                transaction("2026-02-30 09:00"),
                transaction("2026-12-17junk"),
            ],
            categories: [],
            accounts: [],
            budgets: [],
            currentBookId: "book_a"
        )
        let stats = LedgerQueries.calendarStats(
            month: "2026-12",
            now: date("2026-12-17 10:00", timeZone: timeZone),
            timeZone: timeZone,
            model: model
        )
        pass(&result, stats == LedgerCalendarStats(
            dailyCounts: [:],
            totalRecordDays: 0,
            totalRecordCount: 0,
            consecutiveDays: 0
        ), "future and invalid records do not enter any activity stat")
    }

    private static func checkSupportedDateFormatsAndTimezone(result: inout Result) {
        let timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = date("2026-12-17 12:00", timeZone: timeZone)
        let model = LedgerReadModel(
            transactions: [
                transaction("2026/12/15 08:00"),
                transaction("2026年12月13日"),
                transaction("2026-12-12T20:00:00Z"),
                transaction("2026-12-17T09:00:00+0800"),
                transaction("2026-12-17 23:00"),
                transaction("2026-12-16T20:00:00Z"),
            ],
            categories: [],
            accounts: [],
            budgets: [],
            currentBookId: "book_a"
        )
        let stats = LedgerQueries.calendarStats(
            month: "2026-12",
            now: now,
            timeZone: timeZone,
            model: model
        )
        pass(&result, stats.dailyCounts == [17: 3, 15: 1, 13: 2], "stored and imported formats normalize to local calendar days")
        pass(&result, stats.totalRecordDays == 3 && stats.totalRecordCount == 6, "normalized formats use one shared cutoff")
        pass(
            &result,
            AppDate.canonicalTransactionString(from: "2026年12月13日", timeZone: timeZone) == "2026-12-13",
            "day-precision input canonicalizes without adding a time"
        )
        pass(
            &result,
            AppDate.canonicalTransactionString(from: "2026-12-12T20:00:00Z", timeZone: timeZone) == "2026-12-13 04:00",
            "timezoned input canonicalizes into local minute format"
        )
        pass(
            &result,
            AppDate.canonicalTransactionString(from: "今天", timeZone: timeZone) == nil,
            "relative words are rejected outside interactive parsing"
        )
        pass(
            &result,
            AppDate.canonicalTransactionString(from: "2026-02-30", timeZone: timeZone) == nil,
            "impossible calendar dates are rejected"
        )
    }

    private static func checkTrendAxisTickIndices(result: inout Result) {
        pass(&result, StatsTrendAxis.tickIndices(count: 0, maximum: 7).isEmpty, "empty trend has no axis ticks")
        pass(&result, StatsTrendAxis.tickIndices(count: 1, maximum: 7) == [0], "single day keeps its axis tick")
        pass(
            &result,
            StatsTrendAxis.tickIndices(count: 7, maximum: 7) == Array(0..<7),
            "short ranges keep every day label"
        )
        pass(
            &result,
            StatsTrendAxis.tickIndices(count: 31, maximum: 6) == [0, 5, 11, 16, 22, 27],
            "monthly trend samples six evenly spaced days"
        )
        pass(
            &result,
            StatsTrendAxis.tickIndices(count: 365, maximum: 6) == [0, 65, 131, 196, 262, 327],
            "yearly trend samples the full year without flooding the axis"
        )
        pass(
            &result,
            StatsTrendAxis.tickIndices(count: 365, maximum: 4) == [0, 109, 218, 327],
            "accessibility text sizes reduce the axis to four labels"
        )
    }

    private static func transaction(
        _ date: String,
        type: TxType = .expense,
        bookId: String = "book_a",
        excludeFromIncome: Bool = false
    ) -> Transaction {
        Transaction(
            amountCents: 100,
            type: type,
            categoryId: "exp_food",
            bookId: bookId,
            merchant: "测试商户",
            date: date,
            excludeFromIncome: excludeFromIncome
        )
    }

    private static func date(_ value: String, timeZone: TimeZone) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.isLenient = false
        return formatter.date(from: value)!
    }

    private static func pass(_ result: inout Result, _ condition: Bool, _ name: String) {
        if condition {
            result.passed += 1
        } else {
            result.failed += 1
            result.details.append("FAIL: \(name)")
        }
    }
}
