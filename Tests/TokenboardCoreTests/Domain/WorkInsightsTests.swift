import Foundation
import XCTest
@testable import TokenboardCore

final class WorkInsightsTests: XCTestCase {
    /// Sunday 6 December; its window is Mon 30 Nov – Sun 6 Dec, the earlier ones end on 30, 23, 16 and 9 Nov.
    private let today = date("2026-12-06T12:00:00Z")

    func testRatesCompareWithTheMedianOfTheFourEarlierWindowsAndThePairBecomesTheNote() throws {
        // Two dense hours per window. Tokens 200M, 220M, 180M, 200M, then 400M: per focus hour 100M, 110M, 90M,
        // 100M → typical 100M, current 200M. Lines stay 2,000: per M tokens 10, 9.09, 11.1, 10 → typical 10, now 5.
        let history = history(windows: (0..<5).map { index in
            Window(denseMinutes: 120, tokens: [200, 220, 180, 200, 400][index] * 1_000_000, prompts: 10, toolCalls: 400)
        })
        let report = try XCTUnwrap(report(history, lines: { _ in 2_000 }))

        let tokens = try XCTUnwrap(report.insights[.tokensPerFocusHour])
        XCTAssertEqual(tokens.current, 200_000_000)
        XCTAssertEqual(tokens.typical, 100_000_000)
        XCTAssertEqual(tokens.change, 1)
        XCTAssertTrue(tokens.isUnusual)
        XCTAssertTrue(tokens.isHighestInSeries)
        XCTAssertEqual(tokens.series, [100_000_000, 110_000_000, 90_000_000, 100_000_000, 200_000_000])
        let lines = try XCTUnwrap(report.insights[.linesPerMillionTokens])
        XCTAssertEqual(lines.current, 5)
        XCTAssertEqual(try XCTUnwrap(lines.typical), 10, accuracy: 0.000_1)
        XCTAssertEqual(report.note, .costlierChanges(tokens: tokens, lines: lines))
        XCTAssertEqual(report.insights[.promptsPerFocusHour]?.current, 5)
        XCTAssertEqual(report.insights[.toolCallsPerPrompt]?.current, 40)
        XCTAssertEqual(report.window, DateInterval(start: date("2026-11-30T00:00:00Z"), end: date("2026-12-07T00:00:00Z")))
    }

    func testAStatIsLearningUntilThreeEarlierWindowsHaveAValue() throws {
        let windows = (0..<5).map { _ in Window(denseMinutes: 120, tokens: 100_000_000, prompts: 10, toolCalls: 200) }
        // Focus known only from the second-to-last earlier window: one earlier window has a value.
        let learning = try XCTUnwrap(report(history(windows: windows, focusFrom: 3)))
        let deep = try XCTUnwrap(learning.insights[.deepStretches])
        XCTAssertEqual(deep.earlierWindowCount, 1)
        XCTAssertNil(deep.typical)
        XCTAssertTrue(deep.isLearning)
        XCTAssertFalse(deep.isUnusual)
        XCTAssertEqual(deep.series, [nil, nil, nil, 1, 1])

        let known = try XCTUnwrap(report(history(windows: windows, focusFrom: 1)))
        XCTAssertEqual(known.insights[.deepStretches]?.typical, 1, "three earlier windows are enough")
        XCTAssertNil(known.note, "nothing changed")
    }

    func testPromptStatsStartWhereTypedPromptsWereCounted() throws {
        let windows = (0..<5).map { _ in Window(denseMinutes: 120, tokens: 100_000_000, prompts: 10, toolCalls: 200) }
        // Prompts counted from the middle of window 2, so windows 0–2 have no prompt stats.
        let report = try XCTUnwrap(report(history(windows: windows, promptsFrom: date("2026-11-20T00:00:00Z"))))
        let perPrompt = try XCTUnwrap(report.insights[.toolCallsPerPrompt])
        XCTAssertEqual(perPrompt.series, [nil, nil, nil, 20, 20])
        XCTAssertTrue(perPrompt.isLearning)
        XCTAssertEqual(report.insights[.tokensPerFocusHour]?.isLearning, false)
    }

    func testRatesNeedAnHourOfGradedFocusAndCountsStayKnown() throws {
        var windows = (0..<5).map { _ in Window(denseMinutes: 120, tokens: 100_000_000, prompts: 10, toolCalls: 200) }
        windows[4] = Window(denseMinutes: 40, tokens: 50_000_000, prompts: 4, toolCalls: 80)
        let report = try XCTUnwrap(report(history(windows: windows)))
        XCTAssertNil(report.insights[.tokensPerFocusHour]?.current)
        XCTAssertNil(report.insights[.promptsPerFocusHour]?.current)
        XCTAssertEqual(report.insights[.toolCallsPerPrompt]?.current, 20)
        XCTAssertEqual(report.insights[.deepStretches]?.current, 0)
        XCTAssertNil(report.peak, "under an hour of graded focus has no peak")
    }

    func testDeepStretchesCountDenseOrPeakRunsOfAtLeastNinetyMinutes() throws {
        let start = date("2026-12-02T09:00:00Z")
        let blocks = [
            block(start, [(90, .dense)]),
            block(start.addingTimeInterval(3 * 3_600), [(85, .dense)]),
            block(start.addingTimeInterval(6 * 3_600), [(60, .dense), (15, .steady), (60, .dense)]),
            block(start.addingTimeInterval(10 * 3_600), [(30, .light), (120, .dense)]),
            // A run that peaks on the way stays one stretch: 40 + 30 + 30 minutes.
            block(start.addingTimeInterval(14 * 3_600), [(40, .dense), (30, .peak), (30, .dense), (20, .trickle)]),
        ]
        let history = WorkInsightHistory(
            interval: try WorkInsightHistory.interval(endingAt: today, calendar: utc),
            focusBlocks: blocks,
            timeZoneIdentifier: "UTC",
            focusCoverageStart: date("2026-10-01T00:00:00Z"),
            tokenCoverageStart: nil,
            promptCoverageStart: nil,
            tokensByHour: [:],
            toolCallsByQuarterHour: [:],
            promptsByQuarterHour: [:]
        )
        let report = try XCTUnwrap(report(history))
        XCTAssertEqual(report.insights[.deepStretches]?.current, 3)
        XCTAssertNil(report.insights[.tokensPerFocusHour]?.current, "tokens were never covered")
        XCTAssertNil(report.insights[.linesPerMillionTokens]?.current)
    }

    func testPeakHoursAreTheBusiestFourGradedHoursAndMayRunPastMidnight() throws {
        let night = date("2026-12-03T22:00:00Z")
        let blocks = [
            // 22:00–24:00 dense, then 00:00–02:00 dense the next day (blocks are cut at midnight).
            block(night, [(120, .dense)]),
            block(night.addingTimeInterval(2 * 3_600), [(120, .dense)]),
            // A longer light stretch at noon counts for 35%.
            block(date("2026-12-04T11:00:00Z"), [(300, .light)]),
        ]
        let history = WorkInsightHistory(
            interval: try WorkInsightHistory.interval(endingAt: today, calendar: utc),
            focusBlocks: blocks,
            timeZoneIdentifier: "UTC",
            focusCoverageStart: date("2026-10-01T00:00:00Z"),
            tokenCoverageStart: nil,
            promptCoverageStart: nil,
            tokensByHour: [:],
            toolCallsByQuarterHour: [:],
            promptsByQuarterHour: [:]
        )
        let peak = try XCTUnwrap(report(history)?.peak)
        XCTAssertEqual(peak.startHour, 22)
        XCTAssertEqual(peak.endHour, 2)
        XCTAssertTrue(peak.contains(hour: 0))
        XCTAssertFalse(peak.contains(hour: 2))
        XCTAssertEqual(peak.minutesByHour[23], 60)
        XCTAssertEqual(peak.minutesByHour[12], 21, accuracy: 1e-9)
    }

    func testTheNoteIsTheLargestUnusualChangeWithoutThePair() {
        let deep = WorkInsight(stat: .deepStretches, current: 16, typical: 10, earlierWindowCount: 4,
                               series: [11, 11, 9, 10, 16])
        let prompts = WorkInsight(stat: .promptsPerFocusHour, current: 13, typical: 20, earlierWindowCount: 4,
                                  series: [20, 21, 19, 20, 13])
        let tokensUp = WorkInsight(stat: .tokensPerFocusHour, current: 150, typical: 100, earlierWindowCount: 4,
                                   series: [100, 100, 100, 100, 150])
        XCTAssertEqual(
            WorkInsightCalculator.note([.deepStretches: deep, .promptsPerFocusHour: prompts, .tokensPerFocusHour: tokensUp]),
            .unusual(deep),
            "+60% beats +50% and −35%; tokens up without lines down is no pair"
        )
        let calm = WorkInsight(stat: .deepStretches, current: 12, typical: 10, earlierWindowCount: 4,
                               series: [10, 10, 10, 10, 12])
        XCTAssertNil(WorkInsightCalculator.note([.deepStretches: calm]))
        XCTAssertTrue(deep.isHighestInSeries)
        XCTAssertTrue(prompts.isLowestInSeries)
    }

    func testHistorySpansTheSelectableWeekAndItsEarlierWindows() throws {
        let interval = try WorkInsightHistory.interval(endingAt: today, calendar: utc)
        XCTAssertEqual(WorkInsightPolicy.historyDayCount, 41)
        XCTAssertEqual(interval.start, date("2026-10-27T00:00:00Z"))
        XCTAssertEqual(interval.end, date("2026-12-07T00:00:00Z"))
        let oldestSelectable = date("2026-11-30T12:00:00Z")
        let history = history(windows: (0..<5).map { _ in Window(denseMinutes: 120, tokens: 1, prompts: 1, toolCalls: 1) })
        XCTAssertNotNil(
            WorkInsightCalculator().report(history: history, endingOn: oldestSelectable, calendar: utc) { _ in nil }
        )
        XCTAssertNil(
            WorkInsightCalculator().report(history: history, endingOn: date("2026-10-30T12:00:00Z"), calendar: utc) { _ in nil },
            "a window starting before the history cannot be measured"
        )
    }

    // MARK: - Fixtures

    private struct Window {
        let denseMinutes: Int
        let tokens: Int64
        let prompts: Int64
        let toolCalls: Int64
    }

    /// One dense block per window on its third day at 10:00 UTC, tokens in that hour, prompts and tool calls in
    /// its first quarter hour. Windows run oldest to current.
    private func history(
        windows: [Window],
        focusFrom: Int = 0,
        promptsFrom: Date? = nil
    ) -> WorkInsightHistory {
        let currentStart = date("2026-11-30T00:00:00Z")
        var blocks: [WorkPatternFocusBlock] = []
        var tokens: [Date: Int64] = [:]
        var prompts: [Int64: Int64] = [:]
        var toolCalls: [Int64: Int64] = [:]
        for (index, window) in windows.enumerated() {
            let windowStart = currentStart.addingTimeInterval(-Double(windows.count - 1 - index) * 7 * 86_400)
            let start = windowStart.addingTimeInterval(2 * 86_400 + 10 * 3_600)
            blocks.append(block(start, [(window.denseMinutes, .dense)]))
            tokens[start] = window.tokens
            let bucket = Int64(start.timeIntervalSince1970)
            prompts[bucket] = window.prompts
            toolCalls[bucket] = window.toolCalls
        }
        let oldest = currentStart.addingTimeInterval(-Double(windows.count - 1) * 7 * 86_400)
        return WorkInsightHistory(
            interval: try! WorkInsightHistory.interval(endingAt: today, calendar: utc),
            focusBlocks: blocks,
            timeZoneIdentifier: "UTC",
            focusCoverageStart: oldest.addingTimeInterval(Double(focusFrom) * 7 * 86_400),
            tokenCoverageStart: date("2026-10-01T00:00:00Z"),
            promptCoverageStart: promptsFrom ?? date("2026-10-01T00:00:00Z"),
            tokensByHour: tokens,
            toolCallsByQuarterHour: toolCalls,
            promptsByQuarterHour: prompts
        )
    }

    private func report(_ history: WorkInsightHistory, lines: (DateInterval) -> Int64? = { _ in nil }) -> WorkInsightReport? {
        WorkInsightCalculator().report(history: history, endingOn: today, calendar: utc, lines: lines)
    }

    private func block(_ start: Date, _ runs: [(minutes: Int, tier: WorkDensityTier)]) -> WorkPatternFocusBlock {
        var segments: [WorkDensitySegment] = []
        var at = start
        for run in runs {
            let end = at.addingTimeInterval(TimeInterval(run.minutes * 60))
            segments.append(WorkDensitySegment(start: at, end: end, tier: run.tier))
            at = end
        }
        return WorkPatternFocusBlock(start: start, end: at, providers: [.claudeCode], densitySegments: segments)
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
}

private func date(_ value: String) -> Date {
    ISO8601DateFormatter().date(from: value)!
}
