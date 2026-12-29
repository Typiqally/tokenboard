import AppKit
import Foundation
import OSLog
import TokenboardAppLogic
import TokenboardCore
import UserNotifications

/// Everything Tokenboard notifies about. The raw value is the notification's category and travels in its user info,
/// so a response can be routed back to whatever sent it.
enum NotificationKind: Hashable, Sendable {
    case workload(WorkloadNudgeKind)
    case alert(AlertKind)

    var rawValue: String {
        switch self {
        case let .workload(kind): "workload.\(kind.rawValue)"
        case let .alert(kind): "alert.\(kind.rawValue)"
        }
    }

    init?(rawValue: String) {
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
    var actionTitle: String? {
        switch self {
        case let .workload(kind): kind.notificationActionTitle
        case let .alert(kind): kind.notificationActionTitle
        }
    }

    static var allCases: [NotificationKind] {
        WorkloadNudgeKind.allCases.map(NotificationKind.workload) + AlertKind.allCases.map(NotificationKind.alert)
    }
}

struct NotificationContent: Equatable, Sendable {
    /// A later notification with the same identifier replaces the earlier one in Notification Center.
    let identifier: String
    let kind: NotificationKind
    let title: String
    let body: String
}

/// Whether macOS lets Tokenboard post notifications.
enum NotificationPermission: Equatable, Sendable {
    case notDetermined
    case allowed
    case denied
}

/// What the user did with a delivered notification.
enum NotificationResponse: Equatable, Sendable {
    /// Pressed the notification's action button.
    case action(NotificationKind)
    /// Clicked the notification itself.
    case open
}

/// Delivers notifications. Wrapped so senders can be tested without the notification system.
@MainActor
protocol Notifying: AnyObject {
    /// Asks the user for permission. macOS shows its prompt only while the answer is undetermined.
    func requestAuthorization() async -> Bool
    func permission() async -> NotificationPermission
    /// Delivers one notification now. Returns whether the system accepted it.
    func deliver(_ content: NotificationContent) async -> Bool
    /// Receives what the user does with delivered notifications.
    func setResponseHandler(_ handler: @escaping @MainActor (NotificationResponse) -> Void)
}

/// `UNUserNotificationCenter` delivery. The system applies Focus and Do Not Disturb. A process has one center and
/// one delegate, so this is the only notifier: every sender goes through the `NotificationHub` that owns it.
/// Notifications show even while Tokenboard is the active app (the popover activates it).
@MainActor
final class SystemNotifier: NSObject, Notifying, UNUserNotificationCenterDelegate {
    private static let logger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "notifications")
    nonisolated private static let kindKey = "notificationKind"
    /// What notifications delivered before the hub existed carry; still in Notification Center after an upgrade.
    nonisolated private static let legacyWorkloadKindKey = "workloadKind"
    private let center: UNUserNotificationCenter
    private var responseHandler: (@MainActor (NotificationResponse) -> Void)?

    /// `nil` outside an app bundle, where `UNUserNotificationCenter` raises instead of returning a center.
    init?(bundle: Bundle = .main) {
        guard bundle.bundleIdentifier != nil, bundle.bundleURL.pathExtension == "app" else { return nil }
        center = UNUserNotificationCenter.current()
        super.init()
        center.delegate = self
        // Replaces the whole set, which is why every kind is registered here and nowhere else.
        center.setNotificationCategories(Set(NotificationKind.allCases.map { kind in
            UNNotificationCategory(
                identifier: kind.rawValue,
                actions: kind.actionTitle.map { title in
                    [UNNotificationAction(identifier: kind.rawValue + ".action", title: title, options: [])]
                } ?? [],
                intentIdentifiers: [],
                options: []
            )
        }))
    }

    func setResponseHandler(_ handler: @escaping @MainActor (NotificationResponse) -> Void) {
        responseHandler = handler
    }

    func permission() async -> NotificationPermission {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .authorized, .provisional, .ephemeral: .allowed
        case .denied: .denied
        @unknown default: .denied
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let kind = (userInfo[Self.kindKey] as? String).flatMap(NotificationKind.init(rawValue:))
            ?? (userInfo[Self.legacyWorkloadKindKey] as? String)
            .flatMap(WorkloadNudgeKind.init(rawValue:))
            .map(NotificationKind.workload)
        let isAction = response.actionIdentifier != UNNotificationDefaultActionIdentifier
            && response.actionIdentifier != UNNotificationDismissActionIdentifier
        let isOpen = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        await MainActor.run {
            if isAction, let kind {
                self.responseHandler?(.action(kind))
            } else if isOpen {
                self.responseHandler?(.open)
            }
        }
    }

    func requestAuthorization() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            Self.logger.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func deliver(_ content: NotificationContent) async -> Bool {
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return false
        }
        let notification = UNMutableNotificationContent()
        notification.title = content.title
        notification.body = content.body
        notification.sound = .default
        notification.categoryIdentifier = content.kind.rawValue
        notification.userInfo = [Self.kindKey: content.kind.rawValue]
        notification.interruptionLevel = .active
        do {
            try await center.add(UNNotificationRequest(identifier: content.identifier, content: notification, trigger: nil))
            Self.logger.notice("Delivered \(content.kind.rawValue, privacy: .public)")
            return true
        } catch {
            Self.logger.error("Notification delivery failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

/// The one place notifications go through: it owns the notifier, macOS permission, and routes what the user does
/// with a delivered notification back to whatever sent it.
@MainActor
final class NotificationHub: ObservableObject {
    private static let logger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "notifications")
    /// Some notifications are turned on but macOS does not allow them.
    @Published private(set) var denied = false
    /// What macOS last said; `nil` until it was asked or read.
    private(set) var permission: NotificationPermission?
    private var wantsNotifications = false
    /// Clicking a delivered notification opens the popover; set by the status item.
    var onOpen: (@MainActor () -> Void)?
    var onWorkloadAction: (@MainActor (WorkloadNudgeKind) async -> Void)?
    var onAlertAction: (@MainActor (AlertKind) async -> Void)?

    private let makeNotifier: @MainActor () -> (any Notifying)?
    private var resolvedNotifier: (any Notifying)??
    private var isPrepared = false

    init(makeNotifier: @escaping @MainActor () -> (any Notifying)? = { SystemNotifier() }) {
        self.makeNotifier = makeNotifier
    }

    /// Notifications need the app bundle; a bare development binary cannot post them.
    var isAvailable: Bool { notifier != nil }

    /// Starts receiving responses and reads macOS permission. While the answer is undetermined and some notification
    /// is turned on, asks once; a refusal shows in the ⚙︎ menu and nothing is delivered until the user allows it in
    /// System Settings.
    func prepare(requestingPermission wanted: Bool) async {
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
    func refreshPermission() async -> Bool {
        guard isPrepared, let notifier else { return false }
        let current = await notifier.permission()
        guard current != permission else { return false }
        permission = current
        denied = wantsNotifications && current == .denied
        Self.logger.notice("Notification permission changed: \(String(describing: current), privacy: .public)")
        return true
    }

    /// The Notifications page of System Settings, where a refusal is undone.
    static let systemSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.tokenboard.Tokenboard"
    )!

    /// macOS is known to deliver. Alerts are judged only then, so nothing is marked reported that could not be shown.
    var canDeliver: Bool { notifier != nil && permission == .allowed }

    /// Asks for permission when the user turns a notification on. Returns whether macOS allows them.
    func requestAuthorization() async -> Bool {
        guard let notifier else { return false }
        let granted = await notifier.requestAuthorization()
        wantsNotifications = true
        permission = granted ? .allowed : .denied
        denied = !granted
        return granted
    }

    func deliver(_ content: NotificationContent) async -> Bool {
        guard let notifier else { return false }
        let delivered = await notifier.deliver(content)
        // Permission may have been withdrawn in System Settings; re-read it so alerts stop being judged.
        if !delivered { permission = await notifier.permission() }
        return delivered
    }

    func route(_ response: NotificationResponse) async {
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
