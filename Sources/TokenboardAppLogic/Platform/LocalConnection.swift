import Foundation
#if os(Windows)
import CWindowsSupport
import WinSDK
#endif

/// A two-way connection to a program of the same user on this computer: a Unix domain socket, or a named pipe on
/// Windows. One thread may read while another writes and a third shuts it down.
final class LocalConnection: @unchecked Sendable {
    enum Attempt {
        case connected(LocalConnection)
        /// Nothing the user runs listens at the address.
        case unavailable
        case failed
    }

    enum Received {
        /// How much was read; at least one byte.
        case bytes(Int)
        case nothingInTime
        case ended
    }

    #if os(Windows)
    private let pipe: OpaquePointer

    init(pipe: OpaquePointer) { self.pipe = pipe }

    /// Whoever still uses the connection holds a reference, so nothing is waiting on the pipe by now.
    deinit { tokenboard_pipe_free(pipe) }

    static func connect(to address: String) -> Attempt {
        let name = address.replacing("/", with: "\\")
        guard let pipe = name.withCString(encodedAs: UTF16.self, { tokenboard_pipe_connect($0) }) else {
            // EACCES: another user's program.
            return errno == ENOENT || errno == EACCES ? .unavailable : .failed
        }
        return .connected(LocalConnection(pipe: pipe))
    }

    /// Returns how much was written; 0 or less when the connection is gone.
    func send(_ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        tokenboard_pipe_write(pipe, bytes, count)
    }

    /// Waits forever without a timeout.
    func receive(_ buffer: UnsafeMutableRawPointer, _ count: Int, timeoutMilliseconds: Int32?) -> Received {
        let received = tokenboard_pipe_read(pipe, buffer, count, timeoutMilliseconds ?? -1)
        if received > 0 { return .bytes(received) }
        return received < 0 && errno == ETIMEDOUT ? .nothingInTime : .ended
    }

    /// Ends both directions, which wakes a waiting `receive`.
    func shutDown() {
        tokenboard_pipe_shut_down(pipe)
    }
    #else
    private let descriptor: Int32

    /// Takes ownership of a connected socket.
    init(descriptor: Int32) { self.descriptor = descriptor }

    /// Whoever still uses the connection holds a reference, so the number is not reused under a waiting thread.
    deinit { LocalSocket.close(descriptor) }

    static func connect(to address: String) -> Attempt {
        var metadata = stat()
        guard lstat(address, &metadata) == 0,
              metadata.st_mode & S_IFMT == S_IFSOCK,
              metadata.st_uid == geteuid() else { return .unavailable }
        let descriptor = LocalSocket.open()
        guard descriptor >= 0 else { return .failed }
        let connection = LocalConnection(descriptor: descriptor)
        guard LocalSocket.connect(descriptor, to: address),
              LocalSocket.peerUserID(descriptor) == geteuid() else { return .failed }
        return .connected(connection)
    }

    /// Returns how much was written; 0 or less when the connection is gone.
    func send(_ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        while true {
            let sent = LocalSocket.send(descriptor, bytes, count)
            if sent >= 0 || errno != EINTR { return sent }
        }
    }

    /// Waits forever without a timeout.
    func receive(_ buffer: UnsafeMutableRawPointer, _ count: Int, timeoutMilliseconds: Int32?) -> Received {
        if let timeoutMilliseconds,
           !LocalSocket.waitUntilReadable(descriptor, timeoutMilliseconds: timeoutMilliseconds) {
            return .nothingInTime
        }
        while true {
            let received = LocalSocket.receive(descriptor, buffer, count)
            if received > 0 { return .bytes(received) }
            if received == 0 || errno != EINTR { return .ended }
        }
    }

    /// Ends both directions, which wakes a waiting `receive`.
    func shutDown() {
        LocalSocket.shutDown(descriptor)
    }
    #endif
}
