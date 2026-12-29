import AppKit
import TokenboardCore

/// What ⚙︎ → Online Checks shows.
struct OnlineChecksMenuState: Equatable {
    var settings = OnlineCheckSettings.offline
    /// The notice has been answered; until then the choices wait there.
    var canChange = false
    var canCheckNow = false
    var status = "Unavailable in this build"
    var newVersion: ReleaseVersion?

    @MainActor
    static func make(_ online: OnlineCheckController, now: Date, calendar: Calendar) -> OnlineChecksMenuState {
        guard online.isAvailable else { return OnlineChecksMenuState() }
        return OnlineChecksMenuState(
            settings: online.isDisclosed ? online.settings : .offline,
            canChange: online.isDisclosed,
            canCheckNow: online.canCheck && !online.isChecking,
            status: status(
                isDisclosed: online.isDisclosed,
                isOffline: online.settings.isOffline,
                isChecking: online.isChecking,
                record: online.record,
                now: now,
                calendar: calendar
            ),
            newVersion: online.isDisclosed ? online.newVersion : nil
        )
    }

    static func status(
        isDisclosed: Bool,
        isOffline: Bool,
        isChecking: Bool,
        record: OnlineCheckRecord,
        now: Date,
        calendar: Calendar
    ) -> String {
        if !isDisclosed { return "Off until setup is finished" }
        if isOffline { return "Off, Tokenboard stays offline" }
        if isChecking { return "Checking GitHub…" }
        if record.failures > 0 {
            return "Last check failed, next \(time(record.nextDue(now: now), now: now, calendar: calendar))"
        }
        return record.lastSuccess.map { "Last checked \(time($0, now: now, calendar: calendar))" } ?? "Not checked yet"
    }

    /// `at 14:05` today, `on 28 Dec at 14:05` otherwise, in the user's own format.
    private static func time(_ date: Date, now: Date, calendar: Calendar) -> String {
        var clock = Date.FormatStyle(date: .omitted, time: .shortened)
        clock.timeZone = calendar.timeZone
        guard !calendar.isDate(date, inSameDayAs: now) else { return "at \(date.formatted(clock))" }
        var day = Date.FormatStyle().day().month(.abbreviated)
        day.timeZone = calendar.timeZone
        return "on \(date.formatted(day)) at \(date.formatted(clock))"
    }
}

extension SettingsMenuBuilder {
    /// Online Checks ▸ Update Prices, Check for New Versions, Check Now.
    func onlineChecksSubmenu(_ state: OnlineChecksMenuState) -> NSMenuItem {
        submenu("Online Checks", detail: state.settings.isOffline ? "Off" : nil, items: [
            info("About once a day, from Tokenboard’s GitHub page"),
            info("Sends nothing about you or your usage"),
            .separator(),
            item("Update Prices", .online(.togglePrices), checked: state.settings.updatesPrices, enabled: state.canChange),
            item(
                "Check for New Versions",
                .online(.toggleNewVersions),
                checked: state.settings.checksForNewVersions,
                enabled: state.canChange
            ),
            .separator(),
            info(state.status),
            item("Check Now", .online(.checkNow), enabled: state.canCheckNow),
        ])
    }
}
