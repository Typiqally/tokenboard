import Foundation

/// One run of a fixed executable, without a shell. Standard input and error are `/dev/null`; only standard output
/// is read, up to `maximumOutputBytes`.
public struct ProcessRequest: Equatable, Sendable {
    public let executable: URL
    public let arguments: [String]
    /// The complete environment of the child; nothing is inherited.
    public let environment: [String: String]
    public let timeout: TimeInterval
    public let maximumOutputBytes: Int

    public init(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval,
        maximumOutputBytes: Int
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.timeout = timeout
        self.maximumOutputBytes = maximumOutputBytes
    }
}

public enum ProcessOutcome: Equatable, Sendable {
    case exited(status: Int32, output: Data)
    /// Killed after `timeout`; its partial output is discarded.
    case timedOut
    /// Killed once its output passed `maximumOutputBytes`; its partial output is discarded.
    case outputLimitExceeded
    /// Killed because the awaiting task was cancelled.
    case cancelled
    case launchFailed
}

public protocol ProcessRunning: Sendable {
    func run(_ request: ProcessRequest) async -> ProcessOutcome
}

/// Runs a child process on a dispatch thread, never on a Swift concurrency thread, so a slow child cannot starve
/// the cooperative pool.
///
/// The child starts in a process group of its own and inherits only its three standard descriptors. Output is
/// drained while it runs, so a full pipe never blocks it, and the drain is bounded by the timeout rather than by
/// end of file: a grandchild that keeps the pipe open cannot hold the run, and the whole group is killed.
public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    public func run(_ request: ProcessRequest) async -> ProcessOutcome {
        let execution = ProcessExecution(request: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ProcessOutcome, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: execution.runToCompletion())
                }
            }
        } onCancel: {
            execution.stop(.cancelled)
        }
    }
}

private final class ProcessExecution: @unchecked Sendable {
    /// SIGTERM first; SIGKILL to the group this long after.
    private static let killGrace: TimeInterval = 1
    /// How long output may still arrive after the child exited before a lingering grandchild is killed.
    private static let exitGrace: TimeInterval = 0.5
    private static let pollInterval: Int32 = 50

    private let request: ProcessRequest
    private let lock = NSLock()
    private var groupID: pid_t?
    private var stopReason: ProcessOutcome?
    private var stoppedAt: Date?

    init(request: ProcessRequest) {
        self.request = request
    }

    /// Blocks the calling dispatch thread until the child has exited and its output is drained or abandoned.
    func runToCompletion() -> ProcessOutcome {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else { return .launchFailed }
        let readEnd = descriptors[0]
        let writeEnd = descriptors[1]
        defer { close(readEnd) }

        lock.lock()
        if let stopReason {
            lock.unlock()
            close(writeEnd)
            return stopReason
        }
        let pid = spawn(writeEnd: writeEnd)
        close(writeEnd)
        guard let pid else {
            lock.unlock()
            return .launchFailed
        }
        groupID = pid
        lock.unlock()

        _ = fcntl(readEnd, F_SETFL, fcntl(readEnd, F_GETFL) | O_NONBLOCK)
        let deadline = Date().addingTimeInterval(request.timeout)
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var exitStatus: Int32?
        var exitedAt: Date?
        var reachedEnd = false

        while true {
            let now = Date()
            if now >= deadline { stop(.timedOut) }
            escalateIfDue(now: now, pid: pid)

            if !reachedEnd {
                var descriptor = pollfd(fd: readEnd, events: Int16(POLLIN), revents: 0)
                _ = poll(&descriptor, 1, Self.pollInterval)
                while true {
                    let count = buffer.withUnsafeMutableBytes { read(readEnd, $0.baseAddress, $0.count) }
                    if count > 0 {
                        if output.count + count > request.maximumOutputBytes {
                            stop(.outputLimitExceeded)
                            output.removeAll(keepingCapacity: false)
                        } else if !isStopped {
                            output.append(contentsOf: buffer[0..<count])
                        }
                        continue
                    }
                    if count == 0 { reachedEnd = true }
                    else if errno != EAGAIN && errno != EINTR { reachedEnd = true }
                    break
                }
            } else {
                // Output is complete; the child is about to exit, so check back soon rather than a poll later.
                usleep(1_000)
            }

            if exitStatus == nil, let status = Self.reap(pid, blocking: false) {
                exitStatus = status
                exitedAt = Date()
            }
            if let exitedAt, reachedEnd || Date().timeIntervalSince(exitedAt) >= Self.exitGrace {
                // Anything still in the group outlived its parent; it must not outlive the run.
                kill(-pid, SIGKILL)
                break
            }
        }

        lock.lock()
        defer { lock.unlock() }
        groupID = nil
        if let stopReason { return stopReason }
        guard let exitStatus else { return .launchFailed }
        // A normal exit carries its code in bits 8–15; anything else was a signal.
        guard exitStatus & 0x7F == 0 else { return .exited(status: -1, output: output) }
        stopReason = .exited(status: (exitStatus >> 8) & 0xFF, output: output)
        return stopReason ?? .launchFailed
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopReason != nil
    }

    /// Records why the run ends early and asks the child's group to terminate.
    func stop(_ reason: ProcessOutcome) {
        lock.lock()
        guard stopReason == nil else {
            lock.unlock()
            return
        }
        stopReason = reason
        stoppedAt = Date()
        let group = groupID
        lock.unlock()
        if let group { kill(-group, SIGTERM) }
    }

    private func escalateIfDue(now: Date, pid: pid_t) {
        lock.lock()
        let stoppedAt = self.stoppedAt
        lock.unlock()
        guard let stoppedAt, now.timeIntervalSince(stoppedAt) >= Self.killGrace else { return }
        kill(-pid, SIGKILL)
    }

    /// Starts the child in a new process group with stdin and stderr on `/dev/null` and stdout on the pipe; every
    /// other descriptor of this process is closed in the child.
    private func spawn(writeEnd: Int32) -> pid_t? {
        var actions = SpawnSupport.makeFileActions()
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes = SpawnSupport.makeAttributes()
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }

        guard posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, writeEnd, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              SpawnSupport.addCloseOtherDescriptors(&actions) == 0 else {
            return nil
        }
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        let flags = Int32(POSIX_SPAWN_SETPGROUP) | Int32(POSIX_SPAWN_SETSIGDEF) | Int32(POSIX_SPAWN_SETSIGMASK)
            | SpawnSupport.closeOtherDescriptorsFlag
        guard posix_spawnattr_setflags(&attributes, Int16(flags)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaultSignals) == 0,
              posix_spawnattr_setsigmask(&attributes, &noSignals) == 0 else { return nil }

        let path = request.executable.path
        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + request.arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = request.environment
            .sorted { $0.key < $1.key }
            .map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = path.withCString { posix_spawn(&pid, $0, &actions, &attributes, argv, envp) }
        return result == 0 ? pid : nil
    }

    /// The raw wait status once `pid` has exited, or `nil` while it runs.
    private static func reap(_ pid: pid_t, blocking: Bool) -> Int32? {
        var status: Int32 = 0
        while true {
            let result = waitpid(pid, &status, blocking ? 0 : WNOHANG)
            if result == pid { return status }
            if result == -1 && errno == EINTR { continue }
            // 0: still running. -1 (ECHILD): already reaped; report a signal death rather than spin.
            let finished: Int32? = result == 0 ? nil : 0x7F & SIGKILL
            return finished
        }
    }
}
