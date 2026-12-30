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
/// The child inherits only its three standard descriptors. Output is drained while it runs, so a full pipe never
/// blocks it, and the drain is bounded by the timeout rather than by end of file: a grandchild that keeps the pipe
/// open cannot hold the run. `ProcessExecution` keeps the child and all it starts together, in a process group or a
/// Windows job, and ends them together.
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
