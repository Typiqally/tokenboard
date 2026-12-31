import CWindowsUI
import TokenboardAppLogic
import TokenboardCore

/// The answer first: the headline and the day, a nudge when there is one, then one row per topic.
@MainActor
struct FrontPage {
    static let topics: [PopoverPage] = [.usage, .projects, .output, .week]
    /// The button that opens a page, to come back to.
    static func key(_ page: PopoverPage) -> String { "page.\(page.rawValue)" }

    let parts: Parts
    let charts: Charts
    let open: @MainActor (PopoverPage) -> Void
    let performNudge: @MainActor (WorkloadNudgeKind) -> Void

    func view(_ day: WorkdayDayPresentation, _ week: [WorkdayStripDay], _ note: WorkdayInsightNote?, _ workload: WorkloadPresentation?) -> View {
        var views = [hero(day.headline), timeline(day)]
        if let nudge = nudge(workload) { views.append(nudge) }
        let rows = Self.topics.map { topic($0, value($0, day, week, note, workload)) }
        views.append(Column(padding: Edges(left: 10, bottom: 10, right: 10), [
            parts.line(inset: Edges(top: 12, left: 10, bottom: 6, right: 10)),
        ] + rows))
        return Column(views)
    }

    private func hero(_ headline: WorkdayHeadline) -> View {
        let title = Label(headline.title, .hero, parts.palette.text)
        var views: [View] = [Column(padding: Edges(top: 1, left: -2), [title]), parts.label(headline.caption)]
        if let note = headline.note { views.append(parts.message(note)) }
        return Column(padding: Edges(horizontal: Look.inset), views)
            .named(headline.accessibilityTitle, as: tbw_role_heading).helped(headline.help)
    }

    private func timeline(_ day: WorkdayDayPresentation) -> View {
        let content = Column(spacing: 8, [charts.timeline(day.timeline), charts.hours(day.timeline.marks)])
        let button = Button(
            Self.key(.pace), name: Self.spoken(day), parts.rowLook(), padding: Edges(top: 8, left: 10, bottom: 12, right: 10),
            content
        ) { open(.pace) }
        return Column(padding: Edges(top: 10, left: 10, right: 10), [button])
    }

    private static func spoken(_ day: WorkdayDayPresentation) -> String {
        var parts = [day.timeline.accessibilityTitle]
        if !day.densityLegend.isEmpty { parts.append(day.densityLegend.map(\.title).joined(separator: ", ")) }
        if let baseline = day.densityBaselineTitle { parts.append(baseline) }
        return (parts + ["Open Pace"]).joined(separator: ". ")
    }

    private func nudge(_ workload: WorkloadPresentation?) -> View? {
        let views: [View]
        if let banner = workload?.banner {
            views = [
                Symbol(LookIcon(symbol: banner.symbol), parts.palette.warningMark),
                parts.paragraph(banner.rowTitle).growing().named(banner.accessibilityLabel, as: tbw_role_text)
                    .helped("\(banner.title). \(banner.message)"),
                parts.pill("nudge", banner.actionTitle) { performNudge(banner.kind) },
            ]
        } else if let line = workload?.blockLine {
            views = [
                Symbol(.clock, parts.palette.quietText),
                parts.message(line.rowTitle).growing().named(line.accessibilityLabel, as: tbw_role_text).helped(line.text),
            ]
        } else {
            return nil
        }
        return Column(padding: Edges(top: 4), [Row(spacing: 8, padding: Edges(horizontal: Look.inset), height: Look.pillHeight, views)])
    }

    // MARK: Topics

    private struct Value {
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

    private func value(
        _ page: PopoverPage, _ day: WorkdayDayPresentation, _ week: [WorkdayStripDay], _ note: WorkdayInsightNote?,
        _ workload: WorkloadPresentation?
    ) -> Value {
        switch page {
        case .pace: Value()
        case .usage: Value(quiet: day.compactTokenTitle, value: day.compactAPIValueTitle, caution: day.pricingWarning)
        case .projects: Value(quiet: day.projectsSummary.detail, value: day.projectsSummary.value)
        case .output: Value(quiet: day.outputSummary ?? (day.lines.addedTitle == nil ? "—" : nil), lines: day.lines)
        case .week: Value(
            value: workload?.week.value, isWarning: workload?.week.warning != nil,
            spokenValue: workload?.week.accessibilityLabel, note: note, week: week
        )
        }
    }

    private static func icon(_ page: PopoverPage) -> LookIcon {
        switch page {
        case .pace: .clock
        case .usage: .usage
        case .projects: .projects
        case .output: .output
        case .week: .week
        }
    }

    private func topic(_ page: PopoverPage, _ value: Value) -> View {
        var views: [View] = [parts.label(page.title)]
        if let note = value.note { views.append(parts.dot(6, parts.palette.note(note.tone, parts.scheme))) }
        views.append(value.quiet.map { Label($0, .body, parts.palette.quietText, trailing: true).growing() } ?? Spacer())
        if let text = value.value {
            views.append(Label(text, .body, value.isWarning ? parts.palette.warning : parts.palette.text))
        }
        if value.caution != nil { views.append(parts.warningMark()) }
        if let lines = value.lines.flatMap(parts.lines) { views.append(lines) }
        if !value.week.isEmpty { views.append(charts.miniWeek(value.week)) }

        let spoken = [
            page.title, value.quiet, value.spokenValue ?? value.value, value.caution,
            value.lines.flatMap { $0.addedTitle == nil ? nil : $0.accessibilityLabel }, value.note?.text,
        ]
        return Button(
            Self.key(page), name: spoken.compactMap { $0 }.joined(separator: ", "), parts.rowLook(),
            padding: Edges(horizontal: Look.rowInset), height: Look.topicRowHeight,
            Row(spacing: 10, [Symbol(Self.icon(page), parts.palette.quietText), Row(spacing: 7, views).growing(), Symbol(.forward, parts.palette.quietText, size: 10)])
        ) { open(page) }.helped(value.note?.text ?? value.caution)
    }
}
