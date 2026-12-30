import Foundation
import TokenboardCore

/// A question asked before something is done, in the system's own dialog.
package struct ConfirmationPrompt: Equatable, Sendable {
    package let title: String
    package let message: String
    package let confirm: String
    package let isDestructive: Bool

    package static let deleteProjectDetail = ConfirmationPrompt(
        title: ProjectDetailDeletionPrompt.title,
        message: ProjectDetailDeletionPrompt.message,
        confirm: ProjectDetailDeletionPrompt.confirm,
        isDestructive: true
    )

    package static func shareOnDiscord(_ preview: DiscordPresenceActivity) -> ConfirmationPrompt {
        ConfirmationPrompt(
            title: "Share your activity on Discord?",
            message: """
            Playing Tokenboard
            \(preview.details)
            \(preview.state)

            \(DiscordPresencePresentation.disclosure)
            """,
            confirm: "Share",
            isDestructive: false
        )
    }
}

/// What a settings command needs from the app that draws the menu.
@MainActor
package protocol SettingsCommandHost: AnyObject {
    /// Runs `action` only when the user agrees. Called straight from the menu, never from a task: a Mac alert holds
    /// up every task on the main actor while it is open.
    func confirm(_ prompt: ConfirmationPrompt, then action: @escaping @MainActor () -> Void)
    func showProblem(title: String, message: String)
    /// Makes room for something that takes the popover's place.
    func closePopover()
    func toggleLaunchAtLogin() throws
    func openNotificationSettings()
    func openReleasePage(for version: ReleaseVersion)
    func showAbout()
    func quit()
}

/// Carries out what the settings menu sends, the same on every system.
@MainActor
package struct SettingsCommandRouter {
    private let model: AppModel
    private unowned let host: any SettingsCommandHost

    package init(model: AppModel, host: any SettingsCommandHost) {
        self.model = model
        self.host = host
    }

    package func perform(_ command: SettingsMenuCommand) {
        let model = model
        switch command {
        case let .menuBarValue(value):
            model.select(menuBarValue: value)
        case let .headline(value):
            model.select(headlineValue: value)
        case let .tokenScope(scope):
            Task { await model.select(tokenScope: scope) }
        case let .currency(currency):
            model.select(displayCurrency: currency)
        case let .densityColors(scheme):
            model.select(densityColorScheme: scheme)
        case .copyPricingPrompt:
            Task { await model.copyAgentPrompt() }
        case let .changeSource(provider):
            host.closePopover()
            Task { await model.changeSource(provider) }
        case let .revokeSource(provider):
            Task { await model.revokeSource(provider) }
        case .revealLocalData:
            model.revealLocalData()
        case .toggleLaunchAtLogin:
            do {
                try host.toggleLaunchAtLogin()
            } catch {
                host.showProblem(
                    title: "Couldn't change \(SystemWording.current.launchAtLogin)",
                    message: AppModel.errorDescription(error)
                )
            }
        case .toggleProjectTracking:
            let enabled = !model.projectTrackingEnabled
            Task { await model.setProjectTracking(enabled) }
        case .deleteProjectDetail:
            confirmProjectDetailDeletion()
        case .toggleGitLineCounting:
            let enabled = !model.gitLineCountingEnabled
            Task { await model.setGitLineCounting(enabled) }
        case .toggleDiscord:
            toggleDiscord()
        case .retryDiscord:
            Task { await model.retryDiscordPresence() }
        case .openDatabaseRecovery:
            host.closePopover()
            model.openDatabaseRecovery()
        case let .workload(command):
            Task { await model.workload.apply(command) }
        case let .alerts(command):
            Task { await model.alerts.apply(command) }
        case .openNotificationSettings:
            host.closePopover()
            host.openNotificationSettings()
        case let .online(command):
            perform(command)
        case .about:
            host.closePopover()
            host.showAbout()
        case .quit:
            host.quit()
        }
    }

    private func perform(_ command: OnlineCheckMenuCommand) {
        let model = model
        var settings = model.online.settings
        switch command {
        case .togglePrices: settings.updatesPrices.toggle()
        case .toggleNewVersions: settings.checksForNewVersions.toggle()
        case .checkNow:
            Task { await model.online.checkOnRequest() }
            return
        case let .showRelease(version):
            host.closePopover()
            host.openReleasePage(for: version)
            return
        }
        Task { await model.online.update(settings) }
    }

    private func toggleDiscord() {
        let model = model
        guard !model.discordPresenceEnabled else {
            Task { await model.setDiscordPresenceEnabled(false) }
            return
        }
        guard model.discordPresenceRequiresConsent else {
            Task { await model.setDiscordPresenceEnabled(true) }
            return
        }
        host.confirm(.shareOnDiscord(model.discordPresencePreview)) {
            Task { await model.confirmAndEnableDiscordPresence() }
        }
    }

    private func confirmProjectDetailDeletion() {
        let model = model
        host.confirm(.deleteProjectDetail) { [weak host] in
            Task {
                guard await !model.deleteProjectDetail() else { return }
                host?.showProblem(
                    title: "Couldn't delete project detail",
                    message: "Try again once Tokenboard has finished importing."
                )
            }
        }
    }
}
