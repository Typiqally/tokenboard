import Foundation
import XCTest
@testable import TokenboardCore

/// Ledgers written before instant buckets keyed usage by the local day of the zone they were scanned in. Opening
/// them must keep every token and counter, and re-cut what it can into the zone the user views from.
final class InstantBucketMigrationTests: XCTestCase {
    func testUpgradePreservesTotalsAndReCutsHourlyHistoryIntoTheViewingZone() async throws {
        let (database, backups, root) = try makeLegacyLedger()
        defer { try? FileManager.default.removeItem(at: root) }
        let connection = try SQLiteConnection(url: database)
        try connection.execute("""
        -- Before hourly storage: only a daily row.
        INSERT INTO daily_usage VALUES('2026-07-20', 'Europe/Amsterdam', 'codex', 'gpt-test', 'input_uncached', 'additive', 17);
        -- 00:30 on 2 August in Amsterdam, fully covered by an hourly row.
        INSERT INTO daily_usage VALUES('2026-08-02', 'Europe/Amsterdam', 'codex', 'gpt-test', 'output', 'additive', 40);
        INSERT INTO hourly_usage VALUES(\(epoch("2026-08-01T22:00:00Z")), '2026-08-02', 'Europe/Amsterdam', 'codex', 'gpt-test', 'output', 'additive', 40);
        -- Hourly storage began mid-day: 5 tokens are only in the daily row.
        INSERT INTO daily_usage VALUES('2026-08-03', 'Asia/Kolkata', 'claude_code', 'claude-test', 'input_cache_read', 'additive', 35);
        INSERT INTO hourly_usage VALUES(\(epoch("2026-08-03T09:30:00Z")), '2026-08-03', 'Asia/Kolkata', 'claude_code', 'claude-test', 'input_cache_read', 'additive', 30);
        INSERT INTO daily_usage VALUES('2026-08-03', 'Asia/Kolkata', 'claude_code', 'claude-test', 'detail_reasoning_output', 'informational_subset', 4);
        INSERT INTO daily_agent_activity VALUES('2026-08-02', 'Europe/Amsterdam', 'codex', 'gpt-test', 'tasks', 3);
        INSERT INTO daily_agent_activity VALUES('2026-08-02', 'Europe/Amsterdam', 'codex', 'gpt-test', 'context_peak', 900);
        INSERT INTO daily_agent_activity VALUES('2026-08-02', 'America/New_York', 'codex', 'gpt-test', 'context_peak', 700);
        """)
        try connection.close()

        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: backups)
        try await ledger.migrate()

        let newYork = calendar("America/New_York")
        let rows = try await ledger.usageRows(in: nil, calendar: newYork)
        XCTAssertEqual(rows.filter { $0.aggregation == .additive }.reduce(Int64(0)) { $0 + $1.quantity }, 92)
        XCTAssertEqual(rows.filter { $0.metric == .detailReasoningOutput }.map(\.quantity), [4])
        XCTAssertTrue(rows.allSatisfy { $0.localDay.timeZoneIdentifier == "America/New_York" })
        // The hourly row is an exact instant: 18:30 on 1 August in New York.
        XCTAssertEqual(rows.first { $0.metric == .output }?.localDay.value, "2026-08-01")
        // A daily-only row keeps its day: it is placed at local noon of the zone it was recorded in.
        XCTAssertEqual(rows.first { $0.metric == .inputUncached }?.localDay.value, "2026-07-20")
        let kolkataDay = rows.filter { $0.metric == .inputCacheRead }
        XCTAssertEqual(kolkataDay.reduce(Int64(0)) { $0 + $1.quantity }, 35)

        let activity = try await ledger.agentActivityRows(in: nil, calendar: newYork)
        XCTAssertEqual(activity.first { $0.counter == .tasks }?.quantity, 3)
        XCTAssertEqual(activity.filter { $0.counter == .contextPeak }.map(\.quantity).max(), 900)

        // Upgrading again must not count anything twice.
        try await ledger.shutdown()
        let reopened = try SQLiteLedger(databaseURL: database, backupDirectory: backups)
        try await reopened.migrate()
        let again = try await reopened.usageRows(in: nil, calendar: newYork)
        XCTAssertEqual(again.filter { $0.aggregation == .additive }.reduce(Int64(0)) { $0 + $1.quantity }, 92)
        try await reopened.shutdown()
    }

    func testUpgradeKeepsNegativeHourlyRowsConsistentWithTheirDailyResidual() async throws {
        let (database, backups, root) = try makeLegacyLedger()
        defer { try? FileManager.default.removeItem(at: root) }
        let connection = try SQLiteConnection(url: database)
        try connection.execute("""
        INSERT INTO daily_usage VALUES('1969-12-31', 'UTC', 'codex', 'gpt-test', 'output', 'additive', 11);
        INSERT INTO hourly_usage VALUES(-3600, '1969-12-31', 'UTC', 'codex', 'gpt-test', 'output', 'additive', 11);
        """)
        try connection.close()

        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: backups)
        try await ledger.migrate()
        try await ledger.shutdown()

        let reopened = try SQLiteConnection(url: database)
        defer { try? reopened.close() }
        XCTAssertEqual(try reopened.queryStrings("SELECT SUM(quantity) FROM usage_buckets;"), ["11"])
    }

    func testUpgradeWithAnUnknownStoredZonePlacesTheDayAtUTCNoonInsteadOfFailing() async throws {
        let (database, backups, root) = try makeLegacyLedger()
        defer { try? FileManager.default.removeItem(at: root) }
        let connection = try SQLiteConnection(url: database)
        try connection.execute("""
        INSERT INTO daily_usage VALUES('2026-07-20', 'Mars/Olympus_Mons', 'codex', 'gpt-test', 'output', 'additive', 13);
        INSERT INTO daily_agent_activity VALUES('2026-07-20', 'Mars/Olympus_Mons', 'codex', 'gpt-test', 'tasks', 2);
        """)
        try connection.close()

        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: backups)
        try await ledger.migrate()
        try await ledger.shutdown()

        let reopened = try SQLiteConnection(url: database)
        defer { try? reopened.close() }
        let utcNoon = epoch("2026-07-20T12:00:00Z")
        XCTAssertEqual(try reopened.queryStrings("SELECT bucket_start || ':' || quantity FROM usage_buckets;"), ["\(utcNoon):13"])
        XCTAssertEqual(try reopened.queryStrings("SELECT bucket_start || ':' || quantity FROM agent_activity_buckets;"), ["\(utcNoon):2"])
    }

    func testDayOnlyHistoryDoesNotCountAsHourlyCoverage() async throws {
        let (database, backups, root) = try makeLegacyLedger()
        defer { try? FileManager.default.removeItem(at: root) }
        let connection = try SQLiteConnection(url: database)
        try connection.execute("""
        INSERT INTO daily_usage VALUES('2026-07-20', 'Europe/Amsterdam', 'codex', 'gpt-test', 'output', 'additive', 17);
        INSERT INTO daily_usage VALUES('2026-08-02', 'Europe/Amsterdam', 'codex', 'gpt-test', 'output', 'additive', 40);
        INSERT INTO hourly_usage VALUES(\(epoch("2026-08-01T22:00:00Z")), '2026-08-02', 'Europe/Amsterdam', 'codex', 'gpt-test', 'output', 'additive', 40);
        """)
        try connection.close()

        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: backups)
        try await ledger.migrate()
        let coverage = try await ledger.hourlyUsageCoverageStart()
        XCTAssertEqual(coverage, ISO8601DateFormatter().date(from: "2026-08-01T22:00:00Z"))
        try await ledger.shutdown()
    }

    // MARK: - Helpers

    private func makeLegacyLedger() throws -> (database: URL, backups: URL, root: URL) {
        let root = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = root.appending(path: "ledger.sqlite")
        let backups = root.appending(path: "Backups")
        let connection = try SQLiteConnection(url: database)
        try DatabaseMigrator(
            connection: connection,
            backupDirectory: backups,
            migrations: Array(Migrations.all.prefix(7))
        ).migrate()
        try connection.close()
        return (database, backups, root)
    }

    private func epoch(_ value: String) -> Int64 {
        Int64(ISO8601DateFormatter().date(from: value)!.timeIntervalSince1970)
    }

    private func calendar(_ identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier)!
        return calendar
    }
}
