/// The words that differ between systems: what the desktop calls its own parts, and where the settings menu is.
package struct SystemWording: Equatable, Sendable {
    /// The settings menu's button, as `⚙︎ → Pricing`.
    package let settingsMenu: String
    /// What the item beside the clock shows.
    package let statusValue: String
    package let launchAtLogin: String
    package let trackProjects: String
    package let deleteProjectDetail: String
    package let countGitLines: String
    package let shareOnDiscord: String
    package let revealLocalData: String
    /// `nil` where the system does not let the user refuse an app's notifications, or does not tell.
    package let notificationsRefused: NotificationsRefused?
    /// Beside the notifications a build cannot deliver.
    package let notificationsUnavailable: String

    package struct NotificationsRefused: Equatable, Sendable {
        package let explanation: String
        package let openSettings: String
    }

    package static let macOS = SystemWording(
        settingsMenu: "⚙︎",
        statusValue: "Menu Bar Shows",
        launchAtLogin: "Launch at Login",
        trackProjects: "Track projects",
        deleteProjectDetail: "Delete project detail…",
        countGitLines: "Count lines from git",
        shareOnDiscord: "Share Activity on Discord",
        revealLocalData: "Show Local Data in Finder",
        notificationsRefused: NotificationsRefused(
            explanation: "macOS doesn’t allow Tokenboard’s notifications",
            openSettings: "Allow in System Settings…"
        ),
        notificationsUnavailable: "Available in the Tokenboard app"
    )

    package static let linux = SystemWording(
        settingsMenu: "⚙︎",
        statusValue: "Tray Shows",
        launchAtLogin: "Start at Login",
        trackProjects: "Track Projects",
        deleteProjectDetail: "Delete Project Detail…",
        countGitLines: "Count Lines from Git",
        shareOnDiscord: "Share Activity on Discord",
        revealLocalData: "Show Local Data in Files",
        notificationsRefused: nil,
        notificationsUnavailable: "This desktop shows no notifications"
    )

    package static let windows = SystemWording(
        settingsMenu: "⚙︎",
        statusValue: "Tooltip Shows",
        launchAtLogin: "Start with Windows",
        trackProjects: "Track Projects",
        deleteProjectDetail: "Delete Project Detail…",
        countGitLines: "Count Lines from Git",
        shareOnDiscord: "Share Activity on Discord",
        revealLocalData: "Show Local Data in File Explorer",
        notificationsRefused: NotificationsRefused(
            explanation: "Windows doesn’t allow Tokenboard’s notifications",
            openSettings: "Allow in Windows Settings…"
        ),
        notificationsUnavailable: "Available in the installed Tokenboard app"
    )

    #if os(macOS)
    package static let current = macOS
    #elseif os(Windows)
    package static let current = windows
    #else
    package static let current = linux
    #endif
}
