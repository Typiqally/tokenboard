import Foundation
import TokenboardAppLogic
import TokenboardCore

/// Whether this login session's screen is locked, from systemd's login manager, which GNOME and KDE both tell.
@MainActor
package final class SessionLockMonitor: ScreenLockMonitoring {
    private static let service = "org.freedesktop.login1"
    private static let session = "org.freedesktop.login1.Session"

    private let bus: DBusConnection?
    private let sessionID: String
    private var onChange: (@MainActor (Bool) -> Void)?
    private var isListening = false
    package private(set) var isLocked = false

    package init(bus: DBusConnection?, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.bus = bus
        sessionID = environment["XDG_SESSION_ID"] ?? "auto"
    }

    package func start(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        guard !isListening, let bus else { return }
        isListening = true
        Task { await listen(on: bus) }
    }

    private func listen(on bus: DBusConnection) async {
        guard let path = try? await bus.call(
            Self.service, "/org/freedesktop/login1", "org.freedesktop.login1.Manager", "GetSession",
            .tuple([.string(sessionID)])
        )[0]?.string else {
            isListening = false
            return
        }
        bus.subscribe(
            to: "PropertiesChanged", interface: "org.freedesktop.DBus.Properties", path: path, from: Self.service
        ) { [weak self] arguments in
            guard let locked = arguments[1]?["LockedHint"]?.bool else { return }
            self?.update(locked)
        }
        if let locked = await bus.property(Self.service, path, Self.session, "LockedHint")?.bool { update(locked) }
    }

    package func stop() {
        onChange = nil
        isLocked = false
    }

    private func update(_ locked: Bool) {
        guard let onChange, locked != isLocked else { return }
        isLocked = locked
        onChange(locked)
    }
}
