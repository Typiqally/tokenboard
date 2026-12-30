import Foundation
import TokenboardCore

/// Everything Tokenboard notifies about. The raw value is the notification's category and travels in its user info,
/// so a response can be routed back to whatever sent it.
package enum NotificationKind: Hashable, Sendable {
    case workload(WorkloadNudgeKind)
    case alert(AlertKind)

    package var rawValue: String {
        switch self {
        case let .workload(kind): "workload.\(kind.rawValue)"
        case let .alert(kind): "alert.\(kind.rawValue)"
        }
    }

    package init?(rawValue: String) {
        let parts = rawValue.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "workload": guard let kind = WorkloadNudgeKind(rawValue: parts[1]) else { return nil }
            self = .workload(kind)
        case "alert": guard let kind = AlertKind(rawValue: parts[1]) else { return nil }
            self = .alert(kind)
        default: return nil
        }
    }

    /// The one button a delivered notification offers, if any.
    package var actionTitle: String? {
        switch self {
        case let .workload(kind): kind.notificationActionTitle
        case let .alert(kind): kind.notificationActionTitle
        }
    }

    package static var allCases: [NotificationKind] {
        WorkloadNudgeKind.allCases.map(NotificationKind.workload) + AlertKind.allCases.map(NotificationKind.alert)
    }
}

package struct NotificationContent: Equatable, Sendable {
    /// A later notification with the same identifier replaces the earlier one in Notification Center.
    package let identifier: String
    package let kind: NotificationKind
    package let title: String
    package let body: String

    package init(identifier: String, kind: NotificationKind, title: String, body: String) {
        self.identifier = identifier
        self.kind = kind
        self.title = title
        self.body = body
    }
}

/// Whether macOS lets Tokenboard post notifications.
package enum NotificationPermission: Equatable, Sendable {
    case notDetermined
    case allowed
    case denied
}

/// What the user did with a delivered notification.
package enum NotificationResponse: Equatable, Sendable {
    /// Pressed the notification's action button.
    case action(NotificationKind)
    /// Clicked the notification itself.
    case open
}

/// Delivers notifications. Wrapped so senders can be tested without the notification system.
@MainActor
package protocol Notifying: AnyObject {
    /// Asks the user for permission. macOS shows its prompt only while the answer is undetermined.
    func requestAuthorization() async -> Bool
    func permission() async -> NotificationPermission
    /// Delivers one notification now. Returns whether the system accepted it.
    func deliver(_ content: NotificationContent) async -> Bool
    /// Receives what the user does with delivered notifications.
    func setResponseHandler(_ handler: @escaping @MainActor (NotificationResponse) -> Void)
}

/// The one place notifications go through: it owns the notifier, macOS permission, and routes what the user does
/// with a delivered notification back to whatever sent it.
@MainActor
package final class NotificationHub {
    private static let logger = CoreLogger(subsystem: "com.tokenboard.Tokenboard", category: "notifications")
    /// Some notifications are turned on but macOS does not allow them.
    package private(set) var denied = false
    /// What macOS last said; `nil` until it was asked or read.
    package private(set) var permission: NotificationPermission?
    private var wantsNotifications = false
    /// Clicking a delivered notification opens the popover; set by the status item.
    package var onOpen: (@MainActor () -> Void)?
    package var onWorkloadAction: (@MainActor (WorkloadNudgeKind) async -> Void)?
    package var onAlertAction: (@MainActor (AlertKind) async -> Void)?

    private let makeNotifier: @MainActor () -> (any Notifying)?
    private var resolvedNotifier: (any Notifying)??
    private var isPrepared = false

    package init(makeNotifier: @escaping @MainActor () -> (any Notifying)?) {
        self.makeNotifier = makeNotifier
    }

    /// Notifications need the app bundle; a bare development binary cannot post them.
    package var isAvailable: Bool { notifier != nil }

    /// Starts receiving responses and reads macOS permission. While the answer is undetermined and some notification
    /// is turned on, asks once; a refusal shows in the ⚙︎ menu and nothing is delivered until the user allows it in
    /// System Settings.
    package func prepare(requestingPermission wanted: Bool) async {
        wantsNotifications = wanted
        guard let notifier else { return }
        if !isPrepared {
            isPrepared = true
            notifier.setResponseHandler { [weak self] response in
                Task { @MainActor [weak self] in await self?.route(response) }
            }
        }
        var current = await notifier.permission()
        if current == .notDetermined, wanted {
            current = await notifier.requestAuthorization() ? .allowed : .denied
        }
        permission = current
        denied = wanted && current == .denied
        Self.logger.notice(
            "Notification permission: \(String(describing: current), privacy: .public), wanted: \(wanted, privacy: .public)"
        )
    }

    /// Re-reads permission without asking, for when the user may have changed it in System Settings (macOS asks only
    /// once, so after a refusal that is the only way back). Returns whether it changed.
    @discardableResult
    package func refreshPermission() async -> Bool {
        guard isPrepared, let notifier else { return false }
        let current = await notifier.permission()
        guard current != permission else { return false }
        permission = current
        denied = wantsNotifications && current == .denied
        Self.logger.notice("Notification permission changed: \(String(describing: current), privacy: .public)")
        return true
    }

    /// macOS is known to deliver. Alerts are judged only then, so nothing is marked reported that could not be shown.
    package var canDeliver: Bool { notifier != nil && permission == .allowed }

    /// Asks for permission when the user turns a notification on. Returns whether macOS allows them.
    package func requestAuthorization() async -> Bool {
        guard let notifier else { return false }
        let granted = await notifier.requestAuthorization()
        wantsNotifications = true
        permission = granted ? .allowed : .denied
        denied = !granted
        return granted
    }

    package func deliver(_ content: NotificationContent) async -> Bool {
        guard let notifier else { return false }
        let delivered = await notifier.deliver(content)
        // Permission may have been withdrawn in System Settings; re-read it so alerts stop being judged.
        if !delivered { permission = await notifier.permission() }
        return delivered
    }

    package func route(_ response: NotificationResponse) async {
        switch response {
        case let .action(.workload(kind)): await onWorkloadAction?(kind)
        case let .action(.alert(kind)): await onAlertAction?(kind)
        case .open: onOpen?()
        }
    }

    private var notifier: (any Notifying)? {
        if let resolvedNotifier { return resolvedNotifier }
        let notifier = makeNotifier()
        resolvedNotifier = .some(notifier)
        return notifier
    }
}
