import Foundation
import XCTest
@testable import TokenboardCore

/// Claude Code agent activity through the scanner and ledger: live scans, state carried between scans, and the
/// exactly-once backfill of history imported by a parser that did not count tasks, tool calls or lines.
final class AgentActivityCountingTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "UTC")!
        return value
    }

    func testScanCountsTasksToolCallsAndLinesAndMarksActivityCounted() async throws {
        let setup = try await makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try write(session(), to: setup.file)
        let before = try await setup.ledger.hasCountedAgentActivity()

        _ = try await setup.scanner.scan(file: setup.file, provider: .claudeCode)

        let totals = try await totals(setup.ledger)
        XCTAssertFalse(before)
        XCTAssertEqual(totals.adapter, expectedSessionActivity)
        XCTAssertEqual(totals.all[.requests], 2)
        let counted = try await setup.ledger.hasCountedAgentActivity()
        XCTAssertTrue(counted)
    }

    func testAPromptAndItsResponseInSeparateScansAreOneTask() async throws {
        let setup = try await makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try write([assistant(message: "m-0", blocks: #"[{"type":"text"}]"#), prompt()], to: setup.file)
        _ = try await setup.scanner.scan(file: setup.file, provider: .claudeCode)
        let fingerprint = try await setup.ledger.sourceFingerprint(provider: .claudeCode, stableID: "session-a")
        let stored = try await setup.ledger.checkpoint(for: fingerprint)
        XCTAssertEqual(stored?.adapterState, ["current_model": "claude-opus-test", "pending_task": "true"])

        try append([assistant(message: "m-1", blocks: #"[{"type":"text"}]"#)], to: setup.file)
        _ = try await setup.scanner.scan(file: setup.file, provider: .claudeCode)

        let totals = try await totals(setup.ledger)
        XCTAssertEqual(totals.adapter[.tasks], 1)
    }

    /// The real pre-upgrade state: usage and usage-derived counters were imported and backfilled by parser
    /// version 1, which counted no tasks, tool calls or lines; v11 armed the adapter prefix.
    func testBackfillCountsAdapterActivityInHistoryOnceWithoutRecountingUsage() async throws {
        let setup = try await makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try write(session(), to: setup.file)
        let imported = try await setup.scanner.scan(file: setup.file, provider: .claudeCode)
        try execute(
            """
            DELETE FROM agent_activity_buckets
              WHERE counter IN ('tasks', 'tool_calls', 'lines_added', 'lines_removed');
            UPDATE source_checkpoints
              SET parser_version = 1, adapter_state_json = '{}', agent_activity_counted_from_offset = 0;
            """,
            in: setup.directory
        )
        try rearmV11(in: setup.directory)
        let usageBefore = try await setup.ledger.usageRows(in: nil, calendar: calendar)
        let before = try await totals(setup.ledger)
        XCTAssertEqual(before.adapter, [:])
        let pending = try await setup.ledger.agentActivityBackfillPendingCountsByProvider()
        XCTAssertEqual(pending, [.claudeCode: 1])

        let first = try await setup.scanner.backfillAgentActivity(file: setup.file, provider: .claudeCode)
        let second = try await setup.scanner.backfillAgentActivity(file: setup.file, provider: .claudeCode)

        XCTAssertEqual(first, ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: imported.finalOffset))
        XCTAssertEqual(second, ScanOutcome(committedUsageRecords: 0, skippedRecords: 0, finalOffset: 0))
        let after = try await totals(setup.ledger)
        XCTAssertEqual(after.adapter, expectedSessionActivity)
        XCTAssertEqual(after.usageDerived, before.usageDerived, "requests, context and activity tokens are not re-added")
        let usageAfter = try await setup.ledger.usageRows(in: nil, calendar: calendar)
        XCTAssertEqual(usageAfter, usageBefore)
        let remaining = try await setup.ledger.agentActivityBackfillPendingCountsByProvider()
        XCTAssertEqual(remaining, [:])

        // New lines after the upgrade are counted live, on top of the backfilled history.
        try append([prompt(), assistant(message: "m-3", blocks: #"[{"type":"tool_use"}]"#)], to: setup.file)
        _ = try await setup.scanner.scan(file: setup.file, provider: .claudeCode)
        let live = try await totals(setup.ledger)
        XCTAssertEqual(live.adapter[.tasks], 3)
        XCTAssertEqual(live.adapter[.toolCalls], 6)
        XCTAssertEqual(live.all[.requests], 3)
    }

    /// History whose usage-derived counters were never backfilled either: one pass counts both families, each
    /// over its own prefix.
    func testBackfillCountsEachCounterFamilyOverItsOwnPrefix() async throws {
        let setup = try await makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let lines = session()
        try write(lines, to: setup.file)
        _ = try await setup.scanner.scan(file: setup.file, provider: .claudeCode)
        // Usage-derived counters are missing for the first request only; adapter counters for the whole file.
        let firstRequestEnd = Int64(lines.prefix(2).map { $0.utf8.count + 1 }.reduce(0, +))
        try execute(
            """
            DELETE FROM agent_activity_buckets;
            UPDATE source_checkpoints SET parser_version = 1, adapter_state_json = '{}',
              agent_activity_counted_from_offset = \(firstRequestEnd);
            """,
            in: setup.directory
        )
        try rearmV11(in: setup.directory)

        _ = try await setup.scanner.backfillAgentActivity(file: setup.file, provider: .claudeCode)

        let after = try await totals(setup.ledger)
        XCTAssertEqual(after.adapter, expectedSessionActivity)
        XCTAssertEqual(after.all[.requests], 1, "only the request below the usage prefix is backfilled")
    }

    func testMigrationsArmOnlySourcesImportedByAParserThatCountedNoAdapterActivity() async throws {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appending(path: "ledger.sqlite")
        let connection = try SQLiteConnection(url: database)
        try DatabaseMigrator(
            connection: connection,
            backupDirectory: directory.appending(path: "Backups"),
            migrations: Array(Migrations.all.prefix(10))
        ).migrate()
        let digest = { (character: Character) in String(repeating: character, count: 64) }
        try connection.execute(
            """
            INSERT INTO source_checkpoints(fingerprint, provider, parser_version, byte_offset, file_size,
              cumulative_metrics_json, adapter_state_json, agent_activity_counted_from_offset)
            VALUES('\(digest("a"))', 'claude_code', 1, 500, 500, '{}', '{}', 0),
                  ('\(digest("b"))', 'claude_code', 2, 700, 700, '{}', '{}', 0),
                  ('\(digest("c"))', 'codex', 1, 900, 900, '{}', '{}', 300),
                  ('\(digest("d"))', 'codex', 2, 400, 400, '{}', '{}', 0);
            """
        )
        try connection.close()

        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: directory.appending(path: "Backups"))
        try await ledger.migrate()

        let oldClaude = try await ledger.agentActivityBackfillPrefix(for: digest("a"))
        let newClaude = try await ledger.agentActivityBackfillPrefix(for: digest("b"))
        let oldCodex = try await ledger.agentActivityBackfillPrefix(for: digest("c"))
        let newCodex = try await ledger.agentActivityBackfillPrefix(for: digest("d"))
        XCTAssertEqual(oldClaude, AgentActivityBackfillPrefix(usageEnd: 0, adapterEnd: 500))
        XCTAssertEqual(newClaude, .counted)
        XCTAssertEqual(oldCodex, AgentActivityBackfillPrefix(usageEnd: 300, adapterEnd: 900))
        XCTAssertEqual(newCodex, .counted)
    }

    func testCodexScanCountsHumanTurnsAndToolCallsButNotRepeatedSnapshotsOrSubagentTurns() async throws {
        let setup = try await makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let human = setup.directory.appending(path: "rollout-human.jsonl")
        let subagent = setup.directory.appending(path: "rollout-subagent.jsonl")
        try write([
            #"{"type":"session_meta","payload":{"id":"codex-a","source":"cli"}}"#,
            #"{"type":"turn_context","payload":{"model":"gpt-test"}}"#,
            codexTurnStarted(turn: "t-1"),
            #"{"timestamp":"2026-08-05T10:00:00Z","type":"response_item","payload":{"type":"function_call","name":"shell"}}"#,
            #"{"timestamp":"2026-08-05T10:00:01Z","type":"response_item","payload":{"type":"function_call_output"}}"#,
            codexTokenCount(at: "10:00:02", total: 140),
            codexTurnStarted(turn: "t-2"),
            codexTokenCount(at: "10:01:00", total: 140),
            #"{"timestamp":"2026-08-05T10:01:01Z","type":"response_item","payload":{"type":"custom_tool_call","name":"apply_patch"}}"#,
            codexTokenCount(at: "10:01:02", total: 160)
        ], to: human)
        try write([
            #"{"type":"session_meta","payload":{"id":"codex-b","source":{"subagent":{"review":{}}}}}"#,
            #"{"type":"turn_context","payload":{"model":"gpt-test"}}"#,
            codexTurnStarted(turn: "t-9"),
            #"{"timestamp":"2026-08-05T10:02:00Z","type":"response_item","payload":{"type":"function_call","name":"shell"}}"#,
            codexTokenCount(at: "10:02:01", total: 50)
        ], to: subagent)

        _ = try await setup.scanner.scan(file: human, provider: .codex)
        _ = try await setup.scanner.scan(file: subagent, provider: .codex)

        let totals = try await totals(setup.ledger)
        XCTAssertEqual(totals.adapter, [.tasks: 2, .toolCalls: 3], "the repeated snapshot does not carry turn t-2")
        XCTAssertEqual(totals.all[.requests], 3)
    }

    func testCodexBackfillCountsTasksAndToolCallsOnceWithoutRecountingUsage() async throws {
        let setup = try await makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let file = setup.directory.appending(path: "rollout.jsonl")
        try write([
            #"{"type":"session_meta","payload":{"id":"codex-a"}}"#,
            #"{"type":"turn_context","payload":{"model":"gpt-test"}}"#,
            #"{"timestamp":"2026-08-05T09:59:00Z","type":"event_msg","payload":{"type":"user_message","message":"x"}}"#,
            #"{"timestamp":"2026-08-05T10:00:00Z","type":"response_item","payload":{"type":"function_call","name":"shell"}}"#,
            codexTokenCount(at: "10:00:02", total: 140)
        ], to: file)
        _ = try await setup.scanner.scan(file: file, provider: .codex)
        try execute(
            """
            DELETE FROM agent_activity_buckets WHERE counter IN ('tasks', 'tool_calls');
            UPDATE source_checkpoints SET parser_version = 1, adapter_state_json = '{"current_model":"gpt-test"}',
              adapter_activity_counted_from_offset = byte_offset;
            """,
            in: setup.directory
        )
        let before = try await totals(setup.ledger)

        _ = try await setup.scanner.backfillAgentActivity(file: file, provider: .codex)
        _ = try await setup.scanner.backfillAgentActivity(file: file, provider: .codex)

        let after = try await totals(setup.ledger)
        XCTAssertEqual(after.adapter, [.tasks: 1, .toolCalls: 1])
        XCTAssertEqual(after.usageDerived, before.usageDerived)
    }

    /// A subagent rollout imported by parser version 1 has no automated flag in its checkpoint and is already past
    /// its `session_meta`; turns appended after the upgrade must still not count as human tasks.
    func testCodexSubagentImportedBeforeTheUpgradeStillStartsNoTasks() async throws {
        let setup = try await makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let file = setup.directory.appending(path: "rollout-subagent.jsonl")
        try write([
            #"{"type":"session_meta","payload":{"id":"codex-b","source":{"subagent":"review"}}}"#,
            #"{"type":"turn_context","payload":{"model":"gpt-test"}}"#,
            codexTokenCount(at: "10:00:00", total: 100)
        ], to: file)
        _ = try await setup.scanner.scan(file: file, provider: .codex)
        try execute(
            """
            UPDATE source_checkpoints SET parser_version = 1, adapter_state_json = '{"current_model":"gpt-test"}';
            """,
            in: setup.directory
        )

        try append([codexTurnStarted(turn: "t-1"), codexTokenCount(at: "10:01:00", total: 130)], to: file)
        _ = try await setup.scanner.scan(file: file, provider: .codex)

        let totals = try await totals(setup.ledger)
        XCTAssertNil(totals.adapter[.tasks])
        XCTAssertEqual(totals.all[.requests], 2)
    }

    // MARK: - Fixtures

    private func codexTurnStarted(turn: String) -> String {
        #"{"timestamp":"2026-08-05T09:59:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"\#(turn)"}}"#
    }

    /// A token count whose last request used 7 tokens; `total` names the cumulative snapshot.
    private func codexTokenCount(at time: String, total: Int) -> String {
        #"{"timestamp":"2026-08-05T\#(time)Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":5,"cached_input_tokens":1,"output_tokens":2,"total_tokens":7},"total_token_usage":{"input_tokens":\#(total - 40),"cached_input_tokens":20,"output_tokens":40,"total_tokens":\#(total)}}}}"#
    }

    /// Two tasks with five tool calls (one on a duplicate usage line, one server tool), one edit (+2 −1) and one
    /// created file (3 lines), plus a failed edit that does not count.
    private func session() -> [String] {
        [
            prompt(),
            assistant(message: "m-1", blocks: #"[{"type":"thinking"},{"type":"tool_use"}]"#),
            assistant(message: "m-1", blocks: #"[{"type":"tool_use"}]"#),
            toolResult(#"{"structuredPatch":[{"lines":[" a","-b","+c","+d"]}]}"#),
            toolResult(#"{"structuredPatch":[{"lines":["+x"]}]}"#, isError: true),
            prompt(),
            assistant(message: "m-2", blocks: #"[{"type":"server_tool_use"},{"type":"tool_use"},{"type":"tool_use"}]"#),
            toolResult(#"{"type":"create","content":"1\n2\n3\n","structuredPatch":[]}"#)
        ]
    }

    private let expectedSessionActivity: [AgentActivityCounter: Int64] = [
        .tasks: 2, .toolCalls: 5, .linesAdded: 5, .linesRemoved: 1
    ]

    private func prompt() -> String {
        #"{"type":"user","timestamp":"2026-08-05T09:59:00Z","sessionId":"session-a","message":{"role":"user","content":"Do it"}}"#
    }

    private func assistant(message: String, blocks: String) -> String {
        #"{"type":"assistant","timestamp":"2026-08-05T10:00:00Z","sessionId":"session-a","requestId":"r-\#(message)","message":{"id":"\#(message)","model":"claude-opus-test","content":\#(blocks),"usage":{"input_tokens":100,"cache_read_input_tokens":40,"output_tokens":20}}}"#
    }

    private func toolResult(_ result: String, isError: Bool = false) -> String {
        #"{"type":"user","timestamp":"2026-08-05T10:01:00Z","sessionId":"session-a","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","is_error":\#(isError)}]},"toolUseResult":\#(result)}"#
    }

    private func makeSetup() async throws -> (directory: URL, file: URL, ledger: SQLiteLedger, scanner: IncrementalScanner) {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ledger = try SQLiteLedger(
            databaseURL: directory.appending(path: "ledger.sqlite"),
            backupDirectory: directory.appending(path: "Backups")
        )
        try await ledger.migrate()
        return (directory, directory.appending(path: "session-a.jsonl"), ledger, IncrementalScanner(ledger: ledger))
    }

    /// Runs v11's arming statement again on rows made to look like parser version 1 imported them.
    private func rearmV11(in directory: URL) throws {
        try execute(
            """
            UPDATE source_checkpoints SET adapter_activity_counted_from_offset = byte_offset
              WHERE provider = 'claude_code' AND parser_version < 2;
            """,
            in: directory
        )
    }

    private func execute(_ sql: String, in directory: URL) throws {
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        try connection.execute(sql)
        try connection.close()
    }

    private func write(_ lines: [String], to file: URL) throws {
        try Data(lines.map { "\($0)\n" }.joined().utf8).write(to: file)
    }

    private func append(_ lines: [String], to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(lines.map { "\($0)\n" }.joined().utf8))
    }

    private func totals(_ ledger: SQLiteLedger) async throws -> (
        all: [AgentActivityCounter: Int64],
        adapter: [AgentActivityCounter: Int64],
        usageDerived: [AgentActivityCounter: Int64]
    ) {
        let all: [AgentActivityCounter: Int64] = try await ledger.agentActivityRows(in: nil, calendar: calendar)
            .reduce(into: [:]) { result, row in result[row.counter, default: 0] += row.quantity }
        let adapterCounters: Set<AgentActivityCounter> = [.tasks, .toolCalls, .linesAdded, .linesRemoved]
        return (
            all,
            all.filter { adapterCounters.contains($0.key) },
            all.filter { !adapterCounters.contains($0.key) }
        )
    }
}
