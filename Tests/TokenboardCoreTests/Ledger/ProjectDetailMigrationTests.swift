import Foundation
import XCTest
@testable import TokenboardCore

/// v10 adds empty project-detail tables. Every earlier schema must upgrade to it without changing a token, the
/// web start page's v8 detail must survive untouched for rollback, and recovery must accept a v10 backup.
final class ProjectDetailMigrationTests: XCTestCase {
    func testEveryPriorSchemaUpgradesToV10WithUsageAndLegacyDetailPreserved() async throws {
        for startingVersion in 1...9 {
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
            INSERT INTO price_rates VALUES(
              'codex', 'gpt-test', 'output', '5', '2026-01-01', NULL,
              'https://openai.com/api/pricing/', '2026-08-01', 'synthetic-catalog'
            );
            """)
            let prices = try connection.queryStrings("SELECT * FROM price_rates;")
            if startingVersion >= 8 {
                try connection.execute("""
                INSERT INTO web_usage VALUES(1785578400, 'codex', 'p', 'legacy', 's', 'gpt-test', 'output', 12, 0, 0);
                INSERT INTO web_detail_checkpoints VALUES('legacy', '{}');
                """)
            }
            try connection.close()

            let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: backups)
            try await ledger.migrate()
            try await ledger.integrityCheck()
            let rows = try await ledger.usageRows(in: nil, calendar: Self.utc)
            try await ledger.shutdown()

            let reopened = try SQLiteConnection(url: database)
            defer { try? reopened.close() }
            // Later migrations run too; the latest schema is what an upgrade from any prior version lands on.
            XCTAssertEqual(try reopened.userVersion, Migrations.all.last?.version, "from v\(startingVersion)")
            XCTAssertEqual(rows.reduce(Int64(0)) { $0 + $1.quantity }, 12, "from v\(startingVersion)")
            XCTAssertEqual(try reopened.queryStrings("SELECT * FROM price_rates;"), prices, "from v\(startingVersion)")
            for table in ["project_usage_buckets", "project_labels", "project_detail_checkpoints"] {
                XCTAssertEqual(try reopened.queryStrings("SELECT COUNT(*) FROM \(table);"), ["0"], table)
            }
            if startingVersion >= 8 {
                XCTAssertEqual(try reopened.queryStrings("SELECT quantity FROM web_usage;"), ["12"])
                XCTAssertEqual(try reopened.queryStrings("SELECT COUNT(*) FROM web_detail_checkpoints;"), ["1"])
            }
        }
    }

    func testRecoveryOffersAV10BackupHoldingProjectDetail() async throws {
        let root = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source.sqlite")
        let ledger = try SQLiteLedger(databaseURL: source, backupDirectory: root.appending(path: "SourceBackups"))
        try await ledger.migrate()
        let project = ProjectIdentity(id: String(repeating: "c", count: 64), label: "alpha")
        var checkpoint = ProjectDetailCheckpoint()
        checkpoint.offset = 42
        checkpoint.project = project
        let committed = try await ledger.commitProjectDetail(
            [ProjectUsageBucketRow(
                bucketStart: 1_785_924_000, provider: .claudeCode, projectID: project.id,
                sessionID: String(repeating: "d", count: 64), observedModelID: "claude-test",
                metric: .output, quantity: 7
            )],
            labels: [project],
            fingerprint: String(repeating: "d", count: 64),
            expectedOffset: 0,
            checkpoint: checkpoint
        )
        XCTAssertTrue(committed)
        try await ledger.shutdown()

        let backups = root.appending(path: "Backups", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: backups.appending(path: "ledger-v10-100.sqlite"))
        let database = root.appending(path: "ledger.sqlite")
        try Data("database".utf8).write(to: database)

        let offered = try await DatabaseRecoveryService(databaseURL: database, backupDirectory: backups)
            .availableBackups()

        XCTAssertEqual(offered.map(\.filename), ["ledger-v10-100.sqlite"])
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
}
