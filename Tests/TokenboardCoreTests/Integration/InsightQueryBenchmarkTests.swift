import Foundation
import XCTest
@testable import TokenboardCore

/// The 41-day insight read runs with every popover snapshot refresh, and a report is computed on every popover
/// render (at most every 30 seconds while it is open), so both must stay cheap on a heavy ledger. Run with
/// TOKENBOARD_RUN_BENCHMARK=1.
final class InsightQueryBenchmarkTests: XCTestCase {
    func testInsightReadAndReportsOverAYearOfHeavyActivity() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["TOKENBOARD_RUN_BENCHMARK"] == "1",
            "Set TOKENBOARD_RUN_BENCHMARK=1 to run the insight query benchmark"
        )
        let root = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appending(path: "ledger.sqlite")
        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: root.appending(path: "Backups"))
        try await ledger.migrate()

        // 365 days × 16 active hours, both agents: a slice every five minutes, and tool calls, prompts and tokens
        // in every quarter hour — far denser than real use.
        let now = Date()
        let dayStart = Int64(now.timeIntervalSince1970) / 86_400 * 86_400 - 364 * 86_400
        let connection = try SQLiteConnection(url: database)
        try connection.execute("""
        WITH RECURSIVE
          days(day) AS (SELECT 0 UNION ALL SELECT day + 1 FROM days WHERE day < 364),
          slots(slot) AS (SELECT 84 UNION ALL SELECT slot + 1 FROM slots WHERE slot < 275),
          providers(provider) AS (VALUES('claude_code'), ('codex'))
        INSERT INTO activity_slices(slice_start, local_day, time_zone, provider)
        SELECT \(dayStart) + day * 86400 + slot * 300, '2026-01-01', 'UTC', provider
        FROM days, slots, providers;
        WITH RECURSIVE
          days(day) AS (SELECT 0 UNION ALL SELECT day + 1 FROM days WHERE day < 364),
          quarters(quarter) AS (SELECT 28 UNION ALL SELECT quarter + 1 FROM quarters WHERE quarter < 91),
          providers(provider) AS (VALUES('claude_code'), ('codex')),
          counters(counter, quantity) AS (VALUES('tool_calls', 60), ('tasks', 2))
        INSERT INTO agent_activity_buckets(bucket_start, provider, observed_model_id, counter, quantity)
        SELECT \(dayStart) + day * 86400 + quarter * 900, provider, 'model', counter, quantity
        FROM days, quarters, providers, counters;
        WITH RECURSIVE
          days(day) AS (SELECT 0 UNION ALL SELECT day + 1 FROM days WHERE day < 364),
          quarters(quarter) AS (SELECT 28 UNION ALL SELECT quarter + 1 FROM quarters WHERE quarter < 91),
          providers(provider) AS (VALUES('claude_code'), ('codex')),
          metrics(metric) AS (VALUES('input_cache_read'), ('output'))
        INSERT INTO usage_buckets(bucket_start, provider, observed_model_id, metric, aggregation, quantity)
        SELECT \(dayStart) + day * 86400 + quarter * 900, provider, 'model', metric, 'additive', 1000000
        FROM days, quarters, providers, metrics;
        """)
        try connection.close()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kathmandu")!
        let service = UsageQueryService(ledger: ledger)
        let clock = ContinuousClock()
        var history: WorkInsightHistory?
        let query = try await clock.measure {
            history = try await service.insightHistory(now: now, calendar: calendar)
        }
        let loaded = try XCTUnwrap(history)
        var report: WorkInsightReport?
        let reports = clock.measure {
            for offset in 0..<7 {
                report = WorkInsightCalculator().report(
                    history: loaded,
                    endingOn: now.addingTimeInterval(-Double(offset) * 86_400),
                    calendar: calendar,
                    lines: { _ in 1_000 }
                )
            }
        }
        print("insight benchmark: \(loaded.focusBlocks.count) blocks, \(loaded.toolCallsByQuarterHour.count) quarter hours, query \(query), report \(reports / 7)")
        // The popover's widest read: every range at once, density graded against 28 days of lookback before the
        // 90 days.
        var snapshots: [UsageHistoryRange: UsageHistorySnapshot] = [:]
        let historyQuery = try await clock.measure {
            snapshots = try await service.history(ranges: UsageHistoryRange.allCases, now: now, calendar: calendar)
        }
        XCTAssertEqual(snapshots[.ninetyDays]?.workPatterns?.days.last?.densityBaseline?.isPersonal, true)
        // The profile on its own: 90 days plus the 28-day lookback of both agents' quarter hours, with every
        // local day's baseline.
        let lookback = try WorkDensityProfile.lookbackStart(
            for: now.addingTimeInterval(-90 * 86_400),
            calendar: calendar
        )
        let quarterHours = try await ledger.agentActivityQuarterHours(.toolCalls, in: DateInterval(start: lookback, end: now))
        var profile: WorkDensityProfile?
        let profileBuild = clock.measure {
            profile = WorkDensityProfile(
                coverageStart: lookback,
                quarterHours: quarterHours,
                provider: nil,
                now: now,
                calendar: calendar
            )
        }
        XCTAssertNotNil(profile?.tier(at: now.addingTimeInterval(-86_400)))
        print("history benchmark: 90-day read \(historyQuery) (machine-dependent), density profile of \(quarterHours.count) quarter hours \(profileBuild)")
        XCTAssertNotNil(report?.insights[.tokensPerFocusHour]?.current)
        XCTAssertLessThan(query, .milliseconds(400))
        XCTAssertLessThan(reports / 7, .milliseconds(30))
        XCTAssertLessThan(profileBuild, .milliseconds(100))
        try await ledger.shutdown()
    }
}
