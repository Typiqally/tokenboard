import Foundation

/// The stats on the popover's Insights tab. Each is measured over seven local days and compared with the user's own
/// typical: the median of the four seven-day windows before it.
public enum WorkInsightStat: String, CaseIterable, Sendable {
    /// All tokens per hour of graded focus: how hard the agents ran.
    case tokensPerFocusHour
    /// Lines added and removed in the user's commits (git) per million tokens: what the tokens turned into.
    case linesPerMillionTokens
    /// Prompts a person typed per hour of graded focus: how closely the work was steered.
    case promptsPerFocusHour
    /// Tool calls per typed prompt: how far the agents went on one instruction.
    case toolCallsPerPrompt
    /// Dense stretches of at least 90 minutes: sustained deep work.
    case deepStretches
}

/// The rules behind the insights, in one place.
public enum WorkInsightPolicy {
    public static let windowDays = 7
    /// Earlier windows the typical is the median of.
    public static let typicalWindowCount = 4
    /// Earlier windows with a value before a typical is shown; until then the stat is still learning.
    public static let minimumTypicalWindowCount = 3
    /// A change against the typical at least this large (either way) is unusual.
    public static let unusualChange = 0.3
    /// Rates need at least this much graded focus in a window, so one stray hour cannot swing them.
    public static let minimumFocusMinutesForRates = 60
    /// A run of dense or peak work this long counts as one deep stretch.
    public static let deepStretchMinutes = 90
    /// Peak hours are the busiest run of this many consecutive local hours.
    public static let peakHourSpan = 4

    /// Local days read: the selectable week, plus the earlier windows of its oldest day.
    public static var historyDayCount: Int {
        windowDays * (typicalWindowCount + 1) + (windowDays - 1)
    }
}

/// What the insights are computed from: one bounded read of the last `WorkInsightPolicy.historyDayCount` local days.
/// Run with the popover's snapshot refreshes, never per render.
public struct WorkInsightHistory: Equatable, Sendable {
    public let interval: DateInterval
    /// Focus blocks with density, cut in the zone of `timeZoneIdentifier`.
    public let focusBlocks: [WorkPatternFocusBlock]
    public let timeZoneIdentifier: String
    /// When graded focus is known from: activity slices and tool calls both recorded.
    public let focusCoverageStart: Date?
    /// When per-hour token usage is known from.
    public let tokenCoverageStart: Date?
    /// When typed prompts are known from (see `LedgerStore.humanPromptCoverageStart`).
    public let promptCoverageStart: Date?
    /// All tokens per UTC hour start.
    public let tokensByHour: [Date: Int64]
    /// Tool calls and typed prompts per UTC quarter-hour start, in seconds since 1970.
    public let toolCallsByQuarterHour: [Int64: Int64]
    public let promptsByQuarterHour: [Int64: Int64]

    public init(
        interval: DateInterval,
        focusBlocks: [WorkPatternFocusBlock],
        timeZoneIdentifier: String,
        focusCoverageStart: Date?,
        tokenCoverageStart: Date?,
        promptCoverageStart: Date?,
        tokensByHour: [Date: Int64],
        toolCallsByQuarterHour: [Int64: Int64],
        promptsByQuarterHour: [Int64: Int64]
    ) {
        self.interval = interval
        self.focusBlocks = focusBlocks
        self.timeZoneIdentifier = timeZoneIdentifier
        self.focusCoverageStart = focusCoverageStart
        self.tokenCoverageStart = tokenCoverageStart
        self.promptCoverageStart = promptCoverageStart
        self.tokensByHour = tokensByHour
        self.toolCallsByQuarterHour = toolCallsByQuarterHour
        self.promptsByQuarterHour = promptsByQuarterHour
    }

    /// The local days to read, ending with today.
    public static func interval(endingAt now: Date, calendar: Calendar) throws -> DateInterval {
        guard let today = calendar.dateInterval(of: .day, for: now),
              let start = calendar.date(
                  byAdding: .day,
                  value: -(WorkInsightPolicy.historyDayCount - 1),
                  to: today.start
              ) else {
            throw UsageHistoryError.calendarArithmeticFailure
        }
        return DateInterval(start: start, end: today.end)
    }
}

/// One stat in one report: this window's value against the typical of the windows before it.
public struct WorkInsight: Equatable, Sendable {
    public let stat: WorkInsightStat
    /// `nil` when the window has too little data for the stat.
    public let current: Double?
    /// The median of up to four earlier windows; `nil` while fewer than three of them have a value.
    public let typical: Double?
    /// Earlier windows with a value, up to `typicalWindowCount`.
    public let earlierWindowCount: Int
    /// Oldest first, this window last; `nil` where a window has no value.
    public let series: [Double?]

    /// The relative change against the typical, when both are known and the typical is not zero.
    public var change: Double? {
        guard let current, let typical, typical != 0 else { return nil }
        return (current - typical) / typical
    }

    public var isUnusual: Bool {
        guard let change else { return false }
        return abs(change) >= WorkInsightPolicy.unusualChange
    }

    public var isLearning: Bool { typical == nil }

    /// Whether this window is above (or below) every earlier window that has a value.
    public var isHighestInSeries: Bool { isExtreme(>) }
    public var isLowestInSeries: Bool { isExtreme(<) }

    private func isExtreme(_ beyond: (Double, Double) -> Bool) -> Bool {
        guard let current else { return false }
        let earlier = series.dropLast().compactMap { $0 }
        return earlier.count >= WorkInsightPolicy.minimumTypicalWindowCount && earlier.allSatisfy { beyond(current, $0) }
    }
}

/// The busiest hours of the window and graded focus per local hour, for the strip.
public struct WorkInsightPeak: Equatable, Sendable {
    /// Local hour the busiest `WorkInsightPolicy.peakHourSpan` hours start at; the span may run past midnight.
    public let startHour: Int
    /// Graded focus minutes per local hour 0–23.
    public let minutesByHour: [Double]

    public var endHour: Int { (startHour + WorkInsightPolicy.peakHourSpan) % 24 }

    public func contains(hour: Int) -> Bool {
        (hour - startHour + 24) % 24 < WorkInsightPolicy.peakHourSpan
    }
}

/// The one thing worth saying about a window, when anything is unusual.
public enum WorkInsightNote: Equatable, Sendable {
    /// Tokens per hour rose while lines per million tokens fell, both unusually: the same work got costlier.
    case costlierChanges(tokens: WorkInsight, lines: WorkInsight)
    /// The single most unusual stat.
    case unusual(WorkInsight)
}

public struct WorkInsightReport: Equatable, Sendable {
    /// The seven local days measured, ending with the selected day.
    public let window: DateInterval
    public let insights: [WorkInsightStat: WorkInsight]
    public let peak: WorkInsightPeak?
    public let note: WorkInsightNote?
}

/// Computes reports from a history. Pure: everything it needs is passed in.
public struct WorkInsightCalculator: Sendable {
    public let policy: WorkDensityPolicy

    public init(policy: WorkDensityPolicy = .standard) {
        self.policy = policy
    }

    /// The report for the seven local days ending with the day that holds `day`.
    /// - Parameter lines: lines added plus removed in the user's commits in an interval, or `nil` when git did not
    ///   cover it (counting off, unavailable, or before its read window).
    public func report(
        history: WorkInsightHistory,
        endingOn day: Date,
        calendar: Calendar,
        lines: (DateInterval) -> Int64?
    ) -> WorkInsightReport? {
        let windows = (0...WorkInsightPolicy.typicalWindowCount).reversed().compactMap { back in
            window(endingOn: day, windowsBack: back, calendar: calendar)
        }
        guard windows.count == WorkInsightPolicy.typicalWindowCount + 1,
              let current = windows.last,
              history.interval.start <= current.start else { return nil }
        let measures = windows.map { measure(history: history, window: $0, calendar: calendar, lines: lines) }
        var insights: [WorkInsightStat: WorkInsight] = [:]
        for stat in WorkInsightStat.allCases {
            let series = measures.map { $0.value(stat) }
            let earlier = series.dropLast().compactMap { $0 }
            let typical = earlier.count >= WorkInsightPolicy.minimumTypicalWindowCount
                ? WorkloadStatistics.median(earlier) : nil
            insights[stat] = WorkInsight(
                stat: stat,
                current: series.last ?? nil,
                typical: typical,
                earlierWindowCount: earlier.count,
                series: series
            )
        }
        return WorkInsightReport(
            window: current,
            insights: insights,
            peak: measures.last?.peak,
            note: Self.note(insights)
        )
    }

    // MARK: - Windows

    /// Seven local days ending with the day holding `day`, shifted `windowsBack` windows into the past.
    private func window(endingOn day: Date, windowsBack: Int, calendar: Calendar) -> DateInterval? {
        guard let selected = calendar.dateInterval(of: .day, for: day),
              let end = calendar.date(
                  byAdding: .day,
                  value: -WorkInsightPolicy.windowDays * windowsBack,
                  to: selected.end
              ),
              let start = calendar.date(byAdding: .day, value: -WorkInsightPolicy.windowDays, to: end),
              start < end else { return nil }
        return DateInterval(start: start, end: end)
    }

    private struct Measure {
        var gradedFocusMinutes: Double?
        var tokens: Int64?
        var lines: Int64?
        var prompts: Int64?
        var toolCalls: Int64?
        var deepStretches: Int?
        var peak: WorkInsightPeak?

        func value(_ stat: WorkInsightStat) -> Double? {
            let focusHours = gradedFocusMinutes.flatMap {
                $0 >= Double(WorkInsightPolicy.minimumFocusMinutesForRates) ? $0 / 60 : nil
            }
            switch stat {
            case .tokensPerFocusHour:
                guard let tokens, let focusHours else { return nil }
                return Double(tokens) / focusHours
            case .linesPerMillionTokens:
                guard let lines, let tokens, tokens > 0 else { return nil }
                return Double(lines) / (Double(tokens) / 1_000_000)
            case .promptsPerFocusHour:
                guard let prompts, let focusHours else { return nil }
                return Double(prompts) / focusHours
            case .toolCallsPerPrompt:
                guard let toolCalls, let prompts, prompts > 0 else { return nil }
                return Double(toolCalls) / Double(prompts)
            case .deepStretches:
                return deepStretches.map(Double.init)
            }
        }
    }

    private func measure(
        history: WorkInsightHistory,
        window: DateInterval,
        calendar: Calendar,
        lines: (DateInterval) -> Int64?
    ) -> Measure {
        func covers(_ start: Date?) -> Bool {
            guard let start else { return false }
            return start <= window.start && history.interval.start <= window.start
        }
        var measure = Measure()
        let focusKnown = covers(history.focusCoverageStart)
        if focusKnown {
            let focus = self.focus(history.focusBlocks, in: window, calendar: calendar)
            measure.gradedFocusMinutes = focus.gradedMinutes
            measure.deepStretches = focus.deepStretches
            measure.peak = focus.peak
            measure.toolCalls = Self.sum(history.toolCallsByQuarterHour, in: window)
        }
        if covers(history.tokenCoverageStart) {
            measure.tokens = history.tokensByHour.reduce(Int64(0)) { total, entry in
                window.start <= entry.key && entry.key < window.end ? Self.saturatingAdd(total, entry.value) : total
            }
        }
        if covers(history.promptCoverageStart) {
            measure.prompts = Self.sum(history.promptsByQuarterHour, in: window)
        }
        measure.lines = lines(window)
        return measure
    }

    private struct Focus {
        var gradedMinutes: Double
        var deepStretches: Int
        var peak: WorkInsightPeak?
    }

    /// Graded focus, deep stretches and minutes per local hour of the blocks starting inside `window`. Blocks are
    /// cut at local midnight and windows are whole local days, so each block falls in exactly one window.
    private func focus(_ blocks: [WorkPatternFocusBlock], in window: DateInterval, calendar: Calendar) -> Focus {
        let step = TimeInterval(WorkPatternCalculator.activitySliceMinutes * 60)
        var hundredths = 0
        var deep = 0
        var byHour = [Double](repeating: 0, count: 24)
        for block in blocks where window.start <= block.start && block.start < window.end {
            hundredths += block.density.weightedHundredths(policy: policy)
            deep += Self.deepStretchCount(block.densitySegments)
            for segment in block.densitySegments {
                let weight = Double(policy.percent(for: segment.tier)) / 100
                var stepStart = segment.start
                while stepStart < segment.end {
                    byHour[calendar.component(.hour, from: stepStart)] += weight * step / 60
                    stepStart = stepStart.addingTimeInterval(step)
                }
            }
        }
        let graded = Double(hundredths) / 100
        return Focus(gradedMinutes: graded, deepStretches: deep, peak: Self.peak(byHour))
    }

    /// Runs of dense or peak work of at least `deepStretchMinutes`; a dip to peak and back stays one stretch.
    static func deepStretchCount(_ segments: [WorkDensitySegment]) -> Int {
        var count = 0
        var runStart: Date?
        var runEnd: Date?
        func close() {
            if let runStart, let runEnd,
               runEnd.timeIntervalSince(runStart) >= TimeInterval(WorkInsightPolicy.deepStretchMinutes * 60) {
                count += 1
            }
        }
        for segment in segments {
            guard let tier = segment.tier, tier >= .dense else {
                close()
                runStart = nil
                runEnd = nil
                continue
            }
            if let end = runEnd, end == segment.start {
                runEnd = segment.end
            } else {
                close()
                runStart = segment.start
                runEnd = segment.end
            }
        }
        close()
        return count
    }

    private static func peak(_ byHour: [Double]) -> WorkInsightPeak? {
        let span = WorkInsightPolicy.peakHourSpan
        guard byHour.reduce(0, +) >= Double(WorkInsightPolicy.minimumFocusMinutesForRates) else { return nil }
        var bestStart = 0
        var best = -1.0
        for start in 0..<24 {
            let total = (0..<span).reduce(0.0) { $0 + byHour[(start + $1) % 24] }
            if total > best {
                best = total
                bestStart = start
            }
        }
        return WorkInsightPeak(startHour: bestStart, minutesByHour: byHour)
    }

    private static func sum(_ quarterHours: [Int64: Int64], in window: DateInterval) -> Int64 {
        let start = Int64(window.start.timeIntervalSince1970.rounded(.down))
        let end = Int64(window.end.timeIntervalSince1970.rounded(.down))
        return quarterHours.reduce(Int64(0)) { total, entry in
            start <= entry.key && entry.key < end ? saturatingAdd(total, entry.value) : total
        }
    }

    private static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : sum
    }

    // MARK: - Note

    /// The costlier-changes pair wins, since together they explain each other; otherwise the largest unusual
    /// change. Ties go to the order of `WorkInsightStat.allCases`.
    static func note(_ insights: [WorkInsightStat: WorkInsight]) -> WorkInsightNote? {
        if let tokens = insights[.tokensPerFocusHour], let lines = insights[.linesPerMillionTokens],
           tokens.isUnusual, lines.isUnusual,
           (tokens.change ?? 0) > 0, (lines.change ?? 0) < 0 {
            return .costlierChanges(tokens: tokens, lines: lines)
        }
        var strongest: WorkInsight?
        for stat in WorkInsightStat.allCases {
            guard let insight = insights[stat], insight.isUnusual, let change = insight.change else { continue }
            if abs(change) > abs(strongest?.change ?? 0) { strongest = insight }
        }
        return strongest.map(WorkInsightNote.unusual)
    }
}
