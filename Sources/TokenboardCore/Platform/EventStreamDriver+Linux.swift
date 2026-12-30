#if os(Linux)
import Dispatch
import Foundation

typealias NativeEventStream = InotifyStream

/// One inotify instance over whole directory trees.
///
/// inotify watches single directories, so the stream holds one watch per directory and follows directories as they
/// appear, move and vanish. A directory it cannot watch (`fs.inotify.max_user_watches` is spent) is logged and left
/// to the watcher's periodic metadata reconciliation.
///
/// The watch table is built before the stream starts and then belongs to its queue; `lock` guards only what `start`
/// and `stop` change from other threads.
final class InotifyStream: EventStream, @unchecked Sendable {
    private static let logger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "source-events")
    private static let treeEvents = UInt32(
        IN_MODIFY | IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO | IN_DELETE_SELF | IN_MOVE_SELF
            | IN_ONLYDIR | IN_EXCL_UNLINK
    )
    private static let parentEvents = UInt32(IN_CREATE | IN_MOVED_TO | IN_ONLYDIR)
    private static let bufferSize = 64 * 1_024

    let roots: [String]
    let batcher: EventBatcher
    private let descriptor: Int32

    private let lock = NSLock()
    private var source: (any DispatchSourceRead)?
    private var isStopped = false

    private var directories: [Int32: String] = [:]
    private var hasLoggedMissingWatch = false

    init?(roots: [String], batcher: EventBatcher) {
        descriptor = inotify_init1(Int32(IN_CLOEXEC | IN_NONBLOCK))
        guard descriptor >= 0 else {
            Self.logger.error("inotify is unavailable: error \(errno, privacy: .public)")
            return nil
        }
        self.roots = roots
        self.batcher = batcher
        watchEverything()
    }

    deinit {
        if let source { source.cancel() } else { SystemCall.close(descriptor) }
    }

    func start(reportingChanged changedRoots: [String]) -> Bool {
        lock.withLock {
            guard let queue = batcher.queue, source == nil, !isStopped else { return false }
            let descriptor = descriptor
            let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setEventHandler { [weak self] in self?.readEvents() }
            source.setCancelHandler { SystemCall.close(descriptor) }
            self.source = source
            source.activate()
            changedRoots.forEach { batcher.report($0, flags: kFSEventStreamEventFlagRootChanged) }
            batcher.start()
            return true
        }
    }

    func stop() {
        lock.withLock {
            isStopped = true
            batcher.stop()
            source?.cancel()
        }
    }

    // MARK: - Reading

    private func readEvents() {
        guard !lock.withLock({ isStopped }) else { return }
        var buffer = [UInt8](repeating: 0, count: Self.bufferSize)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            buffer.withUnsafeBytes { bytes in
                var offset = 0
                while offset + MemoryLayout<inotify_event>.size <= count {
                    let event = bytes.loadUnaligned(fromByteOffset: offset, as: inotify_event.self)
                    offset += MemoryLayout<inotify_event>.size
                    // The name is padded with zeros to `len`.
                    let name = bytes[offset..<min(offset + Int(event.len), count)].prefix { $0 != 0 }
                    offset += Int(event.len)
                    process(watch: event.wd, mask: event.mask, name: String(decoding: name, as: UTF8.self))
                }
            }
        }
        batcher.deliverWhenDue()
    }

    private func process(watch: Int32, mask: UInt32, name: String) {
        func has(_ event: UInt32) -> Bool { mask & event != 0 }

        if has(UInt32(IN_Q_OVERFLOW)) {
            // Directories may have come and gone unseen.
            batcher.reportOverflow()
            watchEverything()
            return
        }
        guard let directory = directories[watch] else { return }
        if has(UInt32(IN_IGNORED)) {
            directories[watch] = nil
            return
        }
        if name.isEmpty {
            // A directory inside a tree is reported by its parent; only a root has to speak for itself.
            guard has(UInt32(IN_DELETE_SELF) | UInt32(IN_MOVE_SELF)), roots.contains(directory) else { return }
            stopWatchingTree(at: directory)
            batcher.report(directory, flags: kFSEventStreamEventFlagRootChanged)
            return
        }

        let path = directory == "/" ? "/" + name : directory + "/" + name
        let appeared = has(UInt32(IN_CREATE) | UInt32(IN_MOVED_TO))
        if roots.contains(path) {
            guard appeared else { return }
            watchTree(at: path)
            batcher.report(path, flags: kFSEventStreamEventFlagRootChanged)
            return
        }
        guard isInsideRoot(path) else { return }
        batcher.report(path)
        guard has(UInt32(IN_ISDIR)) else { return }
        if appeared {
            // Files written before the new directory was watched raised no event of their own.
            for file in watchTree(at: path) { batcher.report(file) }
        } else if has(UInt32(IN_MOVED_FROM)) {
            stopWatchingTree(at: path)
        }
    }

    private func isInsideRoot(_ path: String) -> Bool {
        roots.contains { path.hasPrefix($0 == "/" ? "/" : $0 + "/") }
    }

    // MARK: - Watching

    /// Watches every root's tree, and every root's parent so that a root that returns is noticed, and drops watches
    /// on directories that are no longer part of them.
    private func watchEverything() {
        let previous = directories
        directories.removeAll()
        // One watch exists per directory. A parent inside another root is then given that tree's fuller watch.
        for root in roots where root != "/" {
            watch(URL(fileURLWithPath: root).deletingLastPathComponent().path, for: Self.parentEvents)
        }
        for root in roots { watchTree(at: root) }
        for watch in previous.keys where directories[watch] == nil {
            inotify_rm_watch(descriptor, watch)
        }
    }

    /// Watches `path` and every directory below it, never following a link, and returns files found on the way: as
    /// many as one batch can hold and one more, which makes the batch overflow.
    @discardableResult
    private func watchTree(at path: String) -> [String] {
        var files: [String] = []
        var unvisited = [path]
        while let directory = unvisited.popLast() {
            // Watched first and listed second, so an entry made in between is seen at least once.
            let isRoot = roots.contains(directory)
            guard watch(directory, for: Self.treeEvents | (isRoot ? 0 : UInt32(IN_DONT_FOLLOW))),
                  let stream = opendir(directory) else { continue }
            defer { closedir(stream) }
            while let entry = readdir(stream) {
                let name = DirectoryEntry.name(of: entry)
                guard name != ".", name != ".." else { continue }
                let child = directory == "/" ? "/" + name : directory + "/" + name
                switch Int(entry.pointee.d_type) {
                case Int(DT_DIR):
                    unvisited.append(child)
                case Int(DT_UNKNOWN):
                    var information = stat()
                    guard lstat(child, &information) == 0 else { continue }
                    if information.st_mode & S_IFMT == S_IFDIR { unvisited.append(child) } else { fallthrough }
                default:
                    if files.count <= batcher.maximumEvents { files.append(child) }
                }
            }
        }
        return files
    }

    /// Returns whether the directory is there; one that is there but cannot be watched is still worth descending.
    @discardableResult
    private func watch(_ directory: String, for events: UInt32) -> Bool {
        let watch = inotify_add_watch(descriptor, directory, events)
        if watch >= 0 {
            directories[watch] = directory
            return true
        }
        let error = errno
        guard error == ENOSPC || error == ENOMEM else { return false }
        if !hasLoggedMissingWatch {
            hasLoggedMissingWatch = true
            Self.logger.warning("""
            Out of inotify watches after \(self.directories.count, privacy: .public) folders; changes in the rest \
            are found by periodic checks. Raise fs.inotify.max_user_watches to follow them live.
            """)
        }
        return true
    }

    private func stopWatchingTree(at path: String) {
        for (watch, directory) in directories where directory == path || directory.hasPrefix(path + "/") {
            inotify_rm_watch(descriptor, watch)
            directories[watch] = nil
        }
    }
}
#endif
