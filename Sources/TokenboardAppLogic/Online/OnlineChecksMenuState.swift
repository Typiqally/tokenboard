import Foundation
import TokenboardCore

/// What ⚙︎ → Online Checks shows.
package struct OnlineChecksMenuState: Equatable {
    package var settings = OnlineCheckSettings.offline
    /// The notice has been answered; until then the choices wait there.
    package var canChange = false
    package var canCheckNow = false
    package var status = "Unavailable in this build"
    package var newVersion: ReleaseVersion?

    @MainActor
    package static func make(_ online: OnlineCheckController, now: Date, calendar: Calendar) -> OnlineChecksMenuState {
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

    package static func status(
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
