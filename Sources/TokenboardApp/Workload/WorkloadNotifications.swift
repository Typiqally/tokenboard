import AppKit
import Foundation
import OSLog
import UserNotifications

struct WorkloadNotificationContent: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
}

/// Delivers workload reminders. Wrapped so the guard can be tested without the notification system.
@MainActor
protocol WorkloadNotifying: AnyObject {
    /// Asks the user for permission. Called only when they turn notifications on.
    func requestAuthorization() async -> Bool
    /// Delivers one reminder now. Returns whether the system accepted it.
    func deliver(_ content: WorkloadNotificationContent) async -> Bool
}

/// `UNUserNotificationCenter` delivery. The system applies Focus and Do Not Disturb.
@MainActor
final class SystemWorkloadNotifier: WorkloadNotifying {
    private static let logger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "workload")
    private let center: UNUserNotificationCenter

    /// `nil` outside an app bundle, where `UNUserNotificationCenter` raises instead of returning a center.
    init?(bundle: Bundle = .main) {
        guard bundle.bundleIdentifier != nil, bundle.bundleURL.pathExtension == "app" else { return nil }
        center = UNUserNotificationCenter.current()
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
