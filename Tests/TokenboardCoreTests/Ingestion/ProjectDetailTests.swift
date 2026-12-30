import Foundation
import XCTest
@testable import TokenboardCore

/// Opt-in project detail: attribution per adapter, a resumable backfill that never double counts and never touches
/// usage totals, and a delete that cannot be undone by a replay in flight. All fixtures are synthetic.
final class ProjectDetailTests: XCTestCase {
    // MARK: Attribution

    func testClaudeCodeAttributesEachResponseToTheLastComponentOfItsWorkingDirectory() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            Self.claude(id: "a1", cwd: "/synthetic/work/alpha", at: "2026-08-05T10:01:00.000Z", input: 100, output: 20),
            // A second content block of the same message repeats its usage and must not count twice.
            Self.claude(id: "a1", cwd: "/synthetic/work/alpha", at: "2026-08-05T10:01:00.000Z", input: 100, output: 20),
            Self.claude(id: "b1", cwd: "/synthetic/work/beta/../gamma/.", at: "2026-08-05T10:20:00.000Z", input: 7, output: 3),
            Self.claude(id: "a2", cwd: "/synthetic/work/alpha/", at: "2026-08-05T10:21:00.000Z", input: 1, output: 1),
        ])
        await fixture.scanner.setProjectDetailCollectionEnabled(true)

        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)

        XCTAssertEqual(try fixture.projectTotals(), ["alpha": 122, "gamma": 10])
        XCTAssertEqual(try fixture.strings("SELECT bucket_start FROM project_usage_buckets GROUP BY bucket_start;"),
                       ["1785924000", "1785924900"])
        XCTAssertEqual(try fixture.projectTotalTokens(), try fixture.usageTotalTokens())
        try fixture.assertNoPathIsStored()
    }

    func testCodexTakesTheProjectFromSessionMetaAndTurnContext() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("codex.jsonl", [
            #"{"timestamp":"2026-08-05T09:59:00.000Z","type":"session_meta","payload":{"id":"synthetic-session","cwd":"/synthetic/work/alpha"}}"#,
            #"{"timestamp":"2026-08-05T09:59:01.000Z","type":"turn_context","payload":{"model":"gpt-test"}}"#,
            Self.codexTokens(at: "2026-08-05T10:00:00.000Z", input: 100, output: 30, totalInput: 100, totalOutput: 30),
            // An unchanged cumulative snapshot repeats and must not count twice.
            Self.codexTokens(at: "2026-08-05T10:00:01.000Z", input: 100, output: 30, totalInput: 100, totalOutput: 30),
            #"{"timestamp":"2026-08-05T10:30:00.000Z","type":"turn_context","payload":{"model":"gpt-test","cwd":"/synthetic/work/beta"}}"#,
            Self.codexTokens(at: "2026-08-05T10:31:00.000Z", input: 40, output: 2, totalInput: 140, totalOutput: 32),
        ])
        await fixture.scanner.setProjectDetailCollectionEnabled(true)

        _ = try await fixture.scanner.scan(file: file, provider: .codex)

        XCTAssertEqual(try fixture.projectTotals(), ["alpha": 130, "beta": 42])
        XCTAssertEqual(try fixture.projectTotalTokens(), try fixture.usageTotalTokens())
        try fixture.assertNoPathIsStored()
    }

    func testUsageBeforeAnyWorkingDirectoryStaysUnattributed() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("codex.jsonl", [
            #"{"timestamp":"2026-08-05T09:59:00.000Z","type":"session_meta","payload":{"id":"synthetic-session"}}"#,
            #"{"timestamp":"2026-08-05T09:59:01.000Z","type":"turn_context","payload":{"model":"gpt-test"}}"#,
            Self.codexTokens(at: "2026-08-05T10:00:00.000Z", input: 100, output: 30, totalInput: 100, totalOutput: 30),
            #"{"timestamp":"2026-08-05T10:30:00.000Z","type":"turn_context","payload":{"model":"gpt-test","cwd":"/"}}"#,
            Self.codexTokens(at: "2026-08-05T10:31:00.000Z", input: 40, output: 2, totalInput: 140, totalOutput: 32),
        ])
        await fixture.scanner.setProjectDetailCollectionEnabled(true)

        _ = try await fixture.scanner.scan(file: file, provider: .codex)

        XCTAssertEqual(try fixture.projectTotals(), [:])
        XCTAssertEqual(try fixture.usageTotalTokens(), 172)
        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM project_detail_checkpoints;"), ["1"],
                       "the source is still marked replayed so it is not read again")
    }

    func testWorkingDirectoriesFromWindowsReadTheSameOnEverySystem() {
        let project = ProjectWorkingDirectory(#"c:\Users\synthetic\code\app"#)
        XCTAssertEqual(project?.normalizedPath, "C:/Users/synthetic/code/app")
        XCTAssertEqual(project?.label, "app")
        XCTAssertEqual(ProjectWorkingDirectory("C:/Users/synthetic/code/other/../app"), project)
        XCTAssertEqual(
            ProjectWorkingDirectory(#"C:\Users\synthetic\code\app\.claude\worktrees\fix"#)?.projectPath,
            project?.projectPath
        )
        // The home directory is never a repository, and a drive is never a project.
        XCTAssertEqual(ProjectWorkingDirectory(#"C:\Users\synthetic\.claude\worktrees\fix"#)?.label, "fix")
        XCTAssertNil(ProjectWorkingDirectory(#"C:\"#))
        XCTAssertNil(ProjectWorkingDirectory("C:relative"))
        XCTAssertEqual(
            ProjectWorkingDirectory(#"\\server\share\app"#)?.normalizedPath, "//server/share/app"
        )
        XCTAssertEqual(ProjectWorkingDirectory("//a/b")?.normalizedPath, "/a/b")
        XCTAssertEqual(ProjectWorkingDirectory(#"/home/a\b"#)?.label, #"a\b"#)
    }

    func testWorkingDirectoryLabelsAreLexicalBoundedAndPrintable() {
        XCTAssertEqual(ProjectWorkingDirectory("/a/b/../c/./")?.label, "c")
        XCTAssertEqual(ProjectWorkingDirectory("/a/b/../c/./")?.normalizedPath, "/a/c")
        XCTAssertNil(ProjectWorkingDirectory("relative/path"))
        XCTAssertNil(ProjectWorkingDirectory("/"))
        XCTAssertNil(ProjectWorkingDirectory("/a/.."))
        XCTAssertNil(ProjectWorkingDirectory("/a/\u{7}\u{1B}"))
        XCTAssertEqual(ProjectWorkingDirectory("/a/x\u{0}y")?.label, "xy")
        XCTAssertEqual(ProjectWorkingDirectory("/a/one\u{2028}two\u{2029}three\u{85}")?.label, "onetwothree")
        XCTAssertNil(ProjectWorkingDirectory("/a/\u{2028}\u{2029}"))
        XCTAssertEqual(ProjectWorkingDirectory("/a/" + String(repeating: "é", count: 200))?.label.unicodeScalars.count, 80)
        XCTAssertNil(ProjectWorkingDirectory("/" + String(repeating: "a", count: 5000)))
    }

    // MARK: Opt-in, backfill, resume

    func testCollectionIsOffByDefaultAndReadsNothingExtra() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            Self.claude(id: "a1", cwd: "/synthetic/work/alpha", at: "2026-08-05T10:01:00.000Z", input: 100, output: 20),
        ])

        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)

        XCTAssertEqual(try fixture.usageTotalTokens(), 120)
        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM project_usage_buckets;"), ["0"])
        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM project_labels;"), ["0"])
        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM project_detail_checkpoints;"), ["0"])
    }

    func testEnablingBackfillsImportedHistoryOnceWithoutChangingUsageTotals() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", (0..<1_203).map { index in
            Self.claude(id: "m\(index)", cwd: "/synthetic/work/p\(index % 3)",
                        at: "2026-08-05T10:\(String(format: "%02d", index % 60)):00.000Z", input: 10, output: 1)
        })
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        let usageBefore = try fixture.strings("SELECT * FROM usage_buckets ORDER BY 1, 2, 3, 4;")

        await fixture.scanner.setProjectDetailCollectionEnabled(true)
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)

        XCTAssertEqual(try fixture.strings("SELECT * FROM usage_buckets ORDER BY 1, 2, 3, 4;"), usageBefore)
        XCTAssertEqual(try fixture.projectTotals(), ["p0": 401 * 11, "p1": 401 * 11, "p2": 401 * 11] as [String: Int64])
        XCTAssertEqual(try fixture.projectTotalTokens(), try fixture.usageTotalTokens())

        try fixture.append(file, [
            Self.claude(id: "late", cwd: "/synthetic/work/p1", at: "2026-08-05T11:00:00.000Z", input: 5, output: 5),
        ])
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        XCTAssertEqual(try fixture.projectTotals()["p1"], 401 * 11 + 10)
        XCTAssertEqual(try fixture.projectTotalTokens(), try fixture.usageTotalTokens())
    }

    func testAnInterruptedBackfillResumesFromItsCheckpointWithoutDoubleCounting() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", (0..<1_203).map { index in
            Self.claude(id: "m\(index)", cwd: "/synthetic/work/p\(index % 2)",
                        at: "2026-08-05T10:\(String(format: "%02d", index % 60)):00.000Z", input: 10, output: 1)
        })
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        let failing = FailingProjectDetailStore(ledger: fixture.ledger, failOnCommit: 2)
        let interrupted = IncrementalScanner(ledger: fixture.ledger, projectDetail: failing)
        await interrupted.setProjectDetailCollectionEnabled(true)

        let outcome = try await interrupted.scan(file: file, provider: .claudeCode)

        XCTAssertNil(outcome.attention, "a failed replay never fails usage import")
        let partial = try fixture.projectTotalTokens()
        XCTAssertEqual(partial, 500 * 11, "only the first batch committed")

        await fixture.scanner.setProjectDetailCollectionEnabled(true)
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)

        XCTAssertEqual(try fixture.projectTotalTokens(), try fixture.usageTotalTokens())
        XCTAssertEqual(try fixture.projectTotals(), ["p0": 602 * 11, "p1": 601 * 11] as [String: Int64])
    }

    func testAStaleBatchIsRejectedInsteadOfCountedTwice() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let project = ProjectIdentity(id: String(repeating: "a", count: 64), label: "alpha")
        let row = ProjectUsageBucketRow(
            bucketStart: 1_785_924_000, provider: .codex, projectID: project.id,
            sessionID: String(repeating: "b", count: 64), observedModelID: "gpt-test", metric: .output, quantity: 9
        )
        var checkpoint = ProjectDetailCheckpoint()
        checkpoint.offset = 10

        let first = try await fixture.ledger.commitProjectDetail(
            [row], labels: [project], fingerprint: row.sessionID, expectedOffset: 0, checkpoint: checkpoint)
        let repeated = try await fixture.ledger.commitProjectDetail(
            [row], labels: [project], fingerprint: row.sessionID, expectedOffset: 0, checkpoint: checkpoint)

        XCTAssertTrue(first)
        XCTAssertFalse(repeated)
        XCTAssertEqual(try fixture.strings("SELECT SUM(quantity) FROM project_usage_buckets;"), ["9"])
    }

    // MARK: Delete

    func testTurningOffWaitsForTheReplayInFlightSoDeleteLeavesNothingBehind() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", (0..<1_203).map { index in
            Self.claude(id: "m\(index)", cwd: "/synthetic/work/alpha",
                        at: "2026-08-05T10:\(String(format: "%02d", index % 60)):00.000Z", input: 10, output: 1)
        })
        let gate = GatedProjectDetailStore(ledger: fixture.ledger)
        let scanner = IncrementalScanner(ledger: fixture.ledger, projectDetail: gate)
        await scanner.setProjectDetailCollectionEnabled(true)

        let scan = Task { try await scanner.scan(file: file, provider: .claudeCode) }
        await gate.waitUntilACommitIsHeld()
        let disabled = Task {
            await scanner.setProjectDetailCollectionEnabled(false)
            try await fixture.ledger.deleteProjectDetail()
        }
        try await Task.sleep(for: .milliseconds(50))
        let committedWhileHeld = try fixture.strings("SELECT COUNT(*) FROM project_usage_buckets;")
        await gate.release()
        try await disabled.value
        _ = try await scan.value

        XCTAssertEqual(committedWhileHeld, ["0"])
        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM project_usage_buckets;"), ["0"])
        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM project_labels;"), ["0"])
        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM project_detail_checkpoints;"), ["0"])
        _ = try await scanner.scan(file: file, provider: .claudeCode)
        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM project_usage_buckets;"), ["0"], "off stays off")
        XCTAssertEqual(try fixture.usageTotalTokens(), 1_203 * 11)
    }

    func testDeleteLeavesNoLabelBytesInTheDatabaseOrItsWAL() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let sentinel = "zqxlabelsentinel"
        let file = try fixture.write("claude.jsonl", (0..<40).map { index in
            Self.claude(id: "s\(index)", cwd: "/synthetic/work/\(sentinel)\(index % 4)",
                        at: "2026-08-05T10:\(String(format: "%02d", index)):00.000Z", input: 10, output: 1)
        })
        await fixture.scanner.setProjectDetailCollectionEnabled(true)
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        let wal = URL(fileURLWithPath: fixture.database.path + "-wal")
        func containsSentinel() throws -> Bool {
            let needle = Data(sentinel.utf8)
            for url in [fixture.database, wal] where FileManager.default.fileExists(atPath: url.path) {
                if try Data(contentsOf: url).range(of: needle) != nil { return true }
            }
            return false
        }
        XCTAssertTrue(try containsSentinel(), "the fixture must put label bytes on disk")

        await fixture.scanner.setProjectDetailCollectionEnabled(false)
        try await fixture.ledger.deleteProjectDetail()

        XCTAssertFalse(try containsSentinel(), "deleted labels must not survive in freed pages or the WAL")
        XCTAssertEqual(try Data(contentsOf: wal).count, 0, "the WAL is truncated")
        let hasDetail = try await fixture.ledger.hasProjectDetail()
        XCTAssertFalse(hasDetail)
        XCTAssertEqual(try fixture.usageTotalTokens(), 440)
    }

    func testAgentWorktreesCountAsTheRepositoryTheyBelongTo() {
        let cases: [(String, String, String)] = [
            ("/w/tokenboard/.claude/worktrees/peaceful-zhukovsky-3fc49d", "tokenboard", "/w/tokenboard"),
            ("/w/tokenboard/.claude/worktrees/agent-a1/Sources/App", "tokenboard", "/w/tokenboard"),
            ("/w/api/.worktrees/fix-login", "api", "/w/api"),
            ("/Users/me/.codex/worktrees/1a2b/web", "web", "/Users/me/.codex/worktrees/web"),
            ("/Users/me/.codex/worktrees/9z8y/web/src", "web", "/Users/me/.codex/worktrees/web"),
            ("/w/tokenboard", "tokenboard", "/w/tokenboard"),
            // A worktree folder without a name, or a global ~/.claude/worktrees, stays as it is rather than
            // collapsing into the home directory and showing the account name.
            ("/w/repo/.claude/worktrees", "worktrees", "/w/repo/.claude/worktrees"),
            ("/Users/me/.claude/worktrees/sleepy-villani-811da7", "sleepy-villani-811da7",
             "/Users/me/.claude/worktrees/sleepy-villani-811da7"),
        ]
        for (raw, label, projectPath) in cases {
            let directory = ProjectWorkingDirectory(raw)
            XCTAssertEqual(directory?.label, label, raw)
            XCTAssertEqual(directory?.projectPath, projectPath, raw)
        }
    }

    func testWorktreeSessionsAddUpUnderTheirRepository() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            Self.claude(id: "a", cwd: "/synthetic/work/alpha", at: "2026-08-05T10:01:00.000Z", input: 10, output: 1),
            Self.claude(id: "b", cwd: "/synthetic/work/alpha/.claude/worktrees/sleepy-villani-811da7",
                        at: "2026-08-05T10:02:00.000Z", input: 20, output: 2),
            Self.claude(id: "c", cwd: "/synthetic/work/alpha/.claude/worktrees/agent-x/Sources",
                        at: "2026-08-05T10:03:00.000Z", input: 30, output: 3),
        ])
        await fixture.scanner.setProjectDetailCollectionEnabled(true)

        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)

        XCTAssertEqual(try fixture.projectTotals(), ["alpha": 66] as [String: Int64])
        try fixture.assertNoPathIsStored()
    }

    func testDetailFromOlderProjectRulesIsDeletedOnceAndThenRebuilt() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            Self.claude(id: "a", cwd: "/synthetic/work/alpha/.claude/worktrees/w1",
                        at: "2026-08-05T10:01:00.000Z", input: 10, output: 1),
        ])
        await fixture.scanner.setProjectDetailCollectionEnabled(true)
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        // Simulate detail stored by the previous rules: a worktree recorded as its own project.
        let connection = try SQLiteConnection(url: fixture.database)
        try connection.execute("UPDATE project_labels SET label = 'w1';")
        try connection.close()
        XCTAssertEqual(try fixture.projectTotals(), ["w1": 11] as [String: Int64])

        let firstReset = try await fixture.ledger.resetProjectDetailIfAttributionChanged()
        XCTAssertTrue(firstReset)
        let hasDetail = try await fixture.ledger.hasProjectDetail()
        XCTAssertFalse(hasDetail, "old labels and their checkpoints are gone")
        let secondReset = try await fixture.ledger.resetProjectDetailIfAttributionChanged()
        XCTAssertFalse(secondReset, "the current rules are recorded, so later launches keep the detail")

        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        XCTAssertEqual(try fixture.projectTotals(), ["alpha": 11] as [String: Int64], "rebuilt from the surviving log")
        XCTAssertEqual(try fixture.projectTotalTokens(), try fixture.usageTotalTokens())
    }

    func testHasProjectDetailSeesThisBuildsAndTheWebBuildsRows() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let empty = try await fixture.ledger.hasProjectDetail()
        XCTAssertFalse(empty)
        let connection = try SQLiteConnection(url: fixture.database)
        try connection.execute("INSERT INTO web_detail_checkpoints VALUES('legacy', '{}');")
        try connection.close()
        let legacy = try await fixture.ledger.hasProjectDetail()
        XCTAssertTrue(legacy)
    }

    func testDeleteAlsoRemovesTheWebStartPageDetailButNoUsage() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            Self.claude(id: "a1", cwd: "/synthetic/work/alpha", at: "2026-08-05T10:01:00.000Z", input: 100, output: 20),
        ])
        await fixture.scanner.setProjectDetailCollectionEnabled(true)
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        let connection = try SQLiteConnection(url: fixture.database)
        try connection.execute("""
        INSERT INTO web_detail_checkpoints VALUES('legacy', '{}');
        INSERT INTO web_usage VALUES(1785924000, 'codex', 'p', 'legacy-label', 's', 'gpt-test', 'output', 3, 0, 0);
        """)
        try connection.close()

        try await fixture.ledger.deleteProjectDetail()

        for table in ["project_usage_buckets", "project_labels", "project_detail_checkpoints",
                      "web_usage", "web_detail_checkpoints"] {
            XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM \(table);"), ["0"], table)
        }
        XCTAssertEqual(try fixture.usageTotalTokens(), 120)
    }

    // MARK: Reads

    func testAgentActivityCountsOnlyOnceAnAdapterReportsTasksToolsOrLines() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            Self.claude(id: "a1", cwd: "/synthetic/work/alpha", at: "2026-08-05T10:01:00.000Z", input: 100, output: 20),
        ])
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        let usageOnly = try await fixture.ledger.hasCountedAgentActivity()
        XCTAssertFalse(usageOnly, "requests and context come from usage and do not count")

        let connection = try SQLiteConnection(url: fixture.database)
        try connection.execute("INSERT INTO agent_activity_buckets VALUES(1785924000, 'codex', 'gpt-test', 'tool_calls', 2);")
        try connection.close()
        let counted = try await fixture.ledger.hasCountedAgentActivity()
        XCTAssertTrue(counted)
    }

    func testReadsQuarterHoursWithAllScopeAttributionAndScopedDisplayTokens() async throws {
        let fixture = try await Fixture()
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            Self.claude(id: "a1", cwd: "/synthetic/work/alpha", at: "2026-08-05T10:01:00.000Z", input: 100, output: 20),
            Self.claude(id: "b1", cwd: "/synthetic/work/beta", at: "2026-08-05T10:16:00.000Z", input: 7, output: 3),
            Self.claude(id: "c1", cwd: "/synthetic/work/gamma", at: "2026-08-05T12:00:00.000Z", input: 7, output: 3),
        ])
        await fixture.scanner.setProjectDetailCollectionEnabled(true)
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)

        let snapshot = try await fixture.ledger.projectUsage(
            in: DateInterval(start: Date(timeIntervalSince1970: 1_785_924_000),
                             end: Date(timeIntervalSince1970: 1_785_924_000 + 3_600)),
            tokenScope: .output
        )

        XCTAssertEqual(snapshot.buckets.map(\.bucketStart), [1_785_924_000, 1_785_924_900])
        XCTAssertEqual(snapshot.buckets.map(\.attributionTokens), [120, 10])
        XCTAssertEqual(snapshot.buckets.map(\.scopedTokens), [20, 3])
        XCTAssertEqual(Set(snapshot.labels.values), ["alpha", "beta"])
    }

    // MARK: Fixtures

    static func claude(id: String, cwd: String, at timestamp: String, input: Int, output: Int) -> String {
        #"{"type":"assistant","timestamp":"\#(timestamp)","sessionId":"synthetic-session","cwd":"\#(cwd)","requestId":"request-\#(id)","message":{"id":"message-\#(id)","model":"claude-test","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"#
    }

    static func codexTokens(at timestamp: String, input: Int, output: Int, totalInput: Int, totalOutput: Int) -> String {
        #"{"timestamp":"\#(timestamp)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\#(input),"cached_input_tokens":0,"output_tokens":\#(output),"total_tokens":\#(input + output)},"total_token_usage":{"input_tokens":\#(totalInput),"cached_input_tokens":0,"output_tokens":\#(totalOutput),"total_tokens":\#(totalInput + totalOutput)}}}}"#
    }

    struct Fixture {
        let directory: URL
        let database: URL
        let ledger: SQLiteLedger
        let scanner: IncrementalScanner

        init() async throws {
            directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            database = directory.appending(path: "ledger.sqlite")
            ledger = try SQLiteLedger(databaseURL: database, backupDirectory: directory.appending(path: "Backups"))
            try await ledger.migrate()
            scanner = IncrementalScanner(
                ledger: ledger,
                now: { Date(timeIntervalSince1970: 1_786_000_000) },
                projectDetail: ledger
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: directory)
        }

        func write(_ name: String, _ lines: [String]) throws -> URL {
            let file = directory.appending(path: name)
            try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: file)
            return file
        }

        func append(_ file: URL, _ lines: [String]) throws {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(lines.map { $0 + "\n" }.joined().utf8))
        }

        func strings(_ sql: String) throws -> [String] {
            let connection = try SQLiteConnection(url: database)
            defer { try? connection.close() }
            return try connection.queryStrings(sql)
        }

        /// Additive tokens per project label.
        func projectTotals() throws -> [String: Int64] {
            let rows = try strings("""
            SELECT l.label || '=' || SUM(b.quantity) FROM project_usage_buckets b
            JOIN project_labels l USING(project_id)
            WHERE b.metric != 'detail_reasoning_output' GROUP BY l.label ORDER BY l.label;
            """)
            return Dictionary(uniqueKeysWithValues: rows.map { row in
                let parts = row.split(separator: "=")
                return (String(parts[0]), Int64(parts[1])!)
            })
        }

        func projectTotalTokens() throws -> Int64 {
            Int64(try strings("""
            SELECT COALESCE(SUM(quantity), 0) FROM project_usage_buckets WHERE metric != 'detail_reasoning_output';
            """)[0])!
        }

        func usageTotalTokens() throws -> Int64 {
            Int64(try strings("""
            SELECT COALESCE(SUM(quantity), 0) FROM usage_buckets WHERE metric != 'detail_reasoning_output';
            """)[0])!
        }

        /// No table may hold a working directory, only its last component.
        func assertNoPathIsStored(file: StaticString = #filePath, line: UInt = #line) throws {
            let tables = try strings("SELECT name FROM sqlite_master WHERE type = 'table';")
            for table in tables {
                let columns = try strings("SELECT name FROM pragma_table_info('\(table)');")
                for column in columns {
                    let hits = try strings(
                        "SELECT COUNT(*) FROM \"\(table)\" WHERE CAST(\"\(column)\" AS TEXT) LIKE '%synthetic%';"
                    )
                    XCTAssertEqual(hits, ["0"], "\(table).\(column) stores a path", file: file, line: line)
                }
            }
        }
    }
}

/// Fails the n-th commit, as a crash or I/O error between batches would.
private actor FailingProjectDetailStore: ProjectDetailStore {
    private let ledger: SQLiteLedger
    private let failOnCommit: Int
    private var commits = 0

    init(ledger: SQLiteLedger, failOnCommit: Int) {
        self.ledger = ledger
        self.failOnCommit = failOnCommit
    }

    func projectDetailCheckpoint(for fingerprint: String) async throws -> ProjectDetailCheckpoint {
        try await ledger.projectDetailCheckpoint(for: fingerprint)
    }

    func commitProjectDetail(
        _ rows: [ProjectUsageBucketRow],
        labels: [ProjectIdentity],
        fingerprint: String,
        expectedOffset: Int64,
        checkpoint: ProjectDetailCheckpoint
    ) async throws -> Bool {
        commits += 1
        if commits == failOnCommit { throw LedgerError.corruptData("synthetic failure") }
        return try await ledger.commitProjectDetail(
            rows, labels: labels, fingerprint: fingerprint, expectedOffset: expectedOffset, checkpoint: checkpoint)
    }

    func deleteProjectDetail() async throws {
        try await ledger.deleteProjectDetail()
    }
}

/// Holds the first commit until released, so a test can act while a replay is mid-write.
private actor GatedProjectDetailStore: ProjectDetailStore {
    private let ledger: SQLiteLedger
    private var held = false
    private var released = false
    private var heldWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    init(ledger: SQLiteLedger) {
        self.ledger = ledger
    }

    func waitUntilACommitIsHeld() async {
        guard !held else { return }
        await withCheckedContinuation { heldWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }

    func projectDetailCheckpoint(for fingerprint: String) async throws -> ProjectDetailCheckpoint {
        try await ledger.projectDetailCheckpoint(for: fingerprint)
    }

    func commitProjectDetail(
        _ rows: [ProjectUsageBucketRow],
        labels: [ProjectIdentity],
        fingerprint: String,
        expectedOffset: Int64,
        checkpoint: ProjectDetailCheckpoint
    ) async throws -> Bool {
        if !released {
            held = true
            heldWaiters.forEach { $0.resume() }
            heldWaiters.removeAll()
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        return try await ledger.commitProjectDetail(
            rows, labels: labels, fingerprint: fingerprint, expectedOffset: expectedOffset, checkpoint: checkpoint)
    }

    func deleteProjectDetail() async throws {
        try await ledger.deleteProjectDetail()
    }
}
