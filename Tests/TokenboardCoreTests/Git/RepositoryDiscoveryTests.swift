import Foundation
import XCTest
@testable import TokenboardCore

/// Which repositories lines are counted in: found from the working directories of imported logs, live and once
/// for history, stored as roots with a last-seen time, and read without running git when there are none.
final class RepositoryDiscoveryTests: XCTestCase {
    static let now = Date(timeIntervalSince1970: 1_786_000_000)
    #if os(Windows)
    private let root = "C:/"
    #else
    private let root = "/"
    #endif

    // MARK: Live discovery

    func testImportingALogRecordsTheRepositoriesItsAgentsWorkedIn() async throws {
        let fixture = try await Fixture(roots: [
            "\(root)synthetic/alpha": "\(root)synthetic/alpha",
            "\(root)synthetic/alpha/sub": "\(root)synthetic/alpha",
            "\(root)synthetic/beta": "\(root)synthetic/beta",
        ])
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            ProjectDetailTests.claude(id: "a", cwd: "\(root)synthetic/alpha", at: "2026-08-05T10:00:00.000Z", input: 1, output: 1),
            ProjectDetailTests.claude(id: "b", cwd: "\(root)synthetic/alpha/sub", at: "2026-08-05T10:01:00.000Z", input: 1, output: 1),
            ProjectDetailTests.claude(id: "c", cwd: "\(root)synthetic/beta", at: "2026-08-05T10:02:00.000Z", input: 1, output: 1),
            ProjectDetailTests.claude(id: "d", cwd: "\(root)synthetic/not-a-repository", at: "2026-08-05T10:03:00.000Z", input: 1, output: 1),
        ])

        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        await fixture.settle()

        let observed1 = try await fixture.ledger.repositoryRoots(seenSince: .distantPast)
        XCTAssertEqual(observed1, ["\(root)synthetic/alpha", "\(root)synthetic/beta"])
        XCTAssertEqual(try fixture.strings("SELECT last_seen FROM repository_roots;"), ["1786000000", "1786000000"])
    }

    func testAWorktreeThatIsGoneResolvesThroughItsRepository() async throws {
        let fixture = try await Fixture(roots: ["\(root)synthetic/alpha": "\(root)synthetic/alpha"])
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            ProjectDetailTests.claude(
                id: "a", cwd: "\(root)synthetic/alpha/.claude/worktrees/agent-1", at: "2026-08-05T10:00:00.000Z",
                input: 1, output: 1
            ),
        ])

        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        await fixture.settle()

        let observed2 = try await fixture.ledger.repositoryRoots(seenSince: .distantPast)
        XCTAssertEqual(observed2, ["\(root)synthetic/alpha"])
        XCTAssertEqual(fixture.counter.resolvedDirectories, [
            "\(root)synthetic/alpha/.claude/worktrees/agent-1", "\(root)synthetic/alpha",
        ])
    }

    func testCodexNamesItsWorkingDirectoryInSessionMetaAndTurnContext() async throws {
        let fixture = try await Fixture(roots: ["\(root)synthetic/gamma": "\(root)synthetic/gamma", "\(root)synthetic/delta": "\(root)synthetic/delta"])
        defer { fixture.cleanup() }
        let file = try fixture.write("codex.jsonl", [
            #"{"timestamp":"2026-08-05T09:59:00.000Z","type":"session_meta","payload":{"id":"synthetic-session","cwd":"\#(root)synthetic/gamma"}}"#,
            #"{"timestamp":"2026-08-05T09:59:01.000Z","type":"turn_context","payload":{"model":"gpt-test","cwd":"\#(root)synthetic/delta"}}"#,
            #"{"timestamp":"2026-08-05T09:59:02.000Z","type":"response_item","payload":{"cwd":"\#(root)synthetic/ignored"}}"#,
        ])

        _ = try await fixture.scanner.scan(file: file, provider: .codex)
        await fixture.settle()

        let observed3 = try await fixture.ledger.repositoryRoots(seenSince: .distantPast)
        XCTAssertEqual(observed3, ["\(root)synthetic/delta", "\(root)synthetic/gamma"])
    }

    func testNothingIsResolvedOrStoredWhileCountingIsOff() async throws {
        let fixture = try await Fixture(roots: ["\(root)synthetic/alpha": "\(root)synthetic/alpha"], enabled: false)
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            ProjectDetailTests.claude(id: "a", cwd: "\(root)synthetic/alpha", at: "2026-08-05T10:00:00.000Z", input: 1, output: 1),
        ])

        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        await fixture.settle()

        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM repository_roots;"), ["0"])
        XCTAssertEqual(fixture.counter.processCount, 0)
    }

    func testARepeatedWorkingDirectoryIsResolvedOnce() async throws {
        let fixture = try await Fixture(roots: ["\(root)synthetic/alpha": "\(root)synthetic/alpha"])
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", (0..<1_200).map { index in
            ProjectDetailTests.claude(
                id: "m\(index)", cwd: "\(root)synthetic/alpha", at: "2026-08-05T10:00:00.000Z", input: 1, output: 1
            )
        })

        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        await fixture.settle()

        XCTAssertEqual(fixture.counter.resolvedDirectories, ["\(root)synthetic/alpha"])
    }

    // MARK: One-time discovery of history

    func testHistoryImportedBeforeDiscoveryIsSearchedOnceAndResumably() async throws {
        let fixture = try await Fixture(roots: ["\(root)synthetic/alpha": "\(root)synthetic/alpha"], enabled: false)
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            ProjectDetailTests.claude(id: "a", cwd: "\(root)synthetic/alpha", at: "2026-08-05T10:00:00.000Z", input: 1, output: 1),
        ])
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        await fixture.service.setEnabled(true)
        try await fixture.ledger.markRepositoryDiscoveryPending()
        let observed4 = try await fixture.ledger.repositoryDiscoveryPendingCountsByProvider()[.claudeCode]
        XCTAssertEqual(observed4, 1)

        _ = try await fixture.scanner.discoverRepositories(file: file, provider: .claudeCode)
        let resolvedAfterFirstPass = fixture.counter.resolvedDirectories
        _ = try await fixture.scanner.discoverRepositories(file: file, provider: .claudeCode)

        let observed5 = try await fixture.ledger.repositoryRoots(seenSince: .distantPast)
        XCTAssertEqual(observed5, ["\(root)synthetic/alpha"])
        let observed6 = try await fixture.ledger.repositoryDiscoveryPendingCountsByProvider()[.claudeCode]
        XCTAssertEqual(observed6, 0)
        XCTAssertEqual(fixture.counter.resolvedDirectories, resolvedAfterFirstPass, "the second pass reads nothing")
    }

    func testHistoryStaysPendingWhileGitIsUnavailable() async throws {
        let fixture = try await Fixture(roots: ["\(root)synthetic/alpha": "\(root)synthetic/alpha"], available: false)
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            ProjectDetailTests.claude(id: "a", cwd: "\(root)synthetic/alpha", at: "2026-08-05T10:00:00.000Z", input: 1, output: 1),
        ])
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        try await fixture.ledger.markRepositoryDiscoveryPending()

        do {
            _ = try await fixture.scanner.discoverRepositories(file: file, provider: .claudeCode)
            XCTFail("expected the pass to stop")
        } catch {
            XCTAssertEqual(error as? GitLineServiceError, .gitUnavailable)
        }

        let observed7 = try await fixture.ledger.repositoryDiscoveryPendingCountsByProvider()[.claudeCode]
        XCTAssertEqual(observed7, 1)
        XCTAssertEqual(fixture.counter.resolvedDirectories, [])
    }

    func testALogLastWrittenBeforeTheRetentionWindowIsMarkedSearchedWithoutReading() async throws {
        let fixture = try await Fixture(
            roots: ["\(root)synthetic/alpha": "\(root)synthetic/alpha"],
            now: Date().addingTimeInterval(200 * 86_400)
        )
        defer { fixture.cleanup() }
        let file = try fixture.write("claude.jsonl", [
            ProjectDetailTests.claude(id: "a", cwd: "\(root)synthetic/alpha", at: "2026-08-05T10:00:00.000Z", input: 1, output: 1),
        ])
        await fixture.service.setEnabled(false)
        _ = try await fixture.scanner.scan(file: file, provider: .claudeCode)
        await fixture.service.setEnabled(true)
        try await fixture.ledger.markRepositoryDiscoveryPending()

        _ = try await fixture.scanner.discoverRepositories(file: file, provider: .claudeCode)

        XCTAssertEqual(try fixture.strings("SELECT COUNT(*) FROM repository_roots;"), ["0"])
        let observed8 = try await fixture.ledger.repositoryDiscoveryPendingCountsByProvider()[.claudeCode]
        XCTAssertEqual(observed8, 0)
        XCTAssertEqual(fixture.counter.processCount, 0)
    }

    // MARK: Storage

    func testRootsKeepTheirLatestSightingAndArePrunedAfterTheWindow() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        let old = Self.now.addingTimeInterval(-121 * 86_400)
        try await fixture.ledger.recordRepositoryRoots(["\(root)synthetic/alpha": Self.now, "\(root)synthetic/beta": old])
        try await fixture.ledger.recordRepositoryRoots(["\(root)synthetic/alpha": old])

        let observed9 = try await fixture.ledger.repositoryRoots(seenSince: Self.now.addingTimeInterval(-120 * 86_400))
        XCTAssertEqual(observed9,
                       ["\(root)synthetic/alpha"])
        let observed10 = try await fixture.ledger.pruneRepositoryRoots(seenBefore: Self.now.addingTimeInterval(-120 * 86_400))
        XCTAssertEqual(observed10, 1)
        XCTAssertEqual(try fixture.strings("SELECT root || '=' || last_seen FROM repository_roots;"), ["\(root)synthetic/alpha=1786000000"])
    }

    func testPrunedRootsLeaveNoPathInTheDatabaseFiles() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        let old = Self.now.addingTimeInterval(-121 * 86_400)
        var roots: [String: Date] = [:]
        for index in 0..<200 { roots["\(root)synthetic/pruned-repository-\(index)"] = old }
        try await fixture.ledger.recordRepositoryRoots(roots)
        try await fixture.ledger.recordRepositoryRoots(["\(root)synthetic/kept": Self.now])

        try await fixture.ledger.pruneRepositoryRoots(seenBefore: Self.now.addingTimeInterval(-120 * 86_400))
        try await fixture.ledger.deleteRepositoryRoots()

        for suffix in ["", "-wal"] {
            guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: fixture.database.path + suffix)) else { continue }
            XCTAssertNil(bytes.range(of: Data("pruned-repository".utf8)), "found in ledger\(suffix)")
        }
    }

    func testAnInvalidRootIsRefused() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        for root in ["relative", "/", "/line\nbreak"] {
            do {
                try await fixture.ledger.recordRepositoryRoots([root: Self.now])
                XCTFail("stored \(root)")
            } catch {}
        }
    }

    func testDeletingRootsLeavesNoPathInTheDatabaseFiles() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        let marker = "\(root)synthetic/secret-repository-name"
        try await fixture.ledger.recordRepositoryRoots([marker: Self.now])
        try await fixture.ledger.markRepositoryDiscoveryPending()

        try await fixture.ledger.deleteRepositoryRoots()
        let stored = try await fixture.ledger.hasRepositoryRoots()

        XCTAssertFalse(stored)
        for suffix in ["", "-wal"] {
            let url = URL(fileURLWithPath: fixture.database.path + suffix)
            guard let bytes = try? Data(contentsOf: url) else { continue }
            XCTAssertNil(bytes.range(of: Data("secret-repository-name".utf8)), "found in ledger\(suffix)")
        }
    }

    // MARK: Reading

    func testReadingWithoutRepositoriesRunsNoProcess() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }

        let result = await fixture.service.read(since: Self.now.addingTimeInterval(-7 * 86_400))

        guard case let .counted(snapshot) = result else { return XCTFail("expected a count, got \(result)") }
        XCTAssertEqual(snapshot.day(containing: Self.now, calendar: GitLineCounterTests.utc), .empty)
        XCTAssertEqual(fixture.counter.processCount, 0)
    }

    func testReadingReportsGitUnavailable() async throws {
        let fixture = try await Fixture(roots: [:], available: false)
        defer { fixture.cleanup() }
        try await fixture.ledger.recordRepositoryRoots(["\(root)synthetic/alpha": Self.now])

        let result = await fixture.service.read(since: Self.now.addingTimeInterval(-7 * 86_400))

        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(fixture.counter.logRoots, [])
    }

    func testAFailingRepositoryKeepsItsLastGoodCommitsAndOneWithoutIdentityIsSkipped() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        try await fixture.ledger.recordRepositoryRoots([
            "\(root)synthetic/alpha": Self.now, "\(root)synthetic/beta": Self.now, "\(root)synthetic/nobody": Self.now,
        ])
        let at = Int64(Self.now.timeIntervalSince1970)
        fixture.counter.logs = [
            "\(root)synthetic/alpha": .commits([GitCommit(hash: String(repeating: "a", count: 40), authorTime: at, linesAdded: 5, linesRemoved: 1, changeSignature: "a")]),
            "\(root)synthetic/beta": .commits([GitCommit(hash: String(repeating: "b", count: 40), authorTime: at, linesAdded: 7, linesRemoved: 2, changeSignature: "b")]),
            "\(root)synthetic/nobody": .noIdentity,
        ]
        let since = Self.now.addingTimeInterval(-7 * 86_400)
        _ = await fixture.service.read(since: since)
        fixture.counter.failing = ["\(root)synthetic/beta"]

        let result = await fixture.service.read(since: since)

        guard case let .counted(snapshot) = result else { return XCTFail("expected a count, got \(result)") }
        XCTAssertEqual(
            snapshot.day(containing: Self.now, calendar: GitLineCounterTests.utc),
            GitLineDay(linesAdded: 12, linesRemoved: 3, commitCount: 2, repositoryCount: 2)
        )
    }

    private static func commit(_ index: Int, added: Int64 = 1) -> GitCommit {
        let hash = String(repeating: "0", count: 32) + String(format: "%08x", index)
        return GitCommit(
            hash: hash, authorTime: Int64(now.timeIntervalSince1970), linesAdded: added, linesRemoved: 0,
            changeSignature: hash
        )
    }

    private func today(_ result: GitLineReadResult) throws -> GitLineDay {
        guard case let .counted(snapshot) = result else {
            XCTFail("expected a count, got \(result)")
            return .empty
        }
        return snapshot.day(containing: Self.now, calendar: GitLineCounterTests.utc)
    }

    func testACommitIsCountedOnceAndLaterReadsCountOnlyNewOnes() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        try await fixture.ledger.recordRepositoryRoots(["\(root)synthetic/alpha": Self.now])
        let since = Self.now.addingTimeInterval(-7 * 86_400)
        // The second one changed only files that are left out; it must not be asked for again either.
        fixture.counter.logs = ["\(root)synthetic/alpha": .commits([Self.commit(1), Self.commit(2, added: 0)])]
        let first = try today(await fixture.service.read(since: since))
        let again = try today(await fixture.service.read(since: since))
        // 1 was rewritten away and 3 is new.
        fixture.counter.logs = ["\(root)synthetic/alpha": .commits([Self.commit(3, added: 5), Self.commit(2, added: 0)])]
        let later = try today(await fixture.service.read(since: since))

        XCTAssertEqual(first.linesAdded, 1)
        XCTAssertEqual(first.commitCount, 1)
        XCTAssertEqual(again, first)
        XCTAssertEqual(later.linesAdded, 5)
        XCTAssertEqual(later.commitCount, 1)
        XCTAssertEqual(
            fixture.counter.countedBatches,
            [[Self.commit(1).hash, Self.commit(2).hash], [Self.commit(3).hash]]
        )
    }

    func testAReadCutShortKeepsWhatItCountedAndGoesOnFromThere() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        try await fixture.ledger.recordRepositoryRoots(["\(root)synthetic/busy": Self.now])
        let since = Self.now.addingTimeInterval(-7 * 86_400)
        let size = GitLineService.countingBatchSize
        let commits = (0..<(size * 2 + 1)).map { Self.commit($0) }
        fixture.counter.logs = ["\(root)synthetic/busy": .commits(commits)]
        fixture.counter.batchesUntilFailure = 1

        let partial = try today(await fixture.service.read(since: since))
        fixture.counter.batchesUntilFailure = nil
        let complete = try today(await fixture.service.read(since: since))

        XCTAssertEqual(partial.commitCount, size)
        XCTAssertEqual(complete.commitCount, commits.count)
        XCTAssertEqual(fixture.counter.countedBatches.map(\.count), [size, size, 1])
        XCTAssertEqual(fixture.counter.countedBatches.flatMap { $0 }, commits.map(\.hash), "newest first, none twice")
    }

    func testADeletedRepositoryIsNotAFailedReadAndKeepsWhatWasCounted() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        try await fixture.ledger.recordRepositoryRoots(["\(root)synthetic/gone": Self.now])
        let since = Self.now.addingTimeInterval(-7 * 86_400)
        fixture.counter.logs = ["\(root)synthetic/gone": .missing]
        let neverSeen = try today(await fixture.service.read(since: since))

        fixture.counter.logs = ["\(root)synthetic/gone": .commits([Self.commit(1, added: 4)])]
        _ = await fixture.service.read(since: since)
        fixture.counter.logs = ["\(root)synthetic/gone": .missing]
        let afterwards = try today(await fixture.service.read(since: since))

        XCTAssertEqual(neverSeen, .empty)
        XCTAssertEqual(afterwards.linesAdded, 4)
        let roots = try await fixture.ledger.repositoryRoots(seenSince: .distantPast)
        XCTAssertEqual(roots, ["\(root)synthetic/gone"], "an unmounted volume can come back")
    }

    func testADirectoryThatWasNotARepositoryIsAskedAgainLater() async throws {
        let clock = MutableNow(Self.now)
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        let ledger = fixture.ledger
        let counter = FakeGitCounter(roots: [:], available: true)
        let service = GitLineService(counter: counter, store: ledger, now: { clock.value })
        await service.setEnabled(true)
        let candidate: Set<RepositoryCandidate> = [RepositoryCandidate(directory: "\(root)synthetic/new", project: "\(root)synthetic/new")]

        await service.note(candidate, seenAt: clock.value)
        await service.waitForPendingResolution()
        counter.roots = ["\(root)synthetic/new": "\(root)synthetic/new"]
        await service.note(candidate, seenAt: clock.value)
        await service.waitForPendingResolution()
        let tooSoon = try await ledger.repositoryRoots(seenSince: .distantPast)
        clock.advance(by: GitLineService.unresolvedLifetime)
        await service.note(candidate, seenAt: clock.value)
        await service.waitForPendingResolution()
        let later = try await ledger.repositoryRoots(seenSince: .distantPast)

        XCTAssertEqual(tooSoon, [])
        XCTAssertEqual(later, ["\(root)synthetic/new"])
    }

    func testEveryRepositoryFailingIsAFailedReadNotAnEmptyDay() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        try await fixture.ledger.recordRepositoryRoots(["\(root)synthetic/alpha": Self.now])
        fixture.counter.failing = ["\(root)synthetic/alpha"]

        let result = await fixture.service.read(since: Self.now.addingTimeInterval(-7 * 86_400))

        XCTAssertEqual(result, .failed)
    }

    func testTurningOffWaitsForAHistoryDiscoveryInFlightAndItWritesNothing() async throws {
        let fixture = try await Fixture(roots: [:])
        defer { fixture.cleanup() }
        let gate = GatedGitCounter()
        let service = GitLineService(counter: gate, store: fixture.ledger, now: { Self.now })
        await service.setEnabled(true)
        let fingerprint = String(repeating: "c", count: 64)
        let candidates: Set<RepositoryCandidate> = [
            RepositoryCandidate(directory: "\(root)synthetic/alpha", project: "\(root)synthetic/alpha"),
        ]
        let seenAt = Self.now

        let discovery = Task<Void, any Error> {
            try await service.completeDiscovery(for: fingerprint, candidates: candidates, seenAt: seenAt)
        }
        await gate.waitUntilAsked()
        let disabling = Task<Void, Never> {
            await service.setEnabled(false)
            gate.markDisableReturned()
        }
        try await Task.sleep(for: .milliseconds(50))
        let returnedEarly = gate.disableReturned
        gate.release()
        await disabling.value
        let outcome = await discovery.result

        XCTAssertFalse(returnedEarly)
        XCTAssertThrowsError(try outcome.get())
        let stored = try await fixture.ledger.repositoryRoots(seenSince: .distantPast)
        XCTAssertEqual(stored, [])
    }

    final class GatedGitCounter: GitLineCounting, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: CheckedContinuation<Void, Never>?
        private var wasAsked = false
        private var gate: CheckedContinuation<Void, Never>?
        private var returned = false
        var disableReturned: Bool { lock.withLock { returned } }
        func markDisableReturned() { lock.withLock { returned = true } }

        func waitUntilAsked() async {
            await withCheckedContinuation { continuation in
                let already = lock.withLock { () -> Bool in
                    if wasAsked { return true }
                    asked = continuation
                    return false
                }
                if already { continuation.resume() }
            }
        }

        func release() { lock.withLock { gate }?.resume() }

        func isGitAvailable() async -> Bool { true }

        func repositoryRoot(containing directory: String) async -> String? {
            await withCheckedContinuation { continuation in
                let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    wasAsked = true
                    gate = continuation
                    return asked
                }
                waiter?.resume()
            }
            return directory
        }

        func authoredCommits(in root: String, since: Date) async throws -> GitAuthoredCommits { .hashes([]) }
        func countLines(of hashes: [String], in root: String) async throws -> [GitCommit] { [] }
    }

    final class MutableNow: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Date
        init(_ date: Date) { current = date }
        var value: Date { lock.withLock { current } }
        func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
    }

    // MARK: Fixture

    enum FakeLog {
        case commits([GitCommit])
        case noIdentity
        case missing
    }

    final class FakeGitCounter: GitLineCounting, @unchecked Sendable {
        private let lock = NSLock()
        private var _roots: [String: String]
        let available: Bool
        private var _resolved: [String] = []
        private var _logRoots: [String] = []
        private var _processes = 0
        private var _logs: [String: FakeLog] = [:]
        private var _countedBatches: [[String]] = []
        private var _batchesUntilFailure: Int?
        private var _failing: Set<String> = []

        init(roots: [String: String], available: Bool) {
            _roots = roots
            self.available = available
        }

        var roots: [String: String] {
            get { lock.withLock { _roots } }
            set { lock.withLock { _roots = newValue } }
        }

        var resolvedDirectories: [String] { lock.withLock { _resolved } }
        var logRoots: [String] { lock.withLock { _logRoots } }
        var processCount: Int { lock.withLock { _processes } }
        var countedBatches: [[String]] { lock.withLock { _countedBatches } }
        /// How many more batches are counted before every later one times out; `nil` never fails.
        var batchesUntilFailure: Int? {
            get { lock.withLock { _batchesUntilFailure } }
            set { lock.withLock { _batchesUntilFailure = newValue } }
        }
        var logs: [String: FakeLog] {
            get { lock.withLock { _logs } }
            set { lock.withLock { _logs = newValue } }
        }
        var failing: Set<String> {
            get { lock.withLock { _failing } }
            set { lock.withLock { _failing = newValue } }
        }

        func isGitAvailable() async -> Bool {
            lock.withLock { _processes += 1 }
            return available
        }

        func repositoryRoot(containing directory: String) async -> String? {
            lock.withLock {
                _processes += 1
                _resolved.append(directory)
                return _roots[directory]
            }
        }

        func authoredCommits(in root: String, since: Date) async throws -> GitAuthoredCommits {
            let (log, fails): (FakeLog?, Bool) = lock.withLock {
                _processes += 1
                _logRoots.append(root)
                return (_logs[root], _failing.contains(root))
            }
            if fails { throw GitReadError.timedOut }
            switch log {
            case let .commits(commits): return .hashes(commits.map(\.hash))
            case .noIdentity: return .noIdentity
            case .missing: return .missing
            case nil: return .hashes([])
            }
        }

        func countLines(of hashes: [String], in root: String) async throws -> [GitCommit] {
            try lock.withLock {
                _processes += 1
                if let left = _batchesUntilFailure {
                    guard left > 0 else { throw GitReadError.timedOut }
                    _batchesUntilFailure = left - 1
                }
                _countedBatches.append(hashes)
                guard case let .commits(commits)? = _logs[root] else { return [] }
                // A commit without lines stands for one that changed only files that are left out.
                return commits.filter { hashes.contains($0.hash) && $0.linesAdded > 0 }
            }
        }
    }

    struct Fixture {
        let directory: URL
        let database: URL
        let ledger: SQLiteLedger
        let counter: FakeGitCounter
        let service: GitLineService
        let scanner: IncrementalScanner

        init(
            roots: [String: String],
            enabled: Bool = true,
            available: Bool = true,
            now: Date = RepositoryDiscoveryTests.now
        ) async throws {
            directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            database = directory.appending(path: "ledger.sqlite")
            ledger = try SQLiteLedger(databaseURL: database, backupDirectory: directory.appending(path: "Backups"))
            try await ledger.migrate()
            counter = FakeGitCounter(roots: roots, available: available)
            service = GitLineService(counter: counter, store: ledger, now: { now })
            await service.setEnabled(enabled)
            scanner = IncrementalScanner(ledger: ledger, now: { now }, repositoryDiscovery: service)
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: directory)
        }

        /// Waits for background resolution to finish.
        func settle() async {
            await service.waitForPendingResolution()
        }

        func write(_ name: String, _ lines: [String]) throws -> URL {
            let file = directory.appending(path: name)
            try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: file)
            return file
        }

        func strings(_ sql: String) throws -> [String] {
            let connection = try SQLiteConnection(url: database)
            defer { try? connection.close() }
            return try connection.queryStrings(sql)
        }
    }
}

final class WorkingDirectoryTrackerTests: XCTestCase {
    func testDecodesOnlyWhenTheRawValueChangesAndReadsTheTopLevelKey() {
        var tracker = WorkingDirectoryTracker()
        let first = tracker.candidate(
            onLine: Data(#"{"type":"user","cwd":"/a/b","message":{"content":"x"}}"#.utf8), provider: .claudeCode
        )
        let escaped = tracker.candidate(
            onLine: Data(#"{"type":"user","cwd" : "/a/\"q\"/c"}"#.utf8), provider: .claudeCode
        )
        let inContent = tracker.candidate(
            onLine: Data(#"{"type":"user","message":{"content":"say \"cwd\":\"/x\""}}"#.utf8), provider: .claudeCode
        )

        XCTAssertEqual(first, RepositoryCandidate(directory: "/a/b", project: "/a/b"))
        XCTAssertEqual(escaped?.directory, #"/a/"q"/c"#)
        XCTAssertNil(inContent)
        XCTAssertEqual(
            WorkingDirectoryTracker.rawStringValue(in: Data(#""cwd":"/p\\q""#.utf8), after: 5).map { String(decoding: $0, as: UTF8.self) },
            #"/p\\q"#
        )
    }
}
