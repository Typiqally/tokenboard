import Foundation
import TokenboardAppLogic
import TokenboardCore

/// Synthetic days shared by the presentation tests and the Mac app's renders.
package enum WorkdayFixtures {
    package static let now = date("2026-12-01T13:32:00Z")

    package static let alpha = String(repeating: "a", count: 64)

    package static let beta = String(repeating: "b", count: 64)

    /// Today's 08:40–11:00 block (07:40–10:00Z): alpha leads every quarter to 08:45Z, beta from 09:00Z. Sunday's
    /// 20:00–21:15 block (19:00–20:15Z): beta leads 19:00–19:45Z, alpha 20:00–20:15Z. No detail on Monday.
    package static func projectState(scope: UsageTokenScope = .all) throws -> AppPublishedState {
        var state = try readyState()
        var buckets: [ProjectTokenBucket] = []
        func add(_ start: String, quarters: Int, project: String, tokens: Int64) {
            let first = Int64(date(start).timeIntervalSince1970)
            for quarter in 0..<quarters {
                buckets.append(ProjectTokenBucket(
                    bucketStart: first + Int64(quarter) * 900,
                    projectID: project,
                    attributionTokens: tokens,
                    scopedTokens: scope == .all ? tokens : tokens / 10_000
                ))
            }
        }
        add("2026-12-01T07:30:00Z", quarters: 6, project: alpha, tokens: 1_000_000)
        add("2026-12-01T09:00:00Z", quarters: 4, project: beta, tokens: 1_000_000)
        add("2026-11-29T19:00:00Z", quarters: 4, project: beta, tokens: 1_000_000)
        add("2026-11-29T20:00:00Z", quarters: 2, project: alpha, tokens: 1_000_000)
        let week = state.historyState.snapshots![.sevenDays]!
        state.projectDetail = .on(ProjectUsageSnapshot(
            interval: week.currentInterval,
            tokenScope: scope,
            buckets: buckets,
            labels: [alpha: "alpha", beta: "beta"]
        ))
        return state
    }

    package static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    package static let summary = UsageSummary(
        period: .today,
        tokenTotal: 412_640_118,
        knownAPIEquivalentUSD: Decimal(string: "98.40")!,
        unpricedTokens: 0
    )

    /// Tool calls from Monday 30 Nov (UTC) on, under a week of history so the default baseline (30) stands in:
    /// Sunday stays ungraded. Monday's late block and today's midnight tail have none (trickle); today 08:40 local
    /// is trickle, 08:45–10:00 peak (50 a quarter hour), 10:00–11:00 steady (15).
    ///
    /// With `personalHistory`, counting starts on 1 Nov and 14–28 Nov hold a quarter hour of 40 calls a day, so
    /// today is graded against a personal median of 40: 50 is dense, 70 (08:45–09:15) peak, 15 light.
    package static func densityProfile(personalHistory: Bool = false) -> WorkDensityProfile {
        let today = stride(from: 0, to: 9, by: 1).map { index -> AgentActivityQuarterHour in
            let start = date("2026-12-01T07:45:00Z").addingTimeInterval(TimeInterval(index * 900))
            return AgentActivityQuarterHour(
                bucketStart: UsageBucket.start(of: start),
                provider: .claudeCode,
                quantity: index < 5 ? (personalHistory && (1...2).contains(index) ? 70 : 50) : 15
            )
        }
        let history = personalHistory ? (13...27).map { day in
            AgentActivityQuarterHour(
                bucketStart: UsageBucket.start(of: date("2026-11-01T10:00:00Z").addingTimeInterval(TimeInterval(day) * 86_400)),
                provider: .claudeCode,
                quantity: 40
            )
        } : []
        return WorkDensityProfile(
            coverageStart: date(personalHistory ? "2026-11-01T00:00:00Z" : "2026-11-30T00:00:00Z"),
            quarterHours: history + today,
            provider: nil,
            now: now,
            calendar: calendar
        )
    }

    package static func readyState(
        todayUnpricedTokens: Int64 = 0,
        todayModels: [ModelUsageBreakdown] = [],
        density: WorkDensityProfile = .ungraded,
        coverageStart: Date? = nil
    ) throws -> AppPublishedState {
        let calendar = Self.calendar
        let todayStart = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -6, to: todayStart)!
        let end = calendar.date(byAdding: .day, value: 1, to: todayStart)!
        let current = DateInterval(start: start, end: end)
        let previous = DateInterval(start: calendar.date(byAdding: .day, value: -7, to: start)!, end: start)

        // Sunday 20:00–21:15, Monday 23:40 → Tuesday 00:20, Tuesday 08:40–11:00 (local).
        var slices: [ActivitySliceRow] = []
        for (first, last) in [
            ("2026-11-29T19:00:00Z", "2026-11-29T20:10:00Z"),
            ("2026-11-30T22:40:00Z", "2026-11-30T23:15:00Z"),
            ("2026-12-01T07:40:00Z", "2026-12-01T09:55:00Z"),
        ] {
            var slice = Self.date(first)
            while slice <= Self.date(last) {
                slices.append(ActivitySliceRow(
                    sliceStart: slice,
                    localDay: LocalDay(date: slice, calendar: calendar),
                    provider: .claudeCode
                ))
                slice = slice.addingTimeInterval(300)
            }
        }
        let workPatterns = try WorkPatternCalculator().make(
            currentRows: [],
            currentActivity: slices,
            previousActivity: [],
            currentInterval: current,
            previousInterval: previous,
            coverageStart: coverageStart ?? previous.start,
            now: now,
            calendar: calendar,
            density: density
        )

        let points = try (0..<7).map { index -> UsageHistoryPoint in
            let dayStart = calendar.date(byAdding: .day, value: index, to: start)!
            let localDay = LocalDay(date: dayStart, calendar: calendar)
            let isToday = index == 6
            let tokens: Int64 = isToday ? 412_640_118 : (index == 0 ? 0 : 100_000_000)
            let activityRows: [AgentActivityRow] = isToday ? [
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .tasks, quantity: 46),
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .toolCalls, quantity: 1_284),
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .linesAdded, quantity: 3_214),
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .linesRemoved, quantity: 1_087),
            ] : []
            return UsageHistoryPoint(
                localDay: localDay,
                tokenTotal: tokens,
                breakdown: UsageBreakdown(
                    tokenTotal: tokens,
                    knownAPIEquivalentUSD: isToday ? Decimal(string: "98.40")! : 20,
                    unpricedTokens: isToday ? todayUnpricedTokens : 0,
                    exchangeRates: nil,
                    providers: [],
                    models: isToday ? todayModels : [],
                    tokenTypes: []
                ),
                agentActivity: AgentActivitySummary(
                    totals: try AgentActivityTotals(rows: activityRows),
                    models: [],
                    coverage: AgentActivityCoverage(tokenTotal: tokens, activityTokens: tokens)
                )
            )
        }
        let breakdown = UsageBreakdown(
            tokenTotal: 1_012_640_118,
            knownAPIEquivalentUSD: 198,
            unpricedTokens: todayUnpricedTokens,
            exchangeRates: nil,
            providers: [],
            models: [],
            tokenTypes: []
        )
        let comparison = UsageComparison(
            currentTokenTotal: 1_012_640_118,
            previousTokenTotal: 0,
            tokenDelta: 1_012_640_118,
            percentChange: nil
        )
        let week = UsageHistorySnapshot(
            range: .sevenDays,
            provider: nil,
            currentInterval: current,
            previousInterval: previous,
            points: points,
            comparison: comparison,
            breakdown: breakdown,
            workPatterns: workPatterns
        )
        let todayInterval = DateInterval(start: todayStart, end: end)
        let today = UsageHistorySnapshot(
            range: .today,
            provider: nil,
            currentInterval: todayInterval,
            previousInterval: DateInterval(start: start, end: todayStart),
            points: [],
            comparison: comparison,
            breakdown: breakdown,
            workPatterns: try WorkPatternCalculator().make(
                currentRows: [],
                currentActivity: slices.filter { $0.sliceStart >= todayStart },
                previousActivity: [],
                currentInterval: todayInterval,
                previousInterval: DateInterval(start: start, end: todayStart),
                coverageStart: previous.start,
                now: now,
                calendar: calendar,
                density: density
            )
        )

        var state = AppPublishedState.initial()
        state.lifecycle = .ready
        state.presentation = MenuPresentation(summary: Self.summary, displayMetric: .tokens)
        state.historyState = .loaded([.today: today, .sevenDays: week])
        state.lastUpdated = now
        return state
    }

    package static func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    /// The mockup's normal week, oldest window first: tokens per hour, lines per M tokens, prompts per hour (none
    /// counted in the oldest window), tool calls per prompt and deep stretches.
    private static let series: [(tokensPerHour: Double, linesPerM: Double, promptsPerHour: Double?, perPrompt: Double, deep: Int)] = [
        (145e6, 16.3, nil, 30, 11),
        (185e6, 17.4, 31, 28, 11),
        (289e6, 8.6, 26, 41, 9),
        (320e6, 3.1, 18, 33, 10),
        (198e6, 10.9, 22, 43, 16),
    ]

    /// Windows of seven local days ending with today (Tue 1 Dec), each holding one two-hour dense block per deep
    /// stretch on its first six days: 19:00 and 21:00 every day, then 13:00, so the peak is 19–23.
    package static func insightHistory(coveredFromWindow: Int = 0) -> WorkInsightHistory {
        let calendar = Self.calendar
        let todayEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Self.now))!
        var blocks: [WorkPatternFocusBlock] = []
        var tokens: [Date: Int64] = [:]
        var prompts: [Int64: Int64] = [:]
        var toolCalls: [Int64: Int64] = [:]
        for (index, window) in series.enumerated() {
            let start = windowStart(index, todayEnd: todayEnd)
            let slots = (0..<6).flatMap { day in [19, 21].map { (day, $0) } } + (0..<6).map { ($0, 13) }
            for (day, hour) in slots.prefix(window.deep) {
                let dayStart = calendar.date(byAdding: .day, value: day, to: start)!
                let blockStart = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: dayStart)!
                let end = blockStart.addingTimeInterval(7_200)
                blocks.append(WorkPatternFocusBlock(
                    start: blockStart,
                    end: end,
                    providers: [.claudeCode],
                    densitySegments: [WorkDensitySegment(start: blockStart, end: end, tier: .dense)]
                ))
            }
            let hours = Double(window.deep * 2)
            let anchor = calendar.date(byAdding: .hour, value: 19, to: start)!
            let windowTokens = window.tokensPerHour * hours
            tokens[anchor] = Int64(windowTokens.rounded())
            let promptCount = (window.promptsPerHour ?? 0) * hours
            let bucket = Int64(anchor.timeIntervalSince1970)
            prompts[bucket] = Int64(promptCount.rounded())
            toolCalls[bucket] = Int64((window.perPrompt * max(promptCount, 1)).rounded())
        }
        return WorkInsightHistory(
            interval: try! WorkInsightHistory.interval(endingAt: Self.now, calendar: calendar),
            focusBlocks: blocks,
            timeZoneIdentifier: calendar.timeZone.identifier,
            focusCoverageStart: windowStart(coveredFromWindow, todayEnd: todayEnd),
            tokenCoverageStart: windowStart(coveredFromWindow, todayEnd: todayEnd),
            promptCoverageStart: windowStart(max(coveredFromWindow, 1), todayEnd: todayEnd),
            tokensByHour: tokens,
            toolCallsByQuarterHour: toolCalls,
            promptsByQuarterHour: prompts
        )
    }

    /// One commit per window with the lines that give its lines per M tokens.
    package static func gitLines() -> GitLineSnapshot {
        let calendar = Self.calendar
        let todayEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Self.now))!
        let commits = series.enumerated().map { index, window in
            let lines = window.linesPerM * window.tokensPerHour * Double(window.deep * 2) / 1_000_000
            return GitCommit(
                hash: "c\(index)",
                authorTime: Int64(windowStart(index, todayEnd: todayEnd).addingTimeInterval(86_400).timeIntervalSince1970),
                linesAdded: Int64(lines.rounded()),
                linesRemoved: 0,
                changeSignature: "c\(index)"
            )
        }
        return GitLineSnapshot(
            readAt: Self.now,
            since: AppModel.gitLinesWindowStart(now: Self.now, calendar: calendar),
            repositories: ["/repo": commits]
        )
    }

    private static func windowStart(_ index: Int, todayEnd: Date) -> Date {
        let calendar = Self.calendar
        return calendar.date(byAdding: .day, value: -7 * (series.count - index), to: todayEnd)!
    }
}
