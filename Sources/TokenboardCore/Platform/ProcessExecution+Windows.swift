#if os(Windows)
import CWindowsSupport
import Foundation

/// One run of a child process, in a job of its own.
final class ProcessExecution: @unchecked Sendable {
    /// How long output may still arrive after the child exited before a lingering grandchild is killed.
    private static let exitGrace: TimeInterval = 0.5
    private static let pollInterval: Int32 = 50

    private let request: ProcessRequest
    /// Guards the rest. `process` is set only while it is safe to use.
    private let lock = NSLock()
    private var process: OpaquePointer?
    private var stopReason: ProcessOutcome?

    init(request: ProcessRequest) {
        self.request = request
    }

    /// Blocks the calling dispatch thread until the child has exited and its output is drained or abandoned.
    func runToCompletion() -> ProcessOutcome {
        let started: Result<OpaquePointer, ProcessStartFailure> = lock.withLock {
            if let stopReason { return .failure(ProcessStartFailure(outcome: stopReason)) }
            guard let process = start() else { return .failure(ProcessStartFailure(outcome: .launchFailed)) }
            self.process = process
            return .success(process)
        }
        let process: OpaquePointer
        switch started {
        case let .success(running): process = running
        case let .failure(failure): return failure.outcome
        }
        defer {
            lock.withLock { self.process = nil }
            tokenboard_process_free(process)
        }

        let pipe = tokenboard_process_output(process)
        let deadline = Date().addingTimeInterval(request.timeout)
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var exitStatus: Int32?
        var exitedAt: Date?
        var reachedEnd = false

        while true {
            if Date() >= deadline { stop(.timedOut) }
            if !reachedEnd {
                let count = tokenboard_pipe_read(pipe, &buffer, buffer.count, Self.pollInterval)
                if count > 0 {
                    if output.count + count > request.maximumOutputBytes {
                        stop(.outputLimitExceeded)
                        output.removeAll(keepingCapacity: false)
                    } else if !isStopped {
                        output.append(contentsOf: buffer[0..<count])
                    }
                } else if count == 0 || errno != ETIMEDOUT {
                    reachedEnd = true
                }
            }
            if exitStatus == nil {
                var code: Int32 = 0
                if tokenboard_process_wait(process, reachedEnd ? UInt32(Self.pollInterval) : 0, &code) != 0 {
                    exitStatus = code
                    exitedAt = Date()
                }
            }
            // Freeing the process ends whatever outlived the child.
            if let exitedAt, reachedEnd || Date().timeIntervalSince(exitedAt) >= Self.exitGrace { break }
        }

        return lock.withLock {
            if let stopReason { return stopReason }
            let outcome = exitStatus.map { ProcessOutcome.exited(status: $0, output: output) } ?? .launchFailed
            stopReason = outcome
            return outcome
        }
    }

    private struct ProcessStartFailure: Error {
        let outcome: ProcessOutcome
    }

    private var isStopped: Bool {
        lock.withLock { stopReason != nil }
    }

    /// Records why the run ends early and ends the child with everything it started. Windows has no gentler way to
    /// ask a program without a window.
    func stop(_ reason: ProcessOutcome) {
        lock.withLock {
            guard stopReason == nil else { return }
            stopReason = reason
            if let process { tokenboard_process_kill(process) }
        }
    }

    private func start() -> OpaquePointer? {
        let path = request.executable.path
        guard LocalPath.isAbsolute(path), !([path] + request.arguments).contains(where: { $0.utf8.contains(0) }) else {
            return nil
        }
        let native = path.replacing("/", with: "\\")
        let line = ([native] + request.arguments).map(Self.quoted).joined(separator: " ")
        var commandLine: [UInt16] = Array(line.utf16) + [0]
        // Each variable ends with a zero, and so does the whole block. Windows wants the names in alphabetical order,
        // ignoring case.
        var environment: [UInt16] = []
        for (name, value) in request.environment.sorted(by: { $0.key.uppercased() < $1.key.uppercased() }) {
            environment += Array("\(name)=\(value)".utf16) + [0]
        }
        environment += environment.isEmpty ? [0, 0] : [0]
        return native.withCString(encodedAs: UTF16.self) {
            tokenboard_process_start($0, &commandLine, &environment)
        }
    }

    /// One argument the way the C runtime of the child takes the command line apart again. No shell is involved.
    static func quoted(_ argument: String) -> String {
        guard argument.isEmpty || argument.contains(where: { " \t\n\u{B}\"".contains($0) }) else { return argument }
        var result = "\""
        var backslashes = 0
        for character in argument.unicodeScalars {
            if character == "\\" {
                backslashes += 1
                continue
            }
            // Backslashes only escape when a quotation mark follows them.
            result += String(repeating: "\\", count: character == "\"" ? backslashes * 2 + 1 : backslashes)
            backslashes = 0
            result.unicodeScalars.append(character)
        }
        return result + String(repeating: "\\", count: backslashes * 2) + "\""
    }
}
#endif
