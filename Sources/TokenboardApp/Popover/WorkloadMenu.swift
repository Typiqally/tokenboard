import AppKit
import TokenboardCore

/// What ⚙︎ → Workload shows.
struct WorkloadMenuState: Equatable {
    let settings: WorkloadSettings
    /// Notifications need the app bundle; a bare development binary cannot post them.
    let notificationsAvailable: Bool
    let notificationsDenied: Bool

    @MainActor
    static func make(_ controller: WorkloadGuardController) -> WorkloadMenuState {
        WorkloadMenuState(
            settings: controller.settings,
            notificationsAvailable: controller.notificationsAvailable,
            notificationsDenied: controller.notificationsDenied
        )
    }
}

extension SettingsMenuBuilder {
    /// Workload ▸ Break Reminders · Evening Wind-Down · Daily Limit ▸ · Weekly Limit ▸ · Notifications ·
    /// Working Days ▸.
    func workloadSubmenu(_ state: WorkloadMenuState) -> NSMenuItem {
        let settings = state.settings
        let daily = [item(
            "Auto (\(WorkloadResearch.dailySpanLimitMinutes / 60)h)",
            .workload(.dailyLimit(nil)),
            checked: settings.dailyLimitHours == nil
        )] + WorkloadSettings.dailyLimitChoices.map {
            item("\($0)h", .workload(.dailyLimit($0)), checked: settings.dailyLimitHours == $0)
        }
        let weekly = WorkloadSettings.weeklyLimitChoices.map {
            item("\($0)h", .workload(.weeklyLimit($0)), checked: settings.weeklyLimitHours == $0)
        }
        let calendar = Calendar.current
        let symbols = calendar.standaloneWeekdaySymbols
        // Listed from the locale's first weekday, like the weeks the guard adds up.
        let ordered = WorkWeekday.allCases.sorted {
            ($0.rawValue % 7 + 1 - calendar.firstWeekday + 7) % 7 < ($1.rawValue % 7 + 1 - calendar.firstWeekday + 7) % 7
        }
        let days = ordered.map { day in
            let title = symbols[day.rawValue % 7]
            let isOnlyWorkingDay = settings.workingDays == [day]
            return item(
                title,
                .workload(.toggleWorkingDay(day)),
                checked: settings.workingDays.contains(day),
                enabled: !isOnlyWorkingDay
            )
        }
        let notifications = item(
            "Notifications",
            .workload(.toggleNotifications),
            checked: settings.notifications,
            enabled: state.notificationsAvailable || settings.notifications
        )
        if !state.notificationsAvailable { notifications.toolTip = "Available in the Tokenboard app" }
        var items = [
            item("Break Reminders", .workload(.toggleBreakReminders), checked: settings.breakReminders),
            item("Evening Wind-Down", .workload(.toggleEveningWindDown), checked: settings.eveningWindDown),
            .separator(),
            submenu("Daily Limit", detail: settings.dailyLimitHours.map { "\($0)h" } ?? "Auto", items: daily),
            submenu("Weekly Limit", detail: "\(settings.weeklyLimitHours)h", items: weekly),
            submenu("Working Days", items: days),
            .separator(),
            notifications,
        ]
        if state.notificationsDenied {
            items.append(info("  Allow Tokenboard in System Settings → Notifications"))
        }
        return submenu("Workload", items: items)
    }
}
