import CWindowsUI
import TokenboardAppLogic
import TokenboardCore

/// The five pages behind the front page.
@MainActor
struct Pages {
    let parts: Parts
    let charts: Charts
    let selectDay: @MainActor (Int) -> Void
    let trackProjects: @MainActor () -> Void

    func view(
        _ page: PopoverPage, _ day: WorkdayDayPresentation, _ presentation: WorkdayPopoverPresentation,
        _ workload: WorkloadPresentation?
    ) -> View {
        let content = switch page {
        case .pace: pace(day, workload?.pace)
        case .usage: usage(day)
        case .projects: projects(day)
        case .output: output(day)
        case .week: week(presentation.week, workload?.week, presentation.insights)
        }
        return Column(padding: Edges(top: 4, left: 20, bottom: 20, right: 20), [content])
    }

    // MARK: Pace

    private func pace(_ day: WorkdayDayPresentation, _ pace: WorkloadPacePresentation?) -> View {
        var top: [View] = [parts.heading(day.paceTitle, .headline)]
        if !day.densityLegend.isEmpty {
            top.append(Row(spacing: 4, isEqual: true, day.densityLegend.map { item in
                Faded(item.hasMinutes ? 1 : 0.45, Column(spacing: 6, [
                    charts.densityBar(item.tier),
                    Column([parts.quiet(item.name, .caption), parts.label(item.durationTitle, .captionStrong)]),
                ])).named(item.title)
            }).helped(WorkdayPopoverPresentation.densityScaleHelp))
        }
        if let baseline = day.densityBaselineTitle { top.append(parts.paragraph(baseline, .caption, parts.palette.quietText)) }
        var views: [View] = [Column(spacing: 10, top)]
        if let pace { views.append(against(pace)) }
        var facts = [parts.fact("Focus blocks", day.blockCountTitle)]
        if let longest = day.longestBlockTitle { facts.append(parts.fact("Longest block", longest)) }
        views.append(Column(spacing: 10, facts))
        return Column(spacing: 20, views)
    }

    /// The day against the user's typical one and their limit.
    private func against(_ pace: WorkloadPacePresentation) -> View {
        let emphasis = pace.emphasis ?? ""
        var label: [View] = emphasis.isEmpty ? [] : [Label(emphasis, .body, parts.palette.warning)]
        label.append(parts.label(String(pace.label.dropFirst(emphasis.count))))
        return Column(spacing: 5, [
            Row(label),
            charts.meter(
                fill: pace.fillFraction, band: pace.bandFractions, isWarning: pace.isAboveTypical, limit: pace.limitFraction
            ),
            parts.paragraph(pace.detail, .caption, parts.palette.quietText),
        ]).named(pace.accessibilityLabel)
    }

    // MARK: Usage

    private func usage(_ day: WorkdayDayPresentation) -> View {
        var top: [View] = [
            parts.heading(day.apiValueTitle, .headline)
                .helped("What these tokens would cost at API prices, an estimate and not a bill"),
            parts.quiet(day.tokenTitle),
        ]
        if let warning = day.pricingWarning {
            // The tooltip's paragraphs, set close here.
            let text = parts.paragraph(warning.replacing("\n\n", with: "\n"), .caption, parts.palette.quietText)
            top.append(Row(spacing: 6, [Column(padding: Edges(top: 2), [parts.warningMark()]).placed(.start), text.growing()]))
        }
        guard let models = day.models?.rows else {
            return Column(spacing: 20, [Column(spacing: 4, top), parts.message(day.emptyMessage ?? "No model detail for this day.")])
        }
        return Column(spacing: 20, [Column(spacing: 4, top), Table(models.map(line), growing: 1, least: [16, 0, 0, 0, 0])])
    }

    private func line(_ model: WorkdayModelRow) -> Table.Line {
        let isPriced = model.warning == nil
        let cost = isPriced ? parts.label(model.costTitle) : parts.quiet(model.costTitle)
        return Table.Line(cells: [
            parts.logo(model.maker),
            model.maker == nil ? parts.quiet(model.name) : parts.label(model.name),
            parts.quiet(model.shareTitle, .caption).placed(.end),
            parts.quiet(model.tokenTitle).placed(.end),
            Row(spacing: 4, isPriced ? [cost] : [parts.warningMark(), cost]).placed(.end),
        ], help: model.help, spoken: model.accessibilityTitle)
    }

    // MARK: Projects

    private func projects(_ day: WorkdayDayPresentation) -> View {
        switch day.projects {
        case .hidden:
            // A day with tokens hides its projects only until their detail has been read.
            return parts.message(day.emptyMessage ?? "Loading project detail…")
        case let .offer(title):
            let enable = parts.button("track", "Enable", height: 28, action: trackProjects)
                .helped("Collect project names and per-project tokens from your log folders on this computer")
            return Row(spacing: 8, [parts.message(title).growing(), enable])
        case let .empty(message):
            return parts.message(message)
        case let .rows(columns, rows):
            return Table(rows.map { project in
                Table.Line(cells: [
                    parts.dot(8, parts.palette.project(project.projectIndex)),
                    project.projectIndex == nil ? parts.quiet(project.name) : parts.label(project.name),
                    parts.label(project.focusTitle).placed(.end),
                    parts.quiet(project.tokenTitle).placed(.end),
                ], help: "\(project.name): \(columns)", spoken: project.accessibilityTitle)
            }, growing: 1, least: [8, 0, 0, 56])
        }
    }

    // MARK: Output

    private func output(_ day: WorkdayDayPresentation) -> View {
        func count(_ title: String, _ value: String?) -> View {
            let missing = WorkdayPopoverPresentation.activityNotCountedCaption
            return parts.fact(title, value.map { parts.label($0) } ?? parts.quiet(missing), spoken: value ?? missing)
        }
        let lines = day.lines
        return Column(spacing: 10, [
            count("Tasks", day.taskCountTitle),
            count("Tool calls", day.toolCallCountTitle),
            parts.fact(
                lines.hasChanges ? "Lines \(lines.caption)" : "Lines",
                (lines.hasChanges ? parts.lines(lines) : nil) ?? parts.quiet(lines.caption), spoken: lines.accessibilityLabel
            ),
        ])
    }

    // MARK: The week

    /// The week's load, its days, and how the last seven compare with the user's typical.
    private func week(
        _ week: [WorkdayStripDay], _ load: WorkloadWeekPresentation?, _ insights: WorkdayInsightsPresentation?
    ) -> View {
        var views: [View] = []
        if let load { views.append(self.load(load)) }
        views.append(Row(spacing: 8, isEqual: true, week.map(day)))
        views.append(Column(spacing: 12, self.insights(insights)))
        return Column(spacing: 20, views)
    }

    private func load(_ load: WorkloadWeekPresentation) -> View {
        var detail: [View] = [parts.quiet(load.detail, .caption).growing()]
        if let warning = load.warning { detail.append(Label(warning, .caption, parts.palette.warning)) }
        return Column(spacing: 5, [
            parts.label(load.value, .headline),
            charts.meter(fill: load.fillFraction, usual: load.usualFraction, isWarning: load.isOverLimit, limit: load.limitFraction),
            Row(spacing: 8, detail),
        ]).named(load.accessibilityLabel, as: tbw_role_heading)
    }

    private func day(_ day: WorkdayStripDay) -> View {
        let letter = Label(
            day.letter, day.isSelected ? .captionStrong : .caption, day.isSelected ? parts.palette.text : parts.palette.quietText
        ).placed(.center)
        var look = Button.Look(hover: parts.palette.hover, press: parts.palette.press)
        look.ringDistance = 1
        return Button(
            "day.\(day.dayOffset)", name: day.accessibilityTitle, look, isOn: day.isSelected,
            Column(spacing: 6, [charts.weekBar(day), letter])
        ) { selectDay(day.dayOffset) }.helped(day.accessibilityTitle)
    }

    private func insights(_ insights: WorkdayInsightsPresentation?) -> [View] {
        let title = parts.heading("Insights")
        guard let insights else { return [title, parts.message("Reading your last weeks…")] }
        var views: [View] = [Row(spacing: 6, [title, parts.quiet(insights.rangeTitle), Spacer()])]
        if let line = insights.note?.text ?? insights.learningMessage {
            views.append(parts.paragraph(line, .caption, parts.palette.quietText))
        }
        let rows = insights.pairs.map { $0.map(cell) } + [[cell(insights.deepStretches), peak(insights.peak)]]
        return views + rows.map { Row(spacing: 16, isEqual: true, $0.map { $0.placed(.start) }) }
    }

    private func cell(_ cell: WorkdayInsightCell) -> View {
        var value: [View] = [parts.label(cell.valueTitle, .stat)]
        if let unit = cell.unitTitle { value.append(parts.quiet(unit, .caption)) }
        var detail: [View] = []
        if let change = cell.changeTitle {
            detail.append(Label(change, .captionStrong, parts.palette.text, underlined: cell.isUnusual))
        }
        detail.append(parts.quiet(cell.detailTitle, .caption).growing())
        return Column(spacing: 2, [
            parts.quiet(cell.title, .caption),
            Row(spacing: 4, alignsText: true, value + [Spacer(), charts.sparkline(cell.bars)]),
            Row(spacing: 4, detail),
        ]).named(cell.accessibilityLabel).helped(cell.help)
    }

    private func peak(_ peak: WorkdayInsightPeak?) -> View {
        let value: [View] = peak.map { [
            parts.label($0.title, .stat), Column(padding: Edges(vertical: 3), [charts.hoursOfDay($0)]),
        ] } ?? [parts.label("—", .stat), parts.quiet("Under an hour of focus", .caption)]
        return Column(spacing: 2, [parts.quiet("Peak hours", .caption)] + value)
            .named(peak?.accessibilityLabel ?? "Peak hours, under an hour of focus")
            .helped("The four hours with the most graded focus in these 7 days.")
    }
}
