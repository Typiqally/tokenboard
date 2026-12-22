import Foundation
import XCTest
@testable import TokenboardCore

/// Records no tool writes: each is left out, and what surrounds it still counts.
final class HostileStoreTests: XCTestCase {
    private typealias Setup = NewSourceScanTests.Setup

    func testGooseRowsWithImpossibleNumbersAreLeftOut() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try StoreFixture.goose(in: setup.directory)
        let low = "(-9223372036854775807 - 1)", high = "9223372036854775807"
        try database.execute("""
            INSERT INTO sessions(id, working_dir) VALUES ('s1', '/synthetic/one');
            INSERT INTO usage_ledger(session_id, created_timestamp, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens) VALUES
              ('s1', 1785990000, 0, 1, \(low), 0),
              ('s1', 1785990000, 0, 1, \(high), \(high)),
              ('s1', 1785990000, \(high), 0, 0, 0),
              ('s1', 1785990000, \(high), 0, 0, 0),
              ('s1', \(high), 1, 0, 0, 0),
              ('s1', \(low), 1, 0, 0, 0),
              ('s1', 1785990000, 5, 6, 0, 0);
            """)
        for _ in 0..<2 {
            let outcome = try await setup.scanner.scan(file: file, provider: .goose)
            XCTAssertNil(outcome.attention)
        }
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.goose: 11])
        try database.close()
    }

    func testZCodeRowsWithImpossibleNumbersDoNotBlockTheRest() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try StoreFixture.zcode(in: setup.directory)
        try database.execute("INSERT INTO session(id, directory) VALUES ('s1', '/synthetic/one');")
        for (id, calls) in [("u1", -1), ("u2", Int.max), ("u3", Int.max)] {
            try database.execute(StoreFixture.zcodeUsage(
                id, status: "completed", completedAt: 1_785_990_000_000, input: 2, output: 1, calls: calls
            ))
        }
        try database.execute("""
            INSERT INTO model_usage(id, session_id, model_id, status, completed_at, cache_read_input_tokens, computed_total_tokens)
              VALUES ('u4', 's1', 'glm-4.6', 'completed', 1785990000000, -9223372036854775807 - 1, 1);
            """)
        let outcome = try await setup.scanner.scan(file: file, provider: .zcode)
        XCTAssertNil(outcome.attention)
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.zcode: 9])
        try database.close()
    }

    func testOpenCodeRowsWithImpossibleNumbersDoNotBlockTheRest() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try StoreFixture.database(named: "opencode.db", in: setup.directory, """
            CREATE TABLE session (id text PRIMARY KEY, parent_id text, directory text NOT NULL);
            CREATE TABLE message (id text PRIMARY KEY, session_id text NOT NULL, time_created integer NOT NULL, data text NOT NULL);
            CREATE TABLE part (id text PRIMARY KEY, message_id text NOT NULL, data text NOT NULL);
            CREATE TABLE session_v2 (id text PRIMARY KEY, parent_id text, directory text NOT NULL);
            CREATE TABLE session_message (id text PRIMARY KEY, session_id text NOT NULL, type text NOT NULL, seq integer NOT NULL,
              time_created integer NOT NULL, data text NOT NULL);
            INSERT INTO session VALUES ('s1', NULL, '/synthetic/one');
            INSERT INTO session_v2 VALUES ('s1', NULL, '/synthetic/one');
            """)
        let message = #"{"role":"assistant","modelID":"m","time":{"completed":1785990000900},"tokens":{"input":7,"output":0}}"#
        let step = #"{"type":"step-finish","tokens":{"input":9223372036854775807,"output":0}}"#
        let newer = #"{"model":{"id":"m"},"time":{"completed":1785990000900},"tokens":{"input":5,"output":0}}"#
        try database.execute("""
            INSERT INTO message VALUES ('a1', 's1', 1785990000000, '\(message)'), ('a2', 's1', 1785990000001, '\(message)');
            INSERT INTO part VALUES ('p1', 'a1', '\(step)'), ('p2', 'a1', '\(step)');
            INSERT INTO session_message(rowid, id, session_id, type, seq, time_created, data) VALUES
              (1, 'b1', 's1', 'assistant', 1, 1785990000002, '\(newer)'),
              (4611686018427387904, 'b2', 's1', 'assistant', 2, 1785990000003, '\(newer)');
            """)
        let outcome = try await setup.scanner.scan(file: file, provider: .openCode)
        XCTAssertNil(outcome.attention)
        let totals = try await setup.totals()
        XCTAssertNotNil(totals.tokens[.openCode])
        XCTAssertGreaterThanOrEqual(totals.tokens[.openCode] ?? 0, 7)
        XCTAssertLessThanOrEqual(totals.tokens[.openCode] ?? 0, 17)
        try database.close()
    }

    func testAnOverlongFolderIsNotKept() throws {
        let folder = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (file, database) = try StoreFixture.goose(in: folder)
        try database.execute("""
            INSERT INTO sessions(id, working_dir) VALUES ('s1', printf('/%.*c', 5000, 'x')), ('s2', printf('/%.*c', 1000, 'x'));
            INSERT INTO usage_ledger(session_id, created_timestamp, input_tokens) VALUES ('s1', 1785990000, 1), ('s2', 1785990000, 1);
            """)
        try database.close()
        let page = try GooseStore().responses(in: file, .newest(5))
        XCTAssertEqual(page.responses.map(\.directory?.count), [nil, 1_001])
    }

    func testAnEmptyDatabaseWithALogIsLeftAlone() throws {
        let folder = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "sessions.db")
        try Data().write(to: file)
        for suffix in ["-wal", "-shm"] { try Data(repeating: 1, count: 32_768).write(to: URL(filePath: file.path + suffix)) }
        XCTAssertThrowsError(try GooseStore().responses(in: file, .newest(5))) {
            XCTAssertEqual($0 as? ForeignDatabaseError, .notReady)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 3)
    }

    func testAClineFileWithTooManyValuesIsNotDecoded() throws {
        let limit = ClineStore.maximumValues
        XCTAssertTrue(ClineStore.isDecodable(Data(("[" + String(repeating: "0,", count: limit - 1) + "0]").utf8)))
        XCTAssertFalse(ClineStore.isDecodable(Data(("[" + String(repeating: "0,", count: limit) + "0]").utf8)))
        XCTAssertFalse(ClineStore.isDecodable(Data(String(repeating: "[]", count: limit + 1).utf8)))
        let text = #"{"a":"\"\\\""# + String(repeating: ",[{", count: limit) + #""}"#
        XCTAssertTrue(ClineStore.isDecodable(Data(text.utf8)), "text holds no values")
    }

    func testOnlyADatabaseDirectlyInTheGrantedFolderIsRead() {
        let root = URL(filePath: "/synthetic/data")
        for (provider, name) in [(Provider.goose, "sessions.db"), (.zcode, "db.sqlite"), (.openCode, "opencode.db"), (.kilo, "kilo.db")] {
            XCTAssertTrue(provider.isSessionLog(root.appending(path: name), in: root), name)
            XCTAssertFalse(provider.isSessionLog(root.appending(path: "worktree/" + name), in: root), name)
        }
        XCTAssertTrue(Provider.cline.isSessionLog(root.appending(path: "s1/s1.messages.json"), in: root))
        XCTAssertFalse(Provider.openCode.isSessionLog(root.appending(path: "opencode-x.messages.json"), in: root))
    }
}
