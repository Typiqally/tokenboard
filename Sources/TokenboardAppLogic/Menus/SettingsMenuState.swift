import Foundation
import TokenboardCore

/// Everything the ⚙︎ menu shows, derived from model state so it can be checked without a toolkit.
package struct SettingsMenuState: Equatable {
    package struct CurrencyOption: Equatable {
        package let currency: DisplayCurrency
        package let title: String
        package let isSelected: Bool
        package let isAvailable: Bool
    }

    package struct SourceOption: Equatable {
        package let provider: Provider
        package let title: String
        package let detail: String
        package let canRevoke: Bool
        /// Granted, or granted before and now unreachable: an alert sends the user here to choose it again.
        package let isInUse: Bool
    }

    package let menuBarValue: MenuBarValue
    package let tokenScope: UsageTokenScope
    package let currencies: [CurrencyOption]
    package let pricingStatus: String
    package let unpricedModels: [String]
    package let sources: [SourceOption]
    package let canChangeSources: Bool
    package let launchAtLogin: Bool
    package let projectTracking: Bool
    package let discordEnabled: Bool
    package let discordAvailable: Bool
    package let discordStatus: String?
    package let offersDiscordRetry: Bool
    package let needsDatabaseRecovery: Bool
    package let isLocked: Bool
    package var workload = WorkloadMenuState(settings: .default)
    package var notifications = NotificationsMenuState.unavailable
    package var gitLineCounting = false
    package var gitLineCountingAvailable = false
    package var headline = HeadlineValue.focusTime
    package var densityColors = DensityColorScheme.default
    package var online = OnlineChecksMenuState()

    @MainActor
    package static func make(model: AppModel, launchAtLogin: Bool) -> SettingsMenuState {
        let pricing = model.settingsState.pricing
        let locked = model.isDatabaseRestoreInProgress || model.isDatabaseRecoveryActionLocked
        let discordStatus = model.discordPresence.status
        let needsRecovery: Bool = {
            if case .recoveryRequired = model.health.database { return true }
            return model.isDatabaseRecoveryActionLocked
        }()
        return SettingsMenuState(
            menuBarValue: model.menuBarValue,
            tokenScope: model.selectedTokenScope,
            currencies: DisplayCurrency.allCases.map {
                CurrencyOption(
                    currency: $0,
                    title: TokenScopePresentation.currencyTitle($0),
                    isSelected: $0 == model.selectedDisplayCurrency,
                    isAvailable: model.isDisplayCurrencyAvailable($0)
                )
            },
            pricingStatus: pricingStatus(pricing.catalogStatus, activeCatalogID: pricing.activeCatalogID),
            unpricedModels: Set(pricing.unpricedUsage.map { usage in
                let model = usage.reason == .opaqueModel ? "Unidentified model" : usage.observedModelID
                return "\(usage.provider.displayName): \(model)"
            }).sorted(),
            sources: Provider.allCases.map { provider in
                let granted = model.hasActiveGrant(for: provider)
                let hasProblem = !granted && model.sourceHealth[provider, default: .notGranted] != .notGranted
                let detail = model.settingsState.sources[provider]?.resolvedPath
                    ?? (granted ? "Granted" : hasProblem ? "Unavailable" : "Not granted")
                return SourceOption(
                    provider: provider,
                    title: provider.displayName,
                    detail: detail,
                    canRevoke: granted,
                    isInUse: granted || hasProblem
                )
            },
            canChangeSources: !locked && !model.isSourceMutationInProgress,
            launchAtLogin: launchAtLogin,
            projectTracking: model.projectTrackingEnabled,
            discordEnabled: model.discordPresenceEnabled,
            discordAvailable: model.discordPresence.isConfigured,
            discordStatus: model.discordPresenceEnabled ? discordStatus.title : nil,
            offersDiscordRetry: model.discordPresenceEnabled
                && (discordStatus == .failed || discordStatus == .discordNotRunning),
            needsDatabaseRecovery: needsRecovery,
            isLocked: locked,
            workload: WorkloadMenuState.make(model.workload),
            notifications: NotificationsMenuState.make(model),
            gitLineCounting: model.gitLineCountingEnabled,
            gitLineCountingAvailable: model.gitLines != nil,
            headline: model.state.headlineValue,
            densityColors: model.state.densityColorScheme,
            online: OnlineChecksMenuState.make(model.online, now: model.now(), calendar: model.calendar)
        )
    }

    package static func pricingStatus(_ status: PricingCatalogStatus?, activeCatalogID: String?) -> String {
        switch status {
        case let .current(catalogID):
            "Active catalog: \(catalogID)"
        case .invalid:
            activeCatalogID.map { "Last update failed, keeping \($0)" }
                ?? "Last update failed, no valid catalog"
        case nil:
            activeCatalogID.map { "Active catalog: \($0)" } ?? "Pricing catalog is starting"
        }
    }
}

/// Commands the ⚙︎ menu sends; the popover controller routes them to the model.
package enum SettingsMenuCommand: Equatable, Sendable {
    case menuBarValue(MenuBarValue)
    case headline(HeadlineValue)
    case tokenScope(UsageTokenScope)
    case currency(DisplayCurrency)
    case densityColors(DensityColorScheme)
    case copyPricingPrompt
    case changeSource(Provider)
    case revokeSource(Provider)
    case revealLocalData
    case toggleLaunchAtLogin
    case toggleProjectTracking
    case deleteProjectDetail
    case toggleGitLineCounting
    case toggleDiscord
    case retryDiscord
    case openDatabaseRecovery
    case workload(WorkloadMenuCommand)
    case alerts(AlertMenuCommand)
    case openNotificationSettings
    case online(OnlineCheckMenuCommand)
    case about
    case quit
}

/// What ⚙︎ → Workload shows. Whether reminders are delivered is chosen under ⚙︎ → Notifications.
package struct WorkloadMenuState: Equatable {
    package let settings: WorkloadSettings

    @MainActor
    package static func make(_ controller: WorkloadGuardController) -> WorkloadMenuState {
        WorkloadMenuState(settings: controller.settings)
    }
}

/// What ⚙︎ → Notifications shows.
package struct NotificationsMenuState: Equatable {
    package let workloadReminders: Bool
    package let alerts: AlertSettings
    /// Notifications need the app bundle; a bare development binary cannot post them.
    package let available: Bool
    package let denied: Bool
    /// Threshold presets are offered in the currency the popover shows.
    package let currency: DisplayCurrency

    package static let unavailable = NotificationsMenuState(
        workloadReminders: false,
        alerts: .default,
        available: false,
        denied: false,
        currency: .usd
    )

    @MainActor
    package static func make(_ model: AppModel) -> NotificationsMenuState {
        NotificationsMenuState(
            workloadReminders: model.workload.settings.notifications,
            alerts: model.alerts.settings,
            available: model.notifications.isAvailable,
            denied: model.notifications.denied,
            currency: model.selectedDisplayCurrency
        )
    }
}

/// The confirmation shown before project detail is deleted.
package enum ProjectDetailDeletionPrompt {
    package static let title = "Delete project detail?"
    package static let message = """
    This turns off Track projects and removes every project name and per-project token count from \
    Tokenboard's ledger. Token totals, focus, and pricing are kept.

    Recovery backups made while project detail existed keep it until they are replaced by newer ones.
    """
    package static let confirm = "Delete"
}
