import AppKit
import Foundation
import XCTest
@testable import TokenboardApp
import TokenboardCore

@MainActor
final class WorkdayPopoverPresentationTests: XCTestCase {
    // Tuesday 1 December 2026, 14:32 in Amsterdam.
    static let now = date("2026-12-01T13:32:00Z")
    private let now = WorkdayPopoverPresentationTests.now

    func testTodayLeadsWithFocusTokensAndAPIValueFromTheSevenDaySnapshot() throws {
        let presentation = WorkdayPopoverPresentation.make(
            state: try Self.readyState(),
            dayOffset: 0,
            now: now,
            calendar: Self.calendar
        )

        XCTAssertEqual(presentation.dayTitle, "Today")
        XCTAssertFalse(presentation.canSelectNextDay)
        XCTAssertTrue(presentation.canSelectPreviousDay)
        let day = try XCTUnwrap(readyDay(presentation))
        XCTAssertEqual(day.focusTitle, "2h 40m")
        XCTAssertEqual(day.tokenTitle, "412,640,118 tokens")
        XCTAssertEqual(day.apiValueTitle, "≈ $98.40")
        XCTAssertNil(day.pricingWarning)
        XCTAssertEqual(day.taskTitle, "46")
        XCTAssertEqual(day.toolCallTitle, "1,284 tool calls")
        XCTAssertEqual(day.linesAddedTitle, "+3.21K")
        XCTAssertEqual(day.linesRemovedTitle, "−1.09K")
        XCTAssertEqual(day.blockCountTitle, "2", "core splits a block at local midnight, so the 00:00–00:20 tail counts today")
        XCTAssertEqual(day.longestBlockTitle, "longest 2h 20m")
        XCTAssertNil(day.projects, "per-project detail is not collected yet, so the section stays hidden")
        XCTAssertNil(day.emptyMessage)
    }

    func testTimelineClipsABlockThatCrossesMidnightToEachDayAndStartsAtMidnightWhenNeeded() throws {
        let state = try Self.readyState()
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        // 00:00–00:20 from last night's block plus the 08:40–11:00 morning block.
        XCTAssertEqual(today.timeline.startHour, 0)
        XCTAssertEqual(today.timeline.marks.map(\.label), ["00", "06", "12", "18", "24"])
        XCTAssertEqual(today.timeline.blocks.count, 2)
        XCTAssertEqual(today.timeline.blocks[0].startFraction, 0, accuracy: 0.0001)
        XCTAssertEqual(today.timeline.blocks[0].endFraction, 20.0 / 1440, accuracy: 0.0001)
        XCTAssertEqual(today.timeline.blocks[1].startFraction, (8 * 60 + 40) / 1440.0, accuracy: 0.0001)
        XCTAssertEqual(today.timeline.blocks[1].title, "08:40–11:00 · 2h 20m")
        XCTAssertEqual(try XCTUnwrap(today.timeline.nowFraction), (14 * 60 + 32) / 1440.0, accuracy: 0.0001)

        let yesterday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: Self.calendar
        )))
        // Yesterday's 23:40 start ends at its own midnight, and the default 06–24 span applies.
        XCTAssertEqual(yesterday.timeline.startHour, 6)
        XCTAssertEqual(yesterday.timeline.marks.first?.label, "06")
        XCTAssertEqual(yesterday.timeline.blocks.count, 1)
        XCTAssertEqual(yesterday.timeline.blocks[0].startFraction, (23 * 60 + 40 - 360) / 1080.0, accuracy: 0.0001)
        XCTAssertEqual(yesterday.timeline.blocks[0].endFraction, 1, accuracy: 0.0001)
        XCTAssertNil(yesterday.timeline.nowFraction)
    }

    func testDaySelectionWalksBackSixDaysAndClampsOutOfRangeOffsets() throws {
        let state = try Self.readyState()
        let yesterday = WorkdayPopoverPresentation.make(state: state, dayOffset: 1, now: now, calendar: Self.calendar)
        XCTAssertEqual(yesterday.dayTitle, "Yesterday")
        XCTAssertTrue(yesterday.canSelectNextDay)

        let oldest = WorkdayPopoverPresentation.make(state: state, dayOffset: 9, now: now, calendar: Self.calendar)
        XCTAssertEqual(oldest.dayOffset, 6)
        XCTAssertFalse(oldest.canSelectPreviousDay)
        let day = try XCTUnwrap(readyDay(oldest))
        XCTAssertEqual(day.focusTitle, "0m")
        XCTAssertEqual(day.emptyMessage, "No AI work recorded on this day.")
        XCTAssertEqual(day.timeline.blocks, [])
    }

    func testWeekStripRunsOldestToTodayAndMarksTheSelectedDay() throws {
        let presentation = WorkdayPopoverPresentation.make(
            state: try Self.readyState(),
            dayOffset: 2,
            now: now,
            calendar: Self.calendar
        )

        XCTAssertEqual(presentation.week.map(\.dayOffset), [6, 5, 4, 3, 2, 1, 0])
        XCTAssertEqual(presentation.week.map(\.letter), ["W", "T", "F", "S", "S", "M", "T"])
        XCTAssertEqual(presentation.week.filter(\.isSelected).map(\.dayOffset), [2])
        XCTAssertEqual(presentation.week.map(\.focusMinutes), [0, 0, 0, 0, 75, 20, 160])
        XCTAssertEqual(presentation.week.last?.heightFraction, 1)
        XCTAssertEqual(presentation.week.last?.accessibilityTitle, "Today, 2 hours 40 minutes estimated focus")
    }

    func testImportingAndFailedStatesStayHonest() throws {
        var importing = AppPublishedState.initial()
        importing.lifecycle = .ready
        importing.isImporting = true
        let loading = WorkdayPopoverPresentation.make(state: importing, dayOffset: 0, now: now, calendar: Self.calendar)
        XCTAssertEqual(loading.content, .loading(
            title: "Importing usage…",
            detail: "Your day appears as soon as local records are parsed."
        ))
        XCTAssertEqual(loading.week, [])
        XCTAssertEqual(StatusItemPresentation.make(state: importing, now: now).symbol, .system("hourglass"))

        var broken = try Self.readyState()
        broken.health = broken.health.replacing(database: .recoveryRequired(message: "Ledger is damaged."))
        let failed = WorkdayPopoverPresentation.make(state: broken, dayOffset: 0, now: now, calendar: Self.calendar)
        XCTAssertEqual(failed.content, .failed(message: "Ledger is damaged.", offersRecovery: true))
        XCTAssertEqual(StatusItemPresentation.make(state: broken, now: now).title, "Unavailable")
    }

    func testUnpricedTokensRaiseAWarningAndScopedTokensSayWhichScope() throws {
        var state = try Self.readyState(todayUnpricedTokens: 2_000_000)
        state.selectedTokenScope = .output
        let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        XCTAssertEqual(day.tokenTitle, "412,640,118 output tokens")
        XCTAssertEqual(day.pricingWarning?.hasPrefix("This estimate excludes 2M unpriced tokens."), true)
    }

    func testMenuBarShowsTodaysFocusTokensOrAPIValueWithTheDial() throws {
        var state = try Self.readyState()
        state.menuBarValue = .focusTime
        XCTAssertEqual(StatusItemPresentation.make(state: state, now: now), StatusItemPresentation(
            title: "2h 40m",
            symbol: .dial,
            accessibilityLabel: "Tokenboard, 2 hours 40 minutes estimated focus today"
        ))
        state.menuBarValue = .tokens
        XCTAssertEqual(StatusItemPresentation.make(state: state, now: now).title, "413M")
        state.menuBarValue = .apiValue
        state.presentation = MenuPresentation(summary: Self.summary, displayMetric: .apiValue)
        XCTAssertEqual(StatusItemPresentation.make(state: state, now: now).title, "$98.40")
    }

    func testMenuBarGlyphIsAnEighteenPointTemplate() {
        let image = TokenboardMark.menuBarImage()
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
        XCTAssertNotNil(TokenboardMark.pngData(pixels: 128))
    }

    // MARK: - Fixtures

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()

    private static let summary = UsageSummary(
        period: .today,
        tokenTotal: 412_640_118,
        knownAPIEquivalentUSD: Decimal(string: "98.40")!,
        unpricedTokens: 0
    )

    private func readyDay(_ presentation: WorkdayPopoverPresentation) -> WorkdayDayPresentation? {
        guard case let .ready(day) = presentation.content else { return nil }
        return day
    }

    static func readyState(todayUnpricedTokens: Int64 = 0) throws -> AppPublishedState {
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
            coverageStart: previous.start,
            now: now,
            calendar: calendar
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
                    models: [],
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
                calendar: calendar
            )
        )

        var state = AppPublishedState.initial()
        state.lifecycle = .ready
        state.presentation = MenuPresentation(summary: Self.summary, displayMetric: .tokens)
        state.historyState = .loaded([.today: today, .sevenDays: week])
        state.lastUpdated = now
        return state
    }

    static func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}
