import Foundation
import XCTest
@testable import TokenboardApp
@testable import TokenboardAppLogic
import TokenboardCore

/// The real ledger, scanner and coordinator behind the app's protocols, so a no-op protocol default can never
/// stand in for them: enabling backfills already-imported logs through a normal inventory, and delete empties it.
final class ProjectTrackingWiringTests: XCTestCase {
    func testEnablingBackfillsThroughAnInventoryAndDeleteEmptiesItWithRealComponents() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".build/test-scratch/project-wiring-\(UUID().uuidString)")
        let logs = root.appending(path: "claude")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let line = { (id: String, cwd: String, input: Int) in
            #"{"type":"assistant","timestamp":"2026-08-05T10:0\#(id.count):00.000Z","sessionId":"synthetic-session","cwd":"\#(cwd)","requestId":"r-\#(id)","message":{"id":"m-\#(id)","model":"claude-test","usage":{"input_tokens":\#(input),"output_tokens":1}}}"#
        }
        try Data([
            line("a", "/synthetic/work/alpha", 10),
            line("bb", "/synthetic/work/beta", 20),
        ].map { $0 + "\n" }.joined().utf8).write(to: logs.appending(path: "session.jsonl"))

        let sqlite = try SQLiteLedger(
            databaseURL: root.appending(path: "ledger.sqlite"),
            backupDirectory: root.appending(path: "Backups")
        )
        try await sqlite.migrate()
        let ledger: any AppLedgerRuntime = sqlite
        let coordinator: any AppIngestionCoordinating = IngestionCoordinator(
            scanner: IncrementalScanner(ledger: sqlite, projectDetail: sqlite)
        )
        let interval = DateInterval(
            start: ISO8601DateFormatter().date(from: "2026-08-05T00:00:00Z")!,
            end: ISO8601DateFormatter().date(from: "2026-08-06T00:00:00Z")!
        )
        func projectTokens() async throws -> Int64 {
            try await ledger.projectUsage(in: interval, tokenScope: .all).buckets.reduce(0) { $0 + $1.attributionTokens }
        }

        _ = try await coordinator.startMonitoring(roots: [.claudeCode: logs])
        let imported = try await ledger.usageRows(in: interval, calendar: Calendar(identifier: .gregorian))
            .filter { $0.metric.countsTowardTokenTotal }
            .reduce(Int64(0)) { $0 + $1.quantity }
        XCTAssertEqual(imported, 32)
        let counted = try await ledger.hasCountedAgentActivity()
        XCTAssertFalse(counted, "the adapters count no tasks, tool calls or lines yet")
        let beforeEnabling = try await projectTokens()
        XCTAssertEqual(beforeEnabling, 0)

        await coordinator.setProjectDetailCollectionEnabled(true)
        _ = await coordinator.refreshAll()

        let afterEnabling = try await projectTokens()
        XCTAssertEqual(afterEnabling, imported, "an inventory pass replays logs whose usage was already imported")
        let labels = try await ledger.projectUsage(in: interval, tokenScope: .all).labels.values.sorted()
        XCTAssertEqual(labels, ["alpha", "beta"])
        let stored = try await ledger.hasProjectDetail()
        XCTAssertTrue(stored)

        await coordinator.setProjectDetailCollectionEnabled(false)
        try await ledger.deleteProjectDetail()
        let afterDelete = try await projectTokens()
        XCTAssertEqual(afterDelete, 0)
        let stillStored = try await ledger.hasProjectDetail()
        XCTAssertFalse(stillStored, "the real ledger answers, not the protocol default")
        let retained = try await ledger.usageRows(in: interval, calendar: Calendar(identifier: .gregorian))
            .filter { $0.metric.countsTowardTokenTotal }
            .reduce(Int64(0)) { $0 + $1.quantity }
        XCTAssertEqual(retained, imported)

        await coordinator.stop()
        try await ledger.shutdown()
    }
}
