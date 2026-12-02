import Foundation
import XCTest
@testable import TokenboardCore

/// Claude Code copies earlier lines into resumed and forked sessions, so one billed response can appear in several
/// log files. Each response counts once, whichever file is read first, together with the activity on its lines.
final class BilledResponseDeduplicationTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "UTC")!
        return value
    }

    func testAResponseCopiedIntoAnotherSessionCountsOnceWithItsActivity() async throws {
        for order in [["session-a", "session-b"], ["session-b", "session-a"]] {
            let setup = try await makeSetup()
            defer { try? FileManager.default.removeItem(at: setup.directory) }
            try writeSessions(in: setup.directory)

            for session in order {
                _ = try await setup.scanner.scan(file: setup.file(session), provider: .claudeCode)
            }

            let totals = try await totals(setup.ledger)
            XCTAssertEqual(totals.usage, expectedUsage, "order \(order)")
            XCTAssertEqual(totals.activity, expectedActivity, "order \(order)")
            XCTAssertEqual(totals.project, expectedUsage.values.reduce(0, +), "order \(order)")
        }
    }

    /// A copied tool result in a later scan than the copied response it belongs to still counts nothing.
    func testActivityAfterACopiedResponseStaysUncountedAcrossScans() async throws {
        let setup = try await makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try write(original("session-a"), to: setup.file("session-a"))
        _ = try await setup.scanner.scan(file: setup.file("session-a"), provider: .claudeCode)
        let copied = original("session-b")
        try write(Array(copied.prefix(3)), to: setup.file("session-b"))
        _ = try await setup.scanner.scan(file: setup.file("session-b"), provider: .claudeCode)
        try append(Array(copied.dropFirst(3)), to: setup.file("session-b"))
        _ = try await setup.scanner.scan(file: setup.file("session-b"), provider: .claudeCode)

        let totals = try await totals(setup.ledger)
        XCTAssertEqual(totals.activity, [
            .tasks: 2, .toolCalls: 3, .linesAdded: 2, .linesRemoved: 1,
            .requests: 2, .contextTokens: 280, .contextPeak: 140, .activityTokens: 320
        ])
    }

    /// Recorded responses expire 60 days after they were made, when no log can still hold a copy.
    func testExpiredResponsesArePrunedOnlyOnceHistoryIsCorrected() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_785_920_400)) // 2026-08-05T09:00:00Z
        let setup = try await makeSetup(clock: clock)
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try write(original("session-a"), to: setup.file("session-a"))
        _ = try await setup.scanner.scan(file: setup.file("session-a"), provider: .claudeCode)
        clock.date = clock.date.addingTimeInterval(BilledResponseRetention.interval - 86_400)
        let early = try await setup.ledger.pruneExpiredBilledResponses()
        XCTAssertEqual(early, 0)

        try execute("UPDATE source_checkpoints SET billed_responses_recorded_from_offset = 1;", in: setup.directory)
        clock.date = clock.date.addingTimeInterval(2 * 86_400)
        let blocked = try await setup.ledger.pruneExpiredBilledResponses()
        XCTAssertEqual(blocked, 0, "history awaiting correction still needs every response")

        try execute("UPDATE source_checkpoints SET billed_responses_recorded_from_offset = 0;", in: setup.directory)
        let pruned = try await setup.ledger.pruneExpiredBilledResponses()
        XCTAssertEqual(pruned, 2)
    }

    // MARK: - Fixtures

    /// session-b forks session-a: it copies a's lines under its own session id, then continues.
    private func writeSessions(in directory: URL) throws {
        try write(original("session-a"), to: directory.appending(path: "session-a.jsonl"))
        try write(original("session-b") + continuation("session-b"), to: directory.appending(path: "session-b.jsonl"))
    }

    /// Two tasks: m-1 split over two lines with a tool call each and an edit (+2 −1), then m-2 with one tool call.
    private func original(_ session: String) -> [String] {
        [
            prompt(session),
            assistant(session, message: "m-1", minute: 0, blocks: #"[{"type":"tool_use"}]"#),
            assistant(session, message: "m-1", minute: 0, blocks: #"[{"type":"tool_use"}]"#),
            toolResult(session, #"{"structuredPatch":[{"lines":[" a","-b","+c","+d"]}]}"#),
            prompt(session),
            assistant(session, message: "m-2", minute: 5, blocks: #"[{"type":"tool_use"}]"#)
        ]
    }

    /// One new task with a tool call that creates a three-line file.
    private func continuation(_ session: String) -> [String] {
        [
            prompt(session),
            assistant(session, message: "m-3", minute: 20, blocks: #"[{"type":"tool_use"}]"#),
            toolResult(session, #"{"type":"create","content":"1\n2\n3\n","structuredPatch":[]}"#)
        ]
    }

    private let expectedUsage: [UsageMetric: Int64] = [.inputUncached: 300, .inputCacheRead: 120, .output: 60]

    private let expectedActivity: [AgentActivityCounter: Int64] = [
        .tasks: 3, .toolCalls: 4, .linesAdded: 5, .linesRemoved: 1,
        .requests: 3, .contextTokens: 420, .contextPeak: 140, .activityTokens: 480
    ]

    private func prompt(_ session: String) -> String {
        #"{"type":"user","timestamp":"2026-08-05T09:59:00Z","sessionId":"\#(session)","cwd":"/work/app","message":{"role":"user","content":"Do it"}}"#
    }

    private func assistant(_ session: String, message: String, minute: Int, blocks: String) -> String {
        let time = String(format: "10:%02d:00", minute)
        return #"{"type":"assistant","timestamp":"2026-08-05T\#(time)Z","sessionId":"\#(session)","cwd":"/work/app","requestId":"r-\#(message)","message":{"id":"\#(message)","model":"claude-opus-test","content":\#(blocks),"usage":{"input_tokens":100,"cache_read_input_tokens":40,"output_tokens":20}}}"#
    }

    private func toolResult(_ session: String, _ result: String) -> String {
        #"{"type":"user","timestamp":"2026-08-05T10:01:00Z","sessionId":"\#(session)","cwd":"/work/app","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","is_error":false}]},"toolUseResult":\#(result)}"#
    }

    // MARK: - Harness

    private struct Setup {
        let directory: URL
        let ledger: SQLiteLedger
        let scanner: IncrementalScanner

        func file(_ session: String) -> URL { directory.appending(path: "\(session).jsonl") }
    }

    private func makeSetup(clock: TestClock = TestClock(Date(timeIntervalSince1970: 1_785_974_400))) async throws -> Setup {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ledger = try SQLiteLedger(
            databaseURL: directory.appending(path: "ledger.sqlite"),
            backupDirectory: directory.appending(path: "Backups"),
            now: { clock.date }
        )
        try await ledger.migrate()
        let scanner = IncrementalScanner(ledger: ledger, projectDetail: ledger)
        await scanner.setProjectDetailCollectionEnabled(true)
        return Setup(directory: directory, ledger: ledger, scanner: scanner)
    }

    private func totals(_ ledger: SQLiteLedger) async throws -> (
        usage: [UsageMetric: Int64],
        activity: [AgentActivityCounter: Int64],
        project: Int64
    ) {
        let usage: [UsageMetric: Int64] = try await ledger.usageRows(in: nil, calendar: calendar)
            .reduce(into: [:]) { result, row in result[row.metric, default: 0] += row.quantity }
            .filter { $0.value != 0 }
        let activity: [AgentActivityCounter: Int64] = try await ledger.agentActivityRows(in: nil, calendar: calendar)
            .reduce(into: [:]) { result, row in
                result[row.counter] = row.counter == .contextPeak
                    ? max(result[row.counter] ?? 0, row.quantity)
                    : result[row.counter, default: 0] + row.quantity
            }
        let interval = DateInterval(start: Date(timeIntervalSince1970: 1_785_888_000), duration: 86_400 * 2)
        let project = try await ledger.projectUsage(in: interval, tokenScope: .all).buckets
            .reduce(Int64(0)) { $0 + $1.scopedTokens }
        return (usage, activity, project)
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
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ date: Date) { value = date }

    var date: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
