import Foundation

/// Lines the user committed on one local day, across the repositories their agents worked in.
public struct GitLineDay: Equatable, Sendable {
    public let linesAdded: Int64
    public let linesRemoved: Int64
    public let commitCount: Int
    /// Repositories that contributed at least one counted commit that day.
    public let repositoryCount: Int

    public static let empty = GitLineDay(linesAdded: 0, linesRemoved: 0, commitCount: 0, repositoryCount: 0)

    public init(linesAdded: Int64, linesRemoved: Int64, commitCount: Int, repositoryCount: Int) {
        self.linesAdded = linesAdded
        self.linesRemoved = linesRemoved
        self.commitCount = commitCount
        self.repositoryCount = repositoryCount
    }
}

/// The commits read for a window, kept raw so any day can be cut from them in the viewing zone without
/// running git again.
public struct GitLineSnapshot: Equatable, Sendable {
    public let readAt: Date
    /// Commits authored before this instant were not read.
    public let since: Date
    /// Each change once, in a stable order: a commit is kept the first time its hash or change signature appears,
    /// walking repositories by root. Worktrees, clones and rebased or cherry-picked copies count once.
    private let commits: [(root: String, commit: GitCommit)]

    public init(readAt: Date, since: Date, repositories: [String: [GitCommit]]) {
        self.readAt = readAt
        self.since = since
        var seenHashes = Set<String>()
        var seenSignatures = Set<String>()
        var unique: [(root: String, commit: GitCommit)] = []
        for root in repositories.keys.sorted() {
            for commit in repositories[root] ?? [] {
                guard commit.authorTime >= Int64(since.timeIntervalSince1970.rounded(.down)),
                      seenHashes.insert(commit.hash).inserted,
                      seenSignatures.insert(commit.changeSignature).inserted else { continue }
                unique.append((root, commit))
            }
        }
        commits = unique
    }

    public static func == (lhs: GitLineSnapshot, rhs: GitLineSnapshot) -> Bool {
        lhs.readAt == rhs.readAt && lhs.since == rhs.since
            && lhs.commits.map(\.root) == rhs.commits.map(\.root)
            && lhs.commits.map(\.commit) == rhs.commits.map(\.commit)
    }

    /// The local day that contains `date`, cut with `calendar`.
    public func day(containing date: Date, calendar: Calendar) -> GitLineDay {
        guard let interval = calendar.dateInterval(of: .day, for: date) else { return .empty }
        return lines(in: interval)
    }

    /// Lines added plus removed in `interval`, or `nil` when it starts before the read window, whose commits are
    /// unknown rather than zero.
    public func changedLines(in interval: DateInterval) -> Int64? {
        guard since <= interval.start else { return nil }
        let day = lines(in: interval)
        let (total, overflow) = day.linesAdded.addingReportingOverflow(day.linesRemoved)
        return overflow ? .max : total
    }

    private func lines(in interval: DateInterval) -> GitLineDay {
        let start = Int64(interval.start.timeIntervalSince1970.rounded(.down))
        let end = Int64(interval.end.timeIntervalSince1970.rounded(.down))
        var added: Int64 = 0
        var removed: Int64 = 0
        var count = 0
        var roots = Set<String>()
        for (root, commit) in commits where commit.authorTime >= start && commit.authorTime < end {
            added = added.addingReportingOverflow(commit.linesAdded).overflow ? .max : added + commit.linesAdded
            removed = removed.addingReportingOverflow(commit.linesRemoved).overflow
                ? .max : removed + commit.linesRemoved
            count += 1
            roots.insert(root)
        }
        return GitLineDay(linesAdded: added, linesRemoved: removed, commitCount: count, repositoryCount: roots.count)
    }
}
