import Foundation
import XCTest
@testable import TokenboardCore

/// Runs the installed git against throwaway repositories with synthetic content.
final class GitLineCounterTests: XCTestCase {
    /// 2026-12-03 10:00 UTC.
    static let dayOne: Int64 = 1_796_292_000
    static let since = Date(timeIntervalSince1970: TimeInterval(dayOne - 7 * 86_400))
    private var scratch: URL!

    override func setUpWithError() throws {
        // Outside any repository, so an unversioned directory cannot resolve to an enclosing checkout.
        scratch = FileManager.default.temporaryDirectory
            .appending(path: "tokenboard-git-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        // The canonical path, as git reports it.
        scratch = URL(fileURLWithPath: scratch.resolvingSymlinksInPath().path, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func commits(_ repository: TestGitRepository) async throws -> [GitCommit] {
        let counter = TestGitRepository.counter()
        let listed = try await counter.authoredCommits(in: repository.path, since: Self.since)
        guard case let .hashes(hashes) = listed else {
            XCTFail("expected commits, got \(listed)")
            return []
        }
        return try await counter.countLines(of: hashes, in: repository.path)
    }

    func testCountsAddedAndRemovedLinesOfTheUsersOwnCommitsOnly() async throws {
        let repository = try TestGitRepository(in: scratch)
        try repository.write("a.txt", numberedLines(10))
        try repository.commit("first", at: Self.dayOne)
        try repository.write("a.txt", numberedLines(4) + "changed\n")
        try repository.commit("second", at: Self.dayOne + 60)
        try repository.write("b.txt", numberedLines(7))
        try repository.commit("someone else", at: Self.dayOne + 120, email: "other@example.test")
        try repository.write("c.txt", numberedLines(5))
        // `--author` is a substring match; the exact email filter must reject this one.
        try repository.commit("superstring email", at: Self.dayOne + 180, email: "xdev@example.test")

        let found = try await commits(repository)

        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found.map(\.linesAdded).reduce(0, +), 11)
        XCTAssertEqual(found.map(\.linesRemoved).reduce(0, +), 6)
    }

    func testMatchesTheConfiguredEmailIgnoringCase() async throws {
        let repository = try TestGitRepository(in: scratch, email: "Dev@Example.Test")
        try repository.write("a.txt", numberedLines(3))
        try repository.commit("first", at: Self.dayOne, email: "dev@example.test")

        let found = try await commits(repository)

        XCTAssertEqual(found.map(\.linesAdded), [3])
    }

    func testSkipsMergesBinariesLockfilesAndGeneratedOrVendoredFiles() async throws {
        let repository = try TestGitRepository(in: scratch)
        try repository.write(".gitattributes", """
        gen.swift linguist-generated
        gen2.swift linguist-generated=true
        vendor/** linguist-vendored
        kept.swift -linguist-generated

        """)
        try repository.write("kept.swift", numberedLines(2))
        try repository.write("gen.swift", numberedLines(50))
        try repository.write("gen2.swift", numberedLines(50))
        try repository.write("vendor/lib.c", numberedLines(50))
        try repository.write("Package.resolved", numberedLines(50))
        try repository.write("web/package-lock.json", numberedLines(50))
        try repository.write("go.sum", numberedLines(50))
        try repository.write("image.bin", data: Data([0, 1, 2, 0, 255]))
        try repository.commit("base", at: Self.dayOne)
        try repository.git("checkout", "-q", "-b", "feature")
        try repository.write("feature.swift", numberedLines(3))
        try repository.commit("feature", at: Self.dayOne + 60)
        try repository.git("checkout", "-q", "main")
        try repository.write("main.swift", numberedLines(1))
        try repository.commit("main", at: Self.dayOne + 120)
        try repository.git(
            "merge", "-q", "--no-ff", "-m", "merge", "feature",
            environment: [
                "GIT_AUTHOR_DATE": "@\(Self.dayOne + 180) +0000",
                "GIT_COMMITTER_DATE": "@\(Self.dayOne + 180) +0000",
            ]
        )

        let found = try await commits(repository)

        // .gitattributes (4) + kept.swift (2); then feature (3) and main (1); the merge adds nothing.
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found.map(\.linesAdded).reduce(0, +), 10)
        XCTAssertEqual(found.map(\.linesRemoved).reduce(0, +), 0)
    }

    func testIgnoresStashesAndNotesAndCountsOtherBranchesOnce() async throws {
        let repository = try TestGitRepository(in: scratch)
        try repository.write("a.txt", numberedLines(2))
        try repository.commit("base", at: Self.dayOne)
        try repository.git("branch", "side")
        try repository.git("checkout", "-q", "side")
        try repository.write("side.txt", numberedLines(4))
        try repository.commit("side", at: Self.dayOne + 60)
        try repository.git("checkout", "-q", "main")
        try repository.write("a.txt", numberedLines(9))
        try repository.write("untracked.txt", numberedLines(30))
        let stamped = [
            "GIT_AUTHOR_DATE": "@\(Self.dayOne + 120) +0000",
            "GIT_COMMITTER_DATE": "@\(Self.dayOne + 120) +0000",
        ]
        try repository.git("stash", "push", "-q", "-u", environment: stamped)
        try repository.git("notes", "add", "-m", numberedLines(20), "HEAD", environment: stamped)

        let found = try await commits(repository)

        XCTAssertEqual(found.map(\.linesAdded).sorted(), [2, 4])
    }

    func testSeesEveryWorktreeAsTheMainRepository() async throws {
        let repository = try TestGitRepository(in: scratch)
        try repository.write("a.txt", numberedLines(2))
        try repository.commit("base", at: Self.dayOne)
        let worktree = repository.root.appending(path: ".claude/worktrees/agent", directoryHint: .isDirectory)
        try repository.git("worktree", "add", "-q", "-b", "agent", worktree.path)
        let counter = TestGitRepository.counter()

        let fromWorktree = await counter.repositoryRoot(containing: worktree.path)
        let fromSubdirectory = await counter.repositoryRoot(containing: worktree.appending(path: "..").path)
        let fromMain = await counter.repositoryRoot(containing: repository.path)

        XCTAssertEqual(fromWorktree, repository.path)
        XCTAssertEqual(fromSubdirectory, repository.path)
        XCTAssertEqual(fromMain, repository.path)
    }

    func testResolvesNothingForMissingOrUnversionedDirectories() async throws {
        let plain = scratch.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let counter = TestGitRepository.counter()

        let unversioned = await counter.repositoryRoot(containing: plain.path)
        let missing = await counter.repositoryRoot(containing: scratch.appending(path: "gone").path)
        let relative = await counter.repositoryRoot(containing: "relative/path")
        let controlCharacter = await counter.repositoryRoot(containing: plain.path + "\n")

        XCTAssertNil(unversioned)
        XCTAssertNil(missing)
        XCTAssertNil(relative)
        XCTAssertNil(controlCharacter)
    }

    func testReportsARepositoryWithoutAnIdentity() async throws {
        let repository = try TestGitRepository(in: scratch, email: nil)
        try repository.write("a.txt", numberedLines(2))
        try repository.commit("base", at: Self.dayOne)

        let log = try await TestGitRepository.counter().authoredCommits(in: repository.path, since: Self.since)

        XCTAssertEqual(log, .noIdentity)
    }

    func testADeletedRepositoryIsMissingRatherThanAFailure() async throws {
        let log = try await TestGitRepository.counter()
            .authoredCommits(in: scratch.appending(path: "gone").path, since: Self.since)

        XCTAssertEqual(log, .missing)
    }

    func testCountsOnlyTheNamedCommitsAndLeavesOutOnesWithoutCountedFiles() async throws {
        let repository = try TestGitRepository(in: scratch)
        try repository.write("a.txt", numberedLines(3))
        try repository.commit("root", at: Self.dayOne)
        try repository.write("Package.resolved", numberedLines(50))
        try repository.commit("lockfile only", at: Self.dayOne + 60)
        try repository.write("b.txt", numberedLines(8))
        try repository.commit("newest", at: Self.dayOne + 120)
        let counter = TestGitRepository.counter()
        guard case let .hashes(hashes) = try await counter.authoredCommits(in: repository.path, since: Self.since) else {
            return XCTFail("expected commits")
        }
        XCTAssertEqual(hashes.count, 3)

        let newest = try await counter.countLines(of: [hashes[0]], in: repository.path)
        let earlier = try await counter.countLines(of: Array(hashes[1...]), in: repository.path)
        let none = try await counter.countLines(of: [], in: repository.path)

        XCTAssertEqual(newest.map(\.linesAdded), [8], "not the commits it descends from")
        XCTAssertEqual(earlier.map(\.linesAdded), [3])
        XCTAssertEqual(none, [], "naming no commit must not count HEAD")
    }

    func testRefusesACommitNameThatIsNotAHash() async throws {
        let runner = RecordingProcessRunner()
        for name in ["--output=/tmp/x", "HEAD", ""] {
            do {
                _ = try await GitLineCounter(runner: runner).countLines(of: [name], in: scratch.path)
                XCTFail("accepted \(name)")
            } catch {}
        }
        XCTAssertEqual(runner.requests.count, 0)
    }

    func testCountsARebasedCopyOnce() async throws {
        let repository = try TestGitRepository(in: scratch)
        try repository.write("a.txt", numberedLines(2))
        try repository.commit("base", at: Self.dayOne)
        try repository.git("checkout", "-q", "-b", "agent")
        try repository.write("b.txt", numberedLines(6))
        try repository.commit("agent work", at: Self.dayOne + 60)
        try repository.git("checkout", "-q", "main")
        try repository.write("c.txt", numberedLines(1))
        try repository.commit("main work", at: Self.dayOne + 120)
        try repository.git(
            "cherry-pick", "agent",
            environment: ["GIT_COMMITTER_DATE": "@\(Self.dayOne + 180) +0000"]
        )

        let found = try await commits(repository)
        let snapshot = GitLineSnapshot(
            readAt: Date(timeIntervalSince1970: TimeInterval(Self.dayOne)),
            since: Self.since,
            repositories: [repository.path: found]
        )
        let day = snapshot.day(containing: Date(timeIntervalSince1970: TimeInterval(Self.dayOne)), calendar: Self.utc)

        XCTAssertEqual(found.count, 4)
        XCTAssertEqual(day, GitLineDay(linesAdded: 9, linesRemoved: 0, commitCount: 3, repositoryCount: 1))
    }

    func testChangedLinesSumAnIntervalAndAreUnknownBeforeTheReadWindow() {
        let commit = { (hash: String, time: Int64, added: Int64, removed: Int64) in
            GitCommit(hash: hash, authorTime: time, linesAdded: added, linesRemoved: removed, changeSignature: hash)
        }
        let since = Date(timeIntervalSince1970: 1_000_000)
        let snapshot = GitLineSnapshot(readAt: Date(timeIntervalSince1970: 2_000_000), since: since, repositories: [
            "/r": [commit("a", 1_100_000, 10, 4), commit("b", 1_500_000, 3, 0), commit("c", 1_900_000, 7, 7)]
        ])
        XCTAssertEqual(snapshot.changedLines(in: DateInterval(start: since, end: Date(timeIntervalSince1970: 1_500_000))), 14)
        XCTAssertEqual(snapshot.changedLines(in: DateInterval(start: since, end: Date(timeIntervalSince1970: 2_000_000))), 31)
        XCTAssertNil(snapshot.changedLines(in: DateInterval(start: Date(timeIntervalSince1970: 999_999), duration: 10)))
    }

    func testDaysFollowTheAuthorDateInTheViewingZone() async throws {
        let repository = try TestGitRepository(in: scratch)
        // 23:30 UTC on 2 Dec is 00:30 on 3 Dec in Amsterdam.
        let lateEvening = Self.dayOne - 10 * 3_600 - 30 * 60
        try repository.write("a.txt", numberedLines(3))
        try repository.commit("late", at: lateEvening)
        // Authored ten days ago, committed (rebased) today: it belongs to its author day, outside the window.
        try repository.write("b.txt", numberedLines(8))
        try repository.commit("old", at: Self.dayOne - 10 * 86_400, committedAt: Self.dayOne)

        let snapshot = GitLineSnapshot(
            readAt: Date(timeIntervalSince1970: TimeInterval(Self.dayOne)),
            since: Self.since,
            repositories: [repository.path: try await commits(repository)]
        )
        var amsterdam = Calendar(identifier: .gregorian)
        amsterdam.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        let today = Date(timeIntervalSince1970: TimeInterval(Self.dayOne))
        let yesterday = today.addingTimeInterval(-86_400)

        XCTAssertEqual(snapshot.day(containing: today, calendar: Self.utc).linesAdded, 0)
        XCTAssertEqual(snapshot.day(containing: yesterday, calendar: Self.utc).linesAdded, 3)
        XCTAssertEqual(snapshot.day(containing: today, calendar: amsterdam).linesAdded, 3)
        XCTAssertEqual(snapshot.day(containing: yesterday, calendar: amsterdam).linesAdded, 0)
    }

    func testBothLogCommandsIsolateTheRepositoryConfiguration() {
        let hash = String(repeating: "a", count: 40)
        let counting = GitLineCounter.countArguments(root: "/tmp/repo", hashes: [hash])
        XCTAssertEqual(Array(counting.prefix(2)), ["-C", "/tmp/repo"])
        for flag in ["--no-walk=unsorted", "--no-ext-diff", "--no-textconv", "--no-mailmap", "core.fsmonitor=false",
                     "log.showSignature=false"] {
            XCTAssertTrue(counting.contains(flag), flag)
        }
        XCTAssertEqual(Array(counting.suffix(GitLineCounter.pathspecs.count + 2)), [hash, "--"] + GitLineCounter.pathspecs)

        let arguments = GitLineCounter.listArguments(
            root: "/tmp/repo",
            email: "a.b+c@example.test",
            since: Date(timeIntervalSince1970: 1_000)
        )

        XCTAssertEqual(Array(arguments.prefix(2)), ["-C", "/tmp/repo"])
        for flag in ["--no-merges", "--no-ext-diff", "--no-textconv", "--no-mailmap", "--exclude=refs/stash",
                     "-F", "--author=a.b+c@example.test", "--since=@1000", "core.fsmonitor=false"] {
            XCTAssertTrue(arguments.contains(flag), flag)
        }
        XCTAssertEqual(arguments.firstIndex(of: "--exclude=refs/stash").map { $0 < arguments.firstIndex(of: "--all")! }, true)
        XCTAssertEqual(arguments.last, "--")
        XCTAssertFalse(arguments.contains("--numstat"), "listing reads no file content")
    }

    func testGitRunsWithAMinimalEnvironmentThatNeverPromptsLocksOrFetches() async throws {
        let runner = RecordingProcessRunner()
        let counter = GitLineCounter(runner: runner, home: "/Users/synthetic")
        _ = try? await counter.authoredCommits(in: scratch.path, since: Self.since)

        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertEqual(request.executable, GitLineCounter.gitExecutable)
        #if os(Windows)
        let system = ["PATH": #"C:\Windows\System32;C:\Windows"#, "SystemRoot": #"C:\Windows"#]
        #else
        XCTAssertEqual(request.executable.path, "/usr/bin/git")
        let system = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        #endif
        XCTAssertEqual(request.environment, system.merging([
            "HOME": "/Users/synthetic", "LC_ALL": "C",
            "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none",
            "GIT_PAGER": "cat", "PAGER": "cat",
        ]) { $1 })
        XCTAssertEqual(request.timeout, 10)
        XCTAssertEqual(Array(request.arguments.prefix(4)), GitLineCounter.protectedOptions)
    }

    func testAPartialCloneNeverRunsItsRemotesTransportCommand() async throws {
        let origin = try TestGitRepository(in: scratch, name: "origin")
        try origin.write("a.txt", numberedLines(4))
        try origin.commit("base", at: Self.dayOne)
        try origin.git("config", "uploadpack.allowFilter", "true")
        let clone = scratch.appending(path: "clone", directoryHint: .isDirectory)
        try TestGitRepository.run(
            ["clone", "-q", "--no-checkout", "--filter=blob:none", "file://\(origin.path)", clone.path], in: scratch
        )
        let marker = scratch.appending(path: "transport-ran")
        let script = scratch.appending(path: "upload-pack.sh")
        try Data("#!/bin/sh\ntouch '\(marker.path)'\nexec git-upload-pack \"$@\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try TestGitRepository.run(["config", "remote.origin.uploadpack", script.path], in: clone)
        try TestGitRepository.run(["config", "user.email", "dev@example.test"], in: clone)

        let counter = TestGitRepository.counter()
        guard case let .hashes(hashes) = try await counter.authoredCommits(in: clone.path, since: Self.since) else {
            return XCTFail("expected commits")
        }
        XCTAssertEqual(hashes.count, 1)
        let commits = try? await counter.countLines(of: hashes, in: clone.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "git ran the remote's transport command")
        XCTAssertEqual(commits?.map(\.linesAdded) ?? [], [], "missing blobs are not fetched to count them")
    }

    func testARepositoryRootMustContainTheDirectoryItWasResolvedFrom() async throws {
        let repository = try TestGitRepository(in: scratch)
        let link = scratch.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repository.root)

        let throughLink = await TestGitRepository.counter().repositoryRoot(containing: link.path)

        XCTAssertEqual(throughLink, repository.path)
    }

    #if os(macOS)
    func testGitIsUnavailableWhenNoDeveloperDirectoryIsSelected() async {
        let counter = GitLineCounter(runner: StubProcessRunner(outcome: .exited(status: 2, output: Data())))
        let available = await counter.isGitAvailable()
        XCTAssertFalse(available)
    }
    #else
    func testGitIsAvailableWhereverItIsInstalledWithoutAskingMacOSTools() async {
        let runner = RecordingProcessRunner()
        let isAvailable = await GitLineCounter(runner: runner).isGitAvailable()
        XCTAssertTrue(isAvailable, "these tests need git")
        XCTAssertEqual(runner.requests.count, 0)
    }
    #endif

    func testAFailedOrSlowLogIsAnErrorNotAnEmptyDay() async throws {
        let counter = GitLineCounter(runner: StubProcessRunner(outcome: .timedOut))
        do {
            _ = try await counter.authoredCommits(in: scratch.path, since: Self.since)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? GitReadError, .timedOut)
        }
        do {
            _ = try await counter.countLines(of: [String(repeating: "a", count: 40)], in: scratch.path)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? GitReadError, .timedOut)
        }
    }

    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
}

final class SystemProcessRunnerTests: XCTestCase {
    func testKillsAChildThatOutlivesItsTimeout() async {
        let started = Date()
        let outcome = await SystemProcessRunner().run(ProcessRequest(TestProgram.runsFor30Seconds, timeout: 0.2))
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testKillsAChildWhoseOutputPassesTheLimit() async {
        let outcome = await SystemProcessRunner().run(ProcessRequest(
            TestProgram.printsWithoutEnd, timeout: 10, maximumOutputBytes: 100_000
        ))
        XCTAssertEqual(outcome, .outputLimitExceeded)
    }

    func testCancellationKillsTheChild() async {
        let task = Task<ProcessOutcome, Never> {
            await SystemProcessRunner().run(ProcessRequest(TestProgram.runsFor30Seconds, timeout: 30))
        }
        try? await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
    }

    func testPassesOnlyTheGivenEnvironmentAndReadsStandardOutput() async {
        let program = TestProgram.printsItsEnvironment
        let outcome = await SystemProcessRunner().run(ProcessRequest(
            executable: program.0, arguments: program.1, environment: ["ONLY": "this"],
            timeout: 10, maximumOutputBytes: 1_024
        ))
        #if os(Windows)
        // The shell adds a few variables of its own.
        guard case let .exited(status: 0, output) = outcome else { return XCTFail("got \(outcome)") }
        let names = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
            .compactMap { $0.split(separator: "=").first }
        XCTAssertEqual(Set(names).subtracting(["COMSPEC", "PATHEXT", "PROMPT"]), ["ONLY"])
        #else
        XCTAssertEqual(outcome, .exited(status: 0, output: Data("ONLY=this\n".utf8)))
        #endif
    }

    func testAGrandchildHoldingTheOutputOpenCannotHoldTheRun() async {
        let started = Date()
        let exited = await SystemProcessRunner().run(
            ProcessRequest(TestProgram.printsDoneAndLeavesAChild, timeout: 10)
        )
        guard case let .exited(status: 0, output) = exited else { return XCTFail("got \(exited)") }
        XCTAssertEqual(String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).first, "done")
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)

        let stalled = Date()
        let timedOut = await SystemProcessRunner().run(ProcessRequest(TestProgram.startsAChildAndWaits, timeout: 0.3))
        XCTAssertEqual(timedOut, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(stalled), 5)
    }

    func testReportsAMissingExecutable() async {
        let outcome = await SystemProcessRunner().run(ProcessRequest(
            executable: URL(fileURLWithPath: "/nonexistent/tool"), arguments: [], environment: [:],
            timeout: 1, maximumOutputBytes: 1_024
        ))
        XCTAssertEqual(outcome, .launchFailed)
    }
}

final class RecordingProcessRunner: ProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ProcessRequest] = []
    var requests: [ProcessRequest] { lock.withLock { recorded } }

    func run(_ request: ProcessRequest) async -> ProcessOutcome {
        lock.withLock { recorded.append(request) }
        return .exited(status: 0, output: Data())
    }
}

struct StubProcessRunner: ProcessRunning {
    let outcome: ProcessOutcome

    func run(_ request: ProcessRequest) async -> ProcessOutcome { outcome }
}
