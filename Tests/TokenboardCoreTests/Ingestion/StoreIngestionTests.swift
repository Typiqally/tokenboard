import Foundation
import XCTest
@testable import TokenboardCore

/// Tools with stores through the whole path: finding their files, the first import, and later changes.
final class StoreIngestionTests: XCTestCase {
    private typealias Setup = NewSourceScanTests.Setup

    func testImportAndRefreshFindADatabaseAndNothingBelowIt() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let root = setup.directory.appending(path: "opencode")
        let (_, database) = try StoreFixture.database(named: "opencode.db", in: root, """
            CREATE TABLE session (id text PRIMARY KEY, parent_id text, directory text NOT NULL);
            CREATE TABLE message (id text PRIMARY KEY, session_id text NOT NULL, time_created integer NOT NULL, data text NOT NULL);
            CREATE TABLE part (id text PRIMARY KEY, message_id text NOT NULL, data text NOT NULL);
            INSERT INTO session VALUES ('s1', NULL, '/synthetic/one');
            """)
        try database.execute(message("a1", input: 7))
        // A working copy the tool keeps there, holding a file of the right name.
        let copy = root.appending(path: "worktree/opencode.db")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: copy)

        let coordinator = IngestionCoordinator(scanner: setup.scanner, watcher: FSEventWatcher())
        var result = try await coordinator.startMonitoring(roots: [.openCode: root])
        XCTAssertEqual(result.providers, [.openCode: .success(discoveredFiles: 1, scannedFiles: 1)])
        try database.execute(message("a2", input: 5))
        result = await coordinator.refreshAll()
        XCTAssertEqual(result.providers, [.openCode: .success(discoveredFiles: 1, scannedFiles: 1)])
        await coordinator.stop()
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.openCode: 12])
        try database.close()
    }

    /// A change below the folder names a working copy, whose files anyone may have written.
    func testAChangedDatabaseBelowTheGrantedFolderIsNotRead() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let root = setup.directory.appending(path: "goose")
        let (_, database) = try StoreFixture.goose(in: root)
        try database.execute("INSERT INTO sessions(id, working_dir) VALUES ('s1', '/synthetic/one');")
        let coordinator = IngestionCoordinator(scanner: setup.scanner, watcher: FSEventWatcher())
        let results = await coordinator.results()
        _ = try await coordinator.startMonitoring(roots: [.goose: root])

        let (_, copy) = try StoreFixture.goose(in: root.appending(path: "worktree"))
        try copy.execute("""
            INSERT INTO sessions(id, working_dir) VALUES ('s2', '/synthetic/two');
            INSERT INTO usage_ledger(session_id, created_timestamp, input_tokens) VALUES ('s2', 1785990000, 1000);
            """)
        try copy.close()
        try database.execute("INSERT INTO usage_ledger(session_id, created_timestamp, input_tokens) VALUES ('s1', 1785990000, 3);")
        let ledger = setup.ledger
        let counted = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in results {
                    let rows = try? await ledger.usageRows(in: nil, calendar: Calendar(identifier: .gregorian))
                    if rows?.isEmpty == false { return true }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(15))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        XCTAssertTrue(counted)
        let refreshed = await coordinator.refreshAll()
        XCTAssertEqual(refreshed.providers, [.goose: .success(discoveredFiles: 1, scannedFiles: 1)])
        await coordinator.stop()
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.goose: 3])
        try database.close()
    }

    func testClineSessionsAreFoundBesideADatabaseOfItsOwn() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let root = setup.directory.appending(path: "sessions")
        for session in ["s1", "s2"] {
            let folder = root.appending(path: session)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("""
                {"agent":"lead","messages":[{"id":"\(session)","role":"assistant","ts":1785990000000,
                 "modelInfo":{"id":"model-a"},"metrics":{"inputTokens":3,"outputTokens":4}}]}
                """.utf8).write(to: folder.appending(path: "\(session).messages.json"))
            try Data("{}".utf8).write(to: folder.appending(path: "\(session).json"))
        }
        try Data("x".utf8).write(to: root.appending(path: "sessions.db"))

        let coordinator = IngestionCoordinator(scanner: setup.scanner, watcher: FSEventWatcher())
        let result = try await coordinator.startMonitoring(roots: [.cline: root])
        await coordinator.stop()
        XCTAssertEqual(result.providers, [.cline: .success(discoveredFiles: 2, scannedFiles: 2)])
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.cline: 14])
    }

    /// An open database gains rows in its write-ahead log while the database file itself stays the same.
    func testARowThatOnlyReachedTheWriteAheadLogIsNoticedAndCounted() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let root = setup.directory.appending(path: "goose")
        let (file, database) = try StoreFixture.goose(in: root)
        try database.execute("PRAGMA journal_mode = WAL; INSERT INTO sessions(id, working_dir) VALUES ('s1', '/synthetic/one');")
        try database.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        let sizeBefore = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize

        let watcher = FSEventWatcher()
        let coordinator = IngestionCoordinator(scanner: setup.scanner, watcher: watcher)
        let results = await coordinator.results()
        _ = try await coordinator.startMonitoring(roots: [.goose: root])
        try database.execute("""
            INSERT INTO usage_ledger(session_id, created_timestamp, input_tokens, output_tokens) VALUES ('s1', 1785990000, 5, 6);
            """)
        XCTAssertEqual(try URL(filePath: file.path).resourceValues(forKeys: [.fileSizeKey]).fileSize, sizeBefore)

        let ledger = setup.ledger
        let counted = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in results {
                    let rows = try? await ledger.usageRows(in: nil, calendar: Calendar(identifier: .gregorian))
                    if rows?.isEmpty == false { return true }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(15))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        await coordinator.stop()
        XCTAssertTrue(counted)
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.goose: 11])
        try database.close()
    }

    private func message(_ id: String, input: Int) -> String {
        """
        INSERT INTO message VALUES ('\(id)', 's1', 1785990000000, '{"role":"assistant","modelID":"model-a",
          "time":{"completed":1785990000900},"tokens":{"input":\(input),"output":0}}');
        """
    }
}
