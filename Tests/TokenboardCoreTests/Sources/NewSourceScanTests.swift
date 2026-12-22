import Foundation
import XCTest
@testable import TokenboardCore

struct UnexpectedAdapterResult: Error { let result: AdapterResult }

/// Whole-file scans of the sources beyond Claude Code and Codex: identity, repeats and copies through the ledger.
final class NewSourceScanTests: XCTestCase {
    func testGeminiMessageWrittenThreeTimesIsBilledOnceAcrossScans() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let file = try setup.write("chats/session-a.jsonl", [
            GeminiLines.header("a"), GeminiLines.prompt, GeminiLines.response("m1"), GeminiLines.response("m1", calls: 1),
        ])
        _ = try await setup.scanner.scan(file: file, provider: .geminiCLI)
        try setup.append([GeminiLines.response("m2"), GeminiLines.response("m1", calls: 2)], to: file)
        _ = try await setup.scanner.scan(file: file, provider: .geminiCLI)

        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.geminiCLI: 220])
        XCTAssertEqual(totals.activity[.toolCalls], 2)
        XCTAssertEqual(totals.activity[.tasks], 1)
    }

    func testPiForkIsBilledOnceInEitherImportOrder() async throws {
        for forkFirst in [false, true] {
            let setup = try await Setup()
            defer { setup.remove() }
            let shared = [PiLines.prompt("e1"), PiLines.assistant("e2", model: "model-a", calls: 1)]
            let parent = try setup.write("p/a.jsonl", [PiLines.header("a")] + shared)
            let fork = try setup.write("p/b.jsonl", [PiLines.header("b", at: "2026-08-05T11:00:00.000Z", parent: "/a")] + shared + [
                PiLines.assistant("e3", model: "model-a", at: "2026-08-05T11:00:01.000Z"),
            ])
            for file in forkFirst ? [fork, parent] : [parent, fork] {
                _ = try await setup.scanner.scan(file: file, provider: .pi)
            }
            let totals = try await setup.totals()
            XCTAssertEqual(totals.tokens, [.pi: 30], "fork first: \(forkFirst)")
            XCTAssertEqual(totals.activity[.toolCalls], 1)
            XCTAssertEqual(totals.activity[.tasks], 1)
        }
    }

    func testGrokSubagentAndForkedSessionsAddNothingToTheParentsTurn() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let turn = GrokLines.turn("e1", models: ["m-a": 20, "m-b": 5])
        let parent = try setup.write("d/one/updates.jsonl", [GrokLines.prompt, turn])
        let child = try setup.write("d/two/updates.jsonl", [GrokLines.turn("e2", models: ["m-a": 9], session: "two")])
        try Data(#"{"session_kind":"subagent_explore"}"#.utf8).write(
            to: child.deletingLastPathComponent().appending(path: "summary.json")
        )
        let fork = try setup.write("d/three/updates.jsonl", [
            GrokLines.turn("e1", models: ["m-a": 20, "m-b": 5], session: "three"),
            GrokLines.turn("e3", models: ["m-a": 1], session: "three"),
        ])
        for file in [parent, child, fork] { _ = try await setup.scanner.scan(file: file, provider: .grokBuild) }

        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.grokBuild: 326], "parent 120 and 105, plus 101 new in the fork")
        XCTAssertEqual(totals.activity[.tasks], 1)
    }

    func testKimiAndCopilotSessionsAreNamedByTheirFolders() throws {
        let root = URL(filePath: "/synthetic")
        let cases: [(Provider, String, SourceIdentity)] = [
            (.kimiCLI, "h/s1/wire.jsonl", SourceIdentity(stableID: "s1")),
            (.kimiCLI, "h/s1/subagents/a1/wire.jsonl", SourceIdentity(stableID: "s1/agent/a1", startedByAgent: true)),
            (.kimiCode, "w/s1/agents/main/wire.jsonl", SourceIdentity(stableID: "s1/agent/main")),
            (.kimiCode, "w/s1/agents/a1/wire.jsonl", SourceIdentity(stableID: "s1/agent/a1", startedByAgent: true)),
            (.copilotCLI, "x/s1/events.jsonl", SourceIdentity(stableID: "s1")),
        ]
        let setup = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: setup) }
        for (provider, path, expected) in cases {
            let file = setup.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}\n".utf8).write(to: file)
            XCTAssertEqual(try SourceProbe().identity(at: file, provider: provider), expected, path)
            XCTAssertTrue(provider.isSessionLog(root.appending(path: path)), path)
        }
    }

    /// Copilot's tokens reach a project through the directory its session starts in.
    func testCopilotUsageIsAttributedToItsProject() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        await setup.scanner.setProjectDetailCollectionEnabled(true)
        let file = try setup.write("s1/events.jsonl", [
            Data(#"{"type":"session.start","id":"e1","timestamp":"2026-08-05T10:00:00Z","data":{"sessionId":"s1","context":{"cwd":"/synthetic/app"}}}"#.utf8),
            TurnLogAdapterTests.copilotReceipt,
        ])
        _ = try await setup.scanner.scan(file: file, provider: .copilotCLI)
        let project = try await ForkedSessions.totals(setup.ledger).project
        XCTAssertEqual(project, 120)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func testOnlySessionLogsBelowAGrantedFolderAreRead() {
        let root = URL(filePath: "/synthetic/tmp/project")
        XCTAssertTrue(Provider.geminiCLI.isSessionLog(root.appending(path: "chats/session-a.jsonl")))
        XCTAssertTrue(Provider.geminiCLI.isSessionLog(root.appending(path: "chats/parent/child.jsonl")))
        XCTAssertFalse(Provider.geminiCLI.isSessionLog(root.appending(path: "logs/telemetry.jsonl")))
        XCTAssertFalse(Provider.pi.isSessionLog(root.appending(path: "a.json")))
        let id = "0f8fad5b-d9cb-469f-a165-70867728950e"
        XCTAssertTrue(Provider.qwenCode.isSessionLog(root.appending(path: "chats/\(id).jsonl")))
        XCTAssertTrue(Provider.qwenCode.isSessionLog(root.appending(path: "chats/archive/\(id).jsonl")))
        XCTAssertTrue(Provider.qwenCode.isSessionLog(root.appending(path: "subagents/\(id)/agent-a.jsonl")))
        XCTAssertFalse(Provider.qwenCode.isSessionLog(root.appending(path: "chats/\(id).ledger.jsonl")))
        XCTAssertFalse(Provider.openClaw.isSessionLog(root.appending(path: "sessions/a.trajectory.jsonl")))
        XCTAssertFalse(Provider.grokBuild.isSessionLog(root.appending(path: "s/chat_history.jsonl")))
    }

    struct Setup {
        let directory: URL
        let ledger: SQLiteLedger
        let scanner: IncrementalScanner

        init() async throws {
            directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            ledger = try SQLiteLedger(
                databaseURL: directory.appending(path: "usage.sqlite"), backupDirectory: directory.appending(path: "backups")
            )
            try await ledger.migrate()
            scanner = IncrementalScanner(
                ledger: ledger, now: { Date(timeIntervalSince1970: 1_786_000_000) }, projectDetail: ledger
            )
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }

        func write(_ path: String, _ lines: [Data]) throws -> URL {
            let file = directory.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(lines.flatMap { $0 + [0x0A] }).write(to: file)
            return file
        }

        func append(_ lines: [Data], to file: URL) throws {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(lines.flatMap { $0 + [0x0A] }))
        }

        func totals() async throws -> (tokens: [Provider: Int64], activity: [AgentActivityCounter: Int64]) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            let rows = try await ledger.usageRows(in: nil, calendar: calendar)
            let tokens = rows.filter { $0.aggregation == .additive }.reduce(into: [Provider: Int64]()) {
                $0[$1.provider, default: 0] += $1.quantity
            }
            return (tokens, try await ForkedSessions.totals(ledger).activity)
        }
    }
}
