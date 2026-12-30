import TokenboardAppLogic

/// Whether the desktop prefers dark apps, from the settings portal that GNOME, KDE and others answer. GTK alone does
/// not follow it.
@MainActor
package final class ColorSchemePreference {
    private static let service = "org.freedesktop.portal.Desktop"
    private static let path = "/org/freedesktop/portal/desktop"
    private static let interface = "org.freedesktop.portal.Settings"
    private static let namespace = "org.freedesktop.appearance"
    private static let key = "color-scheme"

    private let onChange: @MainActor (Bool) -> Void

    /// Runs `onChange` once the preference is known and after each change.
    package init(bus: DBusConnection, onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        bus.subscribe(to: "SettingChanged", interface: Self.interface, path: Self.path) { arguments in
            guard arguments[0]?.string == Self.namespace, arguments[1]?.string == Self.key else { return }
            onChange(Self.prefersDark(arguments[2]))
        }
        Task {
            let reply = try? await bus.call(Self.service, Self.path, Self.interface, "Read", .tuple([
                .string(Self.namespace), .string(Self.key),
            ]))
            if let reply { onChange(Self.prefersDark(reply[0])) }
        }
    }

    /// 0 is no preference, 1 dark and 2 light.
    private static func prefersDark(_ value: Variant?) -> Bool { value?.unboxed.uint32 == 1 }
}
