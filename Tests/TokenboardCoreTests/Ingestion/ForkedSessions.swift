import Foundation
@testable import TokenboardCore

/// Two Claude Code sessions where `session-b` forked `session-a`: b repeats a's lines under its own session id,
/// then continues. Every response uses 100 uncached input, 40 cache-read input and 20 output tokens.
enum ForkedSessions {
    /// Two tasks: m-1 split over two lines with a tool call each and an edit (+2 −1), then m-2 at 10:35 with one
    /// tool call.
    static func original(_ session: String) -> [String] {
        [
            prompt(session),
            assistant(session, message: "m-1", minute: 0, blocks: #"[{"type":"tool_use"}]"#),
            assistant(session, message: "m-1", minute: 0, blocks: #"[{"type":"tool_use"}]"#),
            toolResult(session, #"{"structuredPatch":[{"lines":[" a","-b","+c","+d"]}]}"#),
            prompt(session),
            assistant(session, message: "m-2", minute: 35, blocks: #"[{"type":"tool_use"}]"#)
        ]
    }

    /// One new task at 10:50 with a tool call that creates a three-line file.
    static func continuation(_ session: String) -> [String] {
        [
            prompt(session),
            assistant(session, message: "m-3", minute: 50, blocks: #"[{"type":"tool_use"}]"#),
            toolResult(session, #"{"type":"create","content":"1\n2\n3\n","structuredPatch":[]}"#)
        ]
    }

    static func write(in directory: URL) throws {
        try write(original("session-a"), to: directory.appending(path: "session-a.jsonl"))
        try write(original("session-b") + continuation("session-b"), to: directory.appending(path: "session-b.jsonl"))
    }

    /// Both sessions counted once: m-1, m-2 and m-3.
    static let expectedUsage: [UsageMetric: Int64] = [.inputUncached: 300, .inputCacheRead: 120, .output: 60]
    static let expectedTokens: Int64 = 480
    static let expectedActivity: [AgentActivityCounter: Int64] = [
        .tasks: 3, .toolCalls: 4, .linesAdded: 5, .linesRemoved: 1,
        .requests: 3, .contextTokens: 420, .contextPeak: 140, .activityTokens: 480
    ]

    static let utc: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "UTC")!
        return value
    }()

    /// 2026-08-05, the fixtures' day.
    static let day = DateInterval(start: Date(timeIntervalSince1970: 1_785_888_000), duration: 86_400)

    static func totals(_ ledger: SQLiteLedger) async throws -> (
        usage: [UsageMetric: Int64],
        activity: [AgentActivityCounter: Int64],
        project: Int64
    ) {
        let usage: [UsageMetric: Int64] = try await ledger.usageRows(in: nil, calendar: utc)
            .reduce(into: [:]) { result, row in result[row.metric, default: 0] += row.quantity }
            .filter { $0.value != 0 }
        let activity: [AgentActivityCounter: Int64] = try await ledger.agentActivityRows(in: nil, calendar: utc)
            .reduce(into: [:]) { result, row in
                result[row.counter] = row.counter == .contextPeak
                    ? max(result[row.counter] ?? 0, row.quantity)
                    : result[row.counter, default: 0] + row.quantity
            }
        let project = try await ledger.projectUsage(in: day, tokenScope: .all).buckets
            .reduce(Int64(0)) { $0 + $1.scopedTokens }
        return (usage, activity, project)
    }

    static func execute(_ sql: String, in directory: URL) throws {
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        try connection.execute(sql)
        try connection.close()
    }

    static func write(_ lines: [String], to file: URL) throws {
        try Data(lines.map { "\($0)\n" }.joined().utf8).write(to: file)
    }

    static func append(_ lines: [String], to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(lines.map { "\($0)\n" }.joined().utf8))
    }

    private static func prompt(_ session: String) -> String {
        #"{"type":"user","timestamp":"2026-08-05T09:59:00Z","sessionId":"\#(session)","cwd":"/work/app","message":{"role":"user","content":"Do it"}}"#
    }

    private static func assistant(_ session: String, message: String, minute: Int, blocks: String) -> String {
        let time = String(format: "10:%02d:00", minute)
        return #"{"type":"assistant","timestamp":"2026-08-05T\#(time)Z","sessionId":"\#(session)","cwd":"/work/app","requestId":"r-\#(message)","message":{"id":"\#(message)","model":"claude-opus-test","content":\#(blocks),"usage":{"input_tokens":100,"cache_read_input_tokens":40,"output_tokens":20}}}"#
    }

    private static func toolResult(_ session: String, _ result: String) -> String {
        #"{"type":"user","timestamp":"2026-08-05T10:01:00Z","sessionId":"\#(session)","cwd":"/work/app","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","is_error":false}]},"toolUseResult":\#(result)}"#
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
