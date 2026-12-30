#if !canImport(CoreServices)
import Dispatch
import Foundation
import XCTest
@testable import TokenboardCore

/// Runs the watcher on the real events of a system without FSEvents, with its metadata reconciliation off, so nothing
/// else can find a change.
final class EventStreamTests: XCTestCase {
    private var directory: URL!
    private var root: URL!

    override func setUpWithError() throws {
        directory = canonicalTestTemporaryDirectory.appending(path: "tokenboard-events-\(UUID().uuidString)")
        root = directory.appending(path: "logs").standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testReportsAnAppendInANestedFolder() async throws {
        let file = root.appending(path: "project/session.jsonl")
        try makeFolder(root.appending(path: "project"))
        try Data("1\n".utf8).write(to: file)
        let changes = try watch([root])

        try append("2\n", to: file)

        await changes.assertReported(file)
    }

    func testReportsFilesWrittenRightAfterTheirFoldersAppear() async throws {
        let changes = try watch([root])
        let deep = root.appending(path: "2026/12/22")
        let first = deep.appending(path: "first.jsonl")

        try makeFolder(deep)
        try Data("1\n".utf8).write(to: first)
        await changes.assertReported(first)

        let second = deep.appending(path: "second.jsonl")
        try Data("1\n".utf8).write(to: second)
        await changes.assertReported(second)
    }

    func testFollowsAFolderMovedInAndForgetsOneMovedOut() async throws {
        let outside = directory.appending(path: "outside")
        try makeFolder(outside)
        try Data("1\n".utf8).write(to: outside.appending(path: "session.jsonl"))
        let changes = try watch([root])
        let inside = root.appending(path: "inside")

        try FileManager.default.moveItem(at: outside, to: inside)
        await changes.assertReported(inside.appending(path: "session.jsonl"))
        changes.forget()

        try FileManager.default.moveItem(at: inside, to: outside)
        await changes.assertReported(inside)
        changes.forget()
        try append("2\n", to: outside.appending(path: "session.jsonl"))
        // A later change inside the root proves the earlier one had time to arrive.
        let marker = root.appending(path: "marker.jsonl")
        try Data("1\n".utf8).write(to: marker)
        await changes.assertReported(marker)
        XCTAssertEqual(changes.reported.filter { $0.path.contains("inside") || $0.path.contains("outside") }, [])
    }

    func testReportsUnderTheNewNameAfterARenameInsideTheRoot() async throws {
        let old = root.appending(path: "old")
        let new = root.appending(path: "new")
        try makeFolder(old)
        try Data("1\n".utf8).write(to: old.appending(path: "session.jsonl"))
        let changes = try watch([root])

        try FileManager.default.moveItem(at: old, to: new)
        await changes.assertReported(new.appending(path: "session.jsonl"))
        changes.forget()

        try append("2\n", to: new.appending(path: "session.jsonl"))
        await changes.assertReported(new.appending(path: "session.jsonl"))
        XCTAssertFalse(changes.reported.contains(old.appending(path: "session.jsonl")))
    }

    func testNeverFollowsALinkedFolder() async throws {
        let outside = directory.appending(path: "outside")
        try makeFolder(outside)
        let changes = try watch([root])
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link"), withDestinationURL: outside)
        await changes.assertReported(root.appending(path: "link"))
        changes.forget()

        try Data("1\n".utf8).write(to: outside.appending(path: "session.jsonl"))
        let marker = root.appending(path: "marker.jsonl")
        try Data("1\n".utf8).write(to: marker)

        await changes.assertReported(marker)
        XCTAssertEqual(changes.reported.filter { $0.path.contains("session") }, [])
    }

    func testARootThatIsReplacedIsReportedAndWatchedAgain() async throws {
        try Data("1\n".utf8).write(to: root.appending(path: "session.jsonl"))
        let changes = try watch([root])

        try FileManager.default.removeItem(at: root)
        await changes.assertReported(root)
        changes.forget()

        try makeFolder(root)
        await changes.assertReported(root)
        let file = root.appending(path: "again.jsonl")
        try Data("1\n".utf8).write(to: file)
        await changes.assertReported(file)
    }

    func testMoreChangesThanABatchHoldsAskForARescan() async throws {
        let changes = try watch([root])
        for index in 0...FSEventWatcher.maximumChangedPaths * 2 {
            try Data("1\n".utf8).write(to: root.appending(path: "\(index).jsonl"))
        }
        await changes.assertReported(root)
    }

    /// Neither system can replay what happened between two streams, so the next one has to ask for a rescan.
    func testARestartAsksToRescanOnlyTheRootsItKept() async throws {
        let added = directory.appending(path: "added").standardizedFileURL
        try makeFolder(added)
        let watcher = FSEventWatcher(driver: NativeEventStreamDriver())
        addTeardownBlock { watcher.stop() }
        let first = Changes(try watcher.start(roots: [root]))
        let marker = root.appending(path: "marker.jsonl")
        try Data("1\n".utf8).write(to: marker)
        await first.assertReported(marker)
        XCTAssertFalse(first.reported.contains(root), "the first start has nothing to catch up on")
        watcher.stop()

        try append("2\n", to: marker)
        let second = Changes(try watcher.start(roots: [root, added]))

        await second.assertReported(root)
        XCTAssertFalse(second.reported.contains(added))
    }

    #if os(Linux)
    func testAFullKernelQueueAsksForARescanAndKeepsWatching() async throws {
        let limit = try XCTUnwrap(Int(String(
            contentsOfFile: "/proc/sys/fs/inotify/max_queued_events", encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)))
        try XCTSkipIf(limit > 100_000, "the kernel queue is too long to fill in a test")
        let queue = DispatchQueue(label: "test.inotify")
        let batches = AsyncStream<FSEventDriverBatch>.makeStream()
        let stream = try XCTUnwrap(InotifyStream(
            roots: [root.path],
            batcher: EventBatcher(
                latency: 0.01, maximumEvents: 64, deliver: { batches.continuation.yield($0) }
            )
        ))
        stream.batcher.schedule(on: queue)
        // Held until the queue is full.
        queue.suspend()
        XCTAssertTrue(stream.start(reportingChanged: []))
        let names = [root.path + "/a", root.path + "/b"]
        for index in 0...limit {
            let name = names[index % 2]
            close(open(name, O_CREAT | O_CLOEXEC | O_WRONLY, 0o600))
            unlink(name)
        }
        queue.resume()

        let overflow = await first(of: batches.stream) { $0.overflowed }
        XCTAssertNotNil(overflow)
        let after = root.path + "/after.jsonl"
        try Data("1\n".utf8).write(to: URL(fileURLWithPath: after))
        let resumed = await first(of: batches.stream) { $0.events.contains { $0.path == after } }
        XCTAssertNotNil(resumed)
        stream.stop()
    }

    func testStoppingReleasesTheInotifyInstance() async throws {
        let count = { try FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd").count }
        let before = try count()
        for _ in 0..<50 {
            let watcher = FSEventWatcher(driver: NativeEventStreamDriver())
            _ = try watcher.start(roots: [root])
            watcher.stop()
        }
        for _ in 0..<100 where try count() >= before + 25 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertLessThan(try count(), before + 25)
    }
    #endif

    // MARK: - Helpers

    private func watch(_ roots: [URL]) throws -> Changes {
        let watcher = FSEventWatcher(driver: NativeEventStreamDriver())
        addTeardownBlock { watcher.stop() }
        return Changes(try watcher.start(roots: roots))
    }

    private func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func first(
        of stream: AsyncStream<FSEventDriverBatch>,
        where matches: @escaping @Sendable (FSEventDriverBatch) -> Bool
    ) async -> FSEventDriverBatch? {
        await withTaskGroup(of: FSEventDriverBatch?.self) { group in
            group.addTask { await stream.first(where: matches) }
            group.addTask { try? await Task.sleep(for: .seconds(10)); return nil }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    /// Everything a watcher has reported since the last `forget`.
    private final class Changes: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: Set<URL> = []

        init(_ stream: AsyncStream<SourceEventBatch>) {
            Task { [self] in
                for await batch in stream { lock.withLock { paths.formUnion(batch.paths) } }
            }
        }

        var reported: Set<URL> { lock.withLock { paths } }

        func forget() { lock.withLock { paths.removeAll() } }

        func assertReported(_ url: URL, line: UInt = #line) async {
            let wanted = url.standardizedFileURL.path
            for _ in 0..<250 {
                if reported.contains(where: { $0.path == wanted }) { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
            XCTFail("\(wanted) was not reported; got \(reported.map(\.path).sorted())", line: line)
        }
    }
}
#endif
