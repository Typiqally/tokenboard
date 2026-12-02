import Foundation
import XCTest
@testable import TokenboardCore

/// Claude Code copies earlier lines into resumed and forked sessions, so one billed response can appear in several
/// log files. Each response counts once, whichever file is read first, together with the activity on its lines.
final class BilledResponseDeduplicationTests: XCTestCase {
    func testAResponseCopiedIntoAnotherSessionCountsOnceWithItsActivity() async throws {
        for order in [["session-a", "session-b"], ["session-b", "session-a"]] {
            let setup = try await makeSetup()
            defer { try? FileManager.default.removeItem(at: setup.directory) }
            try ForkedSessions.write(in: setup.directory)

            for session in order {
                _ = try await setup.scanner.scan(file: setup.file(session), provider: .claudeCode)
            }

            let totals = try await ForkedSessions.totals(setup.ledger)
            XCTAssertEqual(totals.usage, ForkedSessions.expectedUsage, "order \(order)")
            XCTAssertEqual(totals.activity, ForkedSessions.expectedActivity, "order \(order)")
            XCTAssertEqual(totals.project, ForkedSessions.expectedTokens, "order \(order)")
        }
    }

    /// A copied tool result in a later scan than the copied response it belongs to still counts nothing.
    func testActivityAfterACopiedResponseStaysUncountedAcrossScans() async throws {
        let setup = try await makeSetup()
        defer { try? FileManager.default.removeItem(at: setup.directory) }
        try ForkedSessions.write(ForkedSessions.original("session-a"), to: setup.file("session-a"))
        _ = try await setup.scanner.scan(file: setup.file("session-a"), provider: .claudeCode)
        let copied = ForkedSessions.original("session-b")
        try ForkedSessions.write(Array(copied.prefix(3)), to: setup.file("session-b"))
        _ = try await setup.scanner.scan(file: setup.file("session-b"), provider: .claudeCode)
        try ForkedSessions.append(Array(copied.dropFirst(3)), to: setup.file("session-b"))
        _ = try await setup.scanner.scan(file: setup.file("session-b"), provider: .claudeCode)

        let totals = try await ForkedSessions.totals(setup.ledger)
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
        try ForkedSessions.write(ForkedSessions.original("session-a"), to: setup.file("session-a"))
        _ = try await setup.scanner.scan(file: setup.file("session-a"), provider: .claudeCode)
        clock.date = clock.date.addingTimeInterval(BilledResponseRetention.interval - 86_400)
        let early = try await setup.ledger.pruneExpiredBilledResponses()
        XCTAssertEqual(early, 0)

        try ForkedSessions.execute("UPDATE source_checkpoints SET billed_responses_recorded_from_offset = 1;", in: setup.directory)
        clock.date = clock.date.addingTimeInterval(2 * 86_400)
        let blocked = try await setup.ledger.pruneExpiredBilledResponses()
        XCTAssertEqual(blocked, 0, "history awaiting correction still needs every response")

        try ForkedSessions.execute("UPDATE source_checkpoints SET billed_responses_recorded_from_offset = 0;", in: setup.directory)
        let pruned = try await setup.ledger.pruneExpiredBilledResponses()
        XCTAssertEqual(pruned, 2)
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
}
