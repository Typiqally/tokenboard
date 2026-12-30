import Foundation
import TokenboardCore

/// The settings menu's lines, the same on every system but for `SystemWording`.
package enum SettingsMenu {
    package typealias Entry = MenuEntry<SettingsMenuCommand>

    /// - Parameter statusValue: the name of the choice of what the item beside the clock shows; `nil` leaves it out
    ///   where the desktop has no place for one.
    package static func entries(
        _ state: SettingsMenuState,
        wording: SystemWording,
        statusValue: String?,
        calendar: Calendar = .current
    ) -> [Entry] {
        var entries: [Entry] = []
        if let statusValue {
            entries.append(.submenu(title: statusValue, entries: MenuBarValue.allCases.map {
                .item($0.title, .menuBarValue($0), checked: $0 == state.menuBarValue, enabled: !state.isLocked)
            }))
        }
        entries += [
            .submenu(
                title: "Headline",
                detail: state.headline.title,
                entries: HeadlineValue.allCases.map {
                    .item($0.title, .headline($0), checked: $0 == state.headline)
                }
            ),
            .submenu(
                title: "Tokens",
                detail: TokenScopePresentation.option(state.tokenScope),
                entries: UsageTokenScope.allCases.map {
                    .item(
                        TokenScopePresentation.title($0),
                        .tokenScope($0),
                        checked: $0 == state.tokenScope,
                        enabled: !state.isLocked
                    )
                }
            ),
            .submenu(
                title: "Currency",
                detail: state.currencies.first(where: \.isSelected)?.currency.rawValue,
                entries: state.currencies.map {
                    .item(
                        $0.title,
                        .currency($0.currency),
                        checked: $0.isSelected,
                        enabled: $0.isAvailable && !state.isLocked
                    )
                }
            ),
            .submenu(
                title: "Density Colors",
                detail: state.densityColors.title,
                entries: DensityColorScheme.allCases.map {
                    .item($0.title, .densityColors($0), checked: $0 == state.densityColors)
                }
            ),
            .separator,
            pricing(state),
            onlineChecks(state.online),
            logFolders(state, wording: wording),
            .separator,
            workload(state.workload, calendar: calendar),
            notifications(state.notifications, wording: wording),
            .item(wording.launchAtLogin, .toggleLaunchAtLogin, checked: state.launchAtLogin),
            .item(
                wording.trackProjects,
                .toggleProjectTracking,
                checked: state.projectTracking,
                enabled: !state.isLocked
            ),
            .item(wording.deleteProjectDetail, .deleteProjectDetail, enabled: !state.isLocked),
            .item(
                wording.countGitLines,
                .toggleGitLineCounting,
                checked: state.gitLineCounting,
                enabled: state.gitLineCountingAvailable && !state.isLocked,
                help: "Lines added and removed in your commits, in the repositories your coding agents worked in"
            ),
        ]
        entries += discord(state, wording: wording)
        entries.append(.separator)
        if state.needsDatabaseRecovery {
            entries.append(.item("Database Recovery…", .openDatabaseRecovery))
        }
        if let version = state.online.newVersion {
            entries.append(.item("Get Tokenboard \(version)…", .online(.showRelease(version))))
        }
        return entries + [.item("About Tokenboard", .about), .item("Quit Tokenboard", .quit)]
    }

    private static func pricing(_ state: SettingsMenuState) -> Entry {
        var entries: [Entry] = [.info(state.pricingStatus)]
        if !state.unpricedModels.isEmpty {
            entries += [.separator, .info("Unpriced models")] + state.unpricedModels.map { .info("  \($0)") }
        }
        entries += [.separator, .item("Copy Pricing Update Prompt", .copyPricingPrompt, enabled: !state.isLocked)]
        return .submenu(title: "Pricing", entries: entries)
    }

    /// Online Checks ▸ Update Prices, Check for New Versions, Check Now.
    package static func onlineChecks(_ state: OnlineChecksMenuState) -> Entry {
        .submenu(title: "Online Checks", detail: state.settings.isOffline ? "Off" : nil, entries: [
            .info("About once a day, from Tokenboard’s GitHub page"),
            .info("Sends nothing about you or your usage"),
            .separator,
            .item(
                "Update Prices",
                .online(.togglePrices),
                checked: state.settings.updatesPrices,
                enabled: state.canChange
            ),
            .item(
                "Check for New Versions",
                .online(.toggleNewVersions),
                checked: state.settings.checksForNewVersions,
                enabled: state.canChange
            ),
            .separator,
            .info(state.status),
            .item("Check Now", .online(.checkNow), enabled: state.canCheckNow),
        ])
    }

    private static func logFolders(_ state: SettingsMenuState, wording: SystemWording) -> Entry {
        var entries: [Entry] = []
        for source in state.sources where source.isInUse {
            entries.append(.info("\(source.title): \(source.detail)"))
            entries.append(.item(
                "Choose \(source.title) Folder…",
                .changeSource(source.provider),
                enabled: state.canChangeSources
            ))
            if source.canRevoke {
                entries.append(.item(
                    "Revoke \(source.title) Access",
                    .revokeSource(source.provider),
                    enabled: state.canChangeSources
                ))
            }
            entries.append(.separator)
        }
        let available = state.sources.filter { !$0.isInUse }
        if !available.isEmpty {
            entries.append(.submenu(title: "Add Log Folder", entries: available.map {
                .item("\($0.title)…", .changeSource($0.provider), enabled: state.canChangeSources)
            }))
            entries.append(.separator)
        }
        entries.append(.item(wording.revealLocalData, .revealLocalData))
        return .submenu(title: "Log Folders", entries: entries)
    }

    /// Workload ▸ Break Reminders, Evening Wind-Down, Daily Limit ▸, Weekly Limit ▸, Working Days ▸.
    package static func workload(_ state: WorkloadMenuState, calendar: Calendar = .current) -> Entry {
        let settings = state.settings
        let daily: [Entry] = [.item(
            "Auto (\(WorkloadResearch.dailySpanLimitMinutes / 60)h)",
            .workload(.dailyLimit(nil)),
            checked: settings.dailyLimitHours == nil
        )] + WorkloadSettings.dailyLimitChoices.map {
            .item("\($0)h", .workload(.dailyLimit($0)), checked: settings.dailyLimitHours == $0)
        }
        let weekly: [Entry] = WorkloadSettings.weeklyLimitChoices.map {
            .item("\($0)h", .workload(.weeklyLimit($0)), checked: settings.weeklyLimitHours == $0)
        }
        // Listed from the locale's first weekday, like the weeks the guard adds up.
        let ordered = WorkWeekday.allCases.sorted {
            ($0.rawValue % 7 + 1 - calendar.firstWeekday + 7) % 7 < ($1.rawValue % 7 + 1 - calendar.firstWeekday + 7) % 7
        }
        let days: [Entry] = ordered.map { day in
            .item(
                calendar.standaloneWeekdaySymbols[day.rawValue % 7],
                .workload(.toggleWorkingDay(day)),
                checked: settings.workingDays.contains(day),
                // The last working day cannot be turned off.
                enabled: settings.workingDays != [day]
            )
        }
        return .submenu(title: "Workload", entries: [
            .item("Break Reminders", .workload(.toggleBreakReminders), checked: settings.breakReminders),
            .item("Evening Wind-Down", .workload(.toggleEveningWindDown), checked: settings.eveningWindDown),
            .separator,
            .submenu(title: "Daily Limit", detail: settings.dailyLimitHours.map { "\($0)h" } ?? "Auto", entries: daily),
            .submenu(title: "Weekly Limit", detail: "\(settings.weeklyLimitHours)h", entries: weekly),
            .submenu(title: "Working Days", entries: days),
        ])
    }

    /// Notifications ▸ Break & Workload Reminders, Tracking Problems, New Unpriced Models, Weekly Insight,
    /// New Versions, API Equivalent Above ▸.
    package static func notifications(_ state: NotificationsMenuState, wording: SystemWording) -> Entry {
        func toggle(_ title: String, _ command: SettingsMenuCommand, on: Bool) -> Entry {
            .item(
                title,
                command,
                checked: on,
                enabled: state.available || on,
                help: state.available ? nil : wording.notificationsUnavailable
            )
        }
        let current = state.alerts.spendThreshold
        var thresholds: [Entry] = [.item("Off", .alerts(.spendThreshold(nil)), checked: current == nil)]
        thresholds += SpendThreshold.choices(in: state.currency).map {
            .item(
                AlertPresentation.thresholdTitle($0),
                .alerts(.spendThreshold($0)),
                checked: $0 == current,
                enabled: state.available
            )
        }
        // A threshold chosen in another currency stays listed, so it can be seen and replaced.
        if let current, !SpendThreshold.choices(in: state.currency).contains(current) {
            thresholds.append(.item(
                AlertPresentation.thresholdTitle(current),
                .alerts(.spendThreshold(current)),
                checked: true
            ))
        }
        var entries: [Entry] = [
            toggle("Break & Workload Reminders", .workload(.toggleNotifications), on: state.workloadReminders),
            .separator,
            toggle(AlertKind.trackingStopped.menuTitle, .alerts(.toggle(.trackingStopped)), on: state.alerts.trackingProblems),
            toggle(AlertKind.unpricedModel.menuTitle, .alerts(.toggle(.unpricedModel)), on: state.alerts.unpricedModels),
            toggle(AlertKind.weeklyInsight.menuTitle, .alerts(.toggle(.weeklyInsight)), on: state.alerts.weeklyInsights),
            toggle(AlertKind.newVersion.menuTitle, .alerts(.toggle(.newVersion)), on: state.alerts.newVersions),
            .submenu(
                title: AlertKind.spendThreshold.menuTitle,
                detail: current.map(AlertPresentation.thresholdTitle) ?? "Off",
                entries: thresholds
            ),
        ]
        if state.denied, let refused = wording.notificationsRefused {
            entries += [.separator, .info(refused.explanation), .item(refused.openSettings, .openNotificationSettings)]
        }
        return .submenu(title: "Notifications", entries: entries)
    }

    private static func discord(_ state: SettingsMenuState, wording: SystemWording) -> [Entry] {
        var entries: [Entry] = [.item(
            wording.shareOnDiscord,
            .toggleDiscord,
            checked: state.discordEnabled,
            enabled: (state.discordAvailable || state.discordEnabled) && !state.isLocked,
            help: state.discordAvailable ? nil : "Unavailable in this build"
        )]
        if let status = state.discordStatus {
            entries.append(.info("  Discord: \(status)"))
        }
        if state.offersDiscordRetry {
            entries.append(.item("Retry Discord", .retryDiscord))
        }
        return entries
    }
}
