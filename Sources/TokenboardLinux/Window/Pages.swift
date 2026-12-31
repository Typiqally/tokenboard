import CGtk
import TokenboardAppLogic
import TokenboardCore

/// The five pages behind the front page. Each part is built from one value and only again when it changes.
@MainActor
final class Pages {
    private struct Pace: Equatable {
        let day: WorkdayDayPresentation
        let workload: WorkloadPacePresentation?
    }

    private struct Usage: Equatable {
        let value: String
        let tokens: String
        let warning: String?
        let models: [WorkdayModelRow]?
        let empty: String?
    }

    private struct Projects: Equatable {
        let projects: WorkdayProjectsPresentation
        let empty: String?
    }

    private struct Output: Equatable {
        let tasks: String?
        let toolCalls: String?
        let lines: WorkdayLinesPresentation
    }

    let widget = Widget.column(style: "page")
    private let pace: Section<Pace>
    private let usage: Section<Usage>
    private let projects: Section<Projects>
    private let output: Section<Output>
    private let week: WeekPage

    init(
        theme: Theme,
        selectDay: @escaping @MainActor (Int) -> Void,
        trackProjects: @escaping @MainActor () -> Void
    ) {
        let charts = Charts(theme: theme)
        pace = Section(.column(spacing: 20)) { Self.pace($0, charts) }
        usage = Section(.column(spacing: 20)) { Self.usage($0, charts) }
        projects = Section(.column(spacing: Int(Look.rowSpacing))) { Self.projects($0, charts, trackProjects) }
        output = Section(.column(spacing: 10)) { Self.output($0) }
        week = WeekPage(charts: charts, selectDay: selectDay)
        [pace.widget, usage.widget, projects.widget, output.widget, week.widget].forEach(widget.append)
    }

    /// `nil` when there is nothing to show, as while usage loads.
    func show(
        _ page: PopoverPage,
        _ day: WorkdayDayPresentation,
        _ presentation: WorkdayPopoverPresentation,
        workload: WorkloadPresentation?
    ) {
        pace.show(page == .pace ? Pace(day: day, workload: workload?.pace) : nil)
        usage.show(page == .usage ? Usage(
            value: day.apiValueTitle, tokens: day.tokenTitle, warning: day.pricingWarning,
            models: day.models?.rows, empty: day.emptyMessage
        ) : nil)
        projects.show(page == .projects ? Projects(projects: day.projects, empty: day.emptyMessage) : nil)
        output.show(page == .output ? Output(
            tasks: day.taskCountTitle, toolCalls: day.toolCallCountTitle, lines: day.lines
        ) : nil)
        week.widget.isShown = page == .week
        if page == .week {
            week.show(presentation.week, workload: workload?.week, insights: presentation.insights)
        }
    }

    // MARK: Pace

    private static func pace(_ value: Pace, _ charts: Charts) -> [Widget] {
        let day = value.day
        var top: [Widget] = [Parts.headline(day.paceTitle)]
        if !day.densityLegend.isEmpty {
            let scale = Widget.row(spacing: 3, day.densityLegend.map { item in
                .column([
                    charts.densityBar(item.tier).styled(item.hasMinutes ? nil : "faded"),
                    .label(item.name, style: "small quiet scale-name"),
                    .label(item.durationTitle, style: "small medium scale-value"),
                ]).named(item.title)
            })
            gtk_box_set_homogeneous(tb_box(scale), 1)
            top.append(scale.tip(WorkdayPopoverPresentation.densityScaleHelp))
        }
        if let baseline = day.densityBaselineTitle { top.append(.paragraph(baseline, style: "small quiet")) }
        var widgets: [Widget] = [.column(spacing: 8, top)]
        if let pace = value.workload { widgets.append(against(pace, charts)) }
        var facts = [Parts.fact("Focus blocks", [.label(day.blockCountTitle)])]
        if let longest = day.longestBlockTitle { facts.append(Parts.fact("Longest block", [.label(longest)])) }
        widgets.append(.column(spacing: 10, facts))
        return widgets
    }

    /// The day against the user's typical one and their limit.
    private static func against(_ pace: WorkloadPacePresentation, _ charts: Charts) -> Widget {
        let group = tb_group_new(GTK_ORIENTATION_VERTICAL, 6)!.named(pace.accessibilityLabel)
        let emphasis = pace.emphasis ?? ""
        var label: [Widget] = emphasis.isEmpty ? [] : [.label(emphasis, style: "warning")]
        label.append(.label(String(pace.label.dropFirst(emphasis.count))))
        group.append(.row(label))
        group.append(charts.meter(
            fill: pace.fillFraction, band: pace.bandFractions, isWarning: pace.isAboveTypical, limit: pace.limitFraction
        ))
        group.append(.paragraph(pace.detail, style: "small quiet"))
        return group
    }

    // MARK: Usage

    private static func usage(_ value: Usage, _ charts: Charts) -> [Widget] {
        var top: [Widget] = [
            Parts.headline(value.value).tip("What these tokens would cost at API prices, an estimate and not a bill"),
            .label(value.tokens, style: "quiet"),
        ]
        if let warning = value.warning {
            top.append(.row(spacing: 6, [
                .icon(.warning, size: 12, style: "quiet").aligned(nil, GTK_ALIGN_START),
                // The tooltip's paragraphs, set close here.
                .paragraph(warning.replacing("\n\n", with: "\n"), style: "small quiet"),
            ]))
        }
        guard let models = value.models else {
            return [.column(spacing: 4, top), Parts.message(value.empty ?? "No model detail for this day.")]
        }
        return [.column(spacing: 4, top), modelList(models, charts)]
    }

    private static func modelList(_ models: [WorkdayModelRow], _ charts: Charts) -> Widget {
        let list = Table(columns: 5, spacing: 8)
        for model in models {
            let cost = model.warning == nil ? Widget.figure(model.costTitle).sized(width: 70)
                : Widget.row(spacing: 4, [.icon(.warning, size: 12, style: "quiet"), .label(model.costTitle, style: "quiet")])
                    .aligned(GTK_ALIGN_END)
            list.add([
                charts.logo(model.maker),
                .flexibleLabel(model.name, style: model.maker == nil ? "quiet" : nil),
                .figure(model.shareTitle, style: "small quiet"),
                .figure(model.tokenTitle, style: "quiet").sized(width: 42),
                cost,
            ], help: model.help, spoken: model.accessibilityTitle)
        }
        return list.widget
    }

    // MARK: Projects

    private static func projects(
        _ value: Projects,
        _ charts: Charts,
        _ trackProjects: @escaping @MainActor () -> Void
    ) -> [Widget] {
        switch value.projects {
        case .hidden:
            // A day with tokens hides its projects only until their detail has been read.
            return [Parts.message(value.empty ?? "Loading project detail…")]
        case let .offer(title):
            let enable = Widget.button(.label("Enable"), style: "pill", trackProjects)
                .tip("Collect project names and per-project tokens from your log folders on this computer")
            return [.row(spacing: 8, [Parts.message(title), enable.aligned(nil, GTK_ALIGN_CENTER)])]
        case let .empty(message):
            return [Parts.message(message)]
        case let .rows(columns, rows):
            let list = Table(columns: 4, spacing: 10)
            for project in rows {
                list.add([
                    charts.dot { $0.project(project.projectIndex) },
                    .flexibleLabel(project.name, style: project.projectIndex == nil ? "quiet" : nil),
                    .figure(project.focusTitle),
                    .figure(project.tokenTitle, style: "quiet").sized(width: 56),
                ], help: "\(project.name): \(columns)", spoken: project.accessibilityTitle)
            }
            return [list.widget]
        }
    }

    // MARK: Output

    private static func output(_ value: Output) -> [Widget] {
        func count(_ title: String?) -> [Widget] {
            [title.map { .label($0) } ?? .label(WorkdayPopoverPresentation.activityNotCountedCaption, style: "quiet")]
        }
        let lines = value.lines
        return [
            Parts.fact("Tasks", count(value.tasks)),
            Parts.fact("Tool calls", count(value.toolCalls)),
            Parts.fact(
                lines.hasChanges ? "Lines \(lines.caption)" : "Lines",
                lines.hasChanges ? Parts.lines(lines) : [.label(lines.caption, style: "quiet")]
            ),
        ]
    }
}

/// Rows whose columns line up. A row's help and spoken text belong to its name, which fills the row's width.
@MainActor
struct Table {
    let widget: Widget
    private let columns: Int
    private let rowCount = Counter()

    private final class Counter { var value: gint = 0 }

    /// - Parameter spacing: between columns.
    init(columns: Int, spacing: Int) {
        self.columns = columns
        widget = gtk_grid_new()!
        gtk_grid_set_column_spacing(tb_grid(widget), guint(spacing))
        gtk_grid_set_row_spacing(tb_grid(widget), guint(Look.rowSpacing))
    }

    func add(_ cells: [Widget], help: String, spoken: String) {
        precondition(cells.count == columns, "one widget per column")
        for (column, cell) in cells.enumerated() {
            cell.tip(help)
            // Read once, as the name's own label.
            if column == 1 { cell.named(spoken) } else { tb_hide_from_reader(cell) }
            gtk_grid_attach(tb_grid(widget), cell, gint(column), rowCount.value, 1, 1)
        }
        rowCount.value += 1
    }
}

/// The week's load, its days, and how the last seven compare with the user's typical.
@MainActor
final class WeekPage {
    private struct Insights: Equatable {
        let insights: WorkdayInsightsPresentation?
    }

    let widget = Widget.column(spacing: 20)
    private let load: Section<WorkloadWeekPresentation>
    private let insights: Section<Insights>
    private let days: Widget
    private var bars: [(button: Widget, content: Section<WorkdayStripDay>)] = []
    private var week: [WorkdayStripDay] = []

    init(charts: Charts, selectDay: @escaping @MainActor (Int) -> Void) {
        load = Section(tb_group_new(GTK_ORIENTATION_VERTICAL, 6)) { week in
            var detail: [Widget] = [.flexibleLabel(week.detail, style: "small quiet")]
            if let warning = week.warning { detail.append(.label(warning, style: "small warning")) }
            return [
                Parts.headline(week.value),
                charts.meter(
                    fill: week.fillFraction, usual: week.usualFraction, isWarning: week.isOverLimit, limit: week.limitFraction
                ),
                .row(spacing: 8, detail),
            ]
        }
        insights = Section(.column(spacing: 10)) { Self.insights($0.insights, charts) }
        days = .row(spacing: 8)
        gtk_box_set_homogeneous(tb_box(days), 1)
        // The buttons stay while their bars change, so the keyboard keeps its place.
        for index in 0..<WorkdayPopoverPresentation.visibleDayCount {
            let content = Section<WorkdayStripDay>(.column(spacing: 6)) { day in
                let letter = Widget.label(day.letter, style: day.isSelected ? "small strong" : "small quiet")
                return [charts.weekBar(day), letter.aligned(GTK_ALIGN_CENTER)]
            }
            let button = Widget.button(content.widget, style: "flat weekday") { [weak self] in
                guard let self, index < week.count else { return }
                selectDay(week[index].dayOffset)
            }
            days.append(button)
            bars.append((button, content))
        }
        [load.widget, days, insights.widget].forEach(widget.append)
    }

    func show(_ week: [WorkdayStripDay], workload: WorkloadWeekPresentation?, insights: WorkdayInsightsPresentation?) {
        self.week = week
        load.show(workload)
        if let workload { load.widget.named(workload.accessibilityLabel) }
        for (index, bar) in bars.enumerated() {
            let day = index < week.count ? week[index] : nil
            bar.button.isShown = day != nil
            bar.content.show(day)
            guard let day else { continue }
            bar.button.named(day.accessibilityTitle).tip(day.accessibilityTitle)
            tb_set_pressed(bar.button, day.isSelected ? 1 : 0)
        }
        self.insights.show(Insights(insights: insights))
    }

    private static func insights(_ insights: WorkdayInsightsPresentation?, _ charts: Charts) -> [Widget] {
        let title = tb_heading_new()!.styled("title")
        gtk_label_set_text(tb_label(title), "Insights")
        var heading: [Widget] = [title]
        if let insights { heading.append(.label(insights.rangeTitle, style: "quiet")) }
        guard let insights else { return [.row(spacing: 6, heading), Parts.message("Reading your last weeks…")] }

        var widgets: [Widget] = [.row(spacing: 6, heading)]
        if let line = insights.note?.text ?? insights.learningMessage {
            widgets.append(.paragraph(line, style: "note quiet"))
        }
        let rows = insights.pairs.map { $0.map { cell($0, charts) } }
            + [[cell(insights.deepStretches, charts), peak(insights.peak, charts)]]
        widgets.append(.column(spacing: 12, rows.map { row in
            let line = Widget.row(spacing: 17, row)
            gtk_box_set_homogeneous(tb_box(line), 1)
            return line
        }))
        return widgets
    }

    private static func cell(_ cell: WorkdayInsightCell, _ charts: Charts) -> Widget {
        var value: [Widget] = [.label(cell.valueTitle, style: "stat")]
        if let unit = cell.unitTitle { value.append(.label(unit, style: "small quiet").aligned(nil, GTK_ALIGN_BASELINE_FILL)) }
        value += [.spacer(), charts.sparkline(cell.bars)]
        var detail: [Widget] = []
        if let change = cell.changeTitle {
            detail.append(.label(change, style: cell.isUnusual ? "small strong changed" : "small strong"))
        }
        detail.append(.flexibleLabel(cell.detailTitle, style: "small quiet"))
        return group([
            .flexibleLabel(cell.title, style: "small quiet"), .row(spacing: 4, value, style: "cell-value"),
            .row(spacing: 4, detail, style: "cell-detail"),
        ], spoken: cell.accessibilityLabel).tip(cell.help)
    }

    private static func peak(_ peak: WorkdayInsightPeak?, _ charts: Charts) -> Widget {
        let value: [Widget] = peak.map { [
            .label($0.title, style: "stat cell-value"), charts.hoursOfDay($0).styled("cell-hours"),
        ] }
            ?? [
                .label("—", style: "stat cell-value"),
                .label("Under an hour of focus", style: "small quiet cell-detail"),
            ]
        return group(
            [.label("Peak hours", style: "small quiet")] + value,
            spoken: peak?.accessibilityLabel ?? "Peak hours, under an hour of focus"
        ).tip("The four hours with the most graded focus in these 7 days.")
    }

    private static func group(_ children: [Widget], spoken: String) -> Widget {
        let group = tb_group_new(GTK_ORIENTATION_VERTICAL, 0)!.named(spoken)
        children.forEach(group.append)
        return group
    }
}
