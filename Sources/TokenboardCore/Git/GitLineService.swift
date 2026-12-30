import Foundation

/// A directory a coding agent worked in: the directory itself and the project it belongs to (an agent worktree
/// folded into its repository). The worktree may be gone by the time it is resolved; the project usually is not.
public struct RepositoryCandidate: Hashable, Sendable {
    public let directory: String
    public let project: String

    public init(directory: String, project: String) {
        self.directory = directory
        self.project = project
    }

    public init(_ workingDirectory: ProjectWorkingDirectory) {
        self.init(directory: workingDirectory.normalizedPath, project: workingDirectory.projectPath)
    }
}

/// What the scanner tells about the working directories in the logs it reads.
public protocol RepositoryDiscovering: Sendable {
    /// Working directories in newly imported lines of a log last written at `seenAt`. Returns at once; they are
    /// resolved to repositories in the background.
    func note(_ candidates: Set<RepositoryCandidate>, seenAt: Date) async
    /// Where a source's unsearched prefix ends, or `nil` when it has none.
    func pendingDiscoveryEnd(for fingerprint: String) async throws -> Int64?
    /// Resolves the working directories found in a source's prefix, records their repositories, and marks the
    /// prefix searched. Throws, leaving it pending, when git cannot run or counting is off.
    func completeDiscovery(for fingerprint: String, candidates: Set<RepositoryCandidate>, seenAt: Date) async throws
}

public enum GitLineReadResult: Equatable, Sendable {
    case counted(GitLineSnapshot)
    /// Git cannot run without prompting to install the Command Line Tools.
    case unavailable
    /// Off, or the stored repositories could not be read.
    case failed
}

public enum GitLineServiceError: Error, Equatable, Sendable {
    case disabled
    case gitUnavailable
}

/// Lines from git: remembers the repositories coding agents worked in and reads the user's commits there.
///
/// It runs no process while it knows no repository, and at most one git process at a time per caller. A
/// repository that fails keeps its last good commits. A commit never changes, so each is counted once and a read
/// only counts the ones that are new: a busy repository gathers thousands of commits in the read window, far more
/// than can be counted again every few minutes.
public actor GitLineService: RepositoryDiscovering {
    /// Repositories, and the logs searched for them, older than this are forgotten.
    public static let retention: TimeInterval = 120 * 86_400
    /// A root's last-seen time is rewritten at most this often while an agent keeps working in it.
    static let lastSeenResolution: TimeInterval = 3_600
    static let maximumPendingCandidates = 1_024
    static let maximumCachedCandidates = 4_096

    private static let logger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "git-lines")

    private let counter: any GitLineCounting
    private let store: any RepositoryRootStore
    private let now: @Sendable () -> Date
    private var enabled = false
    private var pending: [RepositoryCandidate: Date] = [:]
    private var drainTask: Task<Void, Never>?
    /// Resolved candidates for this process, so steady work spawns no git. A directory that was not in a repository
    /// is asked again after `unresolvedLifetime`, so one that becomes a repository later is found.
    private var resolved: [RepositoryCandidate: (root: String?, resolvedAt: Date)] = [:]
    static let unresolvedLifetime: TimeInterval = 600
    private var discoveriesInFlight = 0
    private var discoveryDrainWaiters: [CheckedContinuation<Void, Never>] = []
    private var recorded: [String: Date] = [:]
    private var readings: [String: Reading] = [:]
    /// How many commits one git process counts. What a batch found is kept, so a read that is cut short goes on
    /// where it stopped.
    static let countingBatchSize = 100
    private var availability: (checkedAt: Date, isAvailable: Bool)?
    /// How long an answer from `xcode-select` is trusted, so a missing toolchain is not probed on every scan.
    static let availabilityLifetime: TimeInterval = 300

    public init(
        counter: any GitLineCounting,
        store: any RepositoryRootStore,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.counter = counter
        self.store = store
        self.now = now
    }

    /// Turning it off returns once no background resolution or history discovery is running, so the caller can
    /// delete the roots without a late write bringing one back.
    public func setEnabled(_ enabled: Bool) async {
        self.enabled = enabled
        guard !enabled else { return }
        pending.removeAll()
        resolved.removeAll()
        recorded.removeAll()
        readings.removeAll()
        availability = nil
        let task = drainTask
        task?.cancel()
        await task?.value
        if discoveriesInFlight > 0 {
            await withCheckedContinuation { discoveryDrainWaiters.append($0) }
        }
    }

    public var isEnabled: Bool { enabled }

    /// Whether a discovery pass can make progress now: counting is on and git runs without prompting. A pass that
    /// cannot would only fail every file.
    public func canDiscoverRepositories() async -> Bool {
        guard enabled else { return false }
        return await isGitAvailable()
    }

    // MARK: - Discovery

    public func note(_ candidates: Set<RepositoryCandidate>, seenAt: Date) async {
        guard enabled, seenAt >= now().addingTimeInterval(-Self.retention) else { return }
        for candidate in candidates where pending.count < Self.maximumPendingCandidates
            || pending[candidate] != nil {
            if let root = cachedRoot(candidate) {
                // Known: only a last-seen time that moved on is worth a write.
                guard let root, (recorded[root] ?? .distantPast) < seenAt.addingTimeInterval(-Self.lastSeenResolution)
                else { continue }
            }
            pending[candidate] = max(pending[candidate] ?? .distantPast, seenAt)
        }
        guard !pending.isEmpty, drainTask == nil else { return }
        drainTask = Task { await self.drain() }
    }

    public func pendingDiscoveryEnd(for fingerprint: String) async throws -> Int64? {
        guard enabled else { return nil }
        return try await store.repositoryDiscoveryEnd(for: fingerprint)
    }

    public func completeDiscovery(
        for fingerprint: String,
        candidates: Set<RepositoryCandidate>,
        seenAt: Date
    ) async throws {
        guard enabled else { throw GitLineServiceError.disabled }
        discoveriesInFlight += 1
        defer {
            discoveriesInFlight -= 1
            if discoveriesInFlight == 0 {
                let waiters = discoveryDrainWaiters
                discoveryDrainWaiters.removeAll()
                waiters.forEach { $0.resume() }
            }
        }
        var roots: [String: Date] = [:]
        if !candidates.isEmpty, seenAt >= now().addingTimeInterval(-Self.retention) {
            guard await isGitAvailable() else { throw GitLineServiceError.gitUnavailable }
            for candidate in candidates.sorted(by: { $0.directory < $1.directory }) {
                try Task.checkCancellation()
                if let root = await resolve(candidate) { roots[root] = max(roots[root] ?? .distantPast, seenAt) }
            }
        }
        guard enabled else { throw GitLineServiceError.disabled }
        try await store.completeRepositoryDiscovery(for: fingerprint, roots: roots)
        remember(roots)
    }

    /// Returns once the working directories noted so far are resolved and recorded.
    public func waitForPendingResolution() async {
        while let task = drainTask { await task.value }
    }

    private func drain() async {
        defer { drainTask = nil }
        guard await isGitAvailable() else {
            // Kept (bounded) for the next note, in case the Command Line Tools are installed meanwhile.
            return
        }
        while enabled, !Task.isCancelled, !pending.isEmpty {
            let batch = pending
            pending.removeAll()
            var roots: [String: Date] = [:]
            for (candidate, seen) in batch.sorted(by: { $0.key.directory < $1.key.directory }) {
                guard enabled, !Task.isCancelled else { return }
                if let root = await resolve(candidate) { roots[root] = max(roots[root] ?? .distantPast, seen) }
            }
            guard enabled, !Task.isCancelled, !roots.isEmpty else { continue }
            do {
                try await store.recordRepositoryRoots(roots)
                remember(roots)
            } catch {
                Self.logger.error("Repository roots not recorded: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// `.some(nil)`: known not to be in a repository, until that answer expires.
    private func cachedRoot(_ candidate: RepositoryCandidate) -> String?? {
        guard let entry = resolved[candidate] else { return nil }
        if entry.root == nil, now().timeIntervalSince(entry.resolvedAt) >= Self.unresolvedLifetime {
            resolved[candidate] = nil
            return nil
        }
        return .some(entry.root)
    }

    private func resolve(_ candidate: RepositoryCandidate) async -> String? {
        if let cached = cachedRoot(candidate) { return cached }
        var root = await counter.repositoryRoot(containing: candidate.directory)
        if root == nil, candidate.project != candidate.directory {
            root = await counter.repositoryRoot(containing: candidate.project)
        }
        if resolved.count >= Self.maximumCachedCandidates { resolved.removeAll() }
        resolved[candidate] = (root, now())
        return root
    }

    private func isGitAvailable() async -> Bool {
        if let availability, now().timeIntervalSince(availability.checkedAt) < Self.availabilityLifetime {
            return availability.isAvailable
        }
        let isAvailable = await counter.isGitAvailable()
        availability = (now(), isAvailable)
        return isAvailable
    }

    private func remember(_ roots: [String: Date]) {
        for (root, seen) in roots { recorded[root] = max(recorded[root] ?? .distantPast, seen) }
    }

    // MARK: - Counting

    /// What is known about one repository's commits in the read window.
    private struct Reading {
        /// Newest first, as last listed.
        var hashes: [String] = []
        /// `.some(nil)`: counted, and only files that are left out changed. A `.gitattributes` edited later changes
        /// the count of an earlier commit only after a restart.
        var counted: [String: GitCommit?] = [:]

        var commits: [GitCommit] { hashes.compactMap { counted[$0] ?? nil } }
    }

    /// Reads the user's commits since `since` in every repository an agent worked in during the retention window.
    public func read(since: Date) async -> GitLineReadResult {
        guard enabled else { return .failed }
        let roots: [String]
        do {
            let cutoff = now().addingTimeInterval(-Self.retention)
            try await store.pruneRepositoryRoots(seenBefore: cutoff)
            roots = try await store.repositoryRoots(seenSince: cutoff)
        } catch {
            Self.logger.error("Repository roots unreadable: \(String(describing: type(of: error)), privacy: .public)")
            return .failed
        }
        readings = readings.filter { roots.contains($0.key) }
        guard !roots.isEmpty else { return .counted(GitLineSnapshot(readAt: now(), since: since, repositories: [:])) }
        guard await isGitAvailable() else { return .unavailable }

        var answered = false
        for root in roots {
            guard enabled, !Task.isCancelled else { return .failed }
            do {
                switch try await counter.authoredCommits(in: root, since: since) {
                case let .hashes(hashes):
                    try await count(hashes, in: root)
                    answered = true
                case .missing:
                    // Not a failure: agents work in folders that are deleted afterwards. The root stays until it
                    // ages out, because an unmounted volume can come back.
                    answered = true
                case .noIdentity:
                    readings[root] = nil
                    answered = true
                    Self.logger.notice("Skipped a repository without user.email: \(root, privacy: .private)")
                }
            } catch {
                // The last good commits stay; the next read tries again.
                Self.logger.error("""
                Git log failed (\(String(describing: error), privacy: .public)) in \(root, privacy: .private)
                """)
            }
        }
        // Every repository failed and none has a last good answer: that is not a day without commits.
        guard enabled, !Task.isCancelled, answered || !readings.isEmpty else { return .failed }
        return .counted(GitLineSnapshot(readAt: now(), since: since, repositories: readings.mapValues(\.commits)))
    }

    /// Counts the commits that are not counted yet, newest first, keeping each batch as it arrives.
    private func count(_ hashes: [String], in root: String) async throws {
        let listed = Set(hashes)
        var reading = Reading(
            hashes: hashes, counted: (readings[root]?.counted ?? [:]).filter { listed.contains($0.key) }
        )
        let new = hashes.filter { !reading.counted.keys.contains($0) }
        if new.isEmpty { readings[root] = reading }
        for start in stride(from: 0, to: new.count, by: Self.countingBatchSize) {
            let batch = Array(new[start..<min(start + Self.countingBatchSize, new.count)])
            let commits = try await counter.countLines(of: batch, in: root)
            guard enabled, !Task.isCancelled else { return }
            for hash in batch { reading.counted.updateValue(nil, forKey: hash) }
            for commit in commits { reading.counted.updateValue(commit, forKey: commit.hash) }
            readings[root] = reading
        }
    }
}
