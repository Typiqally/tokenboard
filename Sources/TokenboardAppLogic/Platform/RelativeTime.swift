import Foundation

/// How long ago a moment was, in words: `5m ago` or `5 minutes ago`.
enum RelativeTime {
    enum Style {
        case abbreviated
        case full
    }

    static func text(_ date: Date, relativeTo reference: Date, style: Style) -> String {
        #if canImport(Darwin)
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = style == .abbreviated ? .abbreviated : .full
        return formatter.localizedString(for: date, relativeTo: reference)
        #else
        return english(date, relativeTo: reference, style: style)
        #endif
    }

    /// For systems whose Foundation has no relative formatter, in the words macOS uses in English.
    static func english(_ date: Date, relativeTo reference: Date, style: Style) -> String {
        let units: [(seconds: Int, short: String, name: String)] = [
            (31_536_000, "y", "year"), (2_592_000, "mo", "month"), (604_800, "w", "week"), (86_400, "d", "day"),
            (3_600, "h", "hour"), (60, "m", "minute"), (1, "s", "second"),
        ]
        let seconds = Int(date.timeIntervalSince(reference))
        let unit = units.first { abs(seconds) >= $0.seconds } ?? units[units.count - 1]
        let count = abs(seconds) / unit.seconds
        let words = switch style {
        case .abbreviated: "\(count)\(unit.short)"
        case .full: "\(count) \(unit.name)\(count == 1 ? "" : "s")"
        }
        return seconds < 0 ? "\(words) ago" : "in \(words)"
    }
}
