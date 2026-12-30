import CWindowsUI

/// The app's one loop. Windows' messages, timers and Swift's main actor all run from it, and it sleeps between them.
@MainActor
package enum MainLoop {
    /// Runs `body` from the loop and outside every task: a menu or a picker may hold it up while tasks go on.
    package static func post(_ body: @escaping @MainActor () -> Void) {
        tbw_post({ context in
            let box = Unmanaged<Callback>.fromOpaque(context!).takeRetainedValue()
            MainActor.assumeIsolated { box.body() }
        }, Unmanaged.passRetained(Callback(body)).toOpaque())
    }

    /// Repeats until it is stopped or let go.
    @MainActor
    package final class Timer {
        private var timer: OpaquePointer?
        private let callback: Callback

        /// - Parameter tolerance: how late it may be, so Windows can wake the computer once for several timers.
        package init(milliseconds: UInt32, tolerance: UInt32, _ body: @escaping @MainActor () -> Void) {
            callback = Callback(body)
            timer = tbw_timer_start(milliseconds, tolerance, { context in
                let box = Unmanaged<Callback>.fromOpaque(context!).takeUnretainedValue()
                MainActor.assumeIsolated { box.body() }
            }, Unmanaged.passUnretained(callback).toOpaque())
        }

        package func stop() {
            tbw_timer_stop(timer)
            timer = nil
        }

        isolated deinit { stop() }
    }

    fileprivate final class Callback: Sendable {
        let body: @MainActor () -> Void

        init(_ body: @escaping @MainActor () -> Void) { self.body = body }
    }
}
