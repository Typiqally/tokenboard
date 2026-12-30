import CGtk
import Foundation

/// Runs Swift's main actor on GLib's main loop.
///
/// Tasks on the main actor go to the main dispatch queue, which nothing serves while GLib runs the main thread. Its
/// descriptor wakes GLib only when there is work, so waiting costs nothing. The two calls are the ones Foundation's run
/// loop uses on Linux; they are not documented, so `MainLoopTests` checks them with each version of Swift.
@MainActor
package enum MainLoop {
    private static var isServingMainQueue = false

    /// Call once, on the main thread, before the loop runs.
    package static func serveMainQueue() {
        guard !isServingMainQueue else { return }
        isServingMainQueue = true
        _ = g_unix_fd_add(_dispatch_get_main_queue_handle_4CF(), G_IO_IN, { descriptor, _, _ in
            // Reading clears the wake-up; unread, it would wake the loop again at once, forever.
            var count: UInt64 = 0
            _ = read(descriptor, &count, MemoryLayout.size(ofValue: count))
            _dispatch_main_queue_callback_4CF(nil)
            return 1
        }, nil)
    }

    /// Runs `body` every `seconds` until `stop()`. GLib groups such timers, so several cost one wake-up.
    package final class Timer {
        private var source: UInt32 = 0

        package init(everySeconds seconds: UInt32, _ body: @escaping @MainActor () -> Void) {
            source = g_timeout_add_seconds_full(G_PRIORITY_DEFAULT, seconds, { data in
                Callback.run(data)
                return 1
            }, Callback(body).retained, { Callback.release($0) })
        }

        package func stop() {
            guard source != 0 else { return }
            g_source_remove(source)
            source = 0
        }
    }
}

/// A Swift closure as the `data` of a C callback. GLib calls back on the main thread, where its loop runs.
package final class Callback: Sendable {
    private let body: @MainActor () -> Void

    package init(_ body: @escaping @MainActor () -> Void) {
        self.body = body
    }

    /// Owned by GLib until it calls `release`.
    package var retained: gpointer { Unmanaged.passRetained(self).toOpaque() }

    package static func run(_ data: gpointer?) {
        guard let data else { return }
        let callback = Unmanaged<Callback>.fromOpaque(data).takeUnretainedValue()
        MainActor.assumeIsolated { callback.body() }
    }

    package static func release(_ data: gpointer?) {
        guard let data else { return }
        Unmanaged<Callback>.fromOpaque(data).release()
    }
}
