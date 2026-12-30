import Foundation
import TokenboardAppLogic
import TokenboardCore

/// Notifications through `org.freedesktop.Notifications`, which every desktop answers. The desktop applies its own Do
/// Not Disturb; there is no permission to ask for.
@MainActor
package final class DesktopNotifier: Notifying {
    private static let service = "org.freedesktop.Notifications"
    private static let path = "/org/freedesktop/Notifications"
    private static let logger = CoreLogger(subsystem: BuildInfo.bundleIdentifier, category: "notifications")

    private let bus: DBusConnection
    private var respond: (@MainActor (NotificationResponse) -> Void)?
    /// The desktop's number for each notification still shown, to replace it and to know what was clicked.
    private var shown: [UInt32: (identifier: String, kind: NotificationKind)] = [:]
    /// `nil` until the service answered; whether its text may hold markup, which must then be escaped.
    private var readsMarkup: Bool?

    package init(bus: DBusConnection) {
        self.bus = bus
        bus.subscribe(to: "ActionInvoked", interface: Self.service, path: Self.path) { [weak self] arguments in
            guard let self, let id = arguments[0]?.uint32, let kind = shown[id]?.kind else { return }
            respond?(arguments[1]?.string == "default" ? .open : .action(kind))
        }
        bus.subscribe(to: "NotificationClosed", interface: Self.service, path: Self.path) { [weak self] arguments in
            guard let id = arguments[0]?.uint32 else { return }
            self?.shown[id] = nil
        }
    }

    package func setResponseHandler(_ handler: @escaping @MainActor (NotificationResponse) -> Void) {
        respond = handler
    }

    package func requestAuthorization() async -> Bool { await permission() == .allowed }

    /// Allowed where something shows notifications.
    package func permission() async -> NotificationPermission {
        if readsMarkup != nil { return .allowed }
        guard let answer = try? await bus.call(Self.service, Self.path, Self.service, "GetCapabilities") else {
            return .denied
        }
        readsMarkup = answer[0]?.children.contains { $0.string == "body-markup" } == true
        return .allowed
    }

    package func deliver(_ content: NotificationContent) async -> Bool {
        guard await permission() == .allowed else { return false }
        let previous = shown.first { $0.value.identifier == content.identifier }?.key ?? 0
        var actions = ["default", "Open Tokenboard"]
        if let title = content.kind.actionTitle { actions += [content.kind.rawValue, title] }
        let body = readsMarkup == true ? Self.escaped(content.body) : content.body
        do throws(DBusFailure) {
            let answer = try await bus.call(Self.service, Self.path, Self.service, "Notify", .tuple([
                .string("Tokenboard"), .uint32(previous), .string(BuildInfo.bundleIdentifier),
                .string(content.title), .string(body), .strings(actions),
                .properties(["desktop-entry": .string(BuildInfo.bundleIdentifier)]),
                .int32(-1),
            ]))
            guard let id = answer[0]?.uint32 else { return false }
            shown[id] = (content.identifier, content.kind)
            Self.logger.notice("Delivered \(content.kind.rawValue, privacy: .public)")
            return true
        } catch {
            // The service may have gone; ask again next time.
            readsMarkup = nil
            Self.logger.error("Notification delivery failed: \(error.description, privacy: .public)")
            return false
        }
    }

    /// Takes down what is still shown, before the app ends: KDE keeps it, and nothing would answer its buttons.
    package func withdrawAll() async {
        let ids = Array(shown.keys)
        shown = [:]
        for id in ids {
            // One the user closed meanwhile is an error that changes nothing.
            _ = try? await bus.call(Self.service, Self.path, Self.service, "CloseNotification", .tuple([.uint32(id)]))
        }
    }

    static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }
}
