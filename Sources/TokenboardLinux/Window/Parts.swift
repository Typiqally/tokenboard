import CGtk
import TokenboardAppLogic
import TokenboardCore

/// Pieces that several pages are made of.
@MainActor
enum Parts {
    static func headline(_ text: String) -> Widget { .label(text, style: "headline").aligned(GTK_ALIGN_START) }

    static func message(_ text: String) -> Widget { .paragraph(text, style: "quiet") }

    /// A quiet name with its value at the other edge.
    static func fact(_ title: String, _ value: [Widget]) -> Widget {
        .row(spacing: 8, [.label(title, style: "quiet"), .spacer()] + value)
    }

    /// `+1.36K −508` in green and orange; nothing when the lines are unknown, `0 lines` when nothing changed.
    static func lines(_ lines: WorkdayLinesPresentation) -> [Widget] {
        guard let added = lines.addedTitle, let removed = lines.removedTitle else { return [] }
        guard lines.hasChanges else { return [.label("0 lines")] }
        return [.row(spacing: 5, [.label(added, style: "added"), .label(removed, style: "removed")])]
    }
}

/// The names of the desktop's icons for what the shared code calls by Apple's names.
enum Icons {
    static let names = [
        "cup.and.saucer": "alarm-symbolic",
        "moon": "weather-clear-night-symbolic",
        "flag": "x-office-calendar-symbolic",
    ]

    static func name(_ symbol: String) -> String { names[symbol] ?? "dialog-information-symbolic" }
}
