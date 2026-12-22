import Foundation
import XCTest
@testable import TokenboardCore

final class UsageHistoryQueryServiceTests: XCTestCase {
    func testScopeFiltersHourlyDailyAndProviderTotalsButPreservesFocusTime() async throws {
        let ledger = HistoryQueryTestLedger(rows: [
            row(day: "2026-08-10", provider: .codex, model: "gpt-5", metric: .output, quantity: 10),
            row(day: "2026-08-11", provider: .codex, model: "gpt-5", metric: .inputCacheRead, quantity: 100),
            row(day: "2026-08-11", provider: .codex, model: "gpt-5", metric: .output, quantity: 20),
            row(day: "2026-08-11", provider: .claudeCode, model: "claude-sonnet-4", metric: .output, quantity: 30),
        ], hourlyRows: [
            hourlyRow(at: "2026-08-11T07:00:00Z", provider: .codex, model: "gpt-5", metric: .inputCacheRead, quantity: 100),
            hourlyRow(at: "2026-08-11T14:00:00Z", provider: .codex, model: "gpt-5", metric: .output, quantity: 20),
        ], activityRows: [
            activityRow(at: "2026-08-11T07:00:00Z", provider: .codex),
            activityRow(at: "2026-08-11T14:00:00Z", provider: .codex),
        ])
        let service = UsageQueryService(ledger: ledger)
        for scope in UsageTokenScope.allCases {
            let snapshots = try await service.history(
                ranges: [.today, .sevenDays], now: date("2026-08-11T20:00:00Z"),
                calendar: amsterdamCalendar(), provider: .codex, tokenScope: scope
            )
            let today = try XCTUnwrap(snapshots[.today])
            XCTAssertEqual(today.tokenScope, scope)
            XCTAssertEqual(today.breakdown.tokenTotal, scope == .input ? 100 : scope == .output ? 20 : 120)
            XCTAssertEqual(today.points.reduce(0) { $0 + $1.tokenTotal }, today.breakdown.tokenTotal)
            XCTAssertEqual(today.comparison.previousTokenTotal, scope == .input ? 0 : 10)
            XCTAssertEqual(today.workPatterns?.totalFocusMinutes, 10)
            XCTAssertEqual(today.workPatterns?.focusSessionCount, 2)
            XCTAssertEqual(today.workPatterns?.volumePeakHour?.hour, scope == .output ? 16 : 9)
            XCTAssertEqual(snapshots[.sevenDays]?.breakdown.tokenTotal, scope == .input ? 100 : scope == .output ? 30 : 130)
        }
    }

    func testFocusIsGradedByTheToolCallsOfTheSnapshotProvider() async throws {
        let quarter = { (value: String, provider: Provider, quantity: Int64) in
            AgentActivityQuarterHour(bucketStart: UsageBucket.start(of: self.date(value)), provider: provider, quantity: quantity)
        }
        let ledger = HistoryQueryTestLedger(rows: [], activityRows: [
            activityRow(at: "2026-08-11T07:00:00Z", provider: .codex),
            activityRow(at: "2026-08-11T07:00:00Z", provider: .claudeCode),
        ], toolCalls: [
            quarter("2026-08-10T07:00:00Z", .codex, 1),
            quarter("2026-08-11T07:00:00Z", .codex, 4),
            quarter("2026-08-11T07:00:00Z", .claudeCode, 40),
        ])
        let service = UsageQueryService(ledger: ledger)
        let now = date("2026-08-11T20:00:00Z")

        let all = try await service.history(ranges: [.today], now: now, calendar: amsterdamCalendar())
        let codex = try await service.history(ranges: [.today], now: now, calendar: amsterdamCalendar(), provider: .codex)

        XCTAssertEqual(all[.today]?.workPatterns?.totalFocusMinutes, 5)
        // Under seven days of history the default baseline (30 per quarter hour) stands in: 44 calls is dense, 4 light.
        XCTAssertEqual(all[.today]?.workPatterns?.density, WorkDensityMinutes([.dense: 5], ungraded: 0))
        XCTAssertEqual(all[.today]?.workPatterns?.totalGradedFocusMinutes, 5)
        XCTAssertEqual(codex[.today]?.workPatterns?.density, WorkDensityMinutes([.light: 5], ungraded: 0))
        XCTAssertEqual(codex[.today]?.workPatterns?.totalGradedFocusMinutes, 2)
    }

    func testADayGradesTheSameInEveryRangeAndInInsightsAgainstItsOwnLookback() async throws {
        // Twelve days of history at 40 calls a quarter hour make a personal baseline of 40 for 2 Dec; the 90-day,
        // 7-day, today and insight reads all start at different places but must all read 2 Dec's lookback.
        let calendar = amsterdamCalendar()
        let history = (0..<12).map { day in
            AgentActivityQuarterHour(
                bucketStart: UsageBucket.start(of: date("2026-11-20T10:00:00Z").addingTimeInterval(TimeInterval(day) * 86_400)),
                provider: .claudeCode,
                quantity: 40
            )
        }
        let target = [("09:00", 70), ("09:15", 35), ("09:30", 10)].map { time, calls in
            AgentActivityQuarterHour(bucketStart: UsageBucket.start(of: date("2026-12-02T\(time):00Z")), provider: .claudeCode, quantity: Int64(calls))
        }
        let ledger = HistoryQueryTestLedger(
            rows: [],
            activityRows: ["09:00", "09:15", "09:30", "09:40"].map { activityRow(at: "2026-12-02T\($0):00Z", provider: .claudeCode) },
            toolCalls: history + target + [
                // Inside the insight read's lookback but before its 41 days, and outside 2 Dec's 28.
                AgentActivityQuarterHour(bucketStart: UsageBucket.start(of: date("2026-10-10T10:00:00Z")), provider: .claudeCode, quantity: 999),
            ]
        )
        let service = UsageQueryService(ledger: ledger)
        let expected = WorkDensityMinutes([.peak: 15, .dense: 15, .light: 15], ungraded: 0)

        let dayNow = date("2026-12-02T20:00:00Z")
        let today = try await service.history(ranges: [.today], now: dayNow, calendar: calendar)
        let wide = try await service.history(ranges: [.sevenDays, .ninetyDays], now: date("2026-12-06T12:00:00Z"), calendar: calendar)
        let insights = try await service.insightHistory(now: date("2026-12-06T12:00:00Z"), calendar: calendar)

        for snapshot in [today[.today], wide[.sevenDays], wide[.ninetyDays]] {
            let day = try XCTUnwrap(snapshot?.workPatterns?.days.first { $0.localDay.value == "2026-12-02" })
            XCTAssertEqual(day.density, expected)
            XCTAssertEqual(day.densityBaseline, WorkDensityBaseline(toolCalls: 40, activeDayCount: 12, isPersonal: true))
        }
        XCTAssertEqual(insights.focusBlocks.map(\.density), [expected])
        XCTAssertNil(
            insights.toolCallsByQuarterHour[UsageBucket.start(of: date("2026-10-10T10:00:00Z"))],
            "the lookback rows are read for grading but the stats keep to their 41 days"
        )
        XCTAssertEqual(insights.toolCallsByQuarterHour.count, 15)
    }

    func testInsightHistoryReadsGradedFocusAllTokensAndQuarterHourCountsAcrossProviders() async throws {
        let quarter = { (value: String, provider: Provider, quantity: Int64) in
            AgentActivityQuarterHour(bucketStart: UsageBucket.start(of: self.date(value)), provider: provider, quantity: quantity)
        }
        let ledger = HistoryQueryTestLedger(
            rows: [],
            hourlyRows: [
                hourlyRow(at: "2026-12-02T09:00:00Z", provider: .claudeCode, model: "m", metric: .inputCacheRead, quantity: 900),
                hourlyRow(at: "2026-12-02T09:00:00Z", provider: .codex, model: "g", metric: .output, quantity: 100),
                hourlyRow(at: "2026-12-02T09:00:00Z", provider: .codex, model: "g", metric: .detailReasoningOutput, quantity: 50),
            ],
            activityRows: [
                activityRow(at: "2026-12-02T09:00:00Z", provider: .claudeCode),
                activityRow(at: "2026-12-02T09:05:00Z", provider: .codex),
                activityRow(at: "2026-10-01T09:00:00Z", provider: .codex),
            ],
            toolCalls: [
                quarter("2026-11-01T08:00:00Z", .claudeCode, 1),
                quarter("2026-12-02T09:00:00Z", .claudeCode, 30),
                quarter("2026-12-02T09:00:00Z", .codex, 15),
            ],
            prompts: [
                quarter("2026-12-02T09:00:00Z", .claudeCode, 2),
                quarter("2026-12-02T09:00:00Z", .codex, 1),
            ]
        )
        let calendar = amsterdamCalendar()
        let history = try await UsageQueryService(ledger: ledger).insightHistory(
            now: date("2026-12-06T12:00:00Z"),
            calendar: calendar
        )

        XCTAssertEqual(history.interval, try WorkInsightHistory.interval(endingAt: date("2026-12-06T12:00:00Z"), calendar: calendar))
        XCTAssertEqual(history.focusCoverageStart, date("2026-11-01T08:00:00Z"), "the later of slices and tool calls")
        XCTAssertEqual(history.promptCoverageStart, date("2026-12-02T09:00:00Z"))
        XCTAssertEqual(history.tokensByHour, [date("2026-12-02T09:00:00Z"): 1_000], "all tokens, informational subsets left out")
        let bucket = UsageBucket.start(of: date("2026-12-02T09:00:00Z"))
        XCTAssertEqual(history.toolCallsByQuarterHour[bucket], 45)
        XCTAssertEqual(history.promptsByQuarterHour, [bucket: 3])
        XCTAssertEqual(history.focusBlocks.count, 1, "the October slice is outside the 41 days")
        XCTAssertEqual(history.focusBlocks.first?.density, WorkDensityMinutes([.peak: 10], ungraded: 0), "45 calls is 150% of the default baseline")
    }

    func testTodayHistoryBuildsHourlyProgressionAndKeepsPreUpgradeUsageAsBaseline() async throws {
        let calendar = amsterdamCalendar()
        let ledger = HistoryQueryTestLedger(
            rows: [
                row(day: "2026-08-10", provider: .codex, model: "gpt-5", metric: .output, quantity: 100),
                row(day: "2026-08-11", provider: .codex, model: "gpt-5", metric: .inputUncached, quantity: 125),
                row(day: "2026-08-11", provider: .claudeCode, model: "claude-opus-4-1", metric: .output, quantity: 50),
            ],
            hourlyRows: [
                hourlyRow(
                    at: "2026-08-11T07:00:00Z",
                    provider: .codex,
                    model: "gpt-5",
                    metric: .inputUncached,
                    quantity: 100
                ),
                hourlyRow(
                    at: "2026-08-11T14:00:00Z",
                    provider: .claudeCode,
                    model: "claude-opus-4-1",
                    metric: .output,
                    quantity: 50
                ),
            ],
            activityRows: [
                activityRow(at: "2026-08-11T07:00:00Z", provider: .codex),
                activityRow(at: "2026-08-11T14:00:00Z", provider: .claudeCode),
            ]
        )

        let snapshot = try await UsageQueryService(ledger: ledger).history(
            range: .today,
            now: date("2026-08-11T20:00:00Z"),
            calendar: calendar
        )

        XCTAssertEqual(snapshot.range, .today)
        XCTAssertEqual(snapshot.points.count, 24)
        let totalsByHour = Dictionary(uniqueKeysWithValues: snapshot.points.map { point in
            (calendar.component(.hour, from: point.hourStart!), point.tokenTotal)
        })
        XCTAssertEqual(totalsByHour[0], 25)
        XCTAssertEqual(totalsByHour[9], 100)
        XCTAssertEqual(totalsByHour[16], 50)
        XCTAssertEqual(snapshot.points.reduce(0) { $0 + $1.tokenTotal }, 175)
        XCTAssertEqual(snapshot.breakdown.tokenTotal, 175)
        XCTAssertEqual(snapshot.comparison.previousTokenTotal, 100)
        XCTAssertEqual(snapshot.comparison.percentChange, 75)
        XCTAssertEqual(snapshot.workPatterns?.totalFocusMinutes, 10)
        XCTAssertEqual(snapshot.workPatterns?.focusSessionCount, 2)
        XCTAssertEqual(snapshot.workPatterns?.activeDayCount, 1)
        XCTAssertEqual(snapshot.workPatterns?.volumePeakHour?.hour, 9)
        XCTAssertEqual(snapshot.workPatterns?.volumePeakHour?.tokenTotal, 100)
    }

    func testHistoryBuildsContinuousDailySeriesComparisonAndBreakdowns() async throws {
        let calendar = amsterdamCalendar()
        let ledger = HistoryQueryTestLedger(rows: [
            row(day: "2026-07-29", provider: .codex, model: "gpt-5", metric: .inputUncached, quantity: 100),
            row(day: "2026-08-04", provider: .claudeCode, model: "claude-opus-4-1", metric: .output, quantity: 100),
            row(day: "2026-08-05", provider: .codex, model: "gpt-5", metric: .inputUncached, quantity: 100),
            row(day: "2026-08-06", provider: .codex, model: "gpt-5", metric: .inputUnclassified, quantity: 10),
            row(day: "2026-08-07", provider: .codex, model: "gpt-5", metric: .inputCacheRead, quantity: 20),
            row(day: "2026-08-08", provider: .claudeCode, model: "claude-opus-4-1", metric: .inputCacheWrite, quantity: 30),
            row(day: "2026-08-09", provider: .claudeCode, model: "claude-opus-4-1", metric: .output, quantity: 40),
            row(day: "2026-08-10", provider: .claudeCode, model: "claude-opus-4-1", metric: .detailReasoningOutput, quantity: 999),
            row(day: "2026-08-11", provider: .codex, model: "gpt-5", metric: .output, quantity: 50)
        ])

        let snapshot = try await UsageQueryService(ledger: ledger).history(
            range: .sevenDays,
            now: date("2026-08-11T10:00:00Z"),
            calendar: calendar
        )

        XCTAssertEqual(snapshot.range, .sevenDays)
        XCTAssertNil(snapshot.provider)
        XCTAssertEqual(snapshot.points.count, 7)
        XCTAssertEqual(snapshot.points.first?.localDay, localDay("2026-08-05"))
        XCTAssertEqual(snapshot.points.first?.tokenTotal, 100)
        XCTAssertEqual(snapshot.points.first?.breakdown?.providers, [
            ProviderUsageBreakdown(provider: .codex, tokenTotal: 100)
        ])
        XCTAssertEqual(snapshot.points.first?.breakdown?.tokenTypes, [
            TokenTypeUsageBreakdown(category: .input, tokenTotal: 100),
            TokenTypeUsageBreakdown(category: .cache, tokenTotal: 0),
            TokenTypeUsageBreakdown(category: .output, tokenTotal: 0)
        ])
        XCTAssertEqual(snapshot.points[1].tokenTotal, 10)
        XCTAssertEqual(snapshot.points[5].tokenTotal, 0)
        XCTAssertEqual(snapshot.points.last?.localDay.value, "2026-08-11")
        XCTAssertEqual(snapshot.points.last?.tokenTotal, 50)

        XCTAssertEqual(snapshot.comparison.currentTokenTotal, 250)
        XCTAssertEqual(snapshot.comparison.previousTokenTotal, 200)
        XCTAssertEqual(snapshot.comparison.tokenDelta, 50)
        XCTAssertEqual(snapshot.comparison.percentChange, Decimal(25))

        XCTAssertEqual(snapshot.breakdown.tokenTotal, 250)
        XCTAssertEqual(snapshot.breakdown.knownAPIEquivalentUSD, .zero)
        XCTAssertEqual(snapshot.breakdown.unpricedTokens, 250)
        XCTAssertEqual(snapshot.breakdown.providers, [
            ProviderUsageBreakdown(provider: .codex, tokenTotal: 180),
            ProviderUsageBreakdown(provider: .claudeCode, tokenTotal: 70)
        ])
        XCTAssertEqual(snapshot.breakdown.models, [
            ModelUsageBreakdown(
                provider: .codex, observedModelID: "gpt-5",
                tokenTotal: 180, knownAPIEquivalentUSD: 0, unpricedTokens: 180
            ),
            ModelUsageBreakdown(
                provider: .claudeCode, observedModelID: "claude-opus-4-1",
                tokenTotal: 70, knownAPIEquivalentUSD: 0, unpricedTokens: 70
            )
        ])
        XCTAssertEqual(snapshot.breakdown.tokenTypes, [
            TokenTypeUsageBreakdown(category: .input, tokenTotal: 110),
            TokenTypeUsageBreakdown(category: .cache, tokenTotal: 50),
            TokenTypeUsageBreakdown(category: .output, tokenTotal: 90)
        ])

        let recordedInterval = await ledger.lastInterval()
        let interval = try XCTUnwrap(recordedInterval)
        XCTAssertEqual(LocalDay(date: interval.start, calendar: calendar).value, "2026-07-29")
        XCTAssertEqual(LocalDay(
            date: calendar.date(byAdding: .day, value: -1, to: interval.end)!,
            calendar: calendar
        ).value, "2026-08-11")
        let pricingCallCount = await ledger.pricingSnapshotCallCount()
        XCTAssertEqual(pricingCallCount, 1)
    }

    func testHistoryCanBeScopedToOneProvider() async throws {
        let ledger = HistoryQueryTestLedger(rows: [
            row(day: "2026-08-04", provider: .claudeCode, model: "claude-sonnet-4", metric: .output, quantity: 30),
            row(day: "2026-08-05", provider: .codex, model: "gpt-5", metric: .output, quantity: 100),
            row(day: "2026-08-06", provider: .claudeCode, model: "claude-sonnet-4", metric: .output, quantity: 60)
        ])

        let snapshot = try await UsageQueryService(ledger: ledger).history(
            range: .sevenDays,
            now: date("2026-08-11T10:00:00Z"),
            calendar: amsterdamCalendar(),
            provider: .claudeCode
        )

        XCTAssertEqual(snapshot.provider, .claudeCode)
        XCTAssertEqual(snapshot.breakdown.tokenTotal, 60)
        XCTAssertEqual(snapshot.comparison.previousTokenTotal, 30)
        XCTAssertEqual(snapshot.comparison.percentChange, Decimal(100))
        XCTAssertEqual(snapshot.breakdown.providers, [
            ProviderUsageBreakdown(provider: .claudeCode, tokenTotal: 60)
        ])
        XCTAssertEqual(snapshot.points.map(\.tokenTotal), [0, 60, 0, 0, 0, 0, 0])
    }

    func testHistoryUsesNilPercentChangeWhenPreviousPeriodIsZero() async throws {
        let ledger = HistoryQueryTestLedger(rows: [
            row(day: "2026-08-11", provider: .codex, model: "gpt-5", metric: .output, quantity: 25)
        ])

        let snapshot = try await UsageQueryService(ledger: ledger).history(
            range: .thirtyDays,
            now: date("2026-08-11T10:00:00Z"),
            calendar: amsterdamCalendar()
        )

        XCTAssertEqual(snapshot.points.count, 30)
        XCTAssertEqual(snapshot.comparison.tokenDelta, 25)
        XCTAssertNil(snapshot.comparison.percentChange)
    }

    func testBulkHistoryReadsUsageAndPricingOnlyOnce() async throws {
        let ledger = HistoryQueryTestLedger(rows: [])

        let snapshots = try await UsageQueryService(ledger: ledger).history(
            ranges: UsageHistoryRange.allCases,
            now: date("2026-08-11T10:00:00Z"),
            calendar: amsterdamCalendar()
        )

        let usageQueries = await ledger.usageQueryCount()
        let hourlyQueries = await ledger.hourlyUsageQueryCount()
        let activityQueries = await ledger.activitySliceQueryCount()
        let pricingQueries = await ledger.pricingSnapshotCallCount()
        XCTAssertEqual(Set(snapshots.keys), Set(UsageHistoryRange.allCases))
        XCTAssertEqual(usageQueries, 1)
        XCTAssertEqual(hourlyQueries, 1)
        XCTAssertEqual(activityQueries, 1)
        XCTAssertEqual(pricingQueries, 1)
    }

    func testTokenScopeDoesNotChangeAgentActivityCoverage() async throws {
        let ledger = HistoryQueryTestLedger(
            rows: [
                row(day: "2026-08-11", provider: .codex, model: "gpt-5", metric: .inputUncached, quantity: 200),
                row(day: "2026-08-11", provider: .codex, model: "gpt-5", metric: .output, quantity: 100),
                row(day: "2026-08-11", provider: .claudeCode, model: "claude-test", metric: .output, quantity: 900)
            ],
            agentActivity: [
                agentActivity(day: "2026-08-11", provider: .codex, model: "gpt-5", counter: .tasks, quantity: 2),
                agentActivity(day: "2026-08-11", provider: .codex, model: "gpt-5", counter: .activityTokens, quantity: 150)
            ]
        )
        let service = UsageQueryService(ledger: ledger)
        for scope in UsageTokenScope.allCases {
            let history = try await service.history(
                range: .sevenDays, now: date("2026-08-11T20:00:00Z"),
                calendar: amsterdamCalendar(), provider: .codex, tokenScope: scope
            )
            let expected = AgentActivityCoverage(tokenTotal: 300, activityTokens: 150)
            XCTAssertEqual(history.agentActivity.coverage, expected, "scope \(scope)")
            XCTAssertEqual(history.agentActivity.totals.tasks, 2)
            XCTAssertEqual(history.agentActivity.coverage.state, .partial)
            XCTAssertEqual(history.points.last?.agentActivity?.coverage, expected)
            XCTAssertEqual(history.breakdown.tokenTotal, scope == .all ? 300 : scope == .input ? 200 : 100)
        }
    }

    func testHistoryCarriesAgentActivityForTheRangeAndEachDailyPoint() async throws {
        let calendar = amsterdamCalendar()
        let ledger = HistoryQueryTestLedger(
            rows: [
                row(day: "2026-08-03", provider: .codex, model: "gpt-5", metric: .inputUncached, quantity: 50),
                row(day: "2026-08-10", provider: .codex, model: "gpt-5", metric: .inputUncached, quantity: 100),
                row(day: "2026-08-11", provider: .claudeCode, model: "claude-opus-4-1", metric: .output, quantity: 80)
            ],
            agentActivity: [
                agentActivity(day: "2026-08-03", provider: .codex, model: "gpt-5", counter: .tasks, quantity: 4),
                agentActivity(day: "2026-08-10", provider: .codex, model: "gpt-5", counter: .tasks, quantity: 2),
                agentActivity(day: "2026-08-10", provider: .codex, model: "gpt-5", counter: .activityTokens, quantity: 100),
                agentActivity(day: "2026-08-11", provider: .claudeCode, model: "claude-opus-4-1", counter: .tasks, quantity: 1),
                agentActivity(day: "2026-08-11", provider: .claudeCode, model: "claude-opus-4-1", counter: .activityTokens, quantity: 80)
            ]
        )
        let service = UsageQueryService(ledger: ledger)

        let snapshots = try await service.history(
            ranges: [.today, .sevenDays],
            now: date("2026-08-11T20:00:00Z"),
            calendar: calendar
        )
        let codexOnly = try await service.history(
            range: .sevenDays,
            now: date("2026-08-11T20:00:00Z"),
            calendar: calendar,
            provider: .codex
        )

        let week = try XCTUnwrap(snapshots[.sevenDays])
        XCTAssertEqual(week.agentActivity.totals.tasks, 3)
        XCTAssertEqual(week.agentActivity.coverage.state, .complete)
        XCTAssertEqual(week.agentActivity.totals.tokensPerTask, 60)
        let pointTasks = week.points.map { $0.agentActivity?.totals.tasks }
        XCTAssertEqual(pointTasks, [nil, nil, nil, nil, nil, 2, 1])
        let today = try XCTUnwrap(snapshots[.today])
        XCTAssertEqual(today.agentActivity.totals.tasks, 1)
        XCTAssertTrue(today.points.allSatisfy { $0.agentActivity == nil })
        XCTAssertEqual(codexOnly.agentActivity.totals.tasks, 2)
        XCTAssertEqual(codexOnly.agentActivity.models.map(\.provider), [.codex])
        let queries = await ledger.agentActivityQueries()
        XCTAssertEqual(queries, 2)
    }

    private func agentActivity(
        day value: String,
        provider: Provider,
        model: String,
        counter: AgentActivityCounter,
        quantity: Int64
    ) -> AgentActivityRow {
        AgentActivityRow(
            localDay: localDay(value),
            provider: provider,
            observedModelID: model,
            counter: counter,
            quantity: quantity
        )
    }

    private func row(
        day value: String,
        provider: Provider,
        model: String,
        metric: UsageMetric,
        quantity: Int64
    ) -> DailyUsageRow {
        DailyUsageRow(
            localDay: localDay(value),
            provider: provider,
            observedModelID: model,
            metric: metric,
            aggregation: metric.aggregation,
            quantity: quantity
        )
    }

    private func hourlyRow(
        at timestamp: String,
        provider: Provider,
        model: String,
        metric: UsageMetric,
        quantity: Int64
    ) -> HourlyUsageRow {
        let hourStart = date(timestamp)
        return HourlyUsageRow(
            hourStart: hourStart,
            localDay: LocalDay(date: hourStart, calendar: amsterdamCalendar()),
            provider: provider,
            observedModelID: model,
            metric: metric,
            aggregation: metric.aggregation,
            quantity: quantity
        )
    }

    private func activityRow(
        at timestamp: String,
        provider: Provider
    ) -> ActivitySliceRow {
        let sliceStart = date(timestamp)
        return ActivitySliceRow(
            sliceStart: sliceStart,
            localDay: LocalDay(date: sliceStart, calendar: amsterdamCalendar()),
            provider: provider
        )
    }

    private func localDay(_ value: String) -> LocalDay {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return LocalDay(date: formatter.date(from: value)!, calendar: amsterdamCalendar())
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func amsterdamCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        return calendar
    }
}

private enum HistoryQueryTestLedgerError: Error {
    case unsupported
}

private actor HistoryQueryTestLedger: LedgerStore {
    private let rows: [DailyUsageRow]
    private let hourlyRows: [HourlyUsageRow]
    private let activityRows: [ActivitySliceRow]
    private let agentActivity: [AgentActivityRow]
    private let toolCalls: [AgentActivityQuarterHour]
    private let prompts: [AgentActivityQuarterHour]
    private var queryIntervals: [DateInterval?] = []
    private var pricingCalls = 0
    private var hourlyQueryCount = 0
    private var activityQueryCount = 0
    private var agentActivityQueryCount = 0

    init(
        rows: [DailyUsageRow],
        hourlyRows: [HourlyUsageRow] = [],
        activityRows: [ActivitySliceRow] = [],
        agentActivity: [AgentActivityRow] = [],
        toolCalls: [AgentActivityQuarterHour] = [],
        prompts: [AgentActivityQuarterHour] = []
    ) {
        self.prompts = prompts
        self.rows = rows
        self.hourlyRows = hourlyRows
        self.activityRows = activityRows
        self.agentActivity = agentActivity
        self.toolCalls = toolCalls
    }

    func agentActivityQuarterHours(
        _ counter: AgentActivityCounter,
        in interval: DateInterval
    ) async -> [AgentActivityQuarterHour] {
        quarterHours(counter).filter { interval.contains(Date(timeIntervalSince1970: TimeInterval($0.bucketStart))) }
    }

    func agentActivityCoverageStart(_ counter: AgentActivityCounter) async -> Date? {
        quarterHours(counter).filter { $0.quantity > 0 }.map { Date(timeIntervalSince1970: TimeInterval($0.bucketStart)) }.min()
    }

    private func quarterHours(_ counter: AgentActivityCounter) -> [AgentActivityQuarterHour] {
        switch counter {
        case .toolCalls: toolCalls
        case .tasks: prompts
        default: []
        }
    }

    func agentActivityRows(in interval: DateInterval?, calendar: Calendar) async -> [AgentActivityRow] {
        agentActivityQueryCount += 1
        guard let interval else { return agentActivity }
        let first = LocalDay(date: interval.start, calendar: calendar).value
        let lastDate = calendar.date(byAdding: .day, value: -1, to: interval.end)!
        let last = LocalDay(date: lastDate, calendar: calendar).value
        return agentActivity.filter { $0.localDay.value >= first && $0.localDay.value <= last }
    }

    func agentActivityQueries() -> Int { agentActivityQueryCount }

    func migrate() {}

    func commit(
        _ usage: [NormalizedUsage],
        agentActivity: [AgentActivityObservation],
        skipped: [SkippedRecord],
        checkpoint: SourceCheckpoint
    ) throws {
        throw HistoryQueryTestLedgerError.unsupported
    }

    func agentActivityBackfillPrefix(for fingerprint: String) throws -> AgentActivityBackfillPrefix? {
        throw HistoryQueryTestLedgerError.unsupported
    }

    func commitAgentActivityBackfill(
        _ rows: [AgentActivityBucketRow],
        fingerprint: String,
        expected: AgentActivityBackfillPrefix
    ) throws {
        throw HistoryQueryTestLedgerError.unsupported
    }

    func backfillActivitySlices(
        _ observations: [ActivityObservation]
    ) throws {
        throw HistoryQueryTestLedgerError.unsupported
    }

    func usageRows(in interval: DateInterval?, calendar: Calendar) -> [DailyUsageRow] {
        queryIntervals.append(interval)
        guard let interval else { return rows }
        let first = LocalDay(date: interval.start, calendar: calendar).value
        let finalDate = calendar.date(byAdding: .day, value: -1, to: interval.end)!
        let last = LocalDay(date: finalDate, calendar: calendar).value
        return rows.filter { $0.localDay.value >= first && $0.localDay.value <= last }
    }

    func hourlyUsageRows(
        in interval: DateInterval?,
        calendar: Calendar
    ) -> [HourlyUsageRow] {
        hourlyQueryCount += 1
        guard let interval else { return hourlyRows }
        return hourlyRows.filter { interval.contains($0.hourStart) }
    }

    func activitySliceRows(
        in interval: DateInterval?,
        calendar: Calendar
    ) -> [ActivitySliceRow] {
        activityQueryCount += 1
        guard let interval else { return activityRows }
        return activityRows.filter { interval.contains($0.sliceStart) }
    }

    func activitySliceCoverageStart() -> Date? {
        activityQueryCount += 1
        return activityRows.map(\.sliceStart).min()
    }

    func checkpoint(for fingerprint: String) throws -> SourceCheckpoint? {
        throw HistoryQueryTestLedgerError.unsupported
    }

    func sourceFingerprint(provider: Provider, stableID: String) throws -> String {
        throw HistoryQueryTestLedgerError.unsupported
    }

    func recordIdentityHash(_ value: String) throws -> String {
        throw HistoryQueryTestLedgerError.unsupported
    }

    func pricingSnapshot() -> PricingSnapshot {
        pricingCalls += 1
        return PricingSnapshot(
            catalogIDs: [],
            rates: [],
            aliases: [],
            exchangeRateSnapshots: []
        )
    }

    func latestAppliedPricingCatalogJSON() throws -> Data? {
        throw HistoryQueryTestLedgerError.unsupported
    }

    func applyPricingCatalog(
        _ catalog: ValidatedPricingCatalog,
        canonicalJSON: Data,
        origin: String,
        validationSummary: String
    ) throws {
        throw HistoryQueryTestLedgerError.unsupported
    }

    func lastInterval() -> DateInterval? { queryIntervals.last ?? nil }
    func usageQueryCount() -> Int { queryIntervals.count }
    func hourlyUsageQueryCount() -> Int { hourlyQueryCount }
    func activitySliceQueryCount() -> Int { activityQueryCount }
    func pricingSnapshotCallCount() -> Int { pricingCalls }
}
