#if !canImport(CoreServices)
import Dispatch
import Foundation

// The watcher speaks FSEvents' vocabulary. These are the values CoreServices gives the names it uses.
let kFSEventStreamCreateFlagUseCFTypes = 0x01
let kFSEventStreamCreateFlagNoDefer = 0x02
let kFSEventStreamCreateFlagWatchRoot = 0x04
let kFSEventStreamCreateFlagFileEvents = 0x10
let kFSEventStreamEventFlagMustScanSubDirs = 0x01
let kFSEventStreamEventFlagUserDropped = 0x02
let kFSEventStreamEventFlagKernelDropped = 0x04
let kFSEventStreamEventFlagEventIdsWrapped = 0x08
let kFSEventStreamEventFlagHistoryDone = 0x10
let kFSEventStreamEventFlagRootChanged = 0x20
let kFSEventStreamEventIdSinceNow = UInt64.max

/// What stands in for FSEvents: one stream over whole directory trees.
protocol EventStream: AnyObject, Sendable {
    var roots: [String] { get }
    var batcher: EventBatcher { get }
    init?(roots: [String], batcher: EventBatcher)
    /// Delivers from now on, starting with `changedRoots`, which changed while no stream ran.
    func start(reportingChanged changedRoots: [String]) -> Bool
    func stop()
}

/// Drives inotify on Linux and directory changes on Windows.
///
/// Neither keeps a history, so events have no IDs and a stream cannot replay what happened while none ran. A stream
/// that takes over roots an earlier one watched reports them as changed instead, and the watcher rescans them.
final class NativeEventStreamDriver: FSEventStreamDriving, @unchecked Sendable {
    private let lock = NSLock()
    private var previouslyWatchedRoots: Set<String> = []

    func currentEventID() -> UInt64 { 0 }

    func create(
        configuration: FSEventStreamConfiguration,
        callback: @escaping @Sendable (FSEventDriverBatch) -> Void
    ) -> FSEventStreamHandle? {
        let handle = FSEventStreamHandle(callback: callback)
        let batcher = EventBatcher(
            latency: configuration.latency,
            maximumEvents: FSEventWatcher.maximumChangedPaths,
            deliver: { [weak handle] in handle?.deliver($0) }
        )
        guard let stream = NativeEventStream(roots: configuration.roots, batcher: batcher) else {
            handle.releaseCallbackContext()
            return nil
        }
        handle.nativeStream = stream
        return handle
    }

    func schedule(_ handle: FSEventStreamHandle, on queue: DispatchQueue) {
        handle.nativeStream?.batcher.schedule(on: queue)
    }

    func start(_ handle: FSEventStreamHandle) -> Bool {
        guard let stream = handle.nativeStream else { return false }
        let unobservedRoots = lock.withLock { () -> [String] in
            defer { previouslyWatchedRoots = Set(stream.roots) }
            return stream.roots.filter(previouslyWatchedRoots.contains)
        }
        return stream.start(reportingChanged: unobservedRoots)
    }

    /// Nothing to do: whatever is still queued is covered by the rescan the next stream asks for.
    func flushSync(_ handle: FSEventStreamHandle) {}

    func stop(_ handle: FSEventStreamHandle) {
        handle.nativeStream?.stop()
    }

    func invalidate(_ handle: FSEventStreamHandle) {}

    func release(_ handle: FSEventStreamHandle) {
        handle.nativeStream = nil
    }
}

/// Collects events until they are due: at once after a quiet period and otherwise at most once per `latency`, as
/// FSEvents does with `kFSEventStreamCreateFlagNoDefer`. Bounded: past `maximumEvents` only the fact remains that
/// there were more.
final class EventBatcher: @unchecked Sendable {
    let maximumEvents: Int
    private let latency: TimeInterval
    private let deliver: @Sendable (FSEventDriverBatch) -> Void

    private let lock = NSLock()
    private var scheduledQueue: DispatchQueue?
    private var isRunning = false
    private var pending: [FSEventDriverEvent] = []
    private var pendingPaths: Set<String> = []
    private var overflowed = false
    private var lastDelivery: DispatchTime?
    private var deliveryIsScheduled = false

    init(latency: TimeInterval, maximumEvents: Int, deliver: @escaping @Sendable (FSEventDriverBatch) -> Void) {
        self.latency = latency
        self.maximumEvents = maximumEvents
        self.deliver = deliver
    }

    var queue: DispatchQueue? { lock.withLock { scheduledQueue } }

    func schedule(on queue: DispatchQueue) {
        lock.withLock { scheduledQueue = queue }
    }

    /// Delivers from now on, with what was reported before.
    func start() {
        lock.withLock { isRunning = true }
        deliverWhenDue()
    }

    func stop() {
        lock.withLock { isRunning = false }
    }

    func report(_ path: String, flags: Int = 0) {
        lock.withLock {
            guard !overflowed, pendingPaths.insert("\(flags):\(path)").inserted else { return }
            guard pending.count < maximumEvents else {
                overflowed = true
                return
            }
            pending.append(FSEventDriverEvent(path: path, flags: UInt32(flags)))
        }
    }

    /// Events were lost; anything may have changed.
    func reportOverflow() {
        lock.withLock { overflowed = true }
    }

    /// Call after the last of the events that came together.
    func deliverWhenDue() {
        lock.withLock {
            guard isRunning, let queue = scheduledQueue, !deliveryIsScheduled,
                  !pending.isEmpty || overflowed else { return }
            deliveryIsScheduled = true
            let now = DispatchTime.now()
            let due = lastDelivery.map { $0 + latency } ?? now
            if due > now {
                queue.asyncAfter(deadline: due) { [weak self] in self?.deliverNow() }
            } else {
                queue.async { [weak self] in self?.deliverNow() }
            }
        }
    }

    private func deliverNow() {
        let batch = lock.withLock { () -> FSEventDriverBatch? in
            deliveryIsScheduled = false
            guard isRunning else { return nil }
            defer {
                pending.removeAll()
                pendingPaths.removeAll()
                overflowed = false
                lastDelivery = .now()
            }
            return FSEventDriverBatch(
                events: pending, overflowed: overflowed, highestConsumedEventID: nil, terminalEventID: nil
            )
        }
        if let batch { deliver(batch) }
    }
}
#endif
