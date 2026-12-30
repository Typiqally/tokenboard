import CGtk
import TokenboardAppLogic
import TokenboardCore

/// The answer first: focus and the day, a nudge when there is one, then one row per topic.
@MainActor
final class FrontPage {
    private struct Hero: Equatable {
        let focus: String
        let detail: String
        let note: String?
        let spoken: String
    }

    private enum Nudge: Equatable {
        case banner(WorkloadBannerPresentation)
        case block(WorkloadBlockLinePresentation)
    }

    let widget = Widget.column()
    private let charts: Charts
    private let hero: Section<Hero>
    private let timeline: Section<WorkdayTimeline>
    private let nudge: Section<Nudge>
    private var rows: [PopoverPage: TopicRow] = [:]
    private let day: Widget

    init(
        theme: Theme,
        open: @escaping @MainActor (PopoverPage) -> Void,
        performNudge: @escaping @MainActor (WorkloadNudgeKind) -> Void
    ) {
        let charts = Charts(theme: theme)
        self.charts = charts
        hero = Section(tb_group_new(GTK_ORIENTATION_VERTICAL, 0).styled("inset")) { hero in
            [
                .label(hero.focus, style: "hero").aligned(GTK_ALIGN_START),
                .label(hero.detail),
            ] + (hero.note.map { [.paragraph($0, style: "quiet")] } ?? [])
        }
        hero.widget.tip(WorkdayPopoverPresentation.densityWeightHelp)
        timeline = Section(.column(spacing: 7)) { [charts.timeline($0), charts.hours($0.marks)] }
        day = .button(timeline.widget, style: "flat day") { open(.pace) }
        nudge = Section(.row(spacing: 10, style: "inset")) { Self.nudge($0, perform: performNudge) }
        widget.append(hero.widget)
        widget.append(day)
        widget.append(nudge.widget.sized(height: 28))
        let topics = Widget.column([.row(style: "hairline")], style: "topics")
        let icons: [(PopoverPage, Widget)] = [
            (.usage, charts.coin()), (.projects, .icon("folder-symbolic", style: "quiet")),
            (.output, .icon("tokenboard-checklist-symbolic", style: "quiet")),
            (.week, .icon("x-office-calendar-symbolic", style: "quiet")),
        ]
        for (page, icon) in icons {
            let row = TopicRow(page: page, icon: icon, charts: charts) { open(page) }
            rows[page] = row
            topics.append(row.button)
        }
        widget.append(topics)
    }

    func show(_ day: WorkdayDayPresentation, _ presentation: WorkdayPopoverPresentation, workload: WorkloadPresentation?) {
        let detail = day.focusDetail.map { "Estimated focus, \($0)" } ?? "Estimated focus"
        hero.show(Hero(focus: day.focusTitle, detail: detail, note: day.focusNote, spoken: day.focusAccessibilityTitle))
        hero.widget.named(day.focusAccessibilityTitle)
        timeline.show(day.timeline)
        self.day.named(Self.spoken(day))
        nudge.show(workload?.banner.map(Nudge.banner) ?? workload?.blockLine.map(Nudge.block))

        rows[.usage]?.show(.init(
            quiet: day.compactTokenTitle, value: day.compactAPIValueTitle, caution: day.pricingWarning
        ))
        rows[.projects]?.show(.init(quiet: day.projectsSummary.detail, value: day.projectsSummary.value))
        rows[.output]?.show(.init(
            quiet: day.outputSummary ?? (day.lines.addedTitle == nil ? "—" : nil), lines: day.lines
        ))
        rows[.week]?.show(.init(
            value: workload?.week.value,
            isWarning: workload?.week.warning != nil,
            spokenValue: workload?.week.accessibilityLabel,
            note: presentation.insights?.note,
            week: presentation.week
        ))
    }

    func focus(_ page: PopoverPage) {
        gtk_widget_grab_focus(rows[page]?.button ?? day)
    }

    private static func spoken(_ day: WorkdayDayPresentation) -> String {
        var parts = [day.timeline.accessibilityTitle]
        if !day.densityLegend.isEmpty { parts.append(day.densityLegend.map(\.title).joined(separator: ", ")) }
        if let baseline = day.densityBaselineTitle { parts.append(baseline) }
        return (parts + ["Open Pace"]).joined(separator: ". ")
    }

    private static func nudge(
        _ nudge: Nudge,
        perform: @escaping @MainActor (WorkloadNudgeKind) -> Void
    ) -> [Widget] {
        switch nudge {
        case let .banner(banner):
            let text = Widget.paragraph(banner.rowTitle).named(banner.accessibilityLabel)
            return [
                .icon(Icons.name(banner.symbol), style: "warning"),
                text.tip("\(banner.title). \(banner.message)"),
                .button(.label(banner.actionTitle), style: "pill") { perform(banner.kind) }
                    .aligned(nil, GTK_ALIGN_CENTER),
            ]
        case let .block(line):
            return [
                .icon("tokenboard-clock-symbolic", size: 14, style: "quiet"),
                .paragraph(line.rowTitle, style: "quiet").named(line.accessibilityLabel).tip(line.text),
            ]
        }
    }
}

/// A topic with its value today; the whole row opens its page.
@MainActor
final class TopicRow {
    struct Value: Equatable {
        var quiet: String?
        var value: String?
        var isWarning = false
        /// Said instead of `value`.
        var spokenValue: String?
        var caution: String?
        var lines: WorkdayLinesPresentation?
        /// A dot says that something changed unusually.
        var note: WorkdayInsightNote?
        var week: [WorkdayStripDay] = []
    }

    let button: Widget
    private let title: String
    private let content: Section<Value>

    init(page: PopoverPage, icon: Widget, charts: Charts, open: @escaping @MainActor () -> Void) {
        title = page.title
        content = Section(Widget.row(spacing: 7).filling()) { Self.content(page.title, $0, charts) }
        button = .button(
            .row(spacing: 11, [icon, content.widget, .icon("go-next-symbolic", size: 10, style: "quiet")]),
            style: "flat line", open
        )
    }

    func show(_ value: Value) {
        content.show(value)
        let spoken = [
            value.quiet, value.spokenValue ?? value.value, value.caution,
            value.lines.flatMap { $0.addedTitle == nil ? nil : $0.accessibilityLabel }, value.note?.text,
        ]
        button.named(([title] + spoken.compactMap { $0 }).joined(separator: ", "))
        button.tip(value.note?.text ?? value.caution)
    }

    private static func content(_ title: String, _ value: Value, _ charts: Charts) -> [Widget] {
        var widgets: [Widget] = [.label(title)]
        if let note = value.note {
            widgets.append(charts.dot(6) { $0.note(note.tone, charts.theme.densityColors) })
        }
        widgets.append(value.quiet.map { .flexibleLabel($0, style: "quiet", xalign: 1) } ?? .spacer())
        if let text = value.value { widgets.append(.label(text, style: value.isWarning ? "warning" : nil)) }
        if value.caution != nil { widgets.append(.icon("dialog-warning-symbolic", size: 12, style: "quiet")) }
        if let lines = value.lines { widgets += Parts.lines(lines) }
        if !value.week.isEmpty { widgets.append(charts.miniWeek(value.week)) }
        return widgets
    }
}

extension Palette {
    func note(_ tone: WorkdayInsightNote.Tone, _ scheme: DensityColorScheme) -> Ink {
        switch tone {
        case .warning: warning
        case .positive: density(.dense, scheme)
        case .neutral: quietText
        }
    }
}
