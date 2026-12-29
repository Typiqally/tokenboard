import AppKit
import Foundation
import OSLog
import TokenboardAppLogic
import TokenboardCore
import UserNotifications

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

extension NotificationHub {
    /// The Notifications page of System Settings, where a refusal is undone.
    static let systemSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.tokenboard.Tokenboard"
    )!

    convenience init() {
        self.init(makeNotifier: { SystemNotifier() })
    }
}
