import Foundation
import XCTest
@testable import TokenboardCore

/// Reading days out of quarter-hour buckets happens on every refresh, so All Time must stay cheap on a heavy
/// ledger. Run with TOKENBOARD_RUN_BENCHMARK=1.
final class BucketQueryBenchmarkTests: XCTestCase {
    func testAllTimeAndNinetyDayReadsOverTwoYearsOfHeavyUsage() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["TOKENBOARD_RUN_BENCHMARK"] == "1",
            "Set TOKENBOARD_RUN_BENCHMARK=1 to run the bucket query benchmark"
        )
        let root = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appending(path: "ledger.sqlite")
        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: root.appending(path: "Backups"))
        try await ledger.migrate()

        // 730 days × 48 active quarter hours × 2 models × 4 metrics ≈ 280k bucket rows.
        // Two years ending today: the work-pattern coverage starts at the real migration time.
        let now = Date()
        let start = UsageBucket.start(of: now.addingTimeInterval(-729 * 86_400)) / 86_400 * 86_400
        let connection = try SQLiteConnection(url: database)
        try connection.execute("""
        WITH RECURSIVE
          days(day) AS (SELECT 0 UNION ALL SELECT day + 1 FROM days WHERE day < 729),
          slots(slot) AS (SELECT 28 UNION ALL SELECT slot + 1 FROM slots WHERE slot < 75),
          models(model) AS (VALUES('claude-test'), ('gpt-test')),
          metrics(metric) AS (VALUES('input_uncached'), ('input_cache_read'), ('output'), ('input_cache_write'))
        INSERT INTO usage_buckets
        SELECT \(start) + day * 86400 + slot * 900,
               CASE model WHEN 'gpt-test' THEN 'codex' ELSE 'claude_code' END,
               model, metric, 'additive', 1000 + slot
        FROM days, slots, models, metrics;
        """)
        let rowCount = try connection.queryStrings("SELECT COUNT(*) FROM usage_buckets;")
        try connection.close()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kathmandu")!
        let clock = ContinuousClock()
        var allTimeRows: [DailyUsageRow] = []
        let allTime = try await clock.measure {
            allTimeRows = try await ledger.usageRows(in: nil, calendar: calendar)
        }
        let history = try await clock.measure {
            _ = try await UsageQueryService(ledger: ledger).history(
                ranges: [.today, .sevenDays, .thirtyDays, .ninetyDays], now: now, calendar: calendar
            )
        }
        print("bucket benchmark: \(rowCount.first ?? "?") rows, all time \(allTime), all ranges \(history)")
        XCTAssertFalse(allTimeRows.isEmpty)
        XCTAssertLessThan(allTime, .seconds(2))
        XCTAssertLessThan(history, .seconds(2))
        try await ledger.shutdown()
    }
}
