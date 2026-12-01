import Foundation
import XCTest
@testable import TokenboardCore

/// A record with a corrupt clock must not reach the ledger, and a ledger that already holds one must not make an
/// All Time read build a period for every day up to it.
final class TimestampBoundsTests: XCTestCase {
    func testRecordsStampedBefore2020OrInTheFarFutureAreSkippedWithAReason() async throws {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = try SQLiteLedger(
            databaseURL: directory.appending(path: "ledger.sqlite"),
            backupDirectory: directory.appending(path: "Backups")
        )
        try await ledger.migrate()
        let file = directory.appending(path: "source.jsonl")
        try Data([
            claudeLine(timestamp: "2019-12-31T23:59:59.000Z", id: "old"),
            claudeLine(timestamp: "2026-08-05T10:00:00.000Z", id: "good"),
            claudeLine(timestamp: "9999-12-31T12:00:00.000Z", id: "future")
        ].map { "\($0)\n" }.joined().utf8).write(to: file)

        let outcome = try await IncrementalScanner(ledger: ledger).scan(file: file, provider: .claudeCode)

        XCTAssertEqual(outcome.committedUsageRecords, 1)
        XCTAssertEqual(outcome.skippedRecords, 2)
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        defer { try? connection.close() }
        XCTAssertEqual(
            try connection.queryStrings("SELECT DISTINCT reason FROM skipped_records;"),
            ["timestamp_out_of_range"]
        )
        XCTAssertEqual(try connection.queryStrings("SELECT COUNT(DISTINCT bucket_start) FROM usage_buckets;"), ["1"])
    }

    func testAllTimeReadsIgnoreBucketsOutsideThePlausibleRange() async throws {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appending(path: "ledger.sqlite")
        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: directory.appending(path: "Backups"))
        try await ledger.migrate()
        let connection = try SQLiteConnection(url: database)
        // A real bucket, one from 2100 and one from 1990, as a ledger written before bounds existed could hold.
        try connection.execute("""
        INSERT INTO usage_buckets VALUES(1785578400, 'codex', 'gpt-test', 'output', 'additive', 5);
        INSERT INTO usage_buckets VALUES(4102444800, 'codex', 'gpt-test', 'output', 'additive', 7);
        INSERT INTO usage_buckets VALUES(631152000, 'codex', 'gpt-test', 'output', 'additive', 9);
        """)
        try connection.close()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!

        let started = ContinuousClock.now
        let rows = try await ledger.usageRows(in: nil, calendar: calendar)

        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
        XCTAssertEqual(rows.map(\.quantity), [5])
    }

    private func claudeLine(timestamp: String, id: String) -> String {
        #"{"type":"assistant","timestamp":"\#(timestamp)","sessionId":"session-a","requestId":"request-\#(id)","message":{"id":"message-\#(id)","model":"claude-opus-test","usage":{"input_tokens":100,"output_tokens":20}}}"#
    }
}
