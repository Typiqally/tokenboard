import SwiftUI
import TokenboardAppLogic
import TokenboardCore

/// The day's pace: how long it ran at each level, then the day against the user's typical one.
struct WorkdayPacePage: View {
    let day: WorkdayDayPresentation
    let workload: WorkloadGuardController
    let dayOffset: Int
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: WorkdayPopoverMetrics.groupSpacing) {
            VStack(alignment: .leading, spacing: 8) {
                WorkdayPageHeadline(text: day.paceTitle)
                if !day.densityLegend.isEmpty {
                    WorkdayDensityScale(legend: day.densityLegend, baselineTitle: day.densityBaselineTitle)
                }
            }
            WorkloadPaceSection(workload: workload, dayOffset: dayOffset, calendar: calendar)
            VStack(spacing: 10) {
                WorkdayFactRow(title: "Focus blocks") { Text(day.blockCountTitle) }
                if let longest = day.longestBlockTitle {
                    WorkdayFactRow(title: "Longest block") { Text(longest) }
                }
            }
        }
    }
}

/// What the day cost at API prices, and which models did the work.
struct WorkdayUsagePage: View {
    let day: WorkdayDayPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: WorkdayPopoverMetrics.groupSpacing) {
            VStack(alignment: .leading, spacing: 4) {
                WorkdayPageHeadline(text: day.apiValueTitle)
                    .help("What these tokens would cost at API prices, an estimate and not a bill")
                Text(day.tokenTitle)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if let warning = day.pricingWarning {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                        // The tooltip's paragraphs, set close here.
                        Text(warning.replacingOccurrences(of: "\n\n", with: "\n"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                }
            }
            .font(.system(size: 13))
            if let models = day.models {
                WorkdayModelList(rows: models.rows)
            } else {
                WorkdayPageMessage(text: day.emptyMessage ?? "No model detail for this day.")
            }
        }
    }
}

struct WorkdayModelList: View {
    let rows: [WorkdayModelRow]

    var body: some View {
        VStack(alignment: .leading, spacing: WorkdayPopoverMetrics.rowSpacing) {
            ForEach(rows) { row in
                HStack(spacing: 8) {
                    if let maker = row.maker {
                        ModelLogoView(maker: maker)
                    } else {
                        Color.clear.frame(width: ModelLogoView.size, height: ModelLogoView.size)
                    }
                    Text(row.name)
                        .truncationMode(.middle)
                        .foregroundStyle(row.maker == nil ? .secondary : .primary)
                    Spacer(minLength: 0)
                    Text(row.shareTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(row.tokenTitle)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 42, alignment: .trailing)
                    HStack(spacing: 4) {
                        if row.warning != nil {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                        }
                        Text(row.costTitle)
                    }
                    .foregroundStyle(row.warning == nil ? .primary : .secondary)
                    .frame(minWidth: 70, alignment: .trailing)
                }
                .font(.system(size: 13))
                .monospacedDigit()
                .lineLimit(1)
                .contentShape(Rectangle())
                .help(row.help)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.accessibilityTitle)
            }
        }
    }
}

/// The day's focus and tokens per project, or the offer to track them.
struct WorkdayProjectsPage: View {
    let day: WorkdayDayPresentation
    let enableTracking: () -> Void

    var body: some View {
        switch day.projects {
        case .hidden:
            // A day with tokens hides its projects only until their detail has been read.
            WorkdayPageMessage(text: day.emptyMessage ?? "Loading project detail…")
        case let .offer(title):
            HStack(spacing: 8) {
                WorkdayPageMessage(text: title)
                Spacer()
                Button("Enable", action: enableTracking)
                    .controlSize(.small)
                    .help("Collect project names and per-project tokens from your granted logs on this Mac")
            }
        case let .empty(text):
            WorkdayPageMessage(text: text)
        case let .rows(columns, rows):
            VStack(alignment: .leading, spacing: WorkdayPopoverMetrics.rowSpacing) {
                ForEach(rows) { row($0, columns: columns) }
            }
        }
    }

    private func row(_ project: WorkdayProjectRow, columns: String) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(WorkdayProjectPalette.color(project.projectIndex))
                .frame(width: 8, height: 8)
            Text(project.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(project.projectIndex == nil ? .secondary : .primary)
            Spacer()
            Text(project.focusTitle)
            Text(project.tokenTitle)
                .foregroundStyle(.secondary)
                .frame(minWidth: 56, alignment: .trailing)
        }
        .font(.system(size: 13))
        .monospacedDigit()
        .contentShape(Rectangle())
        .help("\(project.name): \(columns)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(project.accessibilityTitle)
    }
}

/// What came out of the day: tasks, tool calls, and lines from git. An unknown number says why, never a zero.
struct WorkdayOutputPage: View {
    let day: WorkdayDayPresentation

    var body: some View {
        VStack(spacing: 10) {
            WorkdayFactRow(title: "Tasks") { count(day.taskCountTitle) }
            WorkdayFactRow(title: "Tool calls") { count(day.toolCallCountTitle) }
            WorkdayFactRow(title: day.lines.hasChanges ? "Lines \(day.lines.caption)" : "Lines") {
                if day.lines.hasChanges, let lines = WorkdayLinesText(lines: day.lines) {
                    lines
                } else {
                    Text(day.lines.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func count(_ title: String?) -> some View {
        if let title {
            Text(title)
        } else {
            Text(WorkdayPopoverPresentation.activityNotCountedCaption).foregroundStyle(.secondary)
        }
    }
}

/// The week's load, its days, and how the last seven compare with the user's typical.
struct WorkdayWeekPage: View {
    let week: [WorkdayStripDay]
    /// `nil` until the history has been read.
    let insights: WorkdayInsightsPresentation?
    let workload: WorkloadGuardController
    let selectDay: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: WorkdayPopoverMetrics.groupSpacing) {
            WorkloadWeekSection(workload: workload)
            WorkdayWeekBars(week: week, selectDay: selectDay)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Insights").fontWeight(.semibold)
                    if let insights {
                        Text(insights.rangeTitle).foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 13))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                if let insights {
                    WorkdayInsightsView(insights: insights)
                } else {
                    WorkdayPageMessage(text: "Reading your last weeks…")
                }
            }
        }
    }
}

/// Seven days as bars. A click opens that day.
struct WorkdayWeekBars: View {
    let week: [WorkdayStripDay]
    let selectDay: (Int) -> Void
    @Environment(\.densityColorScheme) private var densityColors

    var body: some View {
        HStack(alignment: .bottom, spacing: WorkdayPopoverMetrics.rowSpacing) {
            ForEach(week) { day in
                Button { selectDay(day.dayOffset) } label: {
                    VStack(spacing: 6) {
                        bar(day)
                            .frame(height: max(3, WorkdayPopoverMetrics.weekBarHeight * day.heightFraction))
                            .frame(height: WorkdayPopoverMetrics.weekBarHeight, alignment: .bottom)
                        Text(day.letter)
                            .font(.system(size: 11, weight: day.isSelected ? .semibold : .regular))
                            .foregroundStyle(day.isSelected ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(day.accessibilityTitle)
                .accessibilityLabel(day.accessibilityTitle)
                .accessibilityAddTraits(day.isSelected ? .isSelected : [])
            }
        }
    }

    /// Only the selected day takes the density colours; the others stay neutral, so the row reads as heights first.
    @ViewBuilder
    private func bar(_ day: WorkdayStripDay) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        if day.isSelected, !day.density.isEmpty {
            shape.fill(LinearGradient(
                gradient: densityColors.gradient(day.density),
                startPoint: .bottom,
                endPoint: .top
            ))
        } else {
            shape.fill(Color(nsColor: .labelColor).opacity(day.isSelected ? 0.62 : 0.26))
        }
    }
}

// MARK: - Parts

/// The one large value a page opens with.
struct WorkdayPageHeadline: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 26, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .tracking(-0.4)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

/// A quiet name with its value at the other edge.
struct WorkdayFactRow<Value: View>: View {
    let title: String
    @ViewBuilder let value: Value

    var body: some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            value
        }
        .font(.system(size: 13))
        .monospacedDigit()
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

struct WorkdayPageMessage: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// `+1.36K −508` in green and orange; `nil` when the lines are unknown, `0 lines` when nothing changed.
struct WorkdayLinesText: View {
    private let text: Text
    private let accessibilityLabel: String

    init?(lines: WorkdayLinesPresentation) {
        guard let added = lines.addedTitle, let removed = lines.removedTitle else { return nil }
        text = lines.hasChanges
            ? Text("\(Text(added).foregroundStyle(Color(nsColor: .systemGreen))) \(Text(removed).foregroundStyle(Color(nsColor: .systemOrange)))")
            : Text("0 lines")
        accessibilityLabel = lines.accessibilityLabel
    }

    var body: some View {
        text.accessibilityLabel(accessibilityLabel)
    }
}
