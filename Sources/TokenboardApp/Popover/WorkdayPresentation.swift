import Foundation
import TokenboardCore

/// How long ago the last successful local scan finished.
struct RecencyPresentation: Equatable, Sendable {
    let visualTitle: String
    let accessibilityTitle: String

    init(lastUpdated: Date?, relativeTo: Date) {
        guard let lastUpdated else {
            visualTitle = "Never updated"
            accessibilityTitle = "Never updated"
            return
        }
        let visualFormatter = RelativeDateTimeFormatter()
        visualFormatter.unitsStyle = .abbreviated
        visualTitle = visualFormatter.localizedString(for: lastUpdated, relativeTo: relativeTo)
        let accessibilityFormatter = RelativeDateTimeFormatter()
        accessibilityFormatter.unitsStyle = .full
        accessibilityTitle = "Updated \(accessibilityFormatter.localizedString(for: lastUpdated, relativeTo: relativeTo))"
    }
}

struct RefreshPresentation: Equatable, Sendable {
    let isInProgress: Bool
    let title: String
    let accessibilityTitle: String
    let helpTitle: String

    static func make(
        lastUpdated: Date?,
        relativeTo date: Date,
        isRefreshPending: Bool,
        isImporting: Bool
    ) -> RefreshPresentation {
        if isRefreshPending || isImporting {
            return RefreshPresentation(
                isInProgress: true,
                title: "Refreshing…",
                accessibilityTitle: "Refreshing local usage",
                helpTitle: "Refreshing local usage…"
            )
        }
        let recency = RecencyPresentation(lastUpdated: lastUpdated, relativeTo: date)
        return RefreshPresentation(
            isInProgress: false,
            title: recency.visualTitle,
            accessibilityTitle: "\(recency.accessibilityTitle). Refresh local usage.",
            helpTitle: "Refresh local usage"
        )
    }
}

/// The menu bar item: the Tokenboard dial and one value.
struct StatusItemPresentation: Equatable, Sendable {
    enum Symbol: Equatable, Sendable {
        case dial
        case system(String)
    }

    let title: String
    let symbol: Symbol
    let accessibilityLabel: String

    static func make(state: AppPublishedState, now: Date) -> StatusItemPresentation {
        switch WorkdayPopoverPresentation.contentKind(state: state) {
        case .failed:
            return StatusItemPresentation(
                title: "Unavailable",
                symbol: .system("exclamationmark.triangle"),
                accessibilityLabel: "Tokenboard is unavailable"
            )
        case .loading:
            return StatusItemPresentation(
                title: "",
                symbol: .system("hourglass"),
                accessibilityLabel: state.lastUpdated == nil
                    ? "Tokenboard is importing usage"
                    : "Tokenboard is loading usage"
            )
        case .ready:
            switch state.menuBarValue {
            case .focusTime:
                let minutes = todayFocusMinutes(state: state, now: now)
                let title = minutes.map { ValueFormatter.duration(minutes: $0) } ?? "—"
                return StatusItemPresentation(
                    title: title,
                    symbol: .dial,
                    accessibilityLabel: minutes.map {
                        "Tokenboard, \(WorkdayPopoverPresentation.spokenDuration($0)) estimated focus today"
                    } ?? "Tokenboard, focus time unavailable"
                )
            case .tokens, .apiValue:
                let title = state.presentation?.statusTitle ?? "0"
                return StatusItemPresentation(
                    title: title,
                    symbol: .dial,
                    accessibilityLabel: "Tokenboard, \(title) today, \(TokenScopePresentation.title(state.selectedTokenScope))"
                )
            }
        }
    }

    /// Estimated focus is derived from activity slices, which every token scope shares.
    static func todayFocusMinutes(state: AppPublishedState, now: Date) -> Int? {
        let today = state.historyState.snapshots?[.today] ?? state.allTokenTodaySnapshot
        guard let today, today.currentInterval.contains(now) else { return nil }
        return today.workPatterns?.totalGradedFocusMinutes
    }
}

enum TokenScopePresentation {
    static func title(_ scope: UsageTokenScope) -> String {
        switch scope {
        case .all: "All tokens"
        case .input: "Input tokens"
        case .output: "Output tokens"
        }
    }

    static func option(_ scope: UsageTokenScope) -> String {
        switch scope {
        case .all: "All"
        case .input: "Input"
        case .output: "Output"
        }
    }

    static func currencyTitle(_ currency: DisplayCurrency) -> String {
        let name = switch currency {
        case .usd: "US Dollar"
        case .eur: "Euro"
        case .jpy: "Japanese Yen"
        case .gbp: "British Pound"
        case .cny: "Chinese Yuan"
        }
        return "\(currency.rawValue) · \(name)"
    }
}

/// A run of one density tier, as fractions of the shape it sits in (a timeline block or a week bar), in order.
/// `tier` is `nil` for time before tool calls were counted.
struct WorkdayDensityRun: Equatable, Sendable {
    let startFraction: Double
    let endFraction: Double
    let tier: WorkDensityTier?
}

/// One focus block on the day timeline, as fractions of the visible span.
struct WorkdayTimelineBlock: Equatable, Sendable {
    let startFraction: Double
    let endFraction: Double
    let title: String
    /// Project colour slot, when per-project detail is known. Drawn as a strip under the block: the block's own
    /// colour shows work density.
    let projectIndex: Int?
    /// The block's density runs as fractions of the block; empty when the block is ungraded.
    var density: [WorkdayDensityRun] = []
}

/// One entry of the density legend under the timeline, e.g. `Dense 2h 40m`.
struct WorkdayDensityLegendItem: Equatable, Sendable, Identifiable {
    let tier: WorkDensityTier
    let title: String

    var id: Int { tier.rawValue }
}

struct WorkdayTimelineMark: Equatable, Sendable {
    let label: String
    let fraction: Double
}

struct WorkdayTimeline: Equatable, Sendable {
    static let defaultStartHour = 6

    let startHour: Int
    let blocks: [WorkdayTimelineBlock]
    let marks: [WorkdayTimelineMark]
    let nowFraction: Double?
    let accessibilityTitle: String
}

/// One row of the Projects section. Rows are keyed by project id: two folders with the same name are two rows.
struct WorkdayProjectRow: Equatable, Sendable, Identifiable {
    static let unattributedID = "unattributed"
    static let otherProjectsID = "other-projects"

    let id: String
    let name: String
    let focusTitle: String
    let tokenTitle: String
    /// Colour slot; `nil` for the neutral "other projects" and unattributed rows.
    let projectIndex: Int?
    let accessibilityTitle: String
}

/// The Projects section. Tokens stand in for tasks: the adapters do not count tasks yet, so a per-project task
/// count would be a misleading zero.
enum WorkdayProjectsPresentation: Equatable, Sendable {
    /// Nothing to show: the day is empty, or detail is still loading.
    case hidden
    /// Tracking is off: one quiet row offering to turn it on.
    case offer(title: String)
    /// Tracking is on but this day has no project detail.
    case empty(message: String)
    case rows(trailingTitle: String, rows: [WorkdayProjectRow])
}

struct WorkdayStripDay: Equatable, Sendable, Identifiable {
    let dayOffset: Int
    let letter: String
    /// Graded focus, which sets the bar's height.
    let focusMinutes: Int
    let heightFraction: Double
    /// The bar's fill from the base up: dense, steady, light, then ungraded, each by its graded share.
    let density: [WorkdayDensityRun]
    let isSelected: Bool
    let accessibilityTitle: String

    var id: Int { dayOffset }
}

struct WorkdayDayPresentation: Equatable, Sendable {
    let focusTitle: String
    /// `of 8h 25m active` when density lowered the headline below the active time; otherwise `nil`.
    let focusDetail: String?
    let focusAccessibilityTitle: String
    let focusNote: String?
    /// Minutes per density tier under the timeline; empty when the day has no graded time.
    let densityLegend: [WorkdayDensityLegendItem]
    let tokenTitle: String
    let apiValueTitle: String
    let pricingWarning: String?
    let timeline: WorkdayTimeline
    let taskTitle: String
    let toolCallTitle: String
    let lines: WorkdayLinesPresentation
    let blockCountTitle: String
    let longestBlockTitle: String
    let projects: WorkdayProjectsPresentation
    let emptyMessage: String?
}

/// The LINES cell: lines added and removed in the user's commits that day, from git. The agent edit counters
/// stay in the ledger but are not shown: they count a rewritten file as all added and miss overwrites.
struct WorkdayLinesPresentation: Equatable, Sendable {
    /// `nil` shows `—`: off, still reading, or git unavailable.
    let addedTitle: String?
    let removedTitle: String?
    /// Whether anything changed, so the values take their colours.
    let hasChanges: Bool
    let caption: String
    let accessibilityLabel: String

    static let offCaption = "Git counting off"
    static let loadingCaption = "Reading git…"
    static let unavailableCaption = "Git unavailable"
    static let noCommitsCaption = "No commits"

    static func make(_ state: GitLinesLoadState, dayStart: Date, calendar: Calendar) -> WorkdayLinesPresentation {
        switch state {
        case .off: return unknown(offCaption, spoken: "Lines from git are off")
        case .loading: return unknown(loadingCaption, spoken: "Reading lines from git")
        case .unavailable: return unknown(unavailableCaption, spoken: "Lines unavailable: git is not installed")
        case let .counted(snapshot):
            let day = snapshot.day(containing: dayStart, calendar: calendar)
            let added = "+\(ValueFormatter.compactTokens(day.linesAdded))"
            let removed = "−\(ValueFormatter.compactTokens(day.linesRemoved))"
            guard day.commitCount > 0 else {
                return WorkdayLinesPresentation(
                    addedTitle: added, removedTitle: removed, hasChanges: false,
                    caption: noCommitsCaption, accessibilityLabel: "Lines, no commits"
                )
            }
            let repositories = day.repositoryCount == 1 ? "1 repo" : "\(day.repositoryCount) repos"
            let spokenRepositories = day.repositoryCount == 1 ? "1 repository" : "\(day.repositoryCount) repositories"
            return WorkdayLinesPresentation(
                addedTitle: added,
                removedTitle: removed,
                hasChanges: day.linesAdded > 0 || day.linesRemoved > 0,
                caption: "in \(repositories)",
                accessibilityLabel: """
                Lines, \(ValueFormatter.exactTokens(day.linesAdded)) added, \
                \(ValueFormatter.exactTokens(day.linesRemoved)) removed in \(spokenRepositories)
                """
            )
        }
    }

    private static func unknown(_ caption: String, spoken: String) -> WorkdayLinesPresentation {
        WorkdayLinesPresentation(
            addedTitle: nil, removedTitle: nil, hasChanges: false, caption: caption, accessibilityLabel: spoken
        )
    }
}

/// Everything the single Tokenboard popover shows: one local day out of the last seven.
struct WorkdayPopoverPresentation: Equatable, Sendable {
    static let visibleDayCount = 7

    enum ContentKind: Equatable, Sendable {
        case loading
        case failed
        case ready
    }

    enum Content: Equatable, Sendable {
        case loading(title: String, detail: String)
        case failed(message: String, offersRecovery: Bool)
        case ready(WorkdayDayPresentation)
    }

    let dayOffset: Int
    let dayTitle: String
    let canSelectPreviousDay: Bool
    let canSelectNextDay: Bool
    let content: Content
    let week: [WorkdayStripDay]
    /// The Insights tab for the seven days ending with the selected day; `nil` until its history loads.
    let insights: WorkdayInsightsPresentation?

    static func contentKind(state: AppPublishedState, startupError: String? = nil) -> ContentKind {
        if startupError != nil { return .failed }
        if case .failed = state.lifecycle { return .failed }
        if case .recoveryRequired = state.health.database { return .failed }
        if state.summaryError != nil, state.presentation == nil { return .failed }
        if case .failed = state.historyState { return .failed }
        let awaitingFirstUsage = state.isImporting
            && state.lastUpdated == nil
            && (state.presentation?.tokenTotal ?? 0) == 0
        if awaitingFirstUsage || state.presentation == nil
            || state.historyState.snapshots?[.sevenDays] == nil {
            return .loading
        }
        return .ready
    }

    static func make(
        state: AppPublishedState,
        dayOffset requestedOffset: Int,
        now: Date,
        calendar: Calendar,
        startupError: String? = nil
    ) -> WorkdayPopoverPresentation {
        let dayOffset = min(max(requestedOffset, 0), visibleDayCount - 1)
        let dayStart = Self.dayStart(offset: dayOffset, now: now, calendar: calendar)
        let content: Content
        var week: [WorkdayStripDay] = []
        var insights: WorkdayInsightsPresentation?
        switch contentKind(state: state, startupError: startupError) {
        case .failed:
            content = .failed(
                message: failureMessage(state: state, startupError: startupError),
                offersRecovery: {
                    if case .recoveryRequired = state.health.database { return true }
                    return false
                }()
            )
        case .loading:
            content = .loading(
                title: state.lastUpdated == nil ? "Importing usage…" : "Loading usage…",
                detail: "Your day appears as soon as local records are parsed."
            )
        case .ready:
            let snapshot = state.historyState.snapshots![.sevenDays]!
            content = .ready(day(
                snapshot: snapshot,
                state: state,
                dayOffset: dayOffset,
                dayStart: dayStart,
                now: now,
                calendar: calendar
            ))
            week = strip(snapshot: snapshot, dayOffset: dayOffset, now: now, calendar: calendar)
            insights = WorkdayInsightsPresentation.make(
                history: state.insightHistory,
                gitLines: state.gitLines,
                dayStart: dayStart,
                isToday: dayOffset == 0,
                calendar: calendar
            )
        }
        return WorkdayPopoverPresentation(
            dayOffset: dayOffset,
            dayTitle: dayTitle(offset: dayOffset, dayStart: dayStart, calendar: calendar),
            canSelectPreviousDay: dayOffset < visibleDayCount - 1,
            canSelectNextDay: dayOffset > 0,
            content: content,
            week: week,
            insights: insights
        )
    }

    // MARK: - Day

    private static func day(
        snapshot: UsageHistorySnapshot,
        state: AppPublishedState,
        dayOffset: Int,
        dayStart: Date,
        now: Date,
        calendar: Calendar
    ) -> WorkdayDayPresentation {
        let localDay = LocalDay(date: dayStart, calendar: calendar)
        let point = snapshot.points.first { $0.hourStart == nil && $0.localDay.value == localDay.value }
        let workDay = snapshot.workPatterns?.days.first { $0.localDay.value == localDay.value }
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
        let isBeforeCoverage = snapshot.workPatterns.map { dayEnd <= $0.coverageStart } ?? true

        let activeMinutes = workDay?.focusMinuteCount ?? 0
        let focusMinutes = workDay?.gradedFocusMinuteCount ?? 0
        let density = workDay?.density ?? .zero
        let focusTitle = isBeforeCoverage ? "—" : ValueFormatter.duration(minutes: focusMinutes)
        let isGraded = !isBeforeCoverage && density.totalMinutes > density.ungraded
        let focusDetail = isGraded && focusMinutes != activeMinutes
            ? "of \(ValueFormatter.duration(minutes: activeMinutes)) active"
            : nil
        let focusNote: String? = isBeforeCoverage
            ? snapshot.workPatterns.map {
                "Focus timing starts \($0.coverageStart.formatted(date: .abbreviated, time: .omitted))."
            } ?? "Focus timing is unavailable for this day."
            : nil

        let tokens = point?.tokenTotal ?? 0
        let breakdown = point?.breakdown
        let scopeLabel = state.selectedTokenScope == .all ? "tokens" : "\(state.selectedTokenScope.rawValue) tokens"
        let currency = state.selectedDisplayCurrency
        let apiValueTitle: String
        if let breakdown,
           let converted = CurrencyConverter.convert(
               usd: breakdown.knownAPIEquivalentUSD,
               to: currency,
               rates: breakdown.exchangeRates?.rates
           ) {
            apiValueTitle = "≈ \(ValueFormatter.currency(converted, currency: currency))"
        } else if tokens == 0 {
            apiValueTitle = "≈ \(ValueFormatter.currency(0, currency: currency))"
        } else {
            apiValueTitle = "\(currency.rawValue) estimate unavailable"
        }

        let activity = point?.agentActivity?.totals ?? .zero
        let blocks = dayBlocks(snapshot: snapshot, dayStart: dayStart, dayEnd: dayEnd)
        let longest = workDay?.longestFocusSessionMinutes ?? blocks.map(\.minuteCount).max() ?? 0
        let blockCount = workDay?.focusSessionCount ?? blocks.count
        let isEmptyDay = tokens == 0 && activeMinutes == 0
        let projectSplit = projectSplit(state: state, blocks: blocks, day: DateInterval(start: dayStart, end: dayEnd))

        return WorkdayDayPresentation(
            focusTitle: focusTitle,
            focusDetail: focusDetail,
            focusAccessibilityTitle: isBeforeCoverage
                ? "Estimated focus unavailable"
                : "\(spokenDuration(focusMinutes)) estimated focus"
                    + (focusDetail == nil ? "" : ", of \(spokenDuration(activeMinutes)) active"),
            focusNote: focusNote,
            densityLegend: isGraded ? densityLegend(density) : [],
            tokenTitle: "\(ValueFormatter.exactTokens(tokens)) \(scopeLabel)",
            apiValueTitle: apiValueTitle,
            pricingWarning: pricingWarning(breakdown: breakdown, presentation: state.presentation),
            timeline: timeline(
                blocks: blocks,
                dayStart: dayStart,
                dayEnd: dayEnd,
                now: dayOffset == 0 ? now : nil,
                calendar: calendar,
                projects: projectSplit.map { split in
                    split.split.blockProjectIDs.map { id in
                        id.map { id in
                            BlockProject(
                                index: split.slots[id],
                                label: split.split.projects.first { $0.id == id }?.label ?? ProjectDaySplit.unknownLabel
                            )
                        }
                    }
                }
            ),
            taskTitle: state.agentActivityCounted ? ValueFormatter.exactTokens(activity.tasks) : "—",
            toolCallTitle: !state.agentActivityCounted ? Self.activityNotCountedCaption : activity.toolCalls == 1
                ? "1 tool call" : "\(ValueFormatter.exactTokens(activity.toolCalls)) tool calls",
            lines: WorkdayLinesPresentation.make(state.gitLines, dayStart: dayStart, calendar: calendar),
            blockCountTitle: "\(blockCount)",
            longestBlockTitle: blockCount == 0 ? "no blocks" : "longest \(ValueFormatter.duration(minutes: longest))",
            projects: projectsSection(
                state: state,
                split: projectSplit,
                dayTokens: tokens,
                scopeLabel: scopeLabel,
                isEmptyDay: isEmptyDay
            ),
            emptyMessage: isEmptyDay
                ? (dayOffset == 0 ? "No AI work recorded yet today." : "No AI work recorded on this day.")
                : nil
        )
    }

    static let activityNotCountedCaption = "Not counted yet"

    // MARK: - Density

    static func densityTitle(_ tier: WorkDensityTier) -> String {
        switch tier {
        case .dense: "Dense"
        case .steady: "Steady"
        case .light: "Light"
        }
    }

    /// Dense first, as in the legend; tiers without minutes are left out.
    private static func densityLegend(_ density: WorkDensityMinutes) -> [WorkdayDensityLegendItem] {
        [(WorkDensityTier.dense, density.dense), (.steady, density.steady), (.light, density.light)]
            .filter { $0.1 > 0 }
            .map { WorkdayDensityLegendItem(tier: $0.0, title: "\(densityTitle($0.0)) \(ValueFormatter.duration(minutes: $0.1))") }
    }

    /// A week bar's fill, dense at the base: each tier's share of the graded focus.
    static func weekBarDensity(_ density: WorkDensityMinutes) -> [WorkdayDensityRun] {
        let policy = WorkDensityPolicy.standard
        let parts: [(WorkDensityTier?, Int)] = [
            (.dense, density.dense * policy.densePercent),
            (.steady, density.steady * policy.steadyPercent),
            (.light, density.light * policy.lightPercent),
            (nil, density.ungraded * policy.percent(for: nil)),
        ].filter { $0.1 > 0 }
        let total = Double(parts.reduce(0) { $0 + $1.1 })
        guard total > 0 else { return [] }
        var start = 0.0
        return parts.map { tier, weight in
            let end = min(1, start + Double(weight) / total)
            defer { start = end }
            return WorkdayDensityRun(startFraction: start, endFraction: end, tier: tier)
        }
    }

    /// A block's density runs as fractions of the block.
    static func blockDensity(_ block: WorkPatternFocusBlock) -> [WorkdayDensityRun] {
        let span = block.end.timeIntervalSince(block.start)
        guard span > 0 else { return [] }
        return block.densitySegments.map { segment in
            WorkdayDensityRun(
                startFraction: min(max(segment.start.timeIntervalSince(block.start) / span, 0), 1),
                endFraction: min(max(segment.end.timeIntervalSince(block.start) / span, 0), 1),
                tier: segment.tier
            )
        }
    }

    /// `4h 35m light, 30m steady` for a block's tooltip; empty when the block is ungraded.
    private static func densitySummary(_ block: WorkPatternFocusBlock) -> String {
        guard !block.densitySegments.isEmpty else { return "" }
        let density = block.density
        return [(WorkDensityTier.dense, density.dense), (.steady, density.steady), (.light, density.light)]
            .filter { $0.1 > 0 }
            .map { "\(ValueFormatter.duration(minutes: $0.1)) \(densityTitle($0.0).lowercased())" }
            .joined(separator: ", ")
    }

    // MARK: - Projects

    static let projectColorSlotCount = 6

    struct BlockProject: Equatable {
        let index: Int?
        let label: String
    }

    private struct DayProjects {
        let split: ProjectDaySplit
        let slots: [String: Int]
    }

    /// The day's project split, when tracking is on and detail for the selected token scope has been read.
    private static func projectSplit(
        state: AppPublishedState,
        blocks: [WorkPatternFocusBlock],
        day: DateInterval
    ) -> DayProjects? {
        guard case let .on(usage?) = state.projectDetail, usage.tokenScope == state.selectedTokenScope else {
            return nil
        }
        let split = ProjectDaySplit.make(blocks: blocks, usage: usage, day: day)
        // Slots are resolved over every project of the visible week, so a project keeps its colour on each day.
        return DayProjects(
            split: split,
            slots: projectColorSlots(for: usage.buckets.map(\.projectID), slotCount: projectColorSlotCount)
        )
    }

    /// Projects listed by name; the rest of the day's projects share one row.
    static let visibleProjectCount = 3

    private static func projectsSection(
        state: AppPublishedState,
        split: DayProjects?,
        dayTokens: Int64,
        scopeLabel: String,
        isEmptyDay: Bool
    ) -> WorkdayProjectsPresentation {
        guard case .on = state.projectDetail else { return .offer(title: "Show time per project") }
        guard !isEmptyDay, let split else { return .hidden }
        guard !split.split.isEmpty else {
            return .empty(message: state.isImporting
                ? "Collecting project detail…"
                : "No project detail for this day.")
        }
        // Only the projects that carried the day get their own row; the rest fold into one, so the list stays
        // short and the rows still add up to the hero.
        let shown = split.split.projects.prefix(visibleProjectCount)
        let folded = split.split.projects.dropFirst(visibleProjectCount)
        var rows = shown.map { project in
            row(
                id: project.id,
                name: project.label,
                focusMinutes: project.focusMinutes,
                tokens: project.tokens,
                scopeLabel: scopeLabel,
                index: split.slots[project.id]
            )
        }
        if !folded.isEmpty {
            rows.append(row(
                id: WorkdayProjectRow.otherProjectsID,
                name: folded.count == 1 ? "1 other project" : "\(folded.count) other projects",
                focusMinutes: folded.reduce(0) { $0 + $1.focusMinutes },
                tokens: folded.reduce(Int64(0)) { total, project in
                    let (sum, overflow) = total.addingReportingOverflow(project.tokens)
                    return overflow ? .max : sum
                },
                scopeLabel: scopeLabel,
                index: nil
            ))
        }
        let attributedTokens = split.split.projects.reduce(Int64(0)) { total, project in
            let (sum, overflow) = total.addingReportingOverflow(project.tokens)
            return overflow ? .max : sum
        }
        let remainingTokens = max(0, dayTokens - attributedTokens)
        if split.split.unattributedFocusMinutes > 0 || remainingTokens > 0 {
            rows.append(row(
                id: WorkdayProjectRow.unattributedID,
                name: "Unattributed",
                focusMinutes: split.split.unattributedFocusMinutes,
                tokens: remainingTokens,
                scopeLabel: scopeLabel,
                index: nil
            ))
        }
        return .rows(trailingTitle: "focus · \(scopeLabel)", rows: rows)
    }

    private static func row(
        id: String,
        name: String,
        focusMinutes: Int,
        tokens: Int64,
        scopeLabel: String,
        index: Int?
    ) -> WorkdayProjectRow {
        WorkdayProjectRow(
            id: id,
            name: name,
            focusTitle: ValueFormatter.duration(minutes: focusMinutes),
            tokenTitle: ValueFormatter.compactTokens(tokens),
            projectIndex: index,
            accessibilityTitle: "\(name), \(spokenDuration(focusMinutes)) estimated focus, "
                + "\(ValueFormatter.exactTokens(tokens)) \(scopeLabel)"
        )
    }

    /// A colour slot per project that depends only on the project ids, never on rank. Each id prefers the slot its
    /// stable hash picks; when two projects of the set prefer the same slot, the larger id moves to the next free
    /// one. Called with the week's projects, a project keeps one colour across the popover; it can only move when
    /// a rival for its slot enters or leaves the week.
    static func projectColorSlots(for ids: [String], slotCount: Int) -> [String: Int] {
        guard slotCount > 0 else { return [:] }
        var taken: Set<Int> = []
        var slots: [String: Int] = [:]
        for id in Set(ids).sorted() {
            let preferred = Int(stableHash(id) % UInt64(slotCount))
            var slot = preferred
            if taken.count < slotCount {
                while taken.contains(slot) { slot = (slot + 1) % slotCount }
            }
            taken.insert(slot)
            slots[id] = slot
        }
        return slots
    }

    /// FNV-1a over UTF-8: unlike `hashValue`, the same in every process.
    private static func stableHash(_ value: String) -> UInt64 {
        value.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { hash, byte in
            (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
    }

    /// Focus blocks that overlap the local day, clipped to it. A block running past midnight appears on both days.
    static func dayBlocks(
        snapshot: UsageHistorySnapshot,
        dayStart: Date,
        dayEnd: Date
    ) -> [WorkPatternFocusBlock] {
        let day = DateInterval(start: dayStart, end: max(dayStart, dayEnd))
        return (snapshot.workPatterns?.focusBlocks ?? []).compactMap { $0.clipped(to: day) }
    }

    /// - Parameter projects: the majority project of each block, when per-project detail is known.
    static func timeline(
        blocks: [WorkPatternFocusBlock],
        dayStart: Date,
        dayEnd: Date,
        now: Date?,
        calendar: Calendar,
        projects: [BlockProject?]? = nil
    ) -> WorkdayTimeline {
        let defaultStart = calendar.date(
            byAdding: .hour,
            value: WorkdayTimeline.defaultStartHour,
            to: dayStart
        ) ?? dayStart
        let startsEarly = blocks.contains { $0.start < defaultStart }
        let startHour = startsEarly ? 0 : WorkdayTimeline.defaultStartHour
        let spanStart = startsEarly ? dayStart : defaultStart
        let span = dayEnd.timeIntervalSince(spanStart)
        func fraction(_ date: Date) -> Double {
            guard span > 0 else { return 0 }
            return min(max(date.timeIntervalSince(spanStart) / span, 0), 1)
        }
        let step = startsEarly ? 6 : 3
        let marks = stride(from: startHour, through: 24, by: step).map { hour -> WorkdayTimelineMark in
            let date = hour == 24 ? dayEnd : (calendar.date(byAdding: .hour, value: hour, to: dayStart) ?? dayEnd)
            return WorkdayTimelineMark(label: String(format: "%02d", hour), fraction: fraction(date))
        }
        let clock = DateFormatter()
        clock.calendar = calendar
        clock.timeZone = calendar.timeZone
        clock.locale = Locale(identifier: "en_GB")
        clock.dateFormat = "HH:mm"
        let timelineBlocks = blocks.enumerated().map { offset, block in
            let project = projects.flatMap { offset < $0.count ? $0[offset] : nil }
            let density = densitySummary(block)
            let span = "\(clock.string(from: block.start))–\(clock.string(from: block.end))"
                + " · \(ValueFormatter.duration(minutes: block.minuteCount))"
                + (density.isEmpty ? "" : " (\(density))")
            return WorkdayTimelineBlock(
                startFraction: fraction(block.start),
                endFraction: fraction(block.end),
                title: project.map { "\(span) · \($0.label)" } ?? span,
                projectIndex: project?.index,
                density: blockDensity(block)
            )
        }
        let nowFraction = now.flatMap { now in
            now >= spanStart && now < dayEnd ? fraction(now) : nil
        }
        let summary = timelineBlocks.isEmpty
            ? "No focus blocks"
            : "\(timelineBlocks.count) focus \(timelineBlocks.count == 1 ? "block" : "blocks"): "
                + timelineBlocks.map(\.title).joined(separator: ", ")
        return WorkdayTimeline(
            startHour: startHour,
            blocks: timelineBlocks,
            marks: marks,
            nowFraction: nowFraction,
            accessibilityTitle: summary
        )
    }

    // MARK: - Week strip

    private static func strip(
        snapshot: UsageHistorySnapshot,
        dayOffset selectedOffset: Int,
        now: Date,
        calendar: Calendar
    ) -> [WorkdayStripDay] {
        let daysByValue = Dictionary(
            (snapshot.workPatterns?.days ?? []).map { ($0.localDay.value, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let offsets = Array((0..<visibleDayCount).reversed())
        let workDays = offsets.map { offset in
            daysByValue[LocalDay(date: dayStart(offset: offset, now: now, calendar: calendar), calendar: calendar).value]
        }
        let minutes = workDays.map { $0?.gradedFocusMinuteCount ?? 0 }
        let maximum = max(minutes.max() ?? 0, 1)
        let letters = calendar.veryShortStandaloneWeekdaySymbols
        let names = calendar.standaloneWeekdaySymbols
        return zip(offsets, zip(minutes, workDays)).map { offset, entry in
            let (focus, workDay) = entry
            let light = workDay?.density.light ?? 0
            let start = dayStart(offset: offset, now: now, calendar: calendar)
            let weekday = calendar.component(.weekday, from: start) - 1
            let name = offset == 0 ? "Today" : names[weekday]
            return WorkdayStripDay(
                dayOffset: offset,
                letter: letters[weekday],
                focusMinutes: focus,
                heightFraction: Double(focus) / Double(maximum),
                density: weekBarDensity(workDay?.density ?? .zero),
                isSelected: offset == selectedOffset,
                accessibilityTitle: "\(name), \(spokenDuration(focus)) estimated focus"
                    + (light > 0 ? ", including \(spokenDuration(light)) of light background work" : "")
            )
        }
    }

    // MARK: - Helpers

    static func dayStart(offset: Int, now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -offset, to: today) ?? today
    }

    private static func dayTitle(offset: Int, dayStart: Date, calendar: Calendar) -> String {
        if offset == 0 { return "Today" }
        if offset == 1 { return "Yesterday" }
        return shortDayTitle(dayStart, calendar: calendar)
    }

    /// `Sat 28 Nov`, in the viewing zone and the user's locale.
    static func shortDayTitle(_ dayStart: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return formatter.string(from: dayStart)
    }

    private static func failureMessage(state: AppPublishedState, startupError: String?) -> String {
        if let startupError { return startupError }
        if case let .recoveryRequired(message) = state.health.database { return message }
        if case let .failed(message) = state.lifecycle { return message }
        if case let .failed(message) = state.historyState { return message }
        return state.summaryError ?? "Local usage is unavailable."
    }

    static func pricingWarning(breakdown: UsageBreakdown?, presentation: MenuPresentation?) -> String? {
        guard let breakdown, breakdown.unpricedTokens > 0 else { return nil }
        let models = Set((presentation?.unpricedUsage ?? []).map { usage in
            let model = usage.reason == .opaqueModel ? "Unidentified model" : usage.observedModelID
            return "\(usage.provider.displayName): \(model)"
        }).sorted()
        let details = models.isEmpty ? "" : "\n\nMissing or incomplete pricing for:\n"
            + models.map { "• \($0)" }.joined(separator: "\n")
        return "This estimate excludes \(ValueFormatter.compactTokens(breakdown.unpricedTokens)) unpriced tokens.\(details)\n\nUpdate pricing from ⚙︎ → Pricing."
    }

    static func spokenDuration(_ minutes: Int) -> String {
        let hours = minutes / 60
        let remainder = minutes % 60
        switch (hours, remainder) {
        case (0, let m): return m == 1 ? "1 minute" : "\(m) minutes"
        case (let h, 0): return h == 1 ? "1 hour" : "\(h) hours"
        case let (h, m): return "\(h == 1 ? "1 hour" : "\(h) hours") \(m == 1 ? "1 minute" : "\(m) minutes")"
        }
    }
}
