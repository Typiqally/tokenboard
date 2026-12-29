import AppKit
import SwiftUI
import TokenboardAppLogic
import TokenboardCore

@MainActor
final class PopoverVisibility: ObservableObject {
    @Published var isPresented = false
}

enum WorkdayPopoverMetrics {
    static let width: CGFloat = 350
    static let inset: CGFloat = 20
    static let timelineHeight: CGFloat = 30
    static let weekBarHeight: CGFloat = 44
}

/// Project colours: muted, distinguishable on both appearances, never decorative. One colour per slot of
/// `WorkdayPopoverPresentation.projectColorSlotCount`.
enum WorkdayProjectPalette {
    static let colors: [Color] = [
        Color(nsColor: .systemBlue),
        Color(nsColor: .systemTeal),
        Color(nsColor: .systemOrange),
        Color(nsColor: .systemPurple),
        Color(nsColor: .systemPink),
        Color(nsColor: .systemBrown),
    ]

    static func color(_ index: Int?) -> Color {
        guard let index else { return Color(nsColor: .labelColor).opacity(0.55) }
        return colors[index % colors.count]
    }
}

/// What the popover's week area shows.
enum WeekTab: Hashable {
    case week
    case insights
}

struct WorkdayPopoverView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var visibility: PopoverVisibility
    let showSettingsMenu: (NSView) -> Void
    /// Pins the clock for snapshot renders; the app follows `TimelineView`.
    var fixedNow: Date?
    @State private var dayOffset = 0
    /// The week area's tab; kept while the popover closes and reopens.
    @State private var weekTab: WeekTab
    /// The day split's tab once the user has chosen one; kept like `weekTab`.
    @State private var daySplitChoice: DaySplitTab?

    init(
        model: AppModel,
        visibility: PopoverVisibility,
        showSettingsMenu: @escaping (NSView) -> Void,
        fixedNow: Date? = nil,
        initialWeekTab: WeekTab = .week,
        initialDaySplit: DaySplitTab? = nil
    ) {
        self.model = model
        self.visibility = visibility
        self.showSettingsMenu = showSettingsMenu
        self.fixedNow = fixedNow
        _weekTab = State(initialValue: initialWeekTab)
        _daySplitChoice = State(initialValue: initialDaySplit)
    }
    @State private var isRefreshPending = false

    /// Read from the model: the environment value is set for this view's children, not for itself.
    private var densityColors: DensityColorScheme { model.state.densityColorScheme }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = fixedNow ?? context.date
            let presentation = WorkdayPopoverPresentation.make(
                state: model.state,
                dayOffset: dayOffset,
                now: now,
                calendar: model.calendar
            )
            let refresh = RefreshPresentation.make(
                lastUpdated: model.state.lastUpdated,
                relativeTo: now,
                isRefreshPending: isRefreshPending,
                isImporting: model.state.isImporting
            )
            VStack(alignment: .leading, spacing: 0) {
                header(presentation, refresh: refresh)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
                content(presentation)
            }
            .frame(width: WorkdayPopoverMetrics.width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(.ultraThinMaterial)
            .environment(\.workloadNow, now)
            .environment(\.densityColorScheme, model.state.densityColorScheme)
        }
        .onChange(of: visibility.isPresented) { _, isPresented in
            if !isPresented { dayOffset = 0 }
        }
    }

    // MARK: Header

    private func header(_ presentation: WorkdayPopoverPresentation, refresh: RefreshPresentation) -> some View {
        HStack(spacing: 2) {
            // The arrows hug the title, so the three read as one control.
            HStack(spacing: 0) {
                Button { dayOffset += 1 } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(HeaderIconButtonStyle())
                    .disabled(!presentation.canSelectPreviousDay)
                    .help("Previous day")
                    .accessibilityLabel("Previous day")
                Text(presentation.dayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                Button { dayOffset -= 1 } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(HeaderIconButtonStyle())
                    .disabled(!presentation.canSelectNextDay)
                    .help("Next day")
                    .accessibilityLabel("Next day")
            }
            Spacer(minLength: 8)
            Button {
                guard !refresh.isInProgress else { return }
                isRefreshPending = true
                Task {
                    await model.refresh()
                    isRefreshPending = false
                }
            } label: {
                HStack(spacing: 5) {
                    Text(refresh.title)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    if refresh.isInProgress {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .buttonStyle(HeaderIconButtonStyle())
            .disabled(refresh.isInProgress)
            .help(refresh.helpTitle)
            .accessibilityLabel(refresh.accessibilityTitle)
            SettingsMenuButton(show: showSettingsMenu)
                .frame(width: 24, height: 22)
        }
        .foregroundStyle(.secondary)
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ presentation: WorkdayPopoverPresentation) -> some View {
        switch presentation.content {
        case let .loading(title, detail):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(title).font(.system(size: 15, weight: .semibold))
                }
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
            .padding(.horizontal, WorkdayPopoverMetrics.inset)
            .padding(.vertical, 16)
            .accessibilityElement(children: .combine)
        case let .failed(message, offersRecovery):
            VStack(alignment: .leading, spacing: 12) {
                Label("Usage unavailable", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 15, weight: .semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if offersRecovery {
                    Button("Database Recovery…") { model.openDatabaseRecovery() }
                } else {
                    Button("Try Again") { Task { await model.refresh() } }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
            .padding(.horizontal, WorkdayPopoverMetrics.inset)
            .padding(.vertical, 16)
        case let .ready(day):
            ready(day, week: presentation.week, insights: presentation.insights)
        }
    }

    private func ready(
        _ day: WorkdayDayPresentation,
        week: [WorkdayStripDay],
        insights: WorkdayInsightsPresentation?
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            hero(day)
                .padding(.horizontal, WorkdayPopoverMetrics.inset)
                .padding(.bottom, insights?.note == nil ? 14 : 10)
            if let note = insights?.note {
                WorkdayInsightNoteButton(note: note) { weekTab = .insights }
                    .padding(.horizontal, WorkdayPopoverMetrics.inset)
                    .padding(.bottom, 14)
            }
            WorkloadDaySection(workload: model.workload, dayOffset: dayOffset, calendar: model.calendar)
            WorkdayTimelineView(timeline: day.timeline, legend: day.densityLegend, baselineTitle: day.densityBaselineTitle)
                .padding(.horizontal, WorkdayPopoverMetrics.inset)
                .padding(.bottom, 14)
            if let emptyMessage = day.emptyMessage {
                Text(emptyMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, WorkdayPopoverMetrics.inset)
                    .padding(.bottom, 12)
            }
            Divider()
            stats(day)
            Divider()
            daySplitSection(day)
            weekSection(week, insights: insights)
                .padding(.horizontal, WorkdayPopoverMetrics.inset)
                .padding(.top, 12)
                .padding(.bottom, 16)
        }
    }

    private func hero(_ day: WorkdayDayPresentation) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("ESTIMATED FOCUS")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(day.focusTitle)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if let detail = day.focusDetail {
                    Text(detail)
                        .font(.system(size: 13))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .help(WorkdayPopoverPresentation.densityWeightHelp)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(day.focusAccessibilityTitle)
            HStack(spacing: 5) {
                Text("\(day.tokenTitle), \(day.apiValueTitle)")
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let warning = day.pricingWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .help(warning)
                        .accessibilityLabel(warning)
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            if let note = day.focusNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func stats(_ day: WorkdayDayPresentation) -> some View {
        HStack(alignment: .top, spacing: 0) {
            statCell("TASKS", value: Text(day.taskTitle), detail: Text(day.toolCallTitle))
            Divider()
            linesCell(day.lines)
            Divider()
            statCell("BLOCKS", value: Text(day.blockCountTitle), detail: Text(day.longestBlockTitle))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func linesCell(_ lines: WorkdayLinesPresentation) -> some View {
        let value: Text
        if let added = lines.addedTitle, let removed = lines.removedTitle {
            value = lines.hasChanges
                ? Text("\(Text(added).foregroundStyle(Color(nsColor: .systemGreen))) \(Text(removed).foregroundStyle(Color(nsColor: .systemOrange)))")
                : Text("\(added) \(removed)")
        } else {
            value = Text("—")
        }
        return statCell("LINES", value: value, detail: Text(lines.caption))
            .accessibilityLabel(lines.accessibilityLabel)
    }

    private func statCell(_ title: String, value: Text, detail: Text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            value
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            detail
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, WorkdayPopoverMetrics.inset)
        // Keeps a wide value, such as thousands of lines added and removed, off the divider.
        .padding(.trailing, 6)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    /// What made up the day: its projects or its models. Without model detail, the projects stand alone.
    @ViewBuilder
    private func daySplitSection(_ day: WorkdayDayPresentation) -> some View {
        if let models = day.models {
            let tab = DaySplitTab.shown(choice: daySplitChoice, projects: day.projects)
            VStack(alignment: .leading, spacing: 8) {
                tabHeader(caption: tab == .models ? models.caption : projectsCaption(day.projects)) {
                    Picker("Day split", selection: Binding(get: { tab }, set: { daySplitChoice = $0 })) {
                        Text("Projects").tag(DaySplitTab.projects)
                        Text("Models").tag(DaySplitTab.models)
                    }
                }
                switch tab {
                case .models: modelList(models.rows)
                case .projects: projectsContent(day.projects)
                }
            }
            .padding(.horizontal, WorkdayPopoverMetrics.inset)
            .padding(.top, 12)
        } else if day.projects != .hidden {
            VStack(alignment: .leading, spacing: 6) {
                if case .offer = day.projects {} else {
                    sectionTitle("PROJECTS", trailing: projectsCaption(day.projects))
                }
                projectsContent(day.projects)
            }
            .padding(.horizontal, WorkdayPopoverMetrics.inset)
            .padding(.top, 12)
        }
    }

    private func projectsCaption(_ projects: WorkdayProjectsPresentation) -> String {
        if case let .rows(trailingTitle, _) = projects { return trailingTitle }
        return ""
    }

    @ViewBuilder
    private func projectsContent(_ projects: WorkdayProjectsPresentation) -> some View {
        switch projects {
        case .hidden:
            // A day with tokens hides its projects only until their detail has been read.
            message("Loading project detail…")
        case let .offer(title):
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Enable") { Task { await model.setProjectTracking(true) } }
                    .controlSize(.small)
                    .help("Collect project names and per-project tokens from your granted logs on this Mac")
            }
        case let .empty(text):
            message(text)
        case let .rows(_, rows):
            projectList(rows)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func modelList(_ rows: [WorkdayModelRow]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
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
                    .foregroundStyle(.secondary)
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

    private func projectList(_ projects: [WorkdayProjectRow]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(projects) { project in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(WorkdayProjectPalette.color(project.projectIndex))
                        .frame(width: 8, height: 8)
                    Text(project.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(project.projectIndex == nil ? .secondary : .primary)
                    Spacer()
                    Text(project.focusTitle)
                        .foregroundStyle(.secondary)
                    Text(project.tokenTitle)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 56, alignment: .trailing)
                }
                .font(.system(size: 13))
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(project.accessibilityTitle)
            }
        }
    }

    private func weekSection(_ week: [WorkdayStripDay], insights: WorkdayInsightsPresentation?) -> some View {
        let tab = insights == nil ? WeekTab.week : weekTab
        return VStack(alignment: .leading, spacing: 8) {
            if insights == nil {
                sectionTitle("THIS WEEK", trailing: "graded focus per day")
            } else {
                tabHeader(caption: tab == .week ? "graded focus per day" : "\(insights?.rangeTitle ?? "") vs typical") {
                    Picker("Week view", selection: $weekTab) {
                        Text("This week").tag(WeekTab.week)
                        Text("Insights").tag(WeekTab.insights)
                    }
                }
            }
            if tab == .insights, let insights {
                WorkdayInsightsView(insights: insights)
            } else {
                weekBars(week)
                WorkloadWeekLine(workload: model.workload)
            }
        }
    }

    private func weekBars(_ week: [WorkdayStripDay]) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(week) { day in
                Button { dayOffset = day.dayOffset } label: {
                    VStack(spacing: 4) {
                        weekBar(day)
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

    @ViewBuilder
    private func weekBar(_ day: WorkdayStripDay) -> some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        if day.density.isEmpty {
            shape.fill(Color(nsColor: .labelColor).opacity(day.isSelected ? 0.62 : 0.2))
        } else {
            shape
                .fill(LinearGradient(
                    gradient: densityColors.gradient(day.density),
                    startPoint: .bottom,
                    endPoint: .top
                ))
                .opacity(day.isSelected ? 1 : 0.55)
                .overlay {
                    if day.isSelected { shape.strokeBorder(Color(nsColor: .labelColor), lineWidth: 1.5) }
                }
        }
    }

    /// A small segmented switch leading a section, with a quiet caption on the right.
    private func tabHeader(caption: String, @ViewBuilder picker: () -> some View) -> some View {
        HStack(spacing: 8) {
            picker()
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            Spacer(minLength: 4)
            Text(caption)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityHidden(true)
        }
    }

    private func sectionTitle(_ title: String, trailing: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            Spacer()
            Text(trailing)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .accessibilityHidden(true)
    }
}

struct WorkdayTimelineView: View {
    let timeline: WorkdayTimeline
    var legend: [WorkdayDensityLegendItem] = []
    var baselineTitle: String?
    @Environment(\.densityColorScheme) private var densityColors

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(nsColor: .labelColor).opacity(0.07))
                    ForEach(Array(timeline.marks.dropFirst().dropLast().enumerated()), id: \.offset) { _, mark in
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor))
                            .frame(width: 1)
                            .offset(x: width * mark.fraction)
                    }
                    ForEach(Array(timeline.blocks.enumerated()), id: \.offset) { _, block in
                        let blockWidth = max(2, width * (block.endFraction - block.startFraction))
                        VStack(spacing: 2) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(block.density.isEmpty
                                    ? AnyShapeStyle(WorkdayProjectPalette.color(block.projectIndex))
                                    : AnyShapeStyle(LinearGradient(
                                        gradient: densityColors.gradient(block.density),
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )))
                            // With density shown, the project keeps its colour on a strip under the block.
                            if !block.density.isEmpty, let project = block.projectIndex {
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(WorkdayProjectPalette.color(project))
                                    .frame(height: 2)
                            }
                        }
                        .frame(width: blockWidth)
                        .padding(.vertical, 5)
                        .offset(x: width * block.startFraction)
                        .help(block.title)
                    }
                    if let now = timeline.nowFraction {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color(nsColor: .labelColor))
                            .frame(width: 2)
                            .offset(x: min(width - 2, width * now))
                    }
                }
            }
            .frame(height: WorkdayPopoverMetrics.timelineHeight)
            GeometryReader { proxy in
                ForEach(Array(timeline.marks.enumerated()), id: \.offset) { index, mark in
                    Text(mark.label)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                        .frame(width: 24, alignment: index == 0 ? .leading
                            : index == timeline.marks.count - 1 ? .trailing : .center)
                        .offset(x: proxy.size.width * mark.fraction
                            - (index == 0 ? 0 : index == timeline.marks.count - 1 ? 24 : 12))
                }
            }
            .frame(height: 13)
            if !legend.isEmpty {
                densityScale
                    .padding(.top, 4)
                    .help(WorkdayPopoverPresentation.densityScaleHelp)
            }
            if let baselineTitle {
                Text(baselineTitle)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(timeline.accessibilityTitle
            + (legend.isEmpty ? "" : ". " + legend.map(\.title).joined(separator: ", "))
            + (baselineTitle.map { ". \($0)" } ?? ""))
    }

    /// Trickle to peak in equal columns: the level's colour, its name, and the day's time at it.
    private var densityScale: some View {
        HStack(alignment: .top, spacing: 2) {
            ForEach(legend) { item in
                VStack(alignment: .leading, spacing: 3) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(densityColors.color(item.tier))
                        .frame(height: 6)
                    Text(item.name)
                        .foregroundStyle(.secondary)
                    Text(item.durationTitle)
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .opacity(item.hasMinutes ? 1 : 0.4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 11))
        .lineLimit(1)
    }
}

private struct HeaderIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 5)
            .frame(minWidth: 22, minHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(configuration.isPressed ? Color(nsColor: .labelColor).opacity(0.12) : .clear)
            )
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(Rectangle())
    }
}

/// An AppKit button so the native ⚙︎ menu can anchor to a real view.
struct SettingsMenuButton: NSViewRepresentable {
    let show: (NSView) -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")!,
            target: context.coordinator,
            action: #selector(Coordinator.click(_:))
        )
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = "Settings"
        button.setAccessibilityLabel("Settings")
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.show = show
    }

    func makeCoordinator() -> Coordinator { Coordinator(show: show) }

    @MainActor
    final class Coordinator: NSObject {
        var show: (NSView) -> Void

        init(show: @escaping (NSView) -> Void) {
            self.show = show
        }

        @objc func click(_ sender: NSButton) {
            show(sender)
        }
    }
}

struct StartupFailurePopoverView: View {
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Tokenboard couldn't start", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Quit Tokenboard") { NSApplication.shared.terminate(nil) }
        }
        .padding(WorkdayPopoverMetrics.inset)
        .frame(width: WorkdayPopoverMetrics.width, alignment: .leading)
    }
}
