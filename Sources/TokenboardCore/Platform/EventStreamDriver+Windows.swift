#if os(Windows)
import CWindowsSupport
import Dispatch
import Foundation

typealias NativeEventStream = DirectoryChangeStream

/// Owns a `tokenboard_watcher`: one thread that sleeps until a watched folder changes. Changes arrive on that
/// thread; one that is late for `stop` finds the handler gone.
final class FolderWatcher: @unchecked Sendable {
    struct Change {
        let folder: Int32
        let kind: tokenboard_change
        let isDirectory: Bool
        /// Relative to the folder, with `/` between components.
        let name: String
    }

    private final class Context {
        private let lock = NSLock()
        private var handler: ((Change) -> Void)?
        init(_ handler: @escaping (Change) -> Void) { self.handler = handler }
        func handle(_ change: Change) { lock.withLock { handler }?(change) }
        func clear() { lock.withLock { handler = nil } }
    }

    private let lock = NSLock()
    private var watcher: OpaquePointer?
    private let context: Context

    /// `nil`, with the reason in `errno`, when Windows cannot start it.
    init?(handler: @escaping @Sendable (Change) -> Void) {
        let context = Context(handler)
        self.context = context
        let retained = Unmanaged.passRetained(context)
        watcher = tokenboard_watcher_create({ info, folder, kind, isDirectory, name, length in
            let context = Unmanaged<Context>.fromOpaque(info!).takeUnretainedValue()
            context.handle(Change(
                folder: folder,
                kind: kind,
                isDirectory: isDirectory != 0,
                name: WindowsText.string(name, count: length).replacing("\\", with: "/")
            ))
        }, { Unmanaged<Context>.fromOpaque($0!).release() }, retained.toOpaque())
        if watcher == nil {
            let error = errno
            retained.release()
            errno = error
            return nil
        }
    }

    deinit { stop() }

    /// Returns a number for the folder, or a negative value with the reason in `errno`.
    func add(_ path: String, subtree: Bool) -> Int32 {
        lock.withLock {
            guard let watcher else { return -1 }
            return WindowsText.withNativePath(path) { tokenboard_watcher_add(watcher, $0, subtree ? 1 : 0) }
        }
    }

    func add(descriptor: Int32) -> Int32 {
        lock.withLock { watcher.map { tokenboard_watcher_add_descriptor($0, descriptor) } ?? -1 }
    }

    func remove(_ folder: Int32) {
        lock.withLock { if let watcher { tokenboard_watcher_remove(watcher, folder) } }
    }

    func stop() {
        context.clear()
        lock.withLock {
            if let watcher { tokenboard_watcher_stop(watcher) }
            watcher = nil
        }
    }
}

/// Windows' directory changes over whole trees: one watch covers a root and everything below it, whatever comes or
/// goes there, and another its parent, which tells when the root itself is removed, renamed or put back.
///
/// Folders on another computer, WSL's included, may report nothing; the watcher's periodic metadata reconciliation
/// covers those.
final class DirectoryChangeStream: EventStream, @unchecked Sendable {
    private static let logger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "source-events")

    private enum Watch {
        case tree(root: String)
        case parent(path: String)
    }

    let roots: [String]
    let batcher: EventBatcher
    /// Held while a folder is added, so its first change waits until its number is known.
    private let lock = NSLock()
    private var watcher: FolderWatcher?
    private var watches: [Int32: Watch] = [:]

    init?(roots: [String], batcher: EventBatcher) {
        self.roots = roots
        self.batcher = batcher
        watcher = FolderWatcher { [weak self] in self?.process($0) }
        guard watcher != nil else {
            Self.logger.error("Folder changes are unavailable: error \(errno, privacy: .public)")
            return nil
        }
        lock.withLock {
            for parent in Set(roots.compactMap(Self.parent(of:))) { watch(.parent(path: parent)) }
            for root in roots { watch(.tree(root: root)) }
        }
    }

    func start(reportingChanged changedRoots: [String]) -> Bool {
        guard batcher.queue != nil, lock.withLock({ watcher != nil }) else { return false }
        changedRoots.forEach { batcher.report($0, flags: kFSEventStreamEventFlagRootChanged) }
        batcher.start()
        return true
    }

    func stop() {
        batcher.stop()
        let watcher = lock.withLock { () -> FolderWatcher? in
            defer { self.watcher = nil }
            return self.watcher
        }
        watcher?.stop()
    }

    // MARK: - Reading

    private func process(_ change: FolderWatcher.Change) {
        if change.kind == tokenboard_change_pause {
            batcher.deliverWhenDue()
            return
        }
        guard let watch = lock.withLock({ watches[change.folder] }) else { return }
        switch change.kind {
        case tokenboard_change_overflow:
            batcher.reportOverflow()
            // A root may have been put back unseen.
            if case let .parent(path) = watch { roots.filter { Self.parent(of: $0) == path }.forEach(rewatch) }
        case tokenboard_change_ended:
            lock.withLock { watches[change.folder] = nil }
            if case let .tree(root) = watch { batcher.report(root, flags: kFSEventStreamEventFlagRootChanged) }
        default:
            switch watch {
            case let .tree(root): processTree(root, change)
            case let .parent(path): processParent(path, change)
            }
        }
    }

    private func processTree(_ root: String, _ change: FolderWatcher.Change) {
        let path = Self.join(root, change.name)
        batcher.report(path)
        // A folder moved in raises one event, not one for each file it brings.
        guard change.isDirectory, change.kind == tokenboard_change_appeared else { return }
        for file in files(in: path) { batcher.report(file) }
    }

    private func processParent(_ parent: String, _ change: FolderWatcher.Change) {
        let path = Self.join(parent, change.name)
        for root in roots where root.compare(path, options: .caseInsensitive) == .orderedSame {
            // The old watch follows a renamed folder, and a removed one until it is let go.
            rewatch(root)
            batcher.report(root, flags: kFSEventStreamEventFlagRootChanged)
        }
    }

    // MARK: - Watching

    /// Call with `lock` held.
    private func watch(_ watch: Watch) {
        guard let watcher else { return }
        let (path, subtree) = switch watch {
        case let .tree(root): (root, true)
        case let .parent(parent): (parent, false)
        }
        let folder = watcher.add(path, subtree: subtree)
        if folder > 0 {
            watches[folder] = watch
        } else if errno != ENOENT {
            Self.logger.warning("""
            A folder cannot be watched (error \(errno, privacy: .public)); changes in it are found by periodic checks
            """)
        }
    }

    private func rewatch(_ root: String) {
        lock.withLock {
            for (folder, watch) in watches {
                guard case let .tree(watched) = watch, watched == root else { continue }
                watcher?.remove(folder)
                watches[folder] = nil
            }
            watch(.tree(root: root))
        }
    }

    /// Every file below `path`, never through a link: as many as one batch can hold and one more, which makes the
    /// batch overflow.
    private func files(in path: String) -> [String] {
        var files: [String] = []
        var unvisited = [path]
        while files.count <= batcher.maximumEvents, let folder = unvisited.popLast() {
            let descriptor = SystemCall.openDirectory(folder)
            guard descriptor >= 0 else { continue }
            defer { SystemCall.close(descriptor) }
            for name in SystemCall.names(in: descriptor) ?? [] {
                switch SystemCall.information(of: name, in: descriptor)?.kind {
                case .directory: unvisited.append(Self.join(folder, name))
                case .regular: files.append(Self.join(folder, name))
                default: break
                }
            }
        }
        return files
    }

    private static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    /// `nil` for a drive, which has none.
    private static func parent(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/"), path.index(after: slash) < path.endIndex else { return nil }
        let parent = String(path[..<slash])
        return WindowsPath.hasDrive(parent + "/") && parent.count == 2 ? parent + "/" : parent
    }
}
#endif
