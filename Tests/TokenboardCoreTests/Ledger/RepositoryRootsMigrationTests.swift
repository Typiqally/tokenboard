import Foundation
import XCTest
@testable import TokenboardCore

/// v14 adds the repository tables. Every earlier schema must upgrade to it without changing a token, and every
/// source imported before it is marked for the one-time repository discovery.
final class RepositoryRootsMigrationTests: XCTestCase {
    func testEveryPriorSchemaUpgradesToV14WithUsagePreservedAndImportedSourcesPending() async throws {
        for startingVersion in 1...13 {
            let root = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let database = root.appending(path: "ledger.sqlite")
            let backups = root.appending(path: "Backups")
            let connection = try SQLiteConnection(url: database)
            try DatabaseMigrator(
                connection: connection,
                backupDirectory: backups,
                migrations: Array(Migrations.all.prefix(startingVersion))
            ).migrate()
            try connection.execute("""
            INSERT INTO daily_usage VALUES('2026-08-01', 'UTC', 'codex', 'gpt-test', 'output', 'additive', 12);
            INSERT INTO source_checkpoints(
              fingerprint, provider, parser_version, byte_offset, file_size, modification_time,
              last_usage_identity_hash, last_committed_line_hash, cumulative_metrics_json, adapter_state_json
            ) VALUES
              ('\(String(repeating: "a", count: 64))', 'codex', 2, 640, 640, NULL, NULL, NULL, '{}', '{}'),
              ('\(String(repeating: "b", count: 64))', 'claude_code', 2, 0, 0, NULL, NULL, NULL, '{}', '{}');
            """)
            try connection.close()

            let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: backups)
            try await ledger.migrate()
            try await ledger.integrityCheck()
            let rows = try await ledger.usageRows(in: nil, calendar: Self.utc)
            let pending = try await ledger.repositoryDiscoveryPendingCountsByProvider()
            let end = try await ledger.repositoryDiscoveryEnd(for: String(repeating: "a", count: 64))
            try await ledger.shutdown()

            let reopened = try SQLiteConnection(url: database)
            defer { try? reopened.close() }
            XCTAssertEqual(try reopened.userVersion, Migrations.all.last?.version, "from v\(startingVersion)")
            XCTAssertEqual(rows.reduce(Int64(0)) { $0 + $1.quantity }, 12, "from v\(startingVersion)")
            XCTAssertEqual(try reopened.queryStrings("SELECT COUNT(*) FROM repository_roots;"), ["0"])
            XCTAssertEqual(pending, [.codex: 1, .claudeCode: 0] as [Provider: Int], "from v\(startingVersion)")
            XCTAssertEqual(end, 640, "from v\(startingVersion)")
        }
    }

    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
}
