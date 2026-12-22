import Foundation
import XCTest
@testable import TokenboardCore

/// OpenCode's two generations of tables, which can hold one history between them, and Kilo's version of the first.
final class OpenCodeStoreTests: XCTestCase {
    private typealias Setup = NewSourceScanTests.Setup
    private static let start: Int64 = 1_785_990_000_000

    func testAResponseCountsOnceItHasFinishedWithItsPromptAndToolCalls() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try first("opencode.db", in: setup.directory)
        try database.execute(session("s1") + session("child", parent: "s1"))
        try database.execute(user("u1", at: 0) + user("u2", at: 1, synthetic: true))
        try database.execute(assistant("a1", at: 2, completed: nil))
        _ = try await setup.scanner.scan(file: file, provider: .openCode)
        var totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [:])

        try database.execute("DELETE FROM message WHERE id = 'a1';")
        try database.execute(assistant("a1", at: 2, completed: 9) + part("t1", of: "a1", "tool") + part("t2", of: "a1", "tool"))
        try database.execute(assistant("a2", at: 10, completed: 11, input: 7))
        try database.execute(user("cu", session: "child", at: 3) + assistant("ca", session: "child", at: 4, completed: 8, input: 1))
        try database.execute(assistant("failed", at: 12, completed: 13, input: 0, output: 0, reasoning: 0, read: 0, write: 0))
        try database.execute("INSERT INTO message VALUES ('bad', 's1', \(Self.start + 14), 0, 'not json');")
        for _ in 0..<2 {
            let outcome = try await setup.scanner.scan(file: file, provider: .openCode)
            XCTAssertNil(outcome.attention)
        }
        totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.openCode: 1_000 + 907 + 901])
        XCTAssertEqual(totals.activity[.toolCalls], 2)
        XCTAssertEqual(totals.activity[.tasks], 1, "synthetic text and a subagent's instructions are not prompts")

        // The prompt after a failed response belongs to the next one that used tokens.
        try database.execute(user("u3", at: 20) + assistant("a3", at: 21, completed: 22, input: 2))
        _ = try await setup.scanner.scan(file: file, provider: .openCode)
        totals = try await setup.totals()
        XCTAssertEqual(totals.activity[.tasks], 2)
        try database.close()
    }

    func testTokensAreReadAsTheToolMeansThem() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (file, database) = try first("opencode.db", in: folder)
        try database.execute(session("s1") + assistant("a1", at: 0, completed: 9))
        try database.close()
        let response = try XCTUnwrap(OpenCodeStore(provider: .openCode).responses(in: file, .newest(5)).responses.first)
        XCTAssertEqual(response.response.tokens, ResponseTokens(
            inputUncached: 100, cacheRead: 800, cacheWrite: 50, output: 50, reasoning: 10
        ))
        XCTAssertEqual(response.response.timestamp, Date(timeIntervalSince1970: TimeInterval(Self.start + 9) / 1_000))
        XCTAssertEqual(response.directory, "/synthetic/one")
    }

    func testAForkCountsOnlyWhatItAdded() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try first("opencode.db", in: setup.directory)
        try database.execute(session("s1") + user("u1", at: 0) + assistant("a1", at: 1, completed: 9) + part("t1", of: "a1", "tool"))
        try database.execute(session("fork") + user("f-u1", session: "fork", at: 0))
        try database.execute(assistant("f-a1", session: "fork", at: 1, completed: 9) + part("f-t1", of: "f-a1", "tool"))
        try database.execute(user("f-u2", session: "fork", at: 100) + assistant("f-a2", session: "fork", at: 101, completed: 109, input: 5))
        _ = try await setup.scanner.scan(file: file, provider: .openCode)
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.openCode: 1_000 + 905])
        XCTAssertEqual(totals.activity[.tasks], 2)
        XCTAssertEqual(totals.activity[.toolCalls], 1)
        try database.close()
    }

    func testAHistoryConvertedToTheNewerTablesIsNotCountedAgain() async throws {
        for scansBefore in [true, false] {
            let setup = try await Setup()
            defer { setup.remove() }
            let (file, database) = try first("opencode.db", in: setup.directory)
            try database.execute(session("s1") + user("u1", at: 0) + assistant("a1", at: 1, completed: 9) + part("t1", of: "a1", "tool"))
            if scansBefore { _ = try await setup.scanner.scan(file: file, provider: .openCode) }

            try second(database)
            try database.execute(newSession("s1") + newMessage("u1", "user", seq: 0, at: 0, "{}"))
            // The conversion writes the row's update time as the completion time.
            try database.execute(newAssistant("a1", seq: 1, at: 1, completed: 5_000, content: #"[{"type":"tool","id":"c1"}]"#))
            try database.execute(newMessage("u2", "user", seq: 2, at: 6_000, "{}") + newAssistant("a2", seq: 3, at: 6_001, completed: 6_009, input: 3))
            try database.execute("INSERT INTO session_part VALUES ('a2', 's1', 0, 'tool'), ('a2', 's1', 1, 'text');")
            for _ in 0..<2 { _ = try await setup.scanner.scan(file: file, provider: .openCode) }
            let totals = try await setup.totals()
            XCTAssertEqual(totals.tokens, [.openCode: 1_000 + 903], "scanned before: \(scansBefore)")
            XCTAssertEqual(totals.activity[.tasks], 2)
            XCTAssertEqual(totals.activity[.toolCalls], 2)
            try database.close()
        }
    }

    func testNewerTablesCountCompactionsAndLeaveClaudeCodesOwnTurnsToItsLog() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let (file, database) = try StoreFixture.database(named: "opencode-next.db", in: setup.directory, "")
        try second(database)
        try database.execute(newSession("s1") + newSession("fork"))
        try database.execute(newMessage("u1", "user", seq: 0, at: 0, "{}") + newAssistant("a1", seq: 1, at: 1, completed: 9))
        try database.execute(newAssistant("f_1", session: "fork", seq: 1, at: 1, completed: 9))
        let tokens = #""tokens":{"input":10,"output":5,"reasoning":0,"cache":{"read":0,"write":0}}"#
        try database.execute(newMessage("c1", "compaction", seq: 2, at: 20, #"{"status":"completed","model":{"id":"model-a"},\#(tokens)}"#))
        try database.execute(newMessage("c2", "compaction", seq: 3, at: 21, #"{"status":"running"}"#))
        try database.execute(newAssistant("cc", seq: 4, at: 30, completed: 39, provider: "claude-agent"))
        try database.execute(newAssistant("open", seq: 5, at: 40, completed: nil))
        _ = try await setup.scanner.scan(file: file, provider: .openCode)
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.openCode: 1_015])
        XCTAssertEqual(totals.activity[.tasks], 1)
        try database.close()
    }

    func testAKiloMessageCountsEveryStepUnderTheModelThatAnswered() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (file, database) = try first("kilo.db", in: folder)
        try database.execute(session("s1") + assistant("a1", at: 0, completed: 9))
        for (id, input) in [("p1", 40), ("p2", 100)] {
            try database.execute("""
                INSERT INTO part VALUES ('\(id)', 'a1', 's1', 0, 0, '{"type":"step-finish","model":{"modelID":"model-b"},
                  "tokens":{"input":\(input),"output":1,"reasoning":0,"cache":{"read":2,"write":0}}}');
                """)
        }
        try database.close()
        let page = try OpenCodeStore(provider: .kilo).responses(in: file, .page(after: 0, limit: 5))
        XCTAssertEqual(page.responses.map(\.response.tokens), [ResponseTokens(inputUncached: 140, cacheRead: 4, output: 2)])
        XCTAssertEqual(page.responses.map(\.response.model), ["model-b"])
    }

    func testAFullReadPassesPagesWithoutResponsesAndContinuesInTheNewerTables() throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (file, database) = try first("opencode.db", in: folder)
        try database.execute(session("s1") + (0..<5).map { user("u\($0)", at: Int64($0)) }.joined())
        try database.execute(assistant("a1", at: 10, completed: 19))
        try second(database)
        try database.execute(newSession("s1") + newAssistant("n1", seq: 0, at: 30, completed: 39))
        try database.close()

        let store = OpenCodeStore(provider: .openCode)
        var position: Int64 = 0
        var sessions = 0
        var pages = 0
        while let last = try store.responses(in: file, .page(after: position, limit: 2)).lastPosition {
            sessions += try store.responses(in: file, .page(after: position, limit: 2)).responses.count
            XCTAssertGreaterThan(last, position)
            position = last
            pages += 1
        }
        XCTAssertEqual(sessions, 2)
        XCTAssertEqual(pages, 4)
    }

    func testEachToolReadsOnlyItsOwnDatabases() {
        let folder = URL(filePath: "/synthetic/opencode")
        for (name, provider) in [
            ("opencode.db", Provider.openCode), ("opencode-next.db", .openCode), ("kilo.db", .kilo), ("kilo-dev.db", .kilo),
        ] {
            let file = folder.appending(path: name)
            XCTAssertEqual(Provider.allCases.filter { $0.isSessionLog(file) }, [provider], name)
            XCTAssertEqual(SessionFiles.scanned(forChangeAt: folder.appending(path: name + "-wal")), file)
        }
        for name in ["auth.json", "opencode.db-shm", "opencode.db.bak", "opencode-notes.jsonl"] {
            XCTAssertFalse(Provider.openCode.isSessionLog(folder.appending(path: name)), name)
        }
    }

    // MARK: Rows

    private func temporaryFolder() -> URL { canonicalTestTemporaryDirectory.appending(path: UUID().uuidString) }

    /// Migration `20260127222353` of OpenCode, without the columns nothing here reads.
    private func first(_ name: String, in folder: URL) throws -> (URL, SQLiteConnection) {
        try StoreFixture.database(named: name, in: folder, """
            CREATE TABLE session (id text PRIMARY KEY, parent_id text, directory text NOT NULL);
            CREATE TABLE message (id text PRIMARY KEY, session_id text NOT NULL, time_created integer NOT NULL,
              time_updated integer NOT NULL, data text NOT NULL);
            CREATE TABLE part (id text PRIMARY KEY, message_id text NOT NULL, session_id text NOT NULL,
              time_created integer NOT NULL, time_updated integer NOT NULL, data text NOT NULL);
            """)
    }

    /// The OpenCode 2 tables of `schema.gen.ts`.
    private func second(_ database: SQLiteConnection) throws {
        try database.execute("""
            CREATE TABLE session_v2 (id text PRIMARY KEY, parent_id text, fork_session_id text, directory text NOT NULL);
            CREATE TABLE session_message (id text PRIMARY KEY, session_id text NOT NULL, type text NOT NULL,
              seq integer NOT NULL, time_created integer NOT NULL, time_updated integer NOT NULL, data text NOT NULL);
            CREATE TABLE session_part (message_id text NOT NULL, session_id text NOT NULL, ordinal integer NOT NULL,
              type text NOT NULL, PRIMARY KEY (message_id, ordinal));
            """)
    }

    private func session(_ id: String, parent: String? = nil) -> String {
        "INSERT INTO session VALUES ('\(id)', \(parent.map { "'\($0)'" } ?? "NULL"), '/synthetic/one');"
    }

    private func newSession(_ id: String) -> String {
        "INSERT INTO session_v2(id, directory) VALUES ('\(id)', '/synthetic/one');"
    }

    private func user(_ id: String, session: String = "s1", at time: Int64, synthetic: Bool = false) -> String {
        """
        INSERT INTO message VALUES ('\(id)', '\(session)', \(Self.start + time), 0, '{"role":"user"}');
        INSERT INTO part VALUES ('p-\(id)', '\(id)', '\(session)', 0, 0, '{"type":"text","synthetic":\(synthetic)}');
        """
    }

    private func part(_ id: String, of message: String, _ type: String) -> String {
        "INSERT INTO part VALUES ('\(id)', '\(message)', 's1', 0, 0, '{\"type\":\"\(type)\"}');"
    }

    private func assistant(
        _ id: String, session: String = "s1", at time: Int64, completed: Int64?, input: Int = 100, output: Int = 40,
        reasoning: Int = 10, read: Int = 800, write: Int = 50
    ) -> String {
        let done = completed.map { #","completed":\#(Self.start + $0)"# } ?? ""
        return """
        INSERT INTO message VALUES ('\(id)', '\(session)', \(Self.start + time), 0, '{"role":"assistant",
          "providerID":"p","modelID":"model-a","time":{"created":\(Self.start + time)\(done)},"tokens":{"input":\(input),
          "output":\(output),"reasoning":\(reasoning),"cache":{"read":\(read),"write":\(write)}}}');
        """
    }

    private func newMessage(
        _ id: String, _ type: String, session: String = "s1", seq: Int, at time: Int64, _ data: String
    ) -> String {
        "INSERT INTO session_message VALUES ('\(id)', '\(session)', '\(type)', \(seq), \(Self.start + time), 0, '\(data)');"
    }

    private func newAssistant(
        _ id: String, session: String = "s1", seq: Int, at time: Int64, completed: Int64?, input: Int = 100,
        provider: String = "p", content: String = "[]"
    ) -> String {
        let done = completed.map { #","completed":\#(Self.start + $0)"# } ?? ""
        return newMessage(id, "assistant", session: session, seq: seq, at: time, """
            {"model":{"id":"model-a","providerID":"\(provider)"},"content":\(content),
            "time":{"created":\(Self.start + time)\(done)},"tokens":{"input":\(input),"output":40,"reasoning":10,
            "cache":{"read":800,"write":50}}}
            """)
    }
}
