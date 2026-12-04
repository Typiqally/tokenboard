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
/// the cooperative pool. Output is drained while the child runs, so a full pipe never deadlocks it.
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
    private static let killGrace: TimeInterval = 1

    private let request: ProcessRequest
    private let lock = NSLock()
    private var process: Process?
    private var stopReason: ProcessOutcome?

    init(request: ProcessRequest) {
        self.request = request
    }

    /// Blocks the calling dispatch thread until the child has exited.
    func runToCompletion() -> ProcessOutcome {
        let process = Process()
        process.executableURL = request.executable
        process.arguments = request.arguments
        process.environment = request.environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe

        lock.lock()
        if let stopReason {
            lock.unlock()
            return stopReason
        }
        do {
            try process.run()
        } catch {
            lock.unlock()
            return .launchFailed
        }
        self.process = process
        lock.unlock()
        try? pipe.fileHandleForWriting.close()

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + request.timeout) { [weak self] in
            self?.stop(.timedOut)
        }

        var output = Data()
        let reader = pipe.fileHandleForReading
        while true {
            guard let chunk = try? reader.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
            if output.count + chunk.count > request.maximumOutputBytes {
                // Keep draining until the killed child closes the pipe, but keep nothing.
                stop(.outputLimitExceeded)
                output.removeAll(keepingCapacity: false)
                continue
            }
            if !isStopped { output.append(chunk) }
        }
        process.waitUntilExit()
        try? reader.close()

        lock.lock()
        defer { lock.unlock() }
        self.process = nil
        if let stopReason { return stopReason }
        stopReason = .exited(status: process.terminationStatus, output: output)
        return stopReason ?? .launchFailed
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopReason != nil
    }

    /// Records why the run ends early and terminates the child: SIGTERM first, SIGKILL after a short grace.
    func stop(_ reason: ProcessOutcome) {
        lock.lock()
        guard stopReason == nil else {
            lock.unlock()
            return
        }
        stopReason = reason
        let running = process
        lock.unlock()
        guard let running, running.isRunning else { return }
        running.terminate()
        let pid = running.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.killGrace) {
            if running.isRunning { kill(pid, SIGKILL) }
        }
    }
}
