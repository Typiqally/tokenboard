import Dispatch
import Foundation

/// Reports when an entry of one directory is created, removed or renamed, or the directory itself is renamed.
/// Changes inside an existing file are not reported.
///
/// Unchecked because Dispatch does not declare its sources `Sendable` on Linux; they are safe to use from any thread.
final class DirectoryChangeMonitor: @unchecked Sendable {
    #if canImport(Darwin)
    private let source: any DispatchSourceFileSystemObject
    #else
    private let source: any DispatchSourceRead
    #endif

    /// Takes ownership of `descriptor`, an open directory, and closes it whether or not monitoring starts. Throws
    /// the `errno` of a failed start.
    init(descriptor: Int32, queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) throws(StartError) {
        #if canImport(Darwin)
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename],
            queue: queue
        )
        source.setCancelHandler { SystemCall.close(descriptor) }
        source.setEventHandler(handler: onChange)
        #else
        // Watching through the descriptor, not a path, keeps the watch on the directory that was checked.
        defer { SystemCall.close(descriptor) }
        let notifications = inotify_init1(Int32(IN_CLOEXEC | IN_NONBLOCK))
        guard notifications >= 0 else { throw StartError(code: errno) }
        let events = IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_MOVE_SELF
        guard inotify_add_watch(notifications, "/proc/self/fd/\(descriptor)", UInt32(events)) >= 0 else {
            let code = errno
            SystemCall.close(notifications)
            throw StartError(code: code)
        }
        source = DispatchSource.makeReadSource(fileDescriptor: notifications, queue: queue)
        source.setCancelHandler { SystemCall.close(notifications) }
        source.setEventHandler {
            // What changed does not matter, only that something did; empty the queue so the source quiets down.
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while read(notifications, &buffer, buffer.count) > 0 {}
            onChange()
        }
        #endif
    }

    struct StartError: Error, Equatable {
        let code: Int32
    }

    func start() { source.activate() }

    func cancel() { source.cancel() }
}
