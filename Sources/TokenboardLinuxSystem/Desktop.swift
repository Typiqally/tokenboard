import Foundation

/// The desktop the session runs, from `XDG_CURRENT_DESKTOP`, for the few places where they behave differently.
package struct Desktop: Equatable, Sendable {
    private let names: Set<String>

    /// - Parameter current: such as `ubuntu:GNOME` or `KDE`.
    package init(current: String?) {
        names = Set((current ?? "").split(separator: ":").map { $0.uppercased() })
    }

    package static var current: Desktop {
        Desktop(current: ProcessInfo.processInfo.environment["XDG_CURRENT_DESKTOP"])
    }

    /// GNOME opens the menu on a click; the others open the app and keep the menu for a right click.
    package var trayClickOpensApp: Bool { !names.contains("GNOME") }
    /// GNOME's extension draws a tray icon's text beside it; the others show it on hover.
    package var showsTrayLabel: Bool { names.contains("GNOME") || names.contains("UNITY") }
}
