import Dispatch
import Foundation
#if os(Windows)
import CWindowsSupport
#endif

/// Reports when an entry of one directory is created, removed or renamed, or the directory itself is renamed.
/// Changes inside an existing file are not reported.
///
/// Unchecked because Dispatch does not declare its sources `Sendable` on Linux; they are safe to use from any thread.
final class DirectoryChangeMonitor: @unchecked Sendable {
    #if canImport(Darwin)
    private let source: any DispatchSourceFileSystemObject
    #elseif os(Windows)
    private let gate: Gate
    private let watcher: FolderWatcher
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
        #elseif os(Windows)
        defer { SystemCall.close(descriptor) }
        guard let path = SystemCall.currentPath(of: descriptor) else { throw StartError(code: errno) }
        let gate = Gate(queue: queue, onChange: onChange)
        let name = (path as NSString).lastPathComponent
        // Only the parent tells that the directory itself is renamed. A drive has none.
        let parent = (path as NSString).deletingLastPathComponent
        guard let watcher = FolderWatcher(handler: { gate.receive($0, directoryName: name) }) else {
            throw StartError(code: errno)
        }
        guard watcher.add(descriptor: descriptor) == Gate.directory else { throw StartError(code: errno) }
        if LocalPath.isAbsolute(parent), parent != path { _ = watcher.add(parent, subtree: false) }
        self.gate = gate
        self.watcher = watcher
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

    #if os(Windows)
    func start() { gate.open() }

    func cancel() { watcher.stop() }

    /// Holds changes back until `start`, then turns those that came together into one call.
    private final class Gate: @unchecked Sendable {
        /// The number of the first folder a watcher is given; any other is the parent.
        static let directory: Int32 = 1

        private let queue: DispatchQueue
        private let onChange: @Sendable () -> Void
        private let lock = NSLock()
        private var isOpen = false
        private var hasChanged = false

        init(queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
            self.queue = queue
            self.onChange = onChange
        }

        func open() {
            lock.withLock { isOpen = true }
            deliver()
        }

        func receive(_ change: FolderWatcher.Change, directoryName: String) {
            if change.kind == tokenboard_change_pause {
                deliver()
                return
            }
            lock.withLock {
                let isDirectory = change.folder == Self.directory
                let isRename = change.kind == tokenboard_change_vanished
                    && change.name.compare(directoryName, options: .caseInsensitive) == .orderedSame
                if isDirectory || isRename { hasChanged = true }
            }
        }

        private func deliver() {
            let isDue = lock.withLock { () -> Bool in
                guard isOpen, hasChanged else { return false }
                hasChanged = false
                return true
            }
            if isDue { queue.async(execute: onChange) }
        }
    }
    #else
    func start() { source.activate() }

    func cancel() { source.cancel() }
    #endif
}
