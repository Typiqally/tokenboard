import Foundation

/// One non-merge commit the user authored, as `git log --numstat` reports it after the noise filters.
public struct GitCommit: Equatable, Sendable {
    public let hash: String
    /// The author date, in seconds since 1970; days are cut from it in the viewing zone.
    public let authorTime: Int64
    public let linesAdded: Int64
    public let linesRemoved: Int64
    /// The author time and per-file counts, hashed. A rebased or cherry-picked copy of a commit keeps both, so
    /// two hashes with one signature are one change.
    public let changeSignature: String

    public init(hash: String, authorTime: Int64, linesAdded: Int64, linesRemoved: Int64, changeSignature: String) {
        self.hash = hash
        self.authorTime = authorTime
        self.linesAdded = linesAdded
        self.linesRemoved = linesRemoved
        self.changeSignature = changeSignature
    }
}

/// Which commits of a repository are the user's.
public enum GitAuthoredCommits: Equatable, Sendable {
    /// Newest first.
    case hashes([String])
    /// The repository has no effective `user.email`, so whose commits count is unknown.
    case noIdentity
    /// The repository's folder is gone: deleted, moved, or on a volume that is not mounted.
    case missing
}

public enum GitReadError: Error, Equatable, Sendable {
    case failed
    case timedOut
    case outputLimitExceeded
    case cancelled
}

/// Reads the user's commits from local repositories. Behind a protocol so everything above it is tested without
/// running git.
public protocol GitLineCounting: Sendable {
    /// Whether git can run without macOS offering to install the Command Line Tools. Never prompts.
    func isGitAvailable() async -> Bool
    /// The repository that contains `directory`, or `nil` when it is gone or not in a repository. All worktrees of
    /// one repository resolve to the same root, so their shared commits are read once.
    func repositoryRoot(containing directory: String) async -> String?
    /// The user's non-merge commits on every ref since `since` (committer date; the caller filters by author date).
    /// Reads no file content, so it stays quick where counting every commit would take minutes.
    func authoredCommits(in root: String, since: Date) async throws -> GitAuthoredCommits
    /// The lines of these commits. One that changed only files the noise filters leave out is not in the result.
    func countLines(of hashes: [String], in root: String) async throws -> [GitCommit]
}

/// `GitLineCounting` with `/usr/bin/git`, run without a shell, a pager, prompts or optional locks.
///
/// Repositories are treated as untrusted: an agent may have cloned anything. External diff drivers, text
/// conversion, signature verification and the fsmonitor hook are switched off, so reading a log runs no
/// command the repository's configuration names.
public struct GitLineCounter: GitLineCounting {
    public static let gitExecutable = URL(fileURLWithPath: "/usr/bin/git")
    public static let xcodeSelectExecutable = URL(fileURLWithPath: "/usr/bin/xcode-select")
    public static let defaultTimeout: TimeInterval = 10
    /// For one batch of commits to count. A batch takes a second or two; a single commit that adds a whole source
    /// tree can take many times that, and must not keep the commits before it from ever being counted.
    public static let countingTimeout: TimeInterval = 60
    public static let maximumLogBytes = 32 * 1024 * 1024
    static let maximumSmallOutputBytes = 64 * 1024
    static let maximumPathBytes = 4096

    /// Dependency lockfiles, matched at any depth. Their churn is generated, not written.
    public static let lockfileNames = [
        "Package.resolved", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml",
        "bun.lockb", "bun.lock", "deno.lock", "Cargo.lock", "Gemfile.lock", "poetry.lock", "Pipfile.lock",
        "uv.lock", "pdm.lock", "composer.lock", "go.sum", "Podfile.lock", "Cartfile.resolved", "mix.lock",
        "pubspec.lock", "flake.lock", "packages.lock.json", "gradle.lockfile", "conan.lock",
    ]

    /// The pathspecs after `--`: everything, minus lockfiles and files `.gitattributes` marks as generated or
    /// vendored (set, or set to `true`, as GitHub Linguist reads them).
    public static let pathspecs: [String] = ["."]
        + lockfileNames.map { ":(exclude,glob)**/\($0)" }
        + ["linguist-generated", "linguist-vendored"].flatMap {
            [":(exclude,attr:\($0))", ":(exclude,attr:\($0)=true)"]
        }

    private let runner: any ProcessRunning
    private let environment: [String: String]
    private let timeout: TimeInterval
    private let maximumLogBytes: Int

    /// - Parameter extraEnvironment: added to the minimal child environment; tests use it to isolate git from the
    ///   machine's global configuration.
    public init(
        runner: any ProcessRunning = SystemProcessRunner(),
        extraEnvironment: [String: String] = [:],
        home: String = NSHomeDirectory(),
        timeout: TimeInterval = GitLineCounter.defaultTimeout,
        maximumLogBytes: Int = GitLineCounter.maximumLogBytes
    ) {
        self.runner = runner
        environment = [
            "HOME": home,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LC_ALL": "C",
            "GIT_OPTIONAL_LOCKS": "0",
            "GIT_TERMINAL_PROMPT": "0",
            // A partial clone would otherwise fetch missing blobs from its remote to count lines.
            "GIT_NO_LAZY_FETCH": "1",
            // Allows no transport at all, whatever a repository's configuration says, so even a git that ignores
            // GIT_NO_LAZY_FETCH cannot fetch or start a transport command such as `uploadpack` or `ext::`.
            "GIT_ALLOW_PROTOCOL": "none",
            "GIT_PAGER": "cat",
            "PAGER": "cat",
        ].merging(extraEnvironment) { _, extra in extra }
        self.timeout = timeout
        self.maximumLogBytes = maximumLogBytes
    }

    /// On macOS `/usr/bin/git` is a shim that asks to install the Command Line Tools when no developer directory is
    /// selected. `xcode-select -p` answers the same question without prompting.
    public func isGitAvailable() async -> Bool {
        guard GitInstallation.mayPromptToInstall else {
            return FileManager.default.isExecutableFile(atPath: Self.gitExecutable.path)
        }
        let outcome = await runner.run(ProcessRequest(
            executable: Self.xcodeSelectExecutable,
            arguments: ["-p"],
            environment: environment,
            timeout: timeout,
            maximumOutputBytes: Self.maximumSmallOutputBytes
        ))
        guard case let .exited(0, output) = outcome,
              let path = Self.singleLine(output), path.hasPrefix("/") else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    public func repositoryRoot(containing directory: String) async -> String? {
        guard Self.isSafeAbsolutePath(directory) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        let outcome = await git(
            ["-C", directory, "rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"],
            maximumOutputBytes: Self.maximumSmallOutputBytes
        )
        guard case let .exited(0, output) = outcome else { return nil }
        // Exactly two lines: a path with a line break in it must not be cut into a different directory.
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count == 3, lines[2].isEmpty, lines[1].hasPrefix("/") else { return nil }
        let topLevel = String(lines[0])
        guard Self.isSafeAbsolutePath(topLevel), let realDirectory = Self.realPath(directory),
              realDirectory == topLevel || realDirectory.hasPrefix(topLevel == "/" ? "/" : topLevel + "/") else {
            return nil
        }
        let commonDirectory = URL(fileURLWithPath: String(lines[1])).standardizedFileURL
        // A linked worktree shares `<main>/.git`; its main checkout is the one root for all of them.
        var root = topLevel
        if commonDirectory.lastPathComponent == ".git" {
            let main = commonDirectory.deletingLastPathComponent().path
            if FileManager.default.fileExists(atPath: main, isDirectory: &isDirectory), isDirectory.boolValue {
                root = main
            }
        }
        return Self.isSafeAbsolutePath(root) ? root : nil
    }

    public func authoredCommits(in root: String, since: Date) async throws -> GitAuthoredCommits {
        guard Self.isSafeAbsolutePath(root) else { throw GitReadError.failed }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .missing
        }
        let identity = await git(
            ["-C", root, "config", "--get", "user.email"],
            maximumOutputBytes: Self.maximumSmallOutputBytes
        )
        let email: String
        switch identity {
        case let .exited(0, output):
            guard let configured = Self.singleLine(output), Self.isPlausibleEmail(configured) else {
                return .noIdentity
            }
            email = configured
        case .exited(1, _):
            return .noIdentity
        default:
            throw Self.error(for: identity)
        }

        let outcome = await git(
            Self.listArguments(root: root, email: email, since: since),
            maximumOutputBytes: maximumLogBytes
        )
        guard case let .exited(0, output) = outcome else { throw Self.error(for: outcome) }
        return .hashes(GitLogParser.hashes(in: output, authoredBy: email))
    }

    public func countLines(of hashes: [String], in root: String) async throws -> [GitCommit] {
        guard Self.isSafeAbsolutePath(root), hashes.allSatisfy(GitLogParser.isHash) else { throw GitReadError.failed }
        // Without a commit named, git would log HEAD.
        guard !hashes.isEmpty else { return [] }
        let outcome = await git(
            Self.countArguments(root: root, hashes: hashes),
            timeout: Self.countingTimeout,
            maximumOutputBytes: maximumLogBytes
        )
        guard case let .exited(0, output) = outcome else { throw Self.error(for: outcome) }
        return GitLogParser.commits(in: output)
    }

    /// The command that lists the user's commits. `--author` with `-F -i` is a fast prefilter on `Name <email>`; the
    /// parser keeps only commits whose author email equals the identity, ignoring case.
    static func listArguments(root: String, email: String, since: Date) -> [String] {
        ["-C", root] + isolatedLog + [
            "--exclude=refs/stash", "--exclude=refs/notes/*", "--exclude=refs/original/*", "--all",
            "--no-merges",
            "--format=\(GitLogParser.listFormat)",
            "-F", "-i", "--author=\(email)",
            "--since=@\(Int64(since.timeIntervalSince1970.rounded(.down)))",
            "--",
        ]
    }

    /// The command that counts the lines of the named commits and of nothing they descend from.
    static func countArguments(root: String, hashes: [String]) -> [String] {
        ["-C", root] + isolatedLog + [
            "--no-walk=unsorted", "-M", "--numstat", "--format=\(GitLogParser.countFormat)",
        ] + hashes + ["--"] + pathspecs
    }

    /// `git log`, whatever the repository's configuration says about it.
    private static let isolatedLog = [
        "-c", "core.fsmonitor=false",
        "-c", "log.showRoot=true",
        "-c", "log.showSignature=false",
        "log", "--no-mailmap", "--no-color", "--no-ext-diff", "--no-textconv",
    ]

    /// Options every invocation starts with: never act on a bare repository found by walking up from a directory
    /// (a cloned project can carry one, configuration included), and allow no transport.
    static let protectedOptions = ["-c", "safe.bareRepository=explicit", "-c", "protocol.allow=never"]

    private func git(
        _ arguments: [String],
        timeout: TimeInterval? = nil,
        maximumOutputBytes: Int
    ) async -> ProcessOutcome {
        await runner.run(ProcessRequest(
            executable: Self.gitExecutable,
            arguments: Self.protectedOptions + arguments,
            environment: environment,
            timeout: timeout ?? self.timeout,
            maximumOutputBytes: maximumOutputBytes
        ))
    }

    private static func error(for outcome: ProcessOutcome) -> GitReadError {
        switch outcome {
        case .timedOut: .timedOut
        case .outputLimitExceeded: .outputLimitExceeded
        case .cancelled: .cancelled
        case .exited, .launchFailed: .failed
        }
    }

    private static func singleLine(_ output: Data) -> String? {
        let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\n") else { return nil }
        return text
    }

    /// The directory with every symbolic link resolved, as git reports its top level.
    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Absolute, bounded, and free of control characters, so it is one argument and one line.
    static func isSafeAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= maximumPathBytes
            && !path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func isPlausibleEmail(_ email: String) -> Bool {
        email.utf8.count <= 320 && !email.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

/// Parses the output of the two log commands. Pure.
enum GitLogParser {
    static let recordSeparator: UInt8 = 0x1E
    static let fieldSeparator: Character = "\u{1F}"
    /// One commit per line: hash and author email.
    static let listFormat = "%H%x1f%ae"
    /// A commit header before its `--numstat` lines: record separator, then hash and author time.
    static let countFormat = "%x1e%H%x1f%at"

    static func isHash(_ text: some StringProtocol) -> Bool {
        text.utf8.count >= 40 && text.utf8.count <= 64 && text.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    static func hashes(in output: Data, authoredBy email: String) -> [String] {
        let identity = email.lowercased()
        return String(decoding: output, as: UTF8.self).split(separator: "\n").compactMap { line in
            let fields = line.split(separator: fieldSeparator, omittingEmptySubsequences: false)
            guard fields.count == 2, isHash(fields[0]), fields[1].lowercased() == identity else { return nil }
            return String(fields[0])
        }
    }

    static func commits(in output: Data) -> [GitCommit] {
        var commits: [GitCommit] = []
        for record in output.split(separator: recordSeparator) {
            let lines = String(decoding: record, as: UTF8.self).split(separator: "\n")
            guard let header = lines.first else { continue }
            let fields = header.split(separator: fieldSeparator, omittingEmptySubsequences: false)
            guard fields.count == 2, isHash(fields[0]), let authorTime = Int64(fields[1]) else { continue }
            var added: Int64 = 0
            var removed: Int64 = 0
            var files: [String] = []
            for line in lines.dropFirst() {
                let columns = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                // Binary files report `-` for both counts and are skipped.
                guard columns.count == 3, let fileAdded = Int64(columns[0]), let fileRemoved = Int64(columns[1]),
                      fileAdded >= 0, fileRemoved >= 0 else { continue }
                let (sumAdded, addOverflow) = added.addingReportingOverflow(fileAdded)
                let (sumRemoved, removeOverflow) = removed.addingReportingOverflow(fileRemoved)
                guard !addOverflow, !removeOverflow else { continue }
                added = sumAdded
                removed = sumRemoved
                files.append(String(line))
            }
            let signatureInput = "\(authorTime)\n" + files.sorted().joined(separator: "\n")
            let signature = ContentDigest.hex(of: Data(signatureInput.utf8))
            commits.append(GitCommit(
                hash: String(fields[0]),
                authorTime: authorTime,
                linesAdded: added,
                linesRemoved: removed,
                changeSignature: signature
            ))
        }
        return commits
    }
}
