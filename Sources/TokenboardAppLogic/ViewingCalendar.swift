import Foundation

/// The single source of the calendar every day and hour is cut in: the zone the Mac is in right now.
package enum ViewingCalendar {
    /// Foundation caches the system zone, so the cache is dropped first; otherwise a zone change would only take
    /// effect after a relaunch.
    package static func current() -> Calendar {
        NSTimeZone.resetSystemTimeZone()
        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current
        return calendar
    }
}
