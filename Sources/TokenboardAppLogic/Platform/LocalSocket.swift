import Foundation
#if os(Linux)
import CLinuxSupport
#endif

/// Unix domain socket calls whose names, flags or credentials check differ between macOS and Linux.
/// Like the calls they wrap, they return a negative value and leave the reason in `errno`.
enum LocalSocket {
    /// A stream socket whose writes fail with `EPIPE` instead of raising `SIGPIPE` once the other end is gone.
    static func open() -> Int32 {
        #if canImport(Darwin)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return descriptor }
        var noSignal: Int32 = 1
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        return descriptor
        #else
        // Linux has no such socket option; `send` passes the flag with every write.
        return socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #endif
    }

    static func connect(_ descriptor: Int32, to path: String) -> Bool {
        withAddress(path) { systemConnect(descriptor, $0, $1) == 0 } ?? false
    }

    /// The user at the other end of a connected socket; `nil` when the system cannot tell.
    static func peerUserID(_ descriptor: Int32) -> uid_t? {
        var userID: uid_t = 0
        #if canImport(Darwin)
        var groupID: gid_t = 0
        return getpeereid(descriptor, &userID, &groupID) == 0 ? userID : nil
        #else
        return tokenboard_peer_user_id(descriptor, &userID) == 0 ? userID : nil
        #endif
    }

    static func send(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        systemSend(descriptor, bytes, count, 0)
        #else
        systemSend(descriptor, bytes, count, Int32(MSG_NOSIGNAL))
        #endif
    }

    static func receive(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        recv(descriptor, buffer, count, 0)
    }

    static func waitUntilReadable(_ descriptor: Int32, timeoutMilliseconds: Int32) -> Bool {
        var item = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return poll(&item, 1, timeoutMilliseconds) > 0 && item.revents & Int16(POLLIN) != 0
    }

    /// Ends both directions, which wakes a thread blocked in `receive`, then closes.
    static func shutdownAndClose(_ descriptor: Int32) {
        _ = shutdown(descriptor, Int32(SHUT_RDWR))
        close(descriptor)
    }

    static func close(_ descriptor: Int32) {
        systemClose(descriptor)
    }

    /// Calls `body` with the address of `path`; `nil` when the path is too long for one.
    static func withAddress<Result>(
        _ path: String,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result
    ) -> Result? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString.map { UInt8(bitPattern: $0) }
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let size = MemoryLayout<sockaddr_un>.size
        #if canImport(Darwin)
        address.sun_len = UInt8(size)
        #endif
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(size)) }
        }
    }
}

// At file scope the plain names mean the C functions on every platform.
private func systemConnect(_ descriptor: Int32, _ address: UnsafePointer<sockaddr>, _ size: socklen_t) -> Int32 {
    connect(descriptor, address, size)
}
private func systemSend(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int, _ flags: Int32) -> Int {
    send(descriptor, bytes, count, flags)
}
private func systemClose(_ descriptor: Int32) { _ = close(descriptor) }
