import AppKit
import Foundation
import OSLog
import TokenboardCore
import UserNotifications

struct WorkloadNotificationContent: Equatable, Sendable {
    let identifier: String
    let kind: WorkloadNudgeKind
    let title: String
    let body: String
}

/// Whether macOS lets Tokenboard post notifications.
enum WorkloadNotificationPermission: Equatable, Sendable {
    case notDetermined
    case allowed
    case denied
}

/// What the user did with a delivered reminder.
enum WorkloadNotificationResponse: Equatable, Sendable {
    /// Pressed the reminder's action button: the same action as the popover banner.
    case action(WorkloadNudgeKind)
    /// Clicked the reminder itself.
    case open
}

extension WorkloadNudgeKind {
    /// The notification button: the same action the popover banner offers for this kind.
    var notificationActionTitle: String {
        switch self {
        case .breakDue: "Snooze 30 min"
        case .late: "Done for today"
        case .week: "Plan a day off"
        }
    }

    var notificationCategoryIdentifier: String { "workload.\(rawValue)" }
}

/// Delivers workload reminders. Wrapped so the guard can be tested without the notification system.
@MainActor
protocol WorkloadNotifying: AnyObject {
    /// Asks the user for permission. macOS shows its prompt only while the answer is undetermined.
    func requestAuthorization() async -> Bool
    func permission() async -> WorkloadNotificationPermission
    /// Delivers one reminder now. Returns whether the system accepted it.
    func deliver(_ content: WorkloadNotificationContent) async -> Bool
    /// Receives what the user does with delivered reminders.
    func setResponseHandler(_ handler: @escaping @MainActor (WorkloadNotificationResponse) -> Void)
}

/// `UNUserNotificationCenter` delivery. The system applies Focus and Do Not Disturb.
/// Each reminder carries one action button matching its popover banner, and shows even while Tokenboard is
/// the active app (the popover activates it).
@MainActor
final class SystemWorkloadNotifier: NSObject, WorkloadNotifying, UNUserNotificationCenterDelegate {
    private static let logger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "workload")
    nonisolated private static let kindKey = "workloadKind"
    private let center: UNUserNotificationCenter
    private var responseHandler: (@MainActor (WorkloadNotificationResponse) -> Void)?

    /// `nil` outside an app bundle, where `UNUserNotificationCenter` raises instead of returning a center.
    init?(bundle: Bundle = .main) {
        guard bundle.bundleIdentifier != nil, bundle.bundleURL.pathExtension == "app" else { return nil }
        center = UNUserNotificationCenter.current()
        super.init()
        center.delegate = self
        center.setNotificationCategories(Set(WorkloadNudgeKind.allCases.map { kind in
            UNNotificationCategory(
                identifier: kind.notificationCategoryIdentifier,
                actions: [UNNotificationAction(
                    identifier: kind.notificationCategoryIdentifier + ".action",
                    title: kind.notificationActionTitle,
                    options: []
                )],
                intentIdentifiers: [],
                options: []
            )
        }))
    }

    func setResponseHandler(_ handler: @escaping @MainActor (WorkloadNotificationResponse) -> Void) {
        responseHandler = handler
    }

    func permission() async -> WorkloadNotificationPermission {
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
        let rawKind = response.notification.request.content.userInfo[Self.kindKey] as? String
        let isAction = response.actionIdentifier != UNNotificationDefaultActionIdentifier
            && response.actionIdentifier != UNNotificationDismissActionIdentifier
        let isOpen = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        await MainActor.run {
            if isAction, let rawKind, let kind = WorkloadNudgeKind(rawValue: rawKind) {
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

    func deliver(_ content: WorkloadNotificationContent) async -> Bool {
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return false
        }
        let notification = UNMutableNotificationContent()
        notification.title = content.title
        notification.body = content.body
        notification.sound = .default
        notification.categoryIdentifier = content.kind.notificationCategoryIdentifier
        notification.userInfo = [Self.kindKey: content.kind.rawValue]
        notification.interruptionLevel = .active
        do {
            try await center.add(UNNotificationRequest(identifier: content.identifier, content: notification, trigger: nil))
            return true
        } catch {
            Self.logger.error("Notification delivery failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

/// Whether the screen is locked. Reminders are held while it is.
@MainActor
protocol ScreenLockMonitoring: AnyObject {
    var isLocked: Bool { get }
    /// Starts observing; `onChange` runs on the main actor with the new locked state.
    func start(onChange: @escaping @MainActor (Bool) -> Void)
    func stop()
}

/// Observes the `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` distributed notifications.
@MainActor
final class DistributedScreenLockMonitor: ScreenLockMonitoring {
    static let lockedName = Notification.Name("com.apple.screenIsLocked")
    static let unlockedName = Notification.Name("com.apple.screenIsUnlocked")

    private let center: DistributedNotificationCenter
    private let readLockedState: @MainActor () -> Bool
    private var observers: [NSObjectProtocol] = []
    private(set) var isLocked = false

    /// - Parameter readLockedState: the session's current state, read when observation starts, since the
    ///   distributed notifications only report changes.
    init(
        center: DistributedNotificationCenter = .default(),
        readLockedState: @escaping @MainActor () -> Bool = DistributedScreenLockMonitor.sessionIsLocked
    ) {
        self.center = center
        self.readLockedState = readLockedState
    }

    /// Whether the login session's screen is locked now, from `CGSessionCopyCurrentDictionary`.
    static func sessionIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    func start(onChange: @escaping @MainActor (Bool) -> Void) {
        guard observers.isEmpty else { return }
        isLocked = readLockedState()
        for (name, locked) in [(Self.lockedName, true), (Self.unlockedName, false)] {
            // Delivered on the posting thread; hop to the main actor before touching state.
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isLocked = locked
                    onChange(locked)
                }
            })
        }
    }

    func stop() {
        observers.forEach(center.removeObserver)
        observers = []
        isLocked = false
    }
}
