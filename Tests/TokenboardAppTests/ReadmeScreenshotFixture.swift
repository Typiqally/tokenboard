import Foundation
import TokenboardAppLogicTestSupport
import TokenboardCore
@testable import TokenboardApp
@testable import TokenboardAppLogic

/// A believable, fully synthetic working week for the README screenshots: a personal density baseline, focus on
/// every weekday, git lines in three repositories and the Insights history. No real logs, paths or projects.
@MainActor
enum ReadmeScreenshotFixture {
    static let calendar = WorkdayFixtures.calendar
    /// Tuesday 1 December 2026, 16:42 in Amsterdam, with a block still running.
    static let now = WorkdayFixtures.date("2026-12-01T15:42:00Z")

    /// Focus blocks of the visible week, as local `day hh:mm` pairs (Amsterdam is UTC+1 in this season).
    private static let blocks: [(day: String, start: String, end: String, provider: Provider)] = [
        ("2026-11-25", "09:10", "12:05", .claudeCode), ("2026-11-25", "13:30", "17:20", .claudeCode),
        ("2026-11-26", "09:40", "12:30", .codex), ("2026-11-26", "14:00", "18:10", .claudeCode),
        ("2026-11-27", "10:00", "12:20", .claudeCode), ("2026-11-27", "13:30", "15:40", .codex),
        ("2026-11-29", "20:00", "21:15", .claudeCode),
        ("2026-11-30", "09:00", "12:10", .claudeCode), ("2026-11-30", "13:20", "17:50", .codex),
        ("2026-12-01", "08:50", "11:40", .claudeCode), ("2026-12-01", "13:10", "15:50", .claudeCode),
        // Ten idle minutes: a real pause, inside one focus block.
        ("2026-12-01", "16:05", "16:40", .claudeCode),
    ]

    /// Tool calls per quarter hour, cycled through each block: mostly steady to dense against a median of 40,
    /// with a few peaks and light stretches.
    private static let pace: [Int64] = [9, 14, 24, 28, 36, 46, 52, 48, 62, 70, 66, 50, 42, 30, 22, 12]

    /// Five 7-day windows, oldest first, ending today: deep stretches, tokens, prompts, tool calls and committed
    /// lines. The latest window has an unusual number of deep stretches, which the Insights note reports.
    private static let windows: [(deep: Int, tokens: Int64, prompts: Int64, toolCalls: Int64, lines: Int64)] = [
        (9, 1_480_000_000, 214, 6_420, 9_310),
        (10, 1_620_000_000, 236, 7_310, 10_420),
        (11, 1_710_000_000, 228, 7_180, 10_050),
        (10, 1_560_000_000, 241, 7_470, 9_880),
        (14, 1_536_000_000, 198, 7_520, 8_640),
    ]

    /// Today's models; they add up to today's tokens and estimate.
    static let todayModels: [ModelUsageBreakdown] = [
        model(.claudeCode, "claude-opus-5-5", 218_306_118, usd: "61.40"),
        model(.codex, "gpt-6.3-astra", 71_920_455, usd: "12.90"),
        model(.claudeCode, "claude-haiku-5-5", 22_221_330, usd: "2.50"),
    ]

    static func model(
        _ provider: Provider, _ id: String, _ tokens: Int64, usd: String, unpriced: Int64 = 0
    ) -> ModelUsageBreakdown {
        ModelUsageBreakdown(
            provider: provider,
            observedModelID: id,
            tokenTotal: tokens,
            knownAPIEquivalentUSD: Decimal(string: usd)!,
            unpricedTokens: unpriced
        )
    }

    /// Today's projects by local quarter-hour ranges and tokens per quarter; the rest of the day is unattributed.
    private static let projects: [(name: String, start: String, quarters: Int, tokens: Int64)] = [
        ("app", "08:45", 7, 10_900_000), ("api", "10:30", 5, 13_400_000),
        ("app", "13:00", 5, 12_300_000), ("api", "14:15", 3, 9_800_000), ("site", "15:00", 4, 9_200_000),
    ]

    private static func projectDetail(interval: DateInterval) -> ProjectUsageSnapshot {
        func id(_ name: String) -> String { String(repeating: ["app": "a", "api": "b", "site": "c"][name]!, count: 64) }
        return ProjectUsageSnapshot(
            interval: interval,
            tokenScope: .all,
            buckets: projects.flatMap { project in
                (0..<project.quarters).map { quarter in
                    ProjectTokenBucket(
                        bucketStart: Int64(local("2026-12-01", project.start).timeIntervalSince1970) + Int64(quarter) * 900,
                        projectID: id(project.name),
                        attributionTokens: project.tokens,
                        scopedTokens: project.tokens
                    )
                }
            },
            labels: Dictionary(uniqueKeysWithValues: Set(projects.map(\.name)).map { (id($0), $0) })
        )
    }

    /// The visible week after three weeks of weekday work, for the pace, the week's load and the break line.
    static func workloadHistory() throws -> WorkloadHistory {
        let interval = try WorkloadHistory.interval(endingAt: now, calendar: calendar)
        var spans = blocks.map { (local($0.day, $0.start), min(local($0.day, $0.end), now)) }
        for dayOffset in 7...27 {
            let day = calendar.date(byAdding: .day, value: -dayOffset, to: calendar.startOfDay(for: now))!
            guard !calendar.isDateInWeekend(day) else { continue }
            func at(_ hour: Int, _ minute: Int) -> Date {
                calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
            }
            spans.append((at(9, 0), at(12, 0)))
            // Two to four and a half hours in the afternoon, so an ordinary day is five to seven and a half.
            spans.append((at(13, 0), at(15 + dayOffset % 6 / 2, dayOffset % 2 * 30)))
        }
        return try WorkloadHistory(
            interval: interval,
            coverageStart: interval.start,
            activity: spans.flatMap { start, end in
                stride(from: start, through: end, by: 300).map {
                    ActivitySliceRow(sliceStart: $0, localDay: LocalDay(date: $0, calendar: calendar), provider: .claudeCode)
                }
            },
            calendar: calendar
        )
    }

    static func state(
        todayModels: [ModelUsageBreakdown] = todayModels,
        tracksProjects: Bool = true
    ) throws -> AppPublishedState {
        let todayStart = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: todayStart)!
        let end = calendar.date(byAdding: .day, value: 1, to: todayStart)!
        let current = DateInterval(start: weekStart, end: end)
        let previous = DateInterval(start: calendar.date(byAdding: .day, value: -7, to: weekStart)!, end: weekStart)
        let coverageStart = calendar.date(byAdding: .day, value: -30, to: todayStart)!

        var slices: [ActivitySliceRow] = []
        var quarters: [Int64: AgentActivityQuarterHour] = [:]
        var paceIndex = 0
        for block in blocks {
            var slice = local(block.day, block.start)
            let blockEnd = min(local(block.day, block.end), now)
            while slice <= blockEnd {
                slices.append(ActivitySliceRow(
                    sliceStart: slice,
                    localDay: LocalDay(date: slice, calendar: calendar),
                    provider: block.provider
                ))
                let bucket = UsageBucket.start(of: slice)
                if quarters[bucket] == nil {
                    quarters[bucket] = AgentActivityQuarterHour(
                        bucketStart: bucket, provider: block.provider, quantity: pace[paceIndex % pace.count]
                    )
                    paceIndex += 1
                }
                slice = slice.addingTimeInterval(300)
            }
        }
        // Three weeks of ordinary weekday work before the visible week give a personal median of 40.
        for dayOffset in 7...27 {
            let day = calendar.date(byAdding: .day, value: -dayOffset, to: todayStart)!
            guard !calendar.isDateInWeekend(day) else { continue }
            for quarter in 0..<20 {
                let start = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
                    .addingTimeInterval(TimeInterval(quarter * 900) + (quarter >= 12 ? 3_600 : 0))
                let bucket = UsageBucket.start(of: start)
                quarters[bucket] = AgentActivityQuarterHour(
                    bucketStart: bucket, provider: .claudeCode, quantity: [32, 40, 48, 40, 36, 44][quarter % 6]
                )
            }
        }
        let density = WorkDensityProfile(
            coverageStart: coverageStart,
            quarterHours: quarters.values.sorted { $0.bucketStart < $1.bucketStart },
            provider: nil,
            now: now,
            calendar: calendar
        )

        let weekPatterns = try WorkPatternCalculator().make(
            currentRows: [],
            currentActivity: slices,
            previousActivity: [],
            currentInterval: current,
            previousInterval: previous,
            coverageStart: coverageStart,
            now: now,
            calendar: calendar,
            density: density
        )
        let dailyTokens: [Int64] = [286_418_330, 341_902_115, 174_330_908, 0, 58_204_771, 362_810_446, 312_447_903]
        let dailyUSD = ["71.20", "84.65", "43.10", "0", "14.35", "90.15", "76.80"]
        let points = try (0..<7).map { index -> UsageHistoryPoint in
            let dayStart = calendar.date(byAdding: .day, value: index, to: weekStart)!
            let localDay = LocalDay(date: dayStart, calendar: calendar)
            let rows: [AgentActivityRow] = index == 6 ? [
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .tasks, quantity: 38),
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .toolCalls, quantity: 1_046),
            ] : []
            return UsageHistoryPoint(
                localDay: localDay,
                tokenTotal: dailyTokens[index],
                breakdown: index == 6
                    ? breakdown(models: todayModels)
                    : breakdown(tokens: dailyTokens[index], usd: dailyUSD[index]),
                agentActivity: AgentActivitySummary(
                    totals: try AgentActivityTotals(rows: rows),
                    models: [],
                    coverage: AgentActivityCoverage(tokenTotal: dailyTokens[index], activityTokens: dailyTokens[index])
                )
            )
        }
        let weekTokens = dailyTokens.reduce(0, +)
        let comparison = UsageComparison(
            currentTokenTotal: weekTokens, previousTokenTotal: 0, tokenDelta: weekTokens, percentChange: nil
        )
        let week = UsageHistorySnapshot(
            range: .sevenDays,
            provider: nil,
            currentInterval: current,
            previousInterval: previous,
            points: points,
            comparison: comparison,
            breakdown: breakdown(tokens: weekTokens, usd: "380.25"),
            workPatterns: weekPatterns
        )
        let todayInterval = DateInterval(start: todayStart, end: end)
        let today = UsageHistorySnapshot(
            range: .today,
            provider: nil,
            currentInterval: todayInterval,
            previousInterval: DateInterval(start: weekStart, end: todayStart),
            points: [],
            comparison: comparison,
            breakdown: breakdown(tokens: dailyTokens[6], usd: dailyUSD[6]),
            workPatterns: try WorkPatternCalculator().make(
                currentRows: [],
                currentActivity: slices.filter { $0.sliceStart >= todayStart },
                previousActivity: [],
                currentInterval: todayInterval,
                previousInterval: DateInterval(start: weekStart, end: todayStart),
                coverageStart: coverageStart,
                now: now,
                calendar: calendar,
                density: density
            )
        )

        var state = AppPublishedState.initial()
        state.lifecycle = .ready
        state.presentation = MenuPresentation(
            summary: UsageSummary(
                period: .today,
                tokenTotal: dailyTokens[6],
                knownAPIEquivalentUSD: Decimal(string: dailyUSD[6])!,
                unpricedTokens: 0
            ),
            displayMetric: .tokens
        )
        state.historyState = .loaded([.today: today, .sevenDays: week])
        state.lastUpdated = now.addingTimeInterval(-120)
        state.insightHistory = insightHistory()
        state.gitLines = .counted(gitLines())
        state.projectDetail = tracksProjects ? .on(projectDetail(interval: current)) : .off
        return state
    }

    /// Weekday work in three blocks a day (09:00–11:30, 13:00–15:30, 16:00–18:00); the first `deep` blocks of each
    /// window are dense throughout, the rest steady. Tokens, prompts and tool calls sit in each window's first block.
    private static func insightHistory() -> WorkInsightHistory {
        var blocks: [WorkPatternFocusBlock] = []
        var tokens: [Date: Int64] = [:]
        var prompts: [Int64: Int64] = [:]
        var toolCalls: [Int64: Int64] = [:]
        for (index, window) in windows.enumerated() {
            let start = windowStart(index)
            var count = 0
            for day in 0..<7 {
                let dayStart = calendar.date(byAdding: .day, value: day, to: start)!
                guard !calendar.isDateInWeekend(dayStart) else { continue }
                for (hour, minute, length) in [(9, 0, 150), (13, 0, 150), (16, 0, 120)] {
                    let blockStart = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayStart)!
                    let blockEnd = blockStart.addingTimeInterval(TimeInterval(length * 60))
                    guard blockEnd <= now else { continue }
                    blocks.append(WorkPatternFocusBlock(
                        start: blockStart,
                        end: blockEnd,
                        providers: [.claudeCode],
                        densitySegments: [WorkDensitySegment(
                            start: blockStart, end: blockEnd, tier: count < window.deep ? .dense : .steady
                        )]
                    ))
                    count += 1
                }
            }
            let anchor = calendar.date(byAdding: .hour, value: 10, to: start)!
            tokens[anchor] = window.tokens
            prompts[Int64(anchor.timeIntervalSince1970)] = window.prompts
            toolCalls[Int64(anchor.timeIntervalSince1970)] = window.toolCalls
        }
        return WorkInsightHistory(
            interval: try! WorkInsightHistory.interval(endingAt: now, calendar: calendar),
            focusBlocks: blocks,
            timeZoneIdentifier: calendar.timeZone.identifier,
            focusCoverageStart: windowStart(0),
            tokenCoverageStart: windowStart(0),
            promptCoverageStart: windowStart(0),
            tokensByHour: tokens,
            toolCallsByQuarterHour: toolCalls,
            promptsByQuarterHour: prompts
        )
    }

    private static func windowStart(_ index: Int) -> Date {
        let todayEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        return calendar.date(byAdding: .day, value: -7 * (windows.count - index), to: todayEnd)!
    }

    /// One commit per earlier window plus today's commits in three synthetic repositories.
    private static func gitLines() -> GitLineSnapshot {
        func commit(_ hash: String, _ time: String, _ added: Int64, _ removed: Int64) -> GitCommit {
            GitCommit(
                hash: hash,
                authorTime: Int64(local("2026-12-01", time).timeIntervalSince1970),
                linesAdded: added,
                linesRemoved: removed,
                changeSignature: hash
            )
        }
        return GitLineSnapshot(
            readAt: now,
            since: AppModel.gitLinesWindowStart(now: now, calendar: calendar),
            repositories: [
                "/synthetic/app": windows.dropLast().enumerated().map { index, window in
                    GitCommit(
                        hash: "w\(index)",
                        authorTime: Int64(windowStart(index).addingTimeInterval(86_400 + 36_000).timeIntervalSince1970),
                        linesAdded: window.lines * 7 / 10,
                        linesRemoved: window.lines * 3 / 10,
                        changeSignature: "w\(index)"
                    )
                } + [GitCommit(
                    hash: "w4",
                    authorTime: Int64(local("2026-11-26", "16:20").timeIntervalSince1970),
                    linesAdded: 4_390,
                    linesRemoved: 2_380,
                    changeSignature: "w4"
                ), commit("a1", "10:12", 412, 96), commit("a2", "15:58", 286, 141)],
                "/synthetic/api": [commit("b1", "11:31", 538, 207)],
                "/synthetic/site": [commit("s1", "14:20", 126, 64)],
            ]
        )
    }

    private static func breakdown(models: [ModelUsageBreakdown]) -> UsageBreakdown {
        UsageBreakdown(
            tokenTotal: models.reduce(0) { $0 + $1.tokenTotal },
            knownAPIEquivalentUSD: models.reduce(0) { $0 + $1.knownAPIEquivalentUSD },
            unpricedTokens: models.reduce(0) { $0 + $1.unpricedTokens },
            exchangeRates: nil,
            providers: [],
            models: models,
            tokenTypes: []
        )
    }

    private static func breakdown(tokens: Int64, usd: String) -> UsageBreakdown {
        UsageBreakdown(
            tokenTotal: tokens,
            knownAPIEquivalentUSD: Decimal(string: usd)!,
            unpricedTokens: 0,
            exchangeRates: nil,
            providers: [],
            models: [],
            tokenTypes: []
        )
    }

    private static func local(_ day: String, _ time: String) -> Date {
        let parts = (day.split(separator: "-") + time.split(separator: ":")).map { Int($0)! }
        return calendar.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]
        ))!
    }
}
