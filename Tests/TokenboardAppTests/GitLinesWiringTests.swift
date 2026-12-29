import Foundation
import XCTest
@testable import TokenboardApp
@testable import TokenboardAppLogic
import TokenboardCore

/// The real ledger, scanner, coordinator, service and `/usr/bin/git` behind the app's protocols, so a no-op
/// protocol default can never stand in for them: history imported before discovery is searched by the pass,
/// lines are read from a real repository, and deleting the roots empties the table.
final class GitLinesWiringTests: XCTestCase {
    func testHistoryIsDiscoveredLinesAreReadAndDeleteEmptiesTheRootsWithRealComponents() async throws {
        // Log discovery accepts the canonical test scratch folder; the repository inside it has its own `.git`.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".build/test-scratch/git-wiring-\(UUID().uuidString)", directoryHint: .isDirectory)
        let logs = root.appending(path: "claude", directoryHint: .isDirectory)
        let repository = root.appending(path: "work/alpha", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let isolated = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
        let commitTime = 1_786_000_000
        func git(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = GitLineCounter.gitExecutable
            process.arguments = ["-C", repository.path] + arguments
            process.environment = isolated.merging([
                "HOME": root.path,
                "GIT_AUTHOR_DATE": "@\(commitTime) +0000",
                "GIT_COMMITTER_DATE": "@\(commitTime) +0000",
            ]) { $1 }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
        }
        try git("init", "-q")
        try git("config", "user.email", "dev@example.test")
        try git("config", "user.name", "Synthetic Developer")
        try Data((0..<12).map { "line \($0)\n" }.joined().utf8).write(to: repository.appending(path: "a.swift"))
        try git("add", "-A")
        try git("commit", "-q", "-m", "synthetic")

        let line = #"{"type":"assistant","timestamp":"2026-08-05T10:00:00.000Z","sessionId":"synthetic-session","cwd":"\#(repository.path)","requestId":"r-1","message":{"id":"m-1","model":"claude-test","usage":{"input_tokens":3,"output_tokens":1}}}"#
        try Data((line + "\n").utf8).write(to: logs.appending(path: "session.jsonl"))

        let now = Date(timeIntervalSince1970: TimeInterval(commitTime + 3_600))
        let sqlite = try SQLiteLedger(
            databaseURL: root.appending(path: "ledger.sqlite"),
            backupDirectory: root.appending(path: "Backups")
        )
        try await sqlite.migrate()
        let service = GitLineService(
            counter: GitLineCounter(extraEnvironment: isolated, home: root.path),
            store: sqlite,
            now: { now }
        )
        let ledger: any AppLedgerRuntime = sqlite
        let gitLines: any AppGitLineReading = service
        let coordinator: any AppIngestionCoordinating = IngestionCoordinator(
            scanner: IncrementalScanner(ledger: sqlite, now: { now }, repositoryDiscovery: service)
        )

        // Imported while counting is off: nothing is discovered live.
        await gitLines.setEnabled(false)
        _ = try await coordinator.startMonitoring(roots: [.claudeCode: logs])
        let storedWhileOff = try await ledger.hasRepositoryRoots()
        XCTAssertFalse(storedWhileOff)

        await gitLines.setEnabled(true)
        try await ledger.markRepositoryDiscoveryPending()
        let pending = try await ledger.repositoryDiscoveryPendingCountsByProvider()
        XCTAssertEqual(pending[.claudeCode], 1)
        let canDiscover = await gitLines.canDiscoverRepositories()
        XCTAssertTrue(canDiscover)
        _ = await coordinator.discoverRepositories()
        let stillPending = try await ledger.repositoryDiscoveryPendingCountsByProvider()
        XCTAssertEqual(stillPending[.claudeCode], 0)

        let result = await gitLines.read(since: now.addingTimeInterval(-8 * 86_400))
        guard case let .counted(snapshot) = result else { return XCTFail("expected a count, got \(result)") }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(
            snapshot.day(containing: now, calendar: utc),
            GitLineDay(linesAdded: 12, linesRemoved: 0, commitCount: 1, repositoryCount: 1)
        )

        await gitLines.setEnabled(false)
        try await ledger.deleteRepositoryRoots()
        let storedAfterDelete = try await ledger.hasRepositoryRoots()
        XCTAssertFalse(storedAfterDelete, "the real ledger answers, not the protocol default")

        await coordinator.stop()
        try await ledger.shutdown()
    }
}
