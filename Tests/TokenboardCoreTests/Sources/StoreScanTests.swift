import Foundation
import XCTest
@testable import TokenboardCore

/// Whole-file scans of tools that keep responses in a database, with the tables their own source creates.
final class StoreScanTests: XCTestCase {
    private typealias Setup = NewSourceScanTests.Setup

    func testGooseCallsCountOnceWithTheirPromptAndToolCalls() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try StoreFixture.goose(in: setup.directory)
        try database.execute("""
            INSERT INTO sessions(id, session_type, working_dir, created_at) VALUES
              ('s1', 'user', '/synthetic/one', datetime(1785990000, 'unixepoch')),
              ('s2', 'sub_agent', '/synthetic/two', datetime(1785990000, 'unixepoch'));
            INSERT INTO messages(session_id, role, content_json, created_timestamp, metadata_json) VALUES
              ('s1', 'user', '[{"type":"text","text":"x"}]', 1785990000, '{"userVisible":true}'),
              ('s1', 'user', '[{"type":"text","text":"x"}]', 1785990000, '{"userVisible":true,"steer":true}'),
              ('s1', 'assistant', '[{"type":"toolRequest","id":"c1"},{"type":"toolRequest","id":"c2"}]', 1785990005, '{}'),
              ('s1', 'user', '[{"type":"toolResponse","id":"c1"}]', 1785990006, '{"userVisible":true}'),
              ('s2', 'user', '[{"type":"text","text":"x"}]', 1785990000, '{"userVisible":true}');
            INSERT INTO usage_ledger(session_id, created_timestamp, model, input_tokens, output_tokens, total_tokens,
              cache_read_tokens, cache_write_tokens, cost_source) VALUES
              ('s1', 1785990001, NULL, 9000, 900, 9900, 0, 0, 'carried_forward'),
              ('s1', 1785990005, 'claude-sonnet-4-5', 950, 50, 1000, 800, 50, NULL),
              ('s1', 1785990009, 'claude-sonnet-4-5', 100, 10, 110, NULL, NULL, NULL),
              ('s2', 1785990005, 'claude-sonnet-4-5', 7, 3, 10, 0, 0, NULL);
            """)
        let store = GooseStore()
        let page = try store.responses(in: file, .page(after: 0, limit: 10))
        XCTAssertEqual(page.lastPosition, 4)
        XCTAssertEqual(page.responses.map(\.response.tokens), [
            ResponseTokens(inputUncached: 100, cacheRead: 800, cacheWrite: 50, output: 50),
            ResponseTokens(inputUncached: 100, output: 10),
            ResponseTokens(inputUncached: 7, output: 3),
        ])
        XCTAssertEqual(page.responses.map(\.activity.toolCalls), [2, 0, 0])

        for _ in 0..<2 {
            let outcome = try await setup.scanner.scan(file: file, provider: .goose)
            XCTAssertNil(outcome.attention)
        }
        var totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.goose: 1_120])
        XCTAssertEqual(totals.activity[.toolCalls], 2)

        try database.execute("""
            INSERT INTO messages(session_id, role, content_json, created_timestamp, metadata_json) VALUES
              ('s1', 'user', '[{"type":"text","text":"x"}]', 1785990100, '{"userVisible":true}'),
              ('s1', 'assistant', 'not json', 1785990101, NULL);
            INSERT INTO usage_ledger(session_id, created_timestamp, model, input_tokens, output_tokens)
              VALUES ('s1', 1785990105, 'claude-sonnet-4-5', 5, 5);
            """)
        _ = try await setup.scanner.scan(file: file, provider: .goose)
        totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.goose: 1_130])
        XCTAssertEqual(totals.activity[.tasks], 1, "the first prompt went before the carried total")
        try database.close()
    }

    func testMessagesCopiedIntoAGooseSessionAreNotNewPromptsOrCalls() throws {
        let folder = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (file, database) = try StoreFixture.goose(in: folder)
        try database.execute("""
            INSERT INTO sessions(id, working_dir, created_at) VALUES ('copy', '/synthetic', datetime(1785990000, 'unixepoch'));
            INSERT INTO messages(session_id, role, content_json, created_timestamp, metadata_json) VALUES
              ('copy', 'user', '[{"type":"text","text":"x"}]', 1785980000, '{"userVisible":true}'),
              ('copy', 'assistant', '[{"type":"toolRequest","id":"c1"}]', 1785980001, '{}'),
              ('copy', 'user', '[{"type":"text","text":"x"}]', 1785990000, '{"userVisible":true}');
            INSERT INTO usage_ledger(session_id, created_timestamp, input_tokens, output_tokens) VALUES ('copy', 1785990002, 1, 1);
            """)
        try database.close()
        let page = try GooseStore().responses(in: file, .newest(5))
        XCTAssertEqual(page.responses.map(\.activity), [AgentActivityDelta(tasks: 1, toolCalls: 0)])
        XCTAssertNil(page.responses.first?.response.model)
    }

    func testAGooseThatPredatesTheLedgerCountsNothingAndAnotherProgramsDatabaseIsReported() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try StoreFixture.goose(in: setup.directory)
        try database.execute("DROP TABLE usage_ledger;")
        var outcome = try await setup.scanner.scan(file: file, provider: .goose)
        XCTAssertEqual(outcome, ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: 0))
        try database.execute("DROP TABLE messages; DROP TABLE sessions; CREATE TABLE other(id INTEGER);")
        outcome = try await setup.scanner.scan(file: file, provider: .goose)
        XCTAssertEqual(outcome.attention, .missingStableIdentity)
        try database.close()
    }

    func testAZCodeRequestCountsWhenItHasEndedAndATurnIsOnePrompt() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try StoreFixture.zcode(in: setup.directory)
        try database.execute("""
            INSERT INTO session(id, directory, parent_id, task_type) VALUES
              ('s1', '/synthetic/one', NULL, 'interactive'), ('s2', '/synthetic/one', 's1', 'interactive');
            """)
        try database.execute(StoreFixture.zcodeUsage("u1", status: "running", completedAt: nil, input: 0, output: 0, calls: 0))
        _ = try await setup.scanner.scan(file: file, provider: .zcode)
        var totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [:])

        try database.execute("""
            UPDATE model_usage SET status = 'completed', completed_at = 1785990009000, input_tokens = 950, output_tokens = 50,
              reasoning_tokens = 10, cache_creation_input_tokens = 50, cache_read_input_tokens = 800,
              computed_total_tokens = 1000, tool_call_count = 2 WHERE id = 'u1';
            """)
        try database.execute(StoreFixture.zcodeUsage("u2", status: "error", completedAt: 1_785_990_010_000, input: 20, output: 0, calls: 0))
        try database.execute(StoreFixture.zcodeUsage("u3", status: "error", completedAt: 1_785_990_011_000, input: 0, output: 0, calls: 0))
        try database.execute(StoreFixture.zcodeUsage(
            "u4", session: "s2", status: "completed", completedAt: 1_785_990_012_000, input: 4, output: 1, calls: 1
        ))
        for _ in 0..<2 { _ = try await setup.scanner.scan(file: file, provider: .zcode) }
        totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.zcode: 1_025])
        XCTAssertEqual(totals.activity[.toolCalls], 3)
        XCTAssertEqual(totals.activity[.tasks], 1, "one turn, and none for the subagent")
        try database.close()
    }

    func testAFullReadGoesThroughEveryPageAndProjectsAddUpToTheTotals() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try StoreFixture.zcode(in: setup.directory)
        try database.execute("""
            INSERT INTO session(id, directory, task_type) VALUES ('s1', '/synthetic/one', 'interactive'), ('s2', '/synthetic/two', 'interactive');
            """)
        let count = IncrementalScanner.responsesPerPage * 2 + 1
        try database.transaction {
            for index in 0..<count {
                try database.execute(StoreFixture.zcodeUsage(
                    "u\(index)", session: index % 2 == 0 ? "s1" : "s2", status: "completed",
                    completedAt: 1_785_990_000_000 + Int64(index), input: 1, output: 1, calls: 0
                ))
            }
        }
        _ = try await setup.scanner.scan(file: file, provider: .zcode)
        var totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.zcode: Int64(count * 2)])

        // Turned on later: everything counted before is attributed, once.
        await setup.scanner.setProjectDetailCollectionEnabled(true)
        for _ in 0..<2 { _ = try await setup.scanner.scan(file: file, provider: .zcode) }
        try database.execute(StoreFixture.zcodeUsage("last", session: "s2", status: "completed", completedAt: 1_785_990_500_000, input: 3, output: 0, calls: 0))
        _ = try await setup.scanner.scan(file: file, provider: .zcode)
        totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.zcode: Int64(count * 2 + 3)])
        let projects = try await setup.ledger.projectUsage(
            in: DateInterval(start: Date(timeIntervalSince1970: 1_785_980_000), duration: 86_400), tokenScope: .all
        )
        let byLabel = projects.buckets.reduce(into: [String: Int64]()) {
            $0[projects.labels[$1.projectID] ?? "", default: 0] += $1.attributionTokens
        }
        XCTAssertEqual(byLabel, ["one": Int64(count + 1), "two": Int64(count - 1 + 3)])
        try database.close()
    }

    func testOnlyTheDatabaseItselfIsFoundAndItsLogStandsForIt() async throws {
        let folder = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (file, database) = try StoreFixture.goose(in: folder)
        let copy = folder.appending(path: "copy")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: copy.appending(path: "a.jsonl"))
        XCTAssertEqual(try LogDiscovery().jsonlFiles(under: folder), [file])
        XCTAssertTrue(Provider.goose.isSessionLog(file))
        XCTAssertFalse(Provider.zcode.isSessionLog(file))
        XCTAssertFalse(Provider.codex.isSessionLog(file))
        XCTAssertEqual(SessionFiles.scanned(forChangeAt: URL(filePath: file.path + "-wal")), file)
        let other = folder.appending(path: "other.db-wal")
        XCTAssertEqual(SessionFiles.scanned(forChangeAt: other), other)
        try database.close()
    }
}

enum StoreFixture {
    /// `create_schema` of Goose's `session_manager.rs`, without the columns nothing here reads.
    static func goose(in folder: URL) throws -> (URL, SQLiteConnection) {
        try database(named: "sessions.db", in: folder, """
            CREATE TABLE sessions (id TEXT PRIMARY KEY, session_type TEXT NOT NULL DEFAULT 'user', working_dir TEXT NOT NULL,
              created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP, parent_session_id TEXT);
            CREATE TABLE messages (id INTEGER PRIMARY KEY AUTOINCREMENT, message_id TEXT, session_id TEXT NOT NULL,
              role TEXT NOT NULL, content_json TEXT NOT NULL, created_timestamp INTEGER NOT NULL, metadata_json TEXT);
            CREATE TABLE usage_ledger (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL,
              created_timestamp INTEGER NOT NULL, model TEXT, input_tokens INTEGER, output_tokens INTEGER,
              total_tokens INTEGER, cache_read_tokens INTEGER, cache_write_tokens INTEGER, cost REAL, cost_source TEXT,
              is_compaction INTEGER DEFAULT 0);
            CREATE INDEX idx_messages_session_created ON messages(session_id, created_timestamp, id);
            CREATE INDEX idx_usage_ledger_session ON usage_ledger(session_id);
            """)
    }

    /// `schema.baseline.sql` of ZCode, without the columns nothing here reads.
    static func zcode(in folder: URL) throws -> (URL, SQLiteConnection) {
        try database(named: "db.sqlite", in: folder, """
            CREATE TABLE session (id text primary key, parent_id text, directory text not null,
              task_type text not null default 'interactive');
            CREATE TABLE model_usage (id text primary key, session_id text not null, turn_id text, model_id text not null,
              status text not null check(status in ('running', 'completed', 'error', 'cancelled')), completed_at integer,
              tool_call_count integer not null default 0, input_tokens integer not null default 0,
              output_tokens integer not null default 0, reasoning_tokens integer not null default 0,
              cache_creation_input_tokens integer not null default 0, cache_read_input_tokens integer not null default 0,
              computed_total_tokens integer not null default 0);
            CREATE INDEX model_usage_session_turn_idx ON model_usage(session_id, turn_id);
            """)
    }

    static func zcodeUsage(
        _ id: String, session: String = "s1", status: String, completedAt: Int64?, input: Int, output: Int, calls: Int
    ) -> String {
        """
        INSERT INTO model_usage(id, session_id, turn_id, model_id, status, completed_at, tool_call_count, input_tokens,
          output_tokens, computed_total_tokens)
        VALUES ('\(id)', '\(session)', 't1', 'glm-4.6', '\(status)', \(completedAt.map(String.init) ?? "NULL"), \(calls),
          \(input), \(output), \(input + output));
        """
    }

    static func database(named name: String, in folder: URL, _ schema: String) throws -> (URL, SQLiteConnection) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        let connection = try SQLiteConnection(url: file)
        try connection.execute(schema)
        return (file, connection)
    }
}
