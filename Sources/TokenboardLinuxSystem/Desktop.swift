import Foundation
import TokenboardAppLogic

/// The desktop the session runs, from `XDG_CURRENT_DESKTOP`, for the few places where they behave differently.
package struct Desktop: Equatable, Sendable {
    private let names: Set<String>
    /// X11 tells every app where the pointer is, Wayland only while it is over the app's own window.
    package let tellsWherePointerIs: Bool

    /// - Parameter current: such as `ubuntu:GNOME` or `KDE`.
    package init(current: String?, isWayland: Bool = false) {
        tellsWherePointerIs = !isWayland
        names = Set((current ?? "").split(separator: ":").map { $0.uppercased() })
    }

    package static var current: Desktop {
        let environment = ProcessInfo.processInfo.environment
        return Desktop(
            current: environment["XDG_CURRENT_DESKTOP"],
            isWayland: environment["XDG_SESSION_TYPE"] == "wayland" || environment["WAYLAND_DISPLAY"] != nil
        )
    }

    /// GNOME opens the menu on a click; the others open the app and keep the menu for a right click.
    package var trayClickOpensApp: Bool { !names.contains("GNOME") }
    /// The side of the screen the tray is on, unless the user moved it.
    package var trayEdge: PopoverPlacement.Edge { names.contains("GNOME") || names.contains("UNITY") ? .top : .bottom }
    /// GNOME's extension draws a tray icon's text beside it; the others show it on hover.
    package var showsTrayLabel: Bool { names.contains("GNOME") || names.contains("UNITY") }
}
