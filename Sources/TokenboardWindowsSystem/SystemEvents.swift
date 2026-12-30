import CWindowsUI
import Foundation
import TokenboardAppLogic
import TokenboardCore

/// What happens to the computer while the app runs. One timer, set for the next midnight, and otherwise only what
/// Windows tells by itself.
@MainActor
package final class SystemEvents {
    /// The day or the time zone may have changed.
    package var onCalendarChange: (@MainActor () -> Void)?
    package var onWake: (@MainActor () -> Void)?
    /// Light or dark, contrast, text size, screens or the taskbar.
    package var onAppearanceChange: (@MainActor () -> Void)?
    /// The user started the app again.
    package var onOpenedAgain: (@MainActor () -> Void)?
    /// The user signs out, or an installer needs the app closed.
    package var onEnding: (@MainActor () -> Void)?
    package var onTrayClick: (@MainActor () -> Void)?
    /// Where the menu belongs, in pixels.
    package var onTrayMenu: (@MainActor (_ x: Double, _ y: Double) -> Void)?
    /// The program `watch(for:)` named has just opened.
    package var onProgramStart: (@MainActor () -> Void)?
    package var onProgramEnd: (@MainActor () -> Void)?
    package let screenLock = ScreenLock()

    private let now: () -> Date
    private var midnight: MainLoop.Timer?

    /// Starts the app's loop; `nil` when Windows refuses. One for as long as the app runs.
    package init?(now: @escaping () -> Date = Date.init) {
        self.now = now
        let handler: tbw_event_handler = { context, event, x, y in
            let events = Unmanaged<SystemEvents>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { events.handle(event, x: Double(x), y: Double(y)) }
        }
        guard tbw_start(BuildInfo.bundleIdentifier, handler, Unmanaged.passRetained(self).toOpaque()) == 0 else { return nil }
        scheduleMidnight()
    }

    /// Windows tells when it opens a window or ends, so nothing is asked in between; `nil` stops.
    package func watch(for program: String?) { tbw_watch_for_program(program) }

    private func handle(_ event: tbw_event, x: Double, y: Double) {
        switch event {
        case tbw_event_time_changed: calendarChanged()
        case tbw_event_woke: onWake?()
        case tbw_event_locked: screenLock.update(true)
        case tbw_event_unlocked: screenLock.update(false)
        case tbw_event_appearance_changed: onAppearanceChange?()
        case tbw_event_opened_again: onOpenedAgain?()
        case tbw_event_ending: onEnding?()
        case tbw_event_tray_clicked: onTrayClick?()
        case tbw_event_tray_menu: onTrayMenu?(x, y)
        case tbw_event_program_appeared: onProgramStart?()
        case tbw_event_program_ended: onProgramEnd?()
        default: break
        }
    }

    private func calendarChanged() {
        scheduleMidnight()
        onCalendarChange?()
    }

    /// Timers stand still while the computer sleeps, so waking sets this one again.
    private func scheduleMidnight() {
        let wait = Self.millisecondsToMidnight(from: now(), calendar: ViewingCalendar.current())
        midnight = MainLoop.Timer(milliseconds: wait, tolerance: 1_000) { [weak self] in self?.calendarChanged() }
    }

    static func millisecondsToMidnight(from now: Date, calendar: Calendar) -> UInt32 {
        let today = calendar.startOfDay(for: now)
        let next = calendar.date(byAdding: .day, value: 1, to: today) ?? now.addingTimeInterval(3_600)
        // A second late rather than early, so the new day has begun.
        return UInt32(max(1, next.timeIntervalSince(now).rounded(.up) + 1)) * 1_000
    }
}

/// Whether this session's screen is locked, which Windows tells the app's loop.
@MainActor
package final class ScreenLock: ScreenLockMonitoring {
    package private(set) var isLocked = false
    private var onChange: (@MainActor (Bool) -> Void)?

    package init() {}

    package func start(onChange: @escaping @MainActor (Bool) -> Void) { self.onChange = onChange }

    package func stop() {
        onChange = nil
        isLocked = false
    }

    package func update(_ locked: Bool) {
        guard let onChange, locked != isLocked else { return }
        isLocked = locked
        onChange(locked)
    }
}
