import Foundation
import XCTest
@testable import TokenboardCore

/// The 120-day workload query runs with every popover snapshot refresh and the evaluation at most once a minute while
/// the popover is open, so both must stay cheap on a heavy ledger. Run with TOKENBOARD_RUN_BENCHMARK=1.
final class WorkloadQueryBenchmarkTests: XCTestCase {
    func testWorkloadWindowReadAndEvaluationOverAYearOfHeavyActivity() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["TOKENBOARD_RUN_BENCHMARK"] == "1",
            "Set TOKENBOARD_RUN_BENCHMARK=1 to run the workload query benchmark"
        )
        let root = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appending(path: "ledger.sqlite")
        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: root.appending(path: "Backups"))
        try await ledger.migrate()

        // 365 days × 16 active hours × 12 slices × 2 providers ≈ 140k slice rows: every five minutes, all day,
        // with both agents — far denser than real use.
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
        """)
        let rowCount = try connection.queryStrings("SELECT COUNT(*) FROM activity_slices;")
        try connection.close()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kathmandu")!
        let service = UsageQueryService(ledger: ledger)
        let clock = ContinuousClock()
        var history: WorkloadHistory?
        let query = try await clock.measure {
            history = try await service.workloadHistory(now: now, calendar: calendar)
        }
        let loaded = try XCTUnwrap(history)
        let interval = try WorkloadHistory.interval(endingAt: now, calendar: calendar)
        var rows: [ActivitySliceRow] = []
        let read = try await clock.measure { rows = try await ledger.activitySliceRows(in: interval, calendar: calendar) }
        let blocks = try clock.measure { _ = try WorkPatternCalculator().focusBlocks(activity: rows, in: interval, calendar: calendar) }
        print("workload parts: read \(read), blocks \(blocks)")
        let evaluation = try clock.measure {
            for _ in 0..<10 {
                _ = try WorkloadGuard.evaluate(
                    history: loaded,
                    settings: .default,
                    state: WorkloadNudgeState(),
                    now: now,
                    calendar: calendar
                )
            }
        }
        print("workload benchmark: \(rowCount.first ?? "?") rows, \(loaded.sliceStarts.count) slices in window, query \(query), evaluation \(evaluation / 10)")
        XCTAssertGreaterThan(loaded.sliceStarts.count, 5_000)
        XCTAssertLessThan(query, .milliseconds(400))
        XCTAssertLessThan(evaluation / 10, .milliseconds(50))
        try await ledger.shutdown()
    }
}
