import Foundation
import TokenboardCore

/// Commands the tray icon's menu sends.
package enum TrayMenuCommand: Equatable, Sendable {
    /// `nil` opens the front page.
    case open(PopoverPage?)
    case refresh
    case quit
}

/// The menu of a tray icon that the desktop draws itself, as on Linux: today's answers in words, each a click away
/// from its page.
package enum TrayMenu {
    package typealias Entry = MenuEntry<TrayMenuCommand>

    package static func entries(
        _ presentation: WorkdayPopoverPresentation,
        workload: WorkloadPresentation?
    ) -> [Entry] {
        let answers: [Entry] = switch presentation.content {
        case let .loading(title, _): [.item(title, .open(nil))]
        case .failed: [.item("Usage unavailable", .open(nil))]
        case let .ready(day): self.answers(day, workload: workload)
        }
        return answers + [
            .separator,
            .item("Open Tokenboard", .open(nil)),
            .item("Refresh", .refresh),
            .item("Quit Tokenboard", .quit),
        ]
    }

    private static func answers(_ day: WorkdayDayPresentation, workload: WorkloadPresentation?) -> [Entry] {
        var entries: [Entry] = [.item("\(day.focusTitle) estimated focus", .open(nil))]
        if let nudge = workload?.banner?.rowTitle ?? workload?.blockLine?.rowTitle {
            entries.append(.item(nudge, .open(nil)))
        }
        entries.append(.separator)
        entries.append(topic(.usage, "\(day.compactTokenTitle), \(day.compactAPIValueTitle)", details: (day.models?.rows ?? []).map {
            "\($0.name): \($0.tokenTitle), \($0.costTitle)"
        }))
        entries.append(topic(
            .projects,
            [day.projectsSummary.detail, day.projectsSummary.value].compactMap { $0 }.joined(separator: " "),
            details: projects(day.projects)
        ))
        let lines = day.lines.hasChanges
            ? [day.lines.addedTitle, day.lines.removedTitle].compactMap { $0 }.joined(separator: " ")
            : nil
        entries.append(topic(
            .output,
            [day.outputSummary, lines].compactMap { $0 }.joined(separator: ", "),
            details: [
                day.toolCallCountTitle.map { "Tool calls: \($0)" },
                lines.map { "Lines \(day.lines.caption): \($0)" },
            ].compactMap { $0 }
        ))
        entries.append(topic(
            .week,
            workload?.week.value ?? "",
            details: workload.map { [capitalized($0.week.detail), $0.week.warning, $0.pace.label].compactMap { $0 } } ?? []
        ))
        return entries
    }

    /// One line when there is nothing below it, a submenu otherwise.
    private static func topic(_ page: PopoverPage, _ value: String, details: [String]) -> Entry {
        let title = value.isEmpty ? page.title : "\(page.title): \(value)"
        guard !details.isEmpty else { return .item(title, .open(page)) }
        let open = page == .week ? "Open This Week" : "Open \(page.title)"
        return .submenu(title: title, entries: details.map { .item($0, .open(page)) } + [.item(open, .open(page))])
    }

    private static func projects(_ projects: WorkdayProjectsPresentation) -> [String] {
        guard case let .rows(_, rows) = projects else { return [] }
        return rows.map { "\($0.name): \($0.focusTitle), \($0.tokenTitle)" }
    }

    private static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// What a tray icon says on hover, where the desktop shows no text beside it: the chosen value, then the others.
package struct TrayToolTip: Equatable, Sendable {
    package let title: String
    package let body: String

    package init(title: String, body: String) {
        self.title = title
        self.body = body
    }

    package static func make(_ presentation: WorkdayPopoverPresentation, value: MenuBarValue) -> TrayToolTip {
        switch presentation.content {
        case let .loading(title, detail): return TrayToolTip(title: title, body: detail)
        case let .failed(message, _): return TrayToolTip(title: "Usage unavailable", body: message)
        case let .ready(day):
            let values = [
                (MenuBarValue.focusTime, "\(day.focusTitle) estimated focus"),
                (.tokens, "\(day.compactTokenTitle) tokens"),
                (.apiValue, day.compactAPIValueTitle),
            ]
            return TrayToolTip(
                title: values.first { $0.0 == value }?.1 ?? "Tokenboard",
                body: values.filter { $0.0 != value }.map(\.1).joined(separator: ", ")
            )
        }
    }
}
