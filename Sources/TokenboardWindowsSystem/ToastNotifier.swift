import CWindowsUI
import Foundation
import TokenboardAppLogic
import TokenboardCore

/// Notifications in Windows' own look and list. Windows applies the user's choices for them; there is no question to
/// ask, and what was turned off is only known by reading it.
@MainActor
package final class ToastNotifier: Notifying {
    private static let logger = CoreLogger(subsystem: BuildInfo.bundleIdentifier, category: "notifications")

    private var respond: (@MainActor (NotificationResponse) -> Void)?

    /// `nil` where Windows cannot show them. One for as long as the app runs.
    package init?(picture: URL) {
        let handler: tbw_toast_handler = { context, argument in
            let text = argument.map { String(cString: $0) } ?? ""
            let notifier = Unmanaged<ToastNotifier>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { notifier.clicked(text) }
        }
        guard tbw_toast_prepare(
            BuildInfo.bundleIdentifier, "Tokenboard", picture.nativePath, handler, Unmanaged.passRetained(self).toOpaque()
        ) == 0 else {
            Self.logger.error("Windows does not take notifications")
            Unmanaged.passUnretained(self).release()
            return nil
        }
    }

    package func setResponseHandler(_ handler: @escaping @MainActor (NotificationResponse) -> Void) { respond = handler }

    package func requestAuthorization() async -> Bool { await permission() == .allowed }

    package func permission() async -> NotificationPermission {
        tbw_toast_read_permission() == tbw_toast_allowed ? .allowed : .denied
    }

    package func deliver(_ content: NotificationContent) async -> Bool {
        guard await permission() == .allowed else { return false }
        let title = content.kind.actionTitle
        let isDelivered = tbw_toast_show(
            content.identifier, content.title, content.body, title, title == nil ? nil : content.kind.rawValue
        ) == 0
        if isDelivered {
            Self.logger.notice("Delivered \(content.kind.rawValue, privacy: .public)")
        } else {
            Self.logger.error("Notification delivery failed")
        }
        return isDelivered
    }

    private func clicked(_ argument: String) { respond?(Self.response(to: argument)) }

    /// The button's argument names what sent it; a click on the notification has none.
    static func response(to argument: String) -> NotificationResponse {
        NotificationKind(rawValue: argument).map(NotificationResponse.action) ?? .open
    }
}
