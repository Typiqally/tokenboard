import Foundation
import XCTest
@testable import TokenboardCore

/// Claude Code writes each subagent transcript to `<session>/subagents/agent-<id>.jsonl` with the parent's
/// `sessionId`. These tests pin that such a transcript is its own source, and that a ledger which keyed it by the
/// shared session id is carried over without counting anything twice.
final class SubagentSourceIdentityTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "UTC")!
        return value
    }

    func testSourceProbeGivesASubagentTranscriptItsOwnIdentity() throws {
        let setup = try makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try write([mainPrompt(), assistantLine(sidechain: false, requestID: "r-main", messageID: "m-main")], to: setup.main)
        try write([subagentPrompt(agentID: "agent-x"), assistantLine(sidechain: true, requestID: "r-sub", messageID: "m-sub")], to: setup.subagent)

        let main = try SourceProbe().identity(at: setup.main, provider: .claudeCode)
        let subagent = try SourceProbe().identity(at: setup.subagent, provider: .claudeCode)

        XCTAssertEqual(main, SourceIdentity(stableID: "session-a", legacyStableID: nil))
        XCTAssertEqual(subagent, SourceIdentity(stableID: "session-a/agent/agent-x", legacyStableID: "session-a", startedByAgent: true))
        XCTAssertEqual(try SourceProbe().stableID(at: setup.subagent, provider: .claudeCode), "session-a/agent/agent-x")
    }

    func testSubagentTranscriptSharingItsParentSessionIsCountedAlongsideIt() async throws {
        let setup = try makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let ledger = try await makeLedger(in: setup.directory)
        let scanner = IncrementalScanner(ledger: ledger)
        try write([mainPrompt(), assistantLine(sidechain: false, requestID: "r-main", messageID: "m-main")], to: setup.main)
        try write([subagentPrompt(agentID: "agent-x"), assistantLine(sidechain: true, requestID: "r-sub", messageID: "m-sub")], to: setup.subagent)

        let main = try await scanner.scan(file: setup.main, provider: .claudeCode)
        let subagent = try await scanner.scan(file: setup.subagent, provider: .claudeCode)
        let mainAgain = try await scanner.scan(file: setup.main, provider: .claudeCode)

        XCTAssertNil(main.attention)
        XCTAssertNil(subagent.attention)
        XCTAssertNil(mainAgain.attention)
        XCTAssertEqual(main.committedUsageRecords, 1)
        XCTAssertEqual(subagent.committedUsageRecords, 1)
        XCTAssertEqual(mainAgain.committedUsageRecords, 0)
        let total = try await tokenTotal(ledger)
        XCTAssertEqual(total, 380)
        let mainFingerprint = try await ledger.sourceFingerprint(provider: .claudeCode, stableID: "session-a")
        let mainCheckpoint = try await ledger.checkpoint(for: mainFingerprint)
        XCTAssertEqual(mainCheckpoint?.byteOffset, main.finalOffset, "the parent keeps its existing checkpoint")
    }

    func testSubagentThatOwnedTheSharedCheckpointKeepsItsProgressAndReleasesTheParent() async throws {
        let setup = try makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let ledger = try await makeLedger(in: setup.directory)
        let scanner = IncrementalScanner(ledger: ledger)
        try write([mainPrompt(), assistantLine(sidechain: false, requestID: "r-main", messageID: "m-main")], to: setup.main)
        try write([subagentPrompt(agentID: "agent-x"), assistantLine(sidechain: true, requestID: "r-sub", messageID: "m-sub")], to: setup.subagent)
        // Reproduce a ledger from before the fix in which the subagent was scanned first and took the shared key.
        let imported = try await scanner.scan(file: setup.subagent, provider: .claudeCode)
        XCTAssertEqual(imported.committedUsageRecords, 1)
        let legacyFingerprint = try await ledger.sourceFingerprint(provider: .claudeCode, stableID: "session-a")
        let subagentFingerprint = try await ledger.sourceFingerprint(
            provider: .claudeCode,
            stableID: "session-a/agent/agent-x"
        )
        try rekey(subagentFingerprint, to: legacyFingerprint, countedFrom: imported.finalOffset, in: setup.directory)

        let adopted = try await scanner.scan(file: setup.subagent, provider: .claudeCode)
        let parent = try await scanner.scan(file: setup.main, provider: .claudeCode)

        XCTAssertNil(adopted.attention)
        XCTAssertEqual(adopted.committedUsageRecords, 0, "the subagent's lines were already counted")
        XCTAssertEqual(adopted.finalOffset, imported.finalOffset)
        XCTAssertNil(parent.attention)
        XCTAssertEqual(parent.committedUsageRecords, 1, "the parent was never counted under the shared key")
        let total = try await tokenTotal(ledger)
        XCTAssertEqual(total, 380)
        let backfillPrefix = try await ledger.agentActivityBackfillPrefix(for: subagentFingerprint)
        XCTAssertEqual(
            backfillPrefix,
            AgentActivityBackfillPrefix(usageEnd: imported.finalOffset, adapterEnd: 0),
            "the uncounted activity prefix moves with the checkpoint"
        )
        let skippedOwner = try SQLiteConnection(url: setup.directory.appending(path: "ledger.sqlite"))
            .queryStrings("SELECT DISTINCT source_fingerprint FROM skipped_records;")
        XCTAssertEqual(skippedOwner, [subagentFingerprint])
    }

    func testSubagentWhoseBytesDoNotMatchTheSharedCheckpointImportsFromTheStart() async throws {
        let setup = try makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        let ledger = try await makeLedger(in: setup.directory)
        let scanner = IncrementalScanner(ledger: ledger)
        try write([mainPrompt(), assistantLine(sidechain: false, requestID: "r-main", messageID: "m-main")], to: setup.main)
        try write([
            subagentPrompt(agentID: "agent-x"),
            assistantLine(sidechain: true, requestID: "r-sub", messageID: "m-sub"),
            assistantLine(sidechain: true, requestID: "r-sub-2", messageID: "m-sub-2")
        ], to: setup.subagent)
        let main = try await scanner.scan(file: setup.main, provider: .claudeCode)

        let subagent = try await scanner.scan(file: setup.subagent, provider: .claudeCode)

        XCTAssertNil(subagent.attention)
        XCTAssertEqual(subagent.committedUsageRecords, 2)
        let legacyFingerprint = try await ledger.sourceFingerprint(provider: .claudeCode, stableID: "session-a")
        let legacy = try await ledger.checkpoint(for: legacyFingerprint)
        XCTAssertEqual(legacy?.byteOffset, main.finalOffset, "the parent's checkpoint is not taken over")
        let total = try await tokenTotal(ledger)
        XCTAssertEqual(total, 570)
    }

    // MARK: - Fixtures

    private func makeSetup() throws -> (directory: URL, main: URL, subagent: URL) {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        let subagents = directory.appending(path: "session-a/subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        return (directory, directory.appending(path: "session-a.jsonl"), subagents.appending(path: "agent-x.jsonl"))
    }

    private func makeLedger(in directory: URL) async throws -> SQLiteLedger {
        let ledger = try SQLiteLedger(
            databaseURL: directory.appending(path: "ledger.sqlite"),
            backupDirectory: directory.appending(path: "Backups")
        )
        try await ledger.migrate()
        return ledger
    }

    /// Moves a checkpoint and everything keyed by it to another fingerprint, as the pre-fix scanner stored it.
    private func rekey(_ fingerprint: String, to legacy: String, countedFrom: Int64, in directory: URL) throws {
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        try connection.execute(
            """
            UPDATE source_checkpoints
            SET fingerprint = '\(legacy)', agent_activity_counted_from_offset = \(countedFrom)
            WHERE fingerprint = '\(fingerprint)';
            INSERT INTO skipped_records(source_fingerprint, byte_offset, record_hash, parser_version, reason)
            VALUES('\(legacy)', 0, '\(String(repeating: "a", count: 64))', 1, 'malformed_record');
            """
        )
        try connection.close()
    }

    private func tokenTotal(_ ledger: SQLiteLedger) async throws -> Int64 {
        try await ledger.usageRows(in: nil, calendar: calendar)
            .filter { $0.metric.countsTowardTokenTotal }
            .reduce(0) { $0 + $1.quantity }
    }

    private func write(_ lines: [String], to file: URL) throws {
        try Data(lines.map { "\($0)\n" }.joined().utf8).write(to: file)
    }

    private func mainPrompt() -> String {
        #"{"type":"user","isSidechain":false,"timestamp":"2026-08-05T09:59:00.000Z","sessionId":"session-a","message":{"role":"user","content":"Fix the bug"}}"#
    }

    private func subagentPrompt(agentID: String) -> String {
        #"{"type":"user","isSidechain":true,"agentId":"\#(agentID)","timestamp":"2026-08-05T09:59:30.000Z","sessionId":"session-a","message":{"role":"user","content":"Investigate"}}"#
    }

    /// 190 tokens: 100 uncached, 40 cache read, 30 cache write and 20 output.
    private func assistantLine(sidechain: Bool, requestID: String, messageID: String) -> String {
        #"{"type":"assistant","isSidechain":\#(sidechain),"timestamp":"2026-08-05T10:00:00.000Z","sessionId":"session-a","requestId":"\#(requestID)","message":{"id":"\#(messageID)","model":"claude-opus-test","usage":{"input_tokens":100,"cache_creation_input_tokens":30,"cache_read_input_tokens":40,"output_tokens":20}}}"#
    }
}
