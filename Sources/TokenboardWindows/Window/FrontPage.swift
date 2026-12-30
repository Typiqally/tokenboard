import CWindowsUI
import TokenboardAppLogic
import TokenboardCore

/// The answer first: focus and the day, a nudge when there is one, then one row per topic.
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
        var views = [hero(day), timeline(day)]
        if let nudge = nudge(workload) { views.append(nudge) }
        let rows = Self.topics.map { topic($0, value($0, day, week, note, workload)) }
        views.append(Column(padding: Edges(top: 12, left: 8, bottom: 8, right: 8), [
            parts.line(inset: Edges(top: 0, left: 12, bottom: 7, right: 12)),
        ] + rows))
        return Column(views)
    }

    private func hero(_ day: WorkdayDayPresentation) -> View {
        let focus = Label(day.focusTitle, .hero, parts.palette.text)
        let detail = day.focusDetail.map { "Estimated focus, \($0)" } ?? "Estimated focus"
        var views: [View] = [Column(padding: Edges(left: -2), [focus]), parts.label(detail)]
        if let note = day.focusNote { views.append(parts.message(note)) }
        return Column(padding: Edges(horizontal: 20), views)
            .named(day.focusAccessibilityTitle, as: tbw_role_heading).helped(WorkdayPopoverPresentation.densityWeightHelp)
    }

    private func timeline(_ day: WorkdayDayPresentation) -> View {
        let content = Column(spacing: 8, [charts.timeline(day.timeline), charts.hours(day.timeline.marks)])
        let button = Button(
            Self.key(.pace), name: Self.spoken(day), parts.rowLook(), padding: Edges(top: 10, left: 12, bottom: 10, right: 12),
            content
        ) { open(.pace) }
        return Column(padding: Edges(top: 8, left: 8, right: 8), [button])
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
                Symbol(.init(shared: banner.symbol), 16, parts.palette.warning),
                parts.paragraph(banner.rowTitle).growing().named(banner.accessibilityLabel, as: tbw_role_text)
                    .helped("\(banner.title). \(banner.message)"),
                parts.button("nudge", banner.actionTitle, height: 28) { performNudge(banner.kind) },
            ]
        } else if let line = workload?.blockLine {
            views = [
                Symbol(.clock, 16, parts.palette.quietText),
                parts.message(line.rowTitle).growing().named(line.accessibilityLabel, as: tbw_role_text).helped(line.text),
            ]
        } else {
            return nil
        }
        return Column(padding: Edges(top: 4), [Row(spacing: 10, padding: Edges(horizontal: 20), height: 28, views)])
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

    private func icon(_ page: PopoverPage) -> View {
        let ink = parts.palette.quietText
        return switch page {
        case .usage: parts.coin()
        case .projects: Symbol(.folder, 16, ink)
        case .output: Symbol(.list, 16, ink)
        case .pace, .week: Symbol(.calendar, 16, ink)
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
            padding: Edges(horizontal: 12), height: 40,
            Row(spacing: 12, [icon(page), Row(spacing: 8, views).growing(), Symbol(.forward, 10, parts.palette.quietText)])
        ) { open(page) }.helped(value.note?.text ?? value.caution)
    }
}
