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
    /// Between a row's edge and its content, so a hovered row reaches past the text column.
    static let rowInset: CGFloat = 10
    /// Between the groups of a page.
    static let groupSpacing: CGFloat = 20
    static let rowSpacing: CGFloat = 8
    static let topicRowHeight: CGFloat = 40
    static let timelineHeight: CGFloat = 56
    static let weekBarHeight: CGFloat = 64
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

/// What the popover shows instead of its front page.
enum PopoverPage: CaseIterable, Hashable {
    case pace
    case usage
    case projects
    case output
    case week

    var title: String {
        switch self {
        case .pace: "Pace"
        case .usage: "Usage"
        case .projects: "Projects"
        case .output: "Output"
        case .week: "This week"
        }
    }
}

struct WorkdayPopoverView: View {
    let model: AppModel
    @ObservedObject var visibility: PopoverVisibility
    let showSettingsMenu: (NSView) -> Void
    /// Pins the clock for snapshot renders; the app follows `TimelineView`.
    var fixedNow: Date?
    @State private var dayOffset = 0
    /// `nil` on the front page, which every opening starts with.
    @State private var page: PopoverPage?
    @State private var isRefreshPending = false

    init(
        model: AppModel,
        visibility: PopoverVisibility,
        showSettingsMenu: @escaping (NSView) -> Void,
        fixedNow: Date? = nil,
        initialPage: PopoverPage? = nil
    ) {
        self.model = model
        self.visibility = visibility
        self.showSettingsMenu = showSettingsMenu
        self.fixedNow = fixedNow
        _page = State(initialValue: initialPage)
    }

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
                if let page, case let .ready(day) = presentation.content {
                    pageHeader(page, dayTitle: presentation.dayTitle)
                    pageContent(page, day: day, presentation: presentation)
                        .padding(.horizontal, WorkdayPopoverMetrics.inset)
                        .padding(.top, 8)
                        .padding(.bottom, WorkdayPopoverMetrics.inset)
                } else {
                    header(presentation, refresh: refresh)
                    content(presentation)
                }
            }
            .frame(width: WorkdayPopoverMetrics.width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(.ultraThinMaterial)
            .environment(\.workloadNow, now)
            .environment(\.densityColorScheme, model.state.densityColorScheme)
        }
        .onChange(of: visibility.isPresented) { _, isPresented in
            if !isPresented {
                dayOffset = 0
                page = nil
            }
        }
    }

    // MARK: Header

    private func header(_ presentation: WorkdayPopoverPresentation, refresh: RefreshPresentation) -> some View {
        HStack(spacing: 2) {
            // The arrows hug the title, so the three read as one control.
            HStack(spacing: 0) {
                Button { dayOffset += 1 } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(!presentation.canSelectPreviousDay)
                    .help("Previous day")
                    .accessibilityLabel("Previous day")
                Text(presentation.dayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                Button { dayOffset -= 1 } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(QuietButtonStyle())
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
                if refresh.isInProgress {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(QuietButtonStyle())
            .disabled(refresh.isInProgress)
            .help(refresh.helpTitle)
            .accessibilityLabel(refresh.accessibilityTitle)
            SettingsMenuButton(show: showSettingsMenu)
                .frame(width: 26, height: 26)
        }
        .foregroundStyle(.secondary)
        .modifier(HeaderPadding())
    }

    private func pageHeader(_ page: PopoverPage, dayTitle: String) -> some View {
        HStack(spacing: 0) {
            Button { self.page = nil } label: { Image(systemName: "chevron.left") }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut("[", modifiers: .command)
                .help("Back")
                .accessibilityLabel("Back")
            Text(page.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            // The week is the same from every day.
            if page != .week {
                Text(dayTitle)
                    .font(.system(size: 13))
                    .padding(.trailing, WorkdayPopoverMetrics.inset - 12)
            }
        }
        .foregroundStyle(.secondary)
        .modifier(HeaderPadding())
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
            frontPage(day, presentation: presentation)
        }
    }

    // MARK: Front page

    /// The answer first: focus and the day, a nudge when there is one, then one row per topic.
    private func frontPage(_ day: WorkdayDayPresentation, presentation: WorkdayPopoverPresentation) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            hero(day)
                .padding(.horizontal, WorkdayPopoverMetrics.inset)
            Button { page = .pace } label: {
                WorkdayTimelineView(timeline: day.timeline, legend: day.densityLegend, baselineTitle: day.densityBaselineTitle)
                    .padding(.horizontal, WorkdayPopoverMetrics.rowInset)
                    .padding(.vertical, 12)
            }
            .buttonStyle(TopicRowStyle())
            .padding(.horizontal, WorkdayPopoverMetrics.inset - WorkdayPopoverMetrics.rowInset)
            .padding(.top, 10)
            .accessibilityHint("Shows your pace")
            WorkloadNudgeSection(workload: model.workload, dayOffset: dayOffset, calendar: model.calendar)
                .padding(.horizontal, WorkdayPopoverMetrics.inset)
                .padding(.top, 4)
                .padding(.bottom, 8)
            Divider()
                .padding(.horizontal, WorkdayPopoverMetrics.inset)
                .padding(.top, 4)
                .padding(.bottom, 6)
            topics(day, presentation: presentation)
                .padding(.horizontal, WorkdayPopoverMetrics.inset - WorkdayPopoverMetrics.rowInset)
                .padding(.bottom, 10)
        }
    }

    private func hero(_ day: WorkdayDayPresentation) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(day.focusTitle)
                .font(.system(size: 56, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .tracking(-1)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(day.focusDetail.map { "Estimated focus, \($0)" } ?? "Estimated focus")
                .monospacedDigit()
            if let note = day.focusNote {
                Text(note).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .contentShape(Rectangle())
        .help(WorkdayPopoverPresentation.densityWeightHelp)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(day.focusAccessibilityTitle)
    }

    private func topics(_ day: WorkdayDayPresentation, presentation: WorkdayPopoverPresentation) -> some View {
        VStack(spacing: 0) {
            topicRow(.usage, symbol: "dollarsign.circle") {
                quiet(day.compactTokenTitle)
                Text(day.compactAPIValueTitle).layoutPriority(1)
                if let warning = day.pricingWarning {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .help(warning)
                        .accessibilityLabel(warning)
                }
            }
            topicRow(.projects, symbol: "folder") {
                if let detail = day.projectsSummary.detail { quiet(detail) }
                if let value = day.projectsSummary.value { Text(value).layoutPriority(1) }
            }
            topicRow(.output, symbol: "checklist") {
                if let tasks = day.outputSummary { quiet(tasks) }
                if let lines = WorkdayLinesText(lines: day.lines) {
                    lines.layoutPriority(1)
                } else if day.outputSummary == nil {
                    quiet("—")
                }
            }
            topicRow(.week, symbol: "calendar", note: presentation.insights?.note) {
                WorkloadWeekValue(workload: model.workload)
                miniWeek(presentation.week)
            }
        }
    }

    /// A topic with its value today; the whole row opens its page. A dot says an insight changed unusually.
    private func topicRow(
        _ topic: PopoverPage,
        symbol: String,
        note: WorkdayInsightNote? = nil,
        @ViewBuilder value: () -> some View
    ) -> some View {
        Button { page = topic } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                HStack(spacing: 7) {
                    Text(topic.title).fixedSize()
                    if let note {
                        Circle()
                            .fill(note.tone.color(densityColors))
                            .frame(width: 6, height: 6)
                            .accessibilityLabel(note.text)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 7) { value() }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .font(.system(size: 13))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, WorkdayPopoverMetrics.rowInset)
            .frame(height: WorkdayPopoverMetrics.topicRowHeight)
        }
        .buttonStyle(TopicRowStyle())
        .help(note?.text ?? "")
        .accessibilityElement(children: .combine)
    }

    private func quiet(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .truncationMode(.middle)
    }

    private func miniWeek(_ week: [WorkdayStripDay]) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(week) { day in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(day.isSelected
                        ? AnyShapeStyle(densityColors.color(.dense))
                        : AnyShapeStyle(Color(nsColor: .labelColor).opacity(0.26)))
                    .frame(width: 4, height: max(2, 16 * day.heightFraction))
            }
        }
        .frame(height: 16, alignment: .bottom)
        .accessibilityHidden(true)
    }

    // MARK: Pages

    @ViewBuilder
    private func pageContent(
        _ page: PopoverPage,
        day: WorkdayDayPresentation,
        presentation: WorkdayPopoverPresentation
    ) -> some View {
        switch page {
        case .pace:
            WorkdayPacePage(day: day, workload: model.workload, dayOffset: dayOffset, calendar: model.calendar)
        case .usage:
            WorkdayUsagePage(day: day)
        case .projects:
            WorkdayProjectsPage(day: day) { Task { await model.setProjectTracking(true) } }
        case .output:
            WorkdayOutputPage(day: day)
        case .week:
            WorkdayWeekPage(week: presentation.week, insights: presentation.insights, workload: model.workload) { offset in
                dayOffset = offset
                self.page = nil
            }
        }
    }
}

private struct HeaderPadding: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(minHeight: 26)
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)
    }
}

/// The day's focus blocks on a line, coloured by work density.
struct WorkdayTimelineView: View {
    let timeline: WorkdayTimeline
    /// Spoken with the blocks; drawn as the scale on the Pace page.
    var legend: [WorkdayDensityLegendItem] = []
    var baselineTitle: String?
    @Environment(\.densityColorScheme) private var densityColors

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let marker = timeline.nowFraction.map { min(width - 2, width * CGFloat($0)) }
                ZStack(alignment: .bottomLeading) {
                    track(width: width)
                        .mask(alignment: .leading) { markerGap(at: marker) }
                    if let marker {
                        Capsule()
                            .fill(Color(nsColor: .labelColor))
                            .frame(width: 2)
                            .offset(x: marker)
                    }
                }
            }
            .frame(height: WorkdayPopoverMetrics.timelineHeight + 4)
            // The marker reaches 4 pt above the highest ridge without moving the layout.
            .padding(.top, -4)
            GeometryReader { proxy in
                ForEach(Array(timeline.marks.enumerated()), id: \.offset) { index, mark in
                    hourLabel(mark, index: index, width: proxy.size.width)
                }
            }
            .frame(height: 14)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenTitle)
    }

    private var spokenTitle: String {
        var parts = [timeline.accessibilityTitle]
        if !legend.isEmpty { parts.append(legend.map(\.title).joined(separator: ", ")) }
        if let baselineTitle { parts.append(baselineTitle) }
        return parts.joined(separator: ". ")
    }

    /// Centred on its hour, except at the ends, where it stays inside the track.
    private func hourLabel(_ mark: WorkdayTimelineMark, index: Int, width: CGFloat) -> some View {
        let labelWidth: CGFloat = 24
        let isFirst = index == 0
        let isLast = index == timeline.marks.count - 1
        let shift: CGFloat = isFirst ? 0 : isLast ? labelWidth : labelWidth / 2
        return Text(mark.label)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize()
            .frame(width: labelWidth, alignment: isFirst ? .leading : isLast ? .trailing : .center)
            .offset(x: width * mark.fraction - shift)
    }

    /// The blocks as ridges on the hour line.
    private func track(width: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Capsule()
                .fill(Color(nsColor: .labelColor).opacity(0.14))
                .frame(width: width, height: 1.5)
            ForEach(Array(timeline.blocks.enumerated()), id: \.offset) { _, block in
                let ridge = WorkdayRidge(block: block, width: width)
                RidgeShape(ridge: ridge)
                    .fill(block.density.isEmpty
                        ? AnyShapeStyle(WorkdayProjectPalette.color(block.projectIndex))
                        : AnyShapeStyle(LinearGradient(
                            gradient: densityColors.gradient(block.density),
                            startPoint: .leading,
                            endPoint: .trailing
                        )))
                    .frame(width: ridge.end - ridge.start, height: WorkdayPopoverMetrics.timelineHeight)
                    .contentShape(Rectangle())
                    .offset(x: ridge.start)
                    .help(block.title)
            }
        }
        .frame(width: width, height: WorkdayPopoverMetrics.timelineHeight, alignment: .bottomLeading)
    }

    /// Everything but 2 pt on both sides of the now marker, so it stands apart from a block that is still running.
    @ViewBuilder
    private func markerGap(at marker: CGFloat?) -> some View {
        if let marker {
            HStack(spacing: 0) {
                Rectangle().frame(width: max(0, marker - 2))
                Color.clear.frame(width: 6)
                Rectangle()
            }
        } else {
            Rectangle()
        }
    }
}

/// A ridge standing on the bottom edge of its frame, which spans the block.
private struct RidgeShape: Shape {
    let ridge: WorkdayRidge

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addLines(ridge.points.map { point in
            CGPoint(x: rect.minX + point.x - ridge.start, y: rect.maxY - rect.height * point.height)
        })
        path.closeSubpath()
        return path
    }
}

/// Trickle to peak in equal columns: the level's colour, its name, and the day's time at it, over what they were
/// measured against.
struct WorkdayDensityScale: View {
    let legend: [WorkdayDensityLegendItem]
    let baselineTitle: String?
    @Environment(\.densityColorScheme) private var densityColors

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 3) {
                ForEach(legend) { item in
                    VStack(alignment: .leading, spacing: 1) {
                        Capsule()
                            .fill(densityColors.color(item.tier))
                            .frame(height: 4)
                            .padding(.bottom, 4)
                        Text(item.name)
                            .foregroundStyle(.secondary)
                        Text(item.durationTitle)
                            .fontWeight(.medium)
                            .monospacedDigit()
                    }
                    .opacity(item.hasMinutes ? 1 : 0.4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let baselineTitle {
                Text(baselineTitle)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .help(WorkdayPopoverPresentation.densityScaleHelp)
        // The timeline speaks the levels.
        .accessibilityHidden(true)
    }
}

/// Text and icons that only show a background under the pointer or while pressed.
struct QuietButtonStyle: ButtonStyle {
    static let inset: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration)
    }

    private struct Surface: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, QuietButtonStyle.inset)
                .frame(minWidth: 26, minHeight: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(nsColor: .labelColor).opacity(fillOpacity))
                )
                .opacity(isEnabled ? 1 : 0.35)
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }

        private var fillOpacity: Double {
            guard isEnabled else { return 0 }
            return configuration.isPressed ? 0.16 : isHovered ? 0.08 : 0
        }
    }
}

/// A full-width row that opens a page: a soft fill on hover and press.
struct TopicRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration)
    }

    private struct Surface: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(nsColor: .labelColor).opacity(configuration.isPressed ? 0.14 : isHovered ? 0.07 : 0))
                )
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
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
