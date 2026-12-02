import Foundation
import XCTest
@testable import TokenboardCore

/// History imported before billed responses were recorded counted a response once per log file that held it. The
/// one-time correction subtracts the extra copies it can still read, exactly once.
final class BilledResponseCorrectionTests: XCTestCase {
    func testCorrectionLeavesOneCopyOfHistoryTheOldImportCountedTwiceAndIsIdempotent() async throws {
        let setup = try await importWithoutRecording()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let ledger = try await openUpgraded(setup)
        let imported = try await ForkedSessions.totals(ledger)
        XCTAssertEqual(imported.activity[.requests], 5, "the old import counted m-1 and m-2 in both sessions")
        XCTAssertEqual(imported.project, 800)
        let pending = try await ledger.billedResponseCorrectionPendingCountsByProvider()
        XCTAssertEqual(pending, [.claudeCode: 2])

        let scanner = try await detailScanner(ledger)
        let first = try await correctBoth(scanner, in: setup.directory)
        // The corrected session's project detail is rebuilt from its log on its next scan.
        _ = try await scanner.scan(file: setup.file("session-b"), provider: .claudeCode)

        XCTAssertEqual(first, 2, "session-b's copies of m-1 and m-2")
        let corrected = try await ForkedSessions.totals(ledger)
        XCTAssertEqual(corrected.usage, ForkedSessions.expectedUsage)
        XCTAssertEqual(corrected.activity, ForkedSessions.expectedActivity)
        XCTAssertEqual(corrected.project, ForkedSessions.expectedTokens)
        let remaining = try await ledger.billedResponseCorrectionPendingCountsByProvider()
        XCTAssertEqual(remaining, [:])

        let second = try await correctBoth(scanner, in: setup.directory)
        XCTAssertEqual(second, 0)
        let repeated = try await ForkedSessions.totals(ledger)
        XCTAssertEqual(repeated.usage, corrected.usage)
        XCTAssertEqual(repeated.activity, corrected.activity)

        // The correction recorded what it kept, so a later copy counts nothing.
        try ForkedSessions.write(ForkedSessions.original("session-c"), to: setup.file("session-c"))
        _ = try await scanner.scan(file: setup.file("session-c"), provider: .claudeCode)
        let later = try await ForkedSessions.totals(ledger)
        XCTAssertEqual(later.usage, corrected.usage)
        XCTAssertEqual(later.activity, corrected.activity)
        try await ledger.shutdown()
    }

    /// Before v9, usage was stored per local hour and request counters per local day; v9 copied them to the hour's
    /// start and the day's noon. A copy is taken from there, so the hour and the day keep exactly one copy.
    func testCorrectionTakesCopiesFromWhereThePreBucketImportPlacedThem() async throws {
        let setup = try await importWithoutRecording()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let hour: Int64 = 1_785_924_000 // 2026-08-05T10:00:00Z
        let noon: Int64 = 1_785_931_200 // 2026-08-05T12:00:00Z
        try ForkedSessions.execute(
            """
            CREATE TEMP TABLE moved AS
              SELECT provider, observed_model_id, metric, aggregation, SUM(quantity) AS quantity
              FROM usage_buckets GROUP BY provider, observed_model_id, metric, aggregation;
            DELETE FROM usage_buckets;
            INSERT INTO usage_buckets SELECT \(hour), provider, observed_model_id, metric, aggregation, quantity FROM moved;
            INSERT INTO hourly_usage SELECT \(hour), '2026-08-05', 'UTC', provider, observed_model_id, metric,
              aggregation, quantity FROM moved;
            INSERT INTO daily_usage SELECT '2026-08-05', 'UTC', provider, observed_model_id, metric, aggregation,
              quantity FROM moved;
            CREATE TEMP TABLE counters AS
              SELECT provider, observed_model_id, counter, CASE WHEN counter = 'context_peak' THEN MAX(quantity)
                ELSE SUM(quantity) END AS quantity
              FROM agent_activity_buckets
              WHERE counter IN ('requests', 'context_tokens', 'context_peak', 'activity_tokens')
              GROUP BY provider, observed_model_id, counter;
            DELETE FROM agent_activity_buckets
              WHERE counter IN ('requests', 'context_tokens', 'context_peak', 'activity_tokens');
            INSERT INTO agent_activity_buckets SELECT \(noon), provider, observed_model_id, counter, quantity FROM counters;
            INSERT INTO daily_agent_activity SELECT '2026-08-05', 'UTC', provider, observed_model_id, counter, quantity
              FROM counters;
            """,
            in: setup.directory
        )
        let ledger = try await openUpgraded(setup)
        let scanner = try await detailScanner(ledger)

        _ = try await correctBoth(scanner, in: setup.directory)

        let corrected = try await ForkedSessions.totals(ledger)
        XCTAssertEqual(corrected.usage, ForkedSessions.expectedUsage)
        XCTAssertEqual(corrected.activity, ForkedSessions.expectedActivity)
        let hours = try await ledger.hourlyUsageRows(in: ForkedSessions.day, calendar: ForkedSessions.utc)
        XCTAssertEqual(Set(hours.filter { $0.quantity > 0 }.map(\.hourStart)), [Date(timeIntervalSince1970: TimeInterval(hour))])
        try await ledger.shutdown()
    }

    func testCorrectionWaitsForTheAgentActivityBackfill() async throws {
        let setup = try await importWithoutRecording()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try ForkedSessions.execute("UPDATE source_checkpoints SET adapter_activity_counted_from_offset = byte_offset;", in: setup.directory)
        let ledger = try await openUpgraded(setup)
        let scanner = try await detailScanner(ledger)

        let deferred = try await correctBoth(scanner, in: setup.directory)
        let released = try await ledger.releaseUncorrectedBilledResponses(provider: .claudeCode)

        XCTAssertEqual(deferred, 0)
        XCTAssertEqual(released, 0, "a source waiting for its activity backfill is not released")
        let pending = try await ledger.billedResponseCorrectionPendingCountsByProvider()
        XCTAssertEqual(pending, [.claudeCode: 2])
        try await ledger.shutdown()
    }

    func testMigrationArmsOnlyClaudeCodeSources() async throws {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        try DatabaseMigrator(
            connection: connection,
            backupDirectory: directory.appending(path: "Backups"),
            migrations: Array(Migrations.all.prefix(12))
        ).migrate()
        let digest = { (character: Character) in String(repeating: character, count: 64) }
        try connection.execute(
            """
            INSERT INTO source_checkpoints(fingerprint, provider, parser_version, byte_offset, file_size,
              cumulative_metrics_json, adapter_state_json)
            VALUES('\(digest("a"))', 'claude_code', 2, 500, 500, '{}', '{}'),
                  ('\(digest("b"))', 'codex', 2, 900, 900, '{}', '{}');
            """
        )
        try connection.close()
        let ledger = try SQLiteLedger(
            databaseURL: directory.appending(path: "ledger.sqlite"),
            backupDirectory: directory.appending(path: "Backups")
        )
        try await ledger.migrate()

        let claude = try await ledger.billedResponsesRecordedFrom(for: digest("a"))
        let codex = try await ledger.billedResponsesRecordedFrom(for: digest("b"))
        XCTAssertEqual(claude, 500)
        XCTAssertEqual(codex, 0)
        try await ledger.shutdown()
    }

    // MARK: - Harness

    private struct Setup {
        let directory: URL
        let clock: TestClock

        func file(_ session: String) -> URL { directory.appending(path: "\(session).jsonl") }
    }

    /// Imports both sessions, with project detail on, into a v12 ledger the way releases before v13 did.
    private func importWithoutRecording() async throws -> Setup {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let setup = Setup(directory: directory, clock: TestClock(Date(timeIntervalSince1970: 1_785_974_400)))
        let clock = setup.clock
        let ledger = try SQLiteLedger(
            databaseURL: directory.appending(path: "ledger.sqlite"),
            backupDirectory: directory.appending(path: "Backups"),
            now: { clock.date },
            migrations: Array(Migrations.all.prefix(12))
        )
        try await ledger.migrate()
        let scanner = IncrementalScanner(ledger: ledger, projectDetail: ledger, recordsBilledResponses: false)
        await scanner.setProjectDetailCollectionEnabled(true)
        try ForkedSessions.write(in: directory)
        for session in ["session-a", "session-b"] {
            _ = try await scanner.scan(file: setup.file(session), provider: .claudeCode)
        }
        try await ledger.shutdown()
        return setup
    }

    private func openUpgraded(_ setup: Setup) async throws -> SQLiteLedger {
        let clock = setup.clock
        let ledger = try SQLiteLedger(
            databaseURL: setup.directory.appending(path: "ledger.sqlite"),
            backupDirectory: setup.directory.appending(path: "Backups"),
            now: { clock.date }
        )
        try await ledger.migrate()
        return ledger
    }

    private func detailScanner(_ ledger: SQLiteLedger) async throws -> IncrementalScanner {
        let scanner = IncrementalScanner(ledger: ledger, projectDetail: ledger)
        await scanner.setProjectDetailCollectionEnabled(true)
        return scanner
    }

    /// Corrects both sessions, the original first; returns the number of copies subtracted.
    private func correctBoth(_ scanner: IncrementalScanner, in directory: URL) async throws -> Int {
        var copies = 0
        for session in ["session-a", "session-b"] {
            let outcome = try await scanner.correctBilledResponses(
                file: directory.appending(path: "\(session).jsonl"),
                provider: .claudeCode
            )
            XCTAssertNil(outcome.attention)
            copies += outcome.committedUsageRecords
        }
        return copies
    }
}
