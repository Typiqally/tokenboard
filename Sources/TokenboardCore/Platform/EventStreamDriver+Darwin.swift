#if canImport(CoreServices)
import CoreServices
import Foundation

typealias NativeEventStream = FSEventStreamRef

/// Drives FSEvents.
struct NativeEventStreamDriver: FSEventStreamDriving {
    func currentEventID() -> UInt64 {
        UInt64(FSEventsGetCurrentEventId())
    }

    func create(
        configuration: FSEventStreamConfiguration,
        callback: @escaping @Sendable (FSEventDriverBatch) -> Void
    ) -> FSEventStreamHandle? {
        let handle = FSEventStreamHandle(callback: callback)
        guard let callbackInfo = handle.callbackInfo else { return nil }
        var context = FSEventStreamContext(
            version: 0,
            info: callbackInfo,
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let nativeCallback: FSEventStreamCallback = { _, info, count, paths, flags, eventIDs in
            guard let info else { return }
            let callbackContext = Unmanaged<FSEventCallbackContext>
                .fromOpaque(info)
                .takeUnretainedValue()
            let pathValues = Unmanaged<CFArray>
                .fromOpaque(paths)
                .takeUnretainedValue()
            let batch = NativeFSEventBatchConverter.convert(
                count: count,
                maximumEvents: FSEventWatcher.maximumChangedPaths,
                pathAt: { index in
                    guard let value = CFArrayGetValueAtIndex(pathValues, index) else {
                        return nil
                    }
                    return Unmanaged<CFString>
                        .fromOpaque(value)
                        .takeUnretainedValue() as String
                },
                flagsAt: { UInt32(flags[$0]) },
                eventIDAt: { UInt64(eventIDs[$0]) }
            )
            if !batch.events.isEmpty || batch.overflowed {
                callbackContext.deliver(batch)
            }
        }
        guard let stream = FSEventStreamCreate(
            nil,
            nativeCallback,
            &context,
            configuration.roots as CFArray,
            FSEventStreamEventId(configuration.sinceWhen),
            configuration.latency,
            FSEventStreamCreateFlags(configuration.flags)
        ) else {
            handle.releaseCallbackContext()
            return nil
        }
        handle.nativeStream = stream
        return handle
    }

    func schedule(_ handle: FSEventStreamHandle, on queue: DispatchQueue) {
        guard let stream = handle.nativeStream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
    }

    func start(_ handle: FSEventStreamHandle) -> Bool {
        guard let stream = handle.nativeStream else { return false }
        return FSEventStreamStart(stream)
    }

    func flushSync(_ handle: FSEventStreamHandle) {
        guard let stream = handle.nativeStream else { return }
        FSEventStreamFlushSync(stream)
    }

    func stop(_ handle: FSEventStreamHandle) {
        guard let stream = handle.nativeStream else { return }
        FSEventStreamStop(stream)
    }

    func invalidate(_ handle: FSEventStreamHandle) {
        guard let stream = handle.nativeStream else { return }
        FSEventStreamInvalidate(stream)
    }

    func release(_ handle: FSEventStreamHandle) {
        if let stream = handle.nativeStream {
            FSEventStreamRelease(stream)
            handle.nativeStream = nil
        }
    }
}
#endif
