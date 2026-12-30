import Foundation
import TokenboardCore

/// How long ago the last successful local scan finished.
package struct RecencyPresentation: Equatable, Sendable {
    package let visualTitle: String
    package let accessibilityTitle: String

    package init(lastUpdated: Date?, relativeTo: Date) {
        guard let lastUpdated else {
            visualTitle = "Never updated"
            accessibilityTitle = "Never updated"
            return
        }
        // The formatter would say "in 0 seconds".
        guard relativeTo.timeIntervalSince(lastUpdated) >= 1 else {
            visualTitle = "just now"
            accessibilityTitle = "Updated just now"
            return
        }
        visualTitle = RelativeTime.text(lastUpdated, relativeTo: relativeTo, style: .abbreviated)
        accessibilityTitle = "Updated \(RelativeTime.text(lastUpdated, relativeTo: relativeTo, style: .full))"
    }
}

package struct RefreshPresentation: Equatable, Sendable {
    package let isInProgress: Bool
    package let accessibilityTitle: String
    package let helpTitle: String

    package static func make(
        lastUpdated: Date?,
        relativeTo date: Date,
        isRefreshPending: Bool,
        isImporting: Bool
    ) -> RefreshPresentation {
        if isRefreshPending || isImporting {
            return RefreshPresentation(
                isInProgress: true,
                accessibilityTitle: "Refreshing local usage",
                helpTitle: "Refreshing local usage…"
            )
        }
        let recency = RecencyPresentation(lastUpdated: lastUpdated, relativeTo: date)
        return RefreshPresentation(
            isInProgress: false,
            accessibilityTitle: "\(recency.accessibilityTitle). Refresh local usage.",
            helpTitle: lastUpdated == nil
                ? "Never updated. Refresh local usage"
                : "Updated \(recency.visualTitle). Refresh local usage"
        )
    }
}

/// The menu bar item: the Tokenboard dial and one value.
package struct StatusItemPresentation: Equatable, Sendable {
    package enum Symbol: Equatable, Sendable {
        /// The day's focus as a share of the daily limit, 0 to 1.
        case dial(progress: Double)
        case system(String)
    }

    package let title: String
    package let symbol: Symbol
    package let accessibilityLabel: String
    /// What the dial stands for; `nil` without a dial.
    package var toolTip: String?

    package init(title: String, symbol: Symbol, accessibilityLabel: String, toolTip: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.accessibilityLabel = accessibilityLabel
        self.toolTip = toolTip
    }

    /// - Parameter dailyLimitMinutes: what fills the dial, whichever value stands beside it.
    package static func make(state: AppPublishedState, now: Date, dailyLimitMinutes: Int) -> StatusItemPresentation {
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
                accessibilityLabel: state.onboardingRequired
                    ? "Tokenboard is not set up yet"
                    : state.lastUpdated == nil ? "Tokenboard is importing usage" : "Tokenboard is loading usage"
            )
        case .ready:
            let minutes = todayFocusMinutes(state: state, now: now)
            let symbol = Symbol.dial(progress: dialProgress(focusMinutes: minutes, dailyLimitMinutes: dailyLimitMinutes))
            let toolTip = minutes.map {
                "\(ValueFormatter.duration(minutes: $0)) of focus today. The ring is full at your "
                    + "\(WorkloadPresentation.hours(dailyLimitMinutes)) limit."
            }
            switch state.menuBarValue {
            case .focusTime:
                let title = minutes.map { ValueFormatter.duration(minutes: $0) } ?? "—"
                return StatusItemPresentation(
                    title: title,
                    symbol: symbol,
                    accessibilityLabel: minutes.map {
                        "Tokenboard, \(WorkdayPopoverPresentation.spokenDuration($0)) estimated focus today"
                    } ?? "Tokenboard, focus time unavailable",
                    toolTip: toolTip
                )
            case .tokens, .apiValue:
                let title = state.presentation?.statusTitle ?? "0"
                return StatusItemPresentation(
                    title: title,
                    symbol: symbol,
                    accessibilityLabel: "Tokenboard, \(title) today, \(TokenScopePresentation.title(state.selectedTokenScope))",
                    toolTip: toolTip
                )
            }
        }
    }

    /// Empty while today's focus is unknown, full once it reaches the limit.
    static func dialProgress(focusMinutes: Int?, dailyLimitMinutes: Int) -> Double {
        guard let focusMinutes, dailyLimitMinutes > 0 else { return 0 }
        return min(max(Double(focusMinutes) / Double(dailyLimitMinutes), 0), 1)
    }

    /// Estimated focus is derived from activity slices, which every token scope shares.
    package static func todayFocusMinutes(state: AppPublishedState, now: Date) -> Int? {
        let today = state.historyState.snapshots?[.today] ?? state.allTokenTodaySnapshot
        guard let today, today.currentInterval.contains(now) else { return nil }
        return today.workPatterns?.totalGradedFocusMinutes
    }
}

package enum TokenScopePresentation {
    package static func title(_ scope: UsageTokenScope) -> String {
        switch scope {
        case .all: "All tokens"
        case .input: "Input tokens"
        case .output: "Output tokens"
        }
    }

    package static func option(_ scope: UsageTokenScope) -> String {
        switch scope {
        case .all: "All"
        case .input: "Input"
        case .output: "Output"
        }
    }

    package static func currencyTitle(_ currency: DisplayCurrency) -> String {
        let name = switch currency {
        case .usd: "US Dollar"
        case .eur: "Euro"
        case .jpy: "Japanese Yen"
        case .gbp: "British Pound"
        case .cny: "Chinese Yuan"
        }
        return "\(name) (\(currency.rawValue))"
    }
}

/// A run of one density tier, as fractions of the shape it sits in (a timeline block or a week bar), in order.
/// `tier` is `nil` for time before tool calls were counted.
package struct WorkdayDensityRun: Equatable, Sendable {
    package let startFraction: Double
    package let endFraction: Double
    package let tier: WorkDensityTier?

    package struct GradientStop: Equatable, Sendable {
        package let fraction: Double
        package let tier: WorkDensityTier?
    }

    /// Each tier blends into the next over a short stretch instead of a hard edge. Without runs, neutral throughout.
    package static func gradientStops(_ runs: [WorkdayDensityRun]) -> [GradientStop] {
        guard !runs.isEmpty else { return [GradientStop(fraction: 0, tier: nil)] }
        func width(_ index: Int) -> Double { runs[index].endFraction - runs[index].startFraction }
        return runs.indices.flatMap { index in
            let run = runs[index]
            let leading = index == 0 ? 0 : min(0.04, width(index) / 3, width(index - 1) / 3)
            let trailing = index == runs.count - 1 ? 0 : min(0.04, width(index) / 3, width(index + 1) / 3)
            return [
                GradientStop(fraction: run.startFraction + leading, tier: run.tier),
                GradientStop(fraction: run.endFraction - trailing, tier: run.tier),
            ]
        }
    }
}

/// One focus block on the day timeline, as fractions of the visible span.
package struct WorkdayTimelineBlock: Equatable, Sendable {
    package let startFraction: Double
    package let endFraction: Double
    package let title: String
    /// Project colour slot, when per-project detail is known. Colours an ungraded block; a graded one shows its
    /// density and names the project in its tooltip.
    package let projectIndex: Int?
    /// The block's density runs as fractions of the block; empty when the block is ungraded.
    package var density: [WorkdayDensityRun] = []
}

/// One column of the density scale on the Pace page: the level's name over its time that day.
package struct WorkdayDensityLegendItem: Equatable, Sendable, Identifiable {
    package let tier: WorkDensityTier
    package let name: String
    /// `2h 40m`, or `—` when the day has no time at this level.
    package let durationTitle: String
    /// `false` dims the column: the day never reached this level.
    package let hasMinutes: Bool

    package var id: Int { tier.rawValue }
    /// `Dense 2h 40m`, for accessibility.
    package var title: String { hasMinutes ? "\(name) \(durationTitle)" : "\(name) none" }
}

/// `4h 40m at peak pace`: the day's leading level, the headline of the Pace page.
package struct WorkdayMainDensity: Equatable, Sendable {
    package let tier: WorkDensityTier
    package let title: String
}

package struct WorkdayTimelineMark: Equatable, Sendable {
    package let label: String
    package let fraction: Double
}

package struct WorkdayTimeline: Equatable, Sendable {
    package static let defaultStartHour = 6

    package let startHour: Int
    package let blocks: [WorkdayTimelineBlock]
    package let marks: [WorkdayTimelineMark]
    package let nowFraction: Double?
    package let accessibilityTitle: String
}

/// One row of the Projects section. Rows are keyed by project id: two folders with the same name are two rows.
package struct WorkdayProjectRow: Equatable, Sendable, Identifiable {
    package static let unattributedID = "unattributed"
    package static let otherProjectsID = "other-projects"

    package let id: String
    package let name: String
    package let focusTitle: String
    package let tokenTitle: String
    /// Colour slot; `nil` for the neutral "other projects" and unattributed rows.
    package let projectIndex: Int?
    package let accessibilityTitle: String
}

/// The Projects section. Tokens stand in for tasks: the adapters do not count tasks yet, so a per-project task
/// count would be a misleading zero.
package enum WorkdayProjectsPresentation: Equatable, Sendable {
    /// Nothing to show: the day is empty, or detail is still loading.
    case hidden
    /// Tracking is off: one quiet row offering to turn it on.
    case offer(title: String)
    /// Tracking is on but this day has no project detail.
    case empty(message: String)
    case rows(trailingTitle: String, rows: [WorkdayProjectRow])
}

package struct WorkdayStripDay: Equatable, Sendable, Identifiable {
    package let dayOffset: Int
    package let letter: String
    /// Graded focus, which sets the bar's height.
    package let focusMinutes: Int
    package let heightFraction: Double
    /// The bar's fill from the base up: peak down to trickle, then ungraded, each by its graded share.
    package let density: [WorkdayDensityRun]
    package let isSelected: Bool
    package let accessibilityTitle: String

    package var id: Int { dayOffset }
}

/// The right side of a front page row: a quiet detail before the value.
package struct WorkdayTopicSummary: Equatable, Sendable {
    package let detail: String?
    package var value: String?
}

/// The large number of the front page with what it stands for; ⚙︎ → Headline chooses which number.
package struct WorkdayHeadline: Equatable, Sendable {
    package let title: String
    /// `Estimated focus, of 8h 25m active`, or `Tokens, 8h 25m estimated focus`.
    package let caption: String
    /// Why there is no number.
    package let note: String?
    package let help: String
    package let accessibilityTitle: String
}

package struct WorkdayDayPresentation: Equatable, Sendable {
    package let headline: WorkdayHeadline
    package let focusTitle: String
    /// Every density level, trickle to peak, with the day's minutes; empty when the day has no graded time.
    package let densityLegend: [WorkdayDensityLegendItem]
    /// What the levels were measured against, under the scale; `nil` when the scale is hidden.
    package let densityBaselineTitle: String?
    /// The Pace page's headline: the level that took most of the day, or what is known without grades.
    package let paceTitle: String
    package let tokenTitle: String
    /// `1.63B`; `tokenTitle` has the exact count.
    package let compactTokenTitle: String
    package let apiValueTitle: String
    /// `apiValueTitle`, or `—` when the currency has no approved rate.
    package let compactAPIValueTitle: String
    package let pricingWarning: String?
    package let timeline: WorkdayTimeline
    /// The day's tasks and tool calls; `nil` until an adapter has ever counted one.
    package let taskCountTitle: String?
    package let toolCallCountTitle: String?
    package let lines: WorkdayLinesPresentation
    package let blockCountTitle: String
    /// `nil` when the day has no blocks.
    package let longestBlockTitle: String?
    package let projects: WorkdayProjectsPresentation
    package let projectsSummary: WorkdayTopicSummary
    /// The tasks half of the Output row, `38 tasks`; `nil` when they were never counted.
    package let outputSummary: String?
    /// `nil` when no model has tokens that day in the selected scope.
    package let models: WorkdayModelsPresentation?
    package let emptyMessage: String?
}

/// Lines on the Output row and page: lines added and removed in the user's commits that day, from git. The agent edit counters
/// stay in the ledger but are not shown: they count a rewritten file as all added and miss overwrites.
package struct WorkdayLinesPresentation: Equatable, Sendable {
    /// `nil` shows `—`: off, still reading, or git unavailable.
    package let addedTitle: String?
    package let removedTitle: String?
    /// Whether anything changed, so the values take their colours.
    package let hasChanges: Bool
    package let caption: String
    package let accessibilityLabel: String

    package static let offCaption = "Git counting off"
    package static let loadingCaption = "Reading git…"
    package static let unavailableCaption = "Git unavailable"
    package static let noCommitsCaption = "No commits"
    /// Commits that change no counted line, such as an image or a rename.
    package static let noChangesCaption = "None changed"

    package static func make(_ state: GitLinesLoadState, dayStart: Date, calendar: Calendar) -> WorkdayLinesPresentation {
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
            let hasChanges = day.linesAdded > 0 || day.linesRemoved > 0
            return WorkdayLinesPresentation(
                addedTitle: added,
                removedTitle: removed,
                hasChanges: hasChanges,
                caption: hasChanges ? "in \(repositories)" : noChangesCaption,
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
package struct WorkdayPopoverPresentation: Equatable, Sendable {
    package static let visibleDayCount = 7

    package enum ContentKind: Equatable, Sendable {
        case loading
        case failed
        case ready
    }

    package enum Content: Equatable, Sendable {
        case loading(title: String, detail: String)
        case failed(message: String, offersRecovery: Bool)
        case ready(WorkdayDayPresentation)
    }

    package let dayOffset: Int
    package let dayTitle: String
    package let canSelectPreviousDay: Bool
    package let canSelectNextDay: Bool
    package let content: Content
    package let week: [WorkdayStripDay]
    /// The Insights stats for the seven days ending with the selected day; `nil` until its history loads.
    package let insights: WorkdayInsightsPresentation?

    package static func contentKind(state: AppPublishedState, startupError: String? = nil) -> ContentKind {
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

    package static func make(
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
            content = state.onboardingRequired
                ? .loading(title: "Not set up yet", detail: "Choose which tools to read and your day appears here.")
                : .loading(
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

        let tokens = point?.tokenTotal ?? 0
        let breakdown = point?.breakdown
        let scopeLabel = state.selectedTokenScope == .all ? "tokens" : "\(state.selectedTokenScope.rawValue) tokens"
        let tokenTitle = "\(ValueFormatter.exactTokens(tokens)) \(scopeLabel)"
        let headline: WorkdayHeadline = switch state.headlineValue {
        case .focusTime:
            focusHeadline(
                focusMinutes: focusMinutes,
                activeMinutes: isGraded ? activeMinutes : focusMinutes,
                coverageStart: snapshot.workPatterns?.coverageStart,
                isBeforeCoverage: isBeforeCoverage
            )
        case .tokens:
            tokenHeadline(
                tokens: tokens,
                exactTitle: tokenTitle,
                scope: state.selectedTokenScope,
                focusMinutes: isBeforeCoverage ? nil : focusMinutes
            )
        }
        let currency = state.selectedDisplayCurrency
        let apiValueTitle: String
        var isAPIValueKnown = true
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
            isAPIValueKnown = false
        }

        let activity = point?.agentActivity?.totals ?? .zero
        let blocks = dayBlocks(snapshot: snapshot, dayStart: dayStart, dayEnd: dayEnd)
        let longest = workDay?.longestFocusSessionMinutes ?? blocks.map(\.minuteCount).max() ?? 0
        let blockCount = workDay?.focusSessionCount ?? blocks.count
        let isEmptyDay = tokens == 0 && activeMinutes == 0
        let projectSplit = projectSplit(state: state, blocks: blocks, day: DateInterval(start: dayStart, end: dayEnd))

        let projects = projectsSection(
            state: state,
            split: projectSplit,
            dayTokens: tokens,
            scopeLabel: scopeLabel,
            isEmptyDay: isEmptyDay
        )

        return WorkdayDayPresentation(
            headline: headline,
            focusTitle: focusTitle,
            densityLegend: isGraded ? densityLegend(density) : [],
            densityBaselineTitle: isGraded ? workDay?.densityBaseline.map(densityBaselineTitle) : nil,
            paceTitle: paceTitle(
                main: isGraded ? mainDensity(density) : nil,
                activeMinutes: activeMinutes,
                isBeforeCoverage: isBeforeCoverage
            ),
            tokenTitle: tokenTitle,
            compactTokenTitle: ValueFormatter.compactTokens(tokens),
            apiValueTitle: apiValueTitle,
            compactAPIValueTitle: isAPIValueKnown ? apiValueTitle : "—",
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
            taskCountTitle: state.agentActivityCounted ? ValueFormatter.exactTokens(activity.tasks) : nil,
            toolCallCountTitle: state.agentActivityCounted ? ValueFormatter.exactTokens(activity.toolCalls) : nil,
            lines: WorkdayLinesPresentation.make(state.gitLines, dayStart: dayStart, calendar: calendar),
            blockCountTitle: "\(blockCount)",
            longestBlockTitle: blockCount == 0 ? nil : ValueFormatter.duration(minutes: longest),
            projects: projects,
            projectsSummary: projectsSummary(projects, isEmptyDay: isEmptyDay),
            outputSummary: state.agentActivityCounted
                ? (activity.tasks == 1 ? "1 task" : "\(ValueFormatter.exactTokens(activity.tasks)) tasks")
                : nil,
            models: WorkdayModelsPresentation.make(
                models: breakdown?.models ?? [],
                scopeLabel: scopeLabel,
                currency: currency,
                rates: breakdown?.exchangeRates?.rates
            ),
            emptyMessage: isEmptyDay
                ? (dayOffset == 0 ? "No AI work recorded yet today." : "No AI work recorded on this day.")
                : nil
        )
    }

    package static let activityNotCountedCaption = "Not counted yet"

    // MARK: - Density

    package static func densityTitle(_ tier: WorkDensityTier) -> String {
        switch tier {
        case .trickle: "Trickle"
        case .light: "Light"
        case .steady: "Steady"
        case .dense: "Dense"
        case .peak: "Peak"
        }
    }

    /// Every level in ascending order, as on the scale; levels without minutes stay, dimmed, so the scale keeps
    /// its shape from day to day.
    private static func densityLegend(_ density: WorkDensityMinutes) -> [WorkdayDensityLegendItem] {
        WorkDensityTier.allCases.map { tier in
            WorkdayDensityLegendItem(
                tier: tier,
                name: densityTitle(tier),
                durationTitle: density[tier] > 0 ? ValueFormatter.duration(minutes: density[tier]) : "—",
                hasMinutes: density[tier] > 0
            )
        }
    }

    /// The level with the most time; between equals, the denser one.
    package static func mainDensity(_ density: WorkDensityMinutes) -> WorkdayMainDensity? {
        guard let tier = WorkDensityTier.allCases.reversed().max(by: { density[$0] < density[$1] }),
              density[tier] > 0 else { return nil }
        return WorkdayMainDensity(
            tier: tier,
            title: "\(ValueFormatter.duration(minutes: density[tier])) at \(densityTitle(tier).lowercased()) pace"
        )
    }

    package static func paceTitle(main: WorkdayMainDensity?, activeMinutes: Int, isBeforeCoverage: Bool) -> String {
        if isBeforeCoverage { return "Not timed" }
        if let main { return main.title }
        // Focus from before tool calls were counted has a length but no level.
        return activeMinutes > 0 ? "\(ValueFormatter.duration(minutes: activeMinutes)) of focus" : "No focus"
    }

    package static func densityBaselineTitle(_ baseline: WorkDensityBaseline) -> String {
        guard baseline.isPersonal else {
            let needed = WorkDensityPolicy.standard.minimumBaselineDayCount
            return "Fixed levels until \(needed) days of history (\(baseline.activeDayCount) so far)"
        }
        let calls = baseline.toolCalls == 1 ? "1 tool call" : "\(ValueFormatter.exactTokens(baseline.toolCalls)) tool calls"
        return "Compared with your median: \(calls) per 15 min"
    }

    /// `Each quarter hour is graded by its tool calls against your median: trickle under 10%, …`, from the policy.
    package static let densityScaleHelp: String = {
        let percents = WorkDensityPolicy.standard.thresholdPercents
        let tiers = WorkDensityTier.allCases
        let ranges = tiers.enumerated().map { index, tier in
            let name = densityTitle(tier).lowercased()
            if index == 0 { return "\(name) under \(percents[0])%" }
            if index == tiers.count - 1 { return "\(name) \(percents[index - 1])%+" }
            return "\(name) \(percents[index - 1])–\(percents[index])%"
        }
        return "Each quarter hour is graded by its tool calls against your median: " + ranges.joined(separator: ", ") + "."
    }()

    /// How much of its time each level counts for in the headline focus, from the policy.
    package static let densityWeightHelp: String = {
        let policy = WorkDensityPolicy.standard
        let weights = WorkDensityTier.allCases.map { "\(densityTitle($0).lowercased()) \(policy.percent(for: $0))%" }
        return "Focus counts each level by how much work happened: " + weights.joined(separator: ", ") + " of its time."
    }()

    /// A week bar's fill, densest at the base: each tier's share of the graded focus.
    package static func weekBarDensity(_ density: WorkDensityMinutes) -> [WorkdayDensityRun] {
        let policy = WorkDensityPolicy.standard
        let parts: [(WorkDensityTier?, Int)] = (WorkDensityTier.allCases.reversed().map { tier in
            (Optional(tier), density[tier] * policy.percent(for: tier))
        } + [(nil, density.ungraded * policy.percent(for: nil))]).filter { $0.1 > 0 }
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
    package static func blockDensity(_ block: WorkPatternFocusBlock) -> [WorkdayDensityRun] {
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

    /// `30m steady, 4h 35m trickle` for a block's tooltip, densest first; empty when the block is ungraded.
    private static func densitySummary(_ block: WorkPatternFocusBlock) -> String {
        guard !block.densitySegments.isEmpty else { return "" }
        let density = block.density
        return WorkDensityTier.allCases.reversed()
            .filter { density[$0] > 0 }
            .map { "\(ValueFormatter.duration(minutes: density[$0])) \(densityTitle($0).lowercased())" }
            .joined(separator: ", ")
    }

    // MARK: - Headline

    /// - Parameter activeMinutes: more than `focusMinutes` when density lowered the focus below the active time.
    private static func focusHeadline(
        focusMinutes: Int,
        activeMinutes: Int,
        coverageStart: Date?,
        isBeforeCoverage: Bool
    ) -> WorkdayHeadline {
        guard !isBeforeCoverage else {
            return WorkdayHeadline(
                title: "—",
                caption: "Estimated focus",
                note: coverageStart.map {
                    "Focus timing starts \($0.formatted(date: .abbreviated, time: .omitted))."
                } ?? "Focus timing is unavailable for this day.",
                help: densityWeightHelp,
                accessibilityTitle: "Estimated focus unavailable"
            )
        }
        let isLowered = focusMinutes != activeMinutes
        return WorkdayHeadline(
            title: ValueFormatter.duration(minutes: focusMinutes),
            caption: "Estimated focus"
                + (isLowered ? ", of \(ValueFormatter.duration(minutes: activeMinutes)) active" : ""),
            note: nil,
            help: densityWeightHelp,
            accessibilityTitle: "\(spokenDuration(focusMinutes)) estimated focus"
                + (isLowered ? ", of \(spokenDuration(activeMinutes)) active" : "")
        )
    }

    /// - Parameter focusMinutes: `nil` for a day before focus was timed; the tokens stand alone then.
    private static func tokenHeadline(
        tokens: Int64,
        exactTitle: String,
        scope: UsageTokenScope,
        focusMinutes: Int?
    ) -> WorkdayHeadline {
        WorkdayHeadline(
            title: ValueFormatter.compactTokens(tokens),
            caption: (scope == .all ? "Tokens" : TokenScopePresentation.title(scope))
                + (focusMinutes.map { ", \(ValueFormatter.duration(minutes: $0)) estimated focus" } ?? ""),
            note: nil,
            help: exactTitle,
            accessibilityTitle: exactTitle
                + (focusMinutes.map { ", \(spokenDuration($0)) estimated focus" } ?? "")
        )
    }

    // MARK: - Projects

    package static let projectColorSlotCount = 6

    package struct BlockProject: Equatable {
        package let index: Int?
        package let label: String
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
    package static let visibleProjectCount = 3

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
        return .rows(trailingTitle: "focus, \(scopeLabel)", rows: rows)
    }

    /// The project that took most of the day, or why there is none.
    static func projectsSummary(_ projects: WorkdayProjectsPresentation, isEmptyDay: Bool) -> WorkdayTopicSummary {
        switch projects {
        case .offer: WorkdayTopicSummary(detail: "Off")
        case .hidden: WorkdayTopicSummary(detail: isEmptyDay ? "None" : "Loading…")
        case .empty: WorkdayTopicSummary(detail: "None")
        case let .rows(_, rows): WorkdayTopicSummary(detail: rows.first?.name, value: rows.first?.focusTitle)
        }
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
    package static func projectColorSlots(for ids: [String], slotCount: Int) -> [String: Int] {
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
    package static func dayBlocks(
        snapshot: UsageHistorySnapshot,
        dayStart: Date,
        dayEnd: Date
    ) -> [WorkPatternFocusBlock] {
        let day = DateInterval(start: dayStart, end: max(dayStart, dayEnd))
        return (snapshot.workPatterns?.focusBlocks ?? []).compactMap { $0.clipped(to: day) }
    }

    /// - Parameter projects: the majority project of each block, when per-project detail is known.
    package static func timeline(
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
        let marks = stride(from: startHour, through: 24, by: 6).map { hour -> WorkdayTimelineMark in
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
                + ", \(ValueFormatter.duration(minutes: block.minuteCount))"
                + (density.isEmpty ? "" : " (\(density))")
            return WorkdayTimelineBlock(
                startFraction: fraction(block.start),
                endFraction: fraction(block.end),
                title: project.map { "\(span), \($0.label)" } ?? span,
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
            let light = (workDay?.density).map { $0[.trickle] + $0[.light] } ?? 0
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
                    + (light > 0 ? ", including \(spokenDuration(light)) of trickle or light background work" : "")
            )
        }
    }

    // MARK: - Helpers

    package static func dayStart(offset: Int, now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -offset, to: today) ?? today
    }

    private static func dayTitle(offset: Int, dayStart: Date, calendar: Calendar) -> String {
        if offset == 0 { return "Today" }
        if offset == 1 { return "Yesterday" }
        return shortDayTitle(dayStart, calendar: calendar)
    }

    /// `Sat 28 Nov`, in the viewing zone and the user's locale.
    package static func shortDayTitle(_ dayStart: Date, calendar: Calendar) -> String {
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

    package static func pricingWarning(breakdown: UsageBreakdown?, presentation: MenuPresentation?) -> String? {
        guard let breakdown, breakdown.unpricedTokens > 0 else { return nil }
        let models = Set((presentation?.unpricedUsage ?? []).map { usage in
            let model = usage.reason == .opaqueModel ? "Unidentified model" : usage.observedModelID
            return "\(usage.provider.displayName): \(model)"
        }).sorted()
        let details = models.isEmpty ? "" : "\n\nMissing or incomplete pricing for:\n"
            + models.map { "• \($0)" }.joined(separator: "\n")
        return "This estimate excludes \(ValueFormatter.compactTokens(breakdown.unpricedTokens)) unpriced tokens.\(details)\n\nUpdate pricing from \(SystemWording.current.settingsMenu) → Pricing."
    }

    package static func spokenDuration(_ minutes: Int) -> String {
        let hours = minutes / 60
        let remainder = minutes % 60
        switch (hours, remainder) {
        case (0, let m): return m == 1 ? "1 minute" : "\(m) minutes"
        case (let h, 0): return h == 1 ? "1 hour" : "\(h) hours"
        case let (h, m): return "\(h == 1 ? "1 hour" : "\(h) hours") \(m == 1 ? "1 minute" : "\(m) minutes")"
        }
    }
}
