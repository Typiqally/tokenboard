import AppKit
import TokenboardCore

/// What ⚙︎ → Notifications shows.
struct NotificationsMenuState: Equatable {
    let workloadReminders: Bool
    let alerts: AlertSettings
    /// Notifications need the app bundle; a bare development binary cannot post them.
    let available: Bool
    let denied: Bool
    /// Threshold presets are offered in the currency the popover shows.
    let currency: DisplayCurrency

    static let unavailable = NotificationsMenuState(
        workloadReminders: false,
        alerts: .default,
        available: false,
        denied: false,
        currency: .usd
    )

    @MainActor
    static func make(_ model: AppModel) -> NotificationsMenuState {
        NotificationsMenuState(
            workloadReminders: model.workload.settings.notifications,
            alerts: model.alerts.settings,
            available: model.notifications.isAvailable,
            denied: model.notifications.denied,
            currency: model.selectedDisplayCurrency
        )
    }
}

extension SettingsMenuBuilder {
    /// Notifications ▸ Break & Workload Reminders, Tracking Problems, New Unpriced Models, Weekly Insight,
    /// New Versions, API Equivalent Above ▸.
    func notificationsSubmenu(_ state: NotificationsMenuState) -> NSMenuItem {
        func toggle(_ title: String, _ command: SettingsMenuCommand, on: Bool) -> NSMenuItem {
            let option = item(title, command, checked: on, enabled: state.available || on)
            if !state.available { option.toolTip = "Available in the Tokenboard app" }
            return option
        }
        let current = state.alerts.spendThreshold
        var thresholds = [item("Off", .alerts(.spendThreshold(nil)), checked: current == nil)]
        thresholds += SpendThreshold.choices(in: state.currency).map {
            item(AlertPresentation.thresholdTitle($0), .alerts(.spendThreshold($0)), checked: $0 == current,
                 enabled: state.available)
        }
        // A threshold chosen in another currency stays listed, so it can be seen and replaced.
        if let current, !SpendThreshold.choices(in: state.currency).contains(current) {
            thresholds.append(item(AlertPresentation.thresholdTitle(current), .alerts(.spendThreshold(current)), checked: true))
        }
        var items = [
            toggle("Break & Workload Reminders", .workload(.toggleNotifications), on: state.workloadReminders),
            .separator(),
            toggle(AlertKind.trackingStopped.menuTitle, .alerts(.toggle(.trackingStopped)), on: state.alerts.trackingProblems),
            toggle(AlertKind.unpricedModel.menuTitle, .alerts(.toggle(.unpricedModel)), on: state.alerts.unpricedModels),
            toggle(AlertKind.weeklyInsight.menuTitle, .alerts(.toggle(.weeklyInsight)), on: state.alerts.weeklyInsights),
            toggle(AlertKind.newVersion.menuTitle, .alerts(.toggle(.newVersion)), on: state.alerts.newVersions),
            submenu(
                AlertKind.spendThreshold.menuTitle,
                detail: current.map(AlertPresentation.thresholdTitle) ?? "Off",
                items: thresholds
            ),
        ]
        if state.denied {
            items.append(.separator())
            items.append(info("macOS doesn’t allow Tokenboard’s notifications"))
            items.append(item("Allow in System Settings…", .openNotificationSettings))
        }
        return submenu("Notifications", items: items)
    }
}
