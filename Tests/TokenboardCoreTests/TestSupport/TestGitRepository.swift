import Foundation
@testable import TokenboardCore

/// A throwaway git repository with synthetic content, isolated from the machine's git configuration.
struct TestGitRepository {
    static let isolatedEnvironment = [
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_CONFIG_NOSYSTEM": "1",
    ]

    let root: URL
    var path: String { root.path }

    /// Creates `<parent>/<name>` with `user.email` set locally (unless `email` is nil).
    init(in parent: URL, name: String = "repo", email: String? = "dev@example.test") throws {
        root = parent.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try git("config", "user.name", "Synthetic Developer")
        if let email { try git("config", "user.email", email) }
        try git("config", "commit.gpgsign", "false")
    }

    /// Waits longer than the app does: git can take more than its ten seconds on a busy machine that runs many tests.
    static func counter(timeout: TimeInterval = 60) -> GitLineCounter {
        GitLineCounter(extraEnvironment: isolatedEnvironment, timeout: timeout)
    }

    func write(_ relativePath: String, _ content: String) throws {
        let url = root.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    func write(_ relativePath: String, data: Data) throws {
        let url = root.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// Commits everything with fixed dates (seconds since 1970) and the given author email.
    func commit(
        _ message: String,
        at authorTime: Int64,
        committedAt committerTime: Int64? = nil,
        email: String = "dev@example.test"
    ) throws {
        try git("add", "-A")
        try git(
            "-c", "user.email=\(email)", "commit", "-q", "--allow-empty", "-m", message,
            environment: [
                "GIT_AUTHOR_DATE": "@\(authorTime) +0000",
                "GIT_COMMITTER_DATE": "@\(committerTime ?? authorTime) +0000",
                "GIT_AUTHOR_EMAIL": email,
                "GIT_COMMITTER_EMAIL": email,
            ]
        )
    }

    @discardableResult
    func git(_ arguments: String..., environment: [String: String] = [:], input: Data? = nil) throws -> String {
        try Self.run(arguments, in: root, environment: environment, input: input)
    }

    @discardableResult
    static func run(
        _ arguments: [String],
        in directory: URL,
        environment: [String: String] = [:],
        input: Data? = nil
    ) throws -> String {
        let process = Process()
        process.executableURL = GitLineCounter.gitExecutable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var merged = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        merged.merge(isolatedEnvironment) { $1 }
        merged.merge(environment) { $1 }
        process.environment = merged
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let inputPipe = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : inputPipe
        try process.run()
        if let input {
            try inputPipe.fileHandleForWriting.write(contentsOf: input)
            try inputPipe.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TestGitError.failed(arguments.joined(separator: " "), process.terminationStatus)
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum TestGitError: Error {
    case failed(String, Int32)
}

/// `count` numbered lines, each ending in a newline.
func numberedLines(_ count: Int, prefix: String = "line") -> String {
    (0..<count).map { "\(prefix) \($0)\n" }.joined()
}
