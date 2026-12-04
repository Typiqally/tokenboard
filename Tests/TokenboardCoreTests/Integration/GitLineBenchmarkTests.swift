import Foundation
import XCTest
@testable import TokenboardCore

/// The cost of one git line read on a synthetic repository with 5,000 commits, 500 of them in the window.
/// Run with `TOKENBOARD_RUN_GIT_BENCHMARK=1`; it prints the measured time.
final class GitLineBenchmarkTests: XCTestCase {
    func testReadsAFiveThousandCommitRepositoryWithinBudget() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["TOKENBOARD_RUN_GIT_BENCHMARK"] == "1",
            "Set TOKENBOARD_RUN_GIT_BENCHMARK=1 to run the git line benchmark"
        )
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "tokenboard-git-benchmark-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repository = try TestGitRepository(in: URL(fileURLWithPath: scratch.resolvingSymlinksInPath().path))

        let now: Int64 = 1_796_292_000
        let commitCount = 5_000
        var stream = ""
        for index in 0..<commitCount {
            // One commit every 1.5 hours backwards: the newest 128 fall in the 8-day read window.
            let time = now - Int64(commitCount - index) * 5_400
            let content = numberedLines(5 + index % 20, prefix: "commit \(index)")
            stream += """
            commit refs/heads/main
            author Synthetic Developer <dev@example.test> \(time) +0000
            committer Synthetic Developer <dev@example.test> \(time) +0000
            data 7
            change

            M 644 inline src/file\(index % 200).swift
            data \(content.utf8.count)
            \(content)

            """
        }
        try repository.git("fast-import", "--quiet", input: Data(stream.utf8))

        let counter = TestGitRepository.counter()
        let since = Date(timeIntervalSince1970: TimeInterval(now - 8 * 86_400))
        let clock = ContinuousClock()
        var log: GitRepositoryLog = .noIdentity
        let elapsed = try await clock.measure {
            log = try await counter.commits(in: repository.path, since: since)
        }
        guard case let .commits(commits) = log else { return XCTFail("expected commits") }
        let snapshot = GitLineSnapshot(
            readAt: Date(timeIntervalSince1970: TimeInterval(now)),
            since: since,
            repositories: [repository.path: commits]
        )
        let tallyElapsed = clock.measure {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            for offset in 0..<7 {
                _ = snapshot.day(
                    containing: Date(timeIntervalSince1970: TimeInterval(now - Int64(offset) * 86_400)),
                    calendar: calendar
                )
            }
        }
        print("Git line benchmark: \(commits.count) commits in window, log \(elapsed), seven days tallied \(tallyElapsed)")
        XCTAssertEqual(commits.count, 128)
        XCTAssertLessThan(elapsed, .seconds(2))
    }
}
