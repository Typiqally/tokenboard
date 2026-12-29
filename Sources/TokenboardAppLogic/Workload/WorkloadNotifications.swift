import Foundation
import TokenboardCore

extension WorkloadNudgeKind {
    /// The notification button: the same action the popover banner offers for this kind.
    package var notificationActionTitle: String {
        switch self {
        case .breakDue: "Snooze 30 min"
        case .late: "Done for today"
        case .week: "Plan a day off"
        }
    }
}

/// Whether the screen is locked. Reminders are held while it is.
@MainActor
package protocol ScreenLockMonitoring: AnyObject {
    var isLocked: Bool { get }
    /// Starts observing; `onChange` runs on the main actor with the new locked state.
    func start(onChange: @escaping @MainActor (Bool) -> Void)
    func stop()
}
