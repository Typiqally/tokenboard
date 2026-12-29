import Foundation
import XCTest
@testable import TokenboardApp
@testable import TokenboardAppLogic
@testable import TokenboardCore

@MainActor
final class WorkdayInsightsPresentationTests: XCTestCase {
    private let now = WorkdayPopoverPresentationTests.now
    private let calendar = WorkdayPopoverPresentationTests.calendar

    func testInsightsPairTheStatsCompareThemWithTheTypicalAndLeadWithTheDeepStretchNote() throws {
        var state = try WorkdayPopoverPresentationTests.readyState()
        state.insightHistory = Self.insightHistory()
        state.gitLines = .counted(Self.gitLines())
        let presentation = WorkdayPopoverPresentation.make(state: state, dayOffset: 0, now: now, calendar: calendar)
        let insights = try XCTUnwrap(presentation.insights)

        XCTAssertEqual(insights.rangeTitle, "Last 7 days")
        XCTAssertNil(insights.learningMessage)
        XCTAssertEqual(insights.pairs.map { $0.map(\.title) }, [
            ["Tokens per hour", "Lines per M tokens"],
            ["Prompts per hour", "Tool calls per prompt"],
        ])
        let tokens = insights.pairs[0][0]
        XCTAssertEqual(tokens.valueTitle, "198M")
        XCTAssertEqual(tokens.changeTitle, "↓ 16%")
        XCTAssertEqual(tokens.detailTitle, "vs typical 237M")
        XCTAssertFalse(tokens.isUnusual)
        XCTAssertEqual(tokens.bars.count, 5)
        XCTAssertEqual(tokens.bars[3], 1, "the tallest window fills the chart")
        XCTAssertEqual(tokens.accessibilityLabel, "Tokens per hour, 198M, down 16% against your typical 237M")
        XCTAssertEqual(insights.pairs[0][1].valueTitle, "10.9")
        let perPrompt = insights.pairs[1][1]
        XCTAssertEqual(perPrompt.valueTitle, "43")
        XCTAssertEqual(perPrompt.changeTitle, "↑ 30%")
        XCTAssertTrue(perPrompt.isUnusual)
        XCTAssertNil(perPrompt.bars.first ?? nil, "prompts were not counted in the oldest window")
        XCTAssertEqual(insights.deepStretches.valueTitle, "16")
        XCTAssertEqual(insights.deepStretches.unitTitle, "× 90m+")
        XCTAssertEqual(insights.deepStretches.detailTitle, "vs typical 10.5", "a median between two windows keeps its half")
        XCTAssertEqual(insights.peak?.title, "19–23")
        XCTAssertEqual(insights.peak?.isPeak.enumerated().filter(\.element).map(\.offset), [19, 20, 21, 22])
        XCTAssertEqual(insights.note, WorkdayInsightNote(tone: .positive, text: "16 deep stretches, your most in 5 weeks."))
    }

    func testAnEarlierDayNamesItsRangeAndGitOffExplainsTheMissingLines() throws {
        var state = try WorkdayPopoverPresentationTests.readyState()
        state.insightHistory = Self.insightHistory()
        let presentation = WorkdayPopoverPresentation.make(state: state, dayOffset: 2, now: now, calendar: calendar)
        let insights = try XCTUnwrap(presentation.insights)
        let sunday = calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: now))!
        XCTAssertEqual(
            insights.rangeTitle,
            "7 days to \(WorkdayPopoverPresentation.shortDayTitle(sunday, calendar: calendar))",
            "the day title follows the user's locale, as the header does"
        )
        let lines = insights.pairs[0][1]
        XCTAssertEqual(lines.valueTitle, "—")
        XCTAssertEqual(lines.detailTitle, "Git counting off")
        XCTAssertNil(lines.changeTitle)
    }

    func testWithoutHistoryThereIsNoInsightsTab() throws {
        let presentation = WorkdayPopoverPresentation.make(
            state: try WorkdayPopoverPresentationTests.readyState(),
            dayOffset: 0,
            now: now,
            calendar: calendar
        )
        XCTAssertNil(presentation.insights)
    }

    func testANewLedgerLearnsForThreeWeeks() throws {
        var state = try WorkdayPopoverPresentationTests.readyState()
        state.insightHistory = Self.insightHistory(coveredFromWindow: 3)
        let insights = try XCTUnwrap(
            WorkdayPopoverPresentation.make(state: state, dayOffset: 0, now: now, calendar: calendar).insights
        )
        XCTAssertEqual(insights.learningMessage, "Comparisons start after three weeks (1 of 3)")
        XCTAssertEqual(insights.pairs[0][0].detailTitle, "learning, 1 of 3 weeks")
        XCTAssertNil(insights.pairs[0][0].changeTitle)
        XCTAssertNil(insights.note)
    }

    func testFormattingStaysShortAndSigned() {
        XCTAssertEqual(WorkdayInsightsPresentation.compact(198_400_000), "198M")
        XCTAssertEqual(WorkdayInsightsPresentation.compact(1_240_000_000), "1.2B")
        XCTAssertEqual(WorkdayInsightsPresentation.compact(850_000), "850k")
        XCTAssertEqual(WorkdayInsightsPresentation.compact(4_500), "4.5k")
        XCTAssertEqual(WorkdayInsightsPresentation.compact(640), "640")
        XCTAssertEqual(WorkdayInsightsPresentation.changeTitle(0.73), "↑ 73%")
        XCTAssertEqual(WorkdayInsightsPresentation.changeTitle(-0.164), "↓ 16%")
        XCTAssertEqual(WorkdayInsightsPresentation.changeTitle(0.02), "→ 2%")
        XCTAssertEqual(WorkdayInsightsPresentation.format(3.14, .linesPerMillionTokens), "3.1")
        XCTAssertEqual(WorkdayInsightsPresentation.format(22, .promptsPerFocusHour), "22")
    }

    // MARK: - Fixture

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
    static func insightHistory(coveredFromWindow: Int = 0) -> WorkInsightHistory {
        let calendar = WorkdayPopoverPresentationTests.calendar
        let todayEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: WorkdayPopoverPresentationTests.now))!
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
            interval: try! WorkInsightHistory.interval(endingAt: WorkdayPopoverPresentationTests.now, calendar: calendar),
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
    static func gitLines() -> GitLineSnapshot {
        let calendar = WorkdayPopoverPresentationTests.calendar
        let todayEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: WorkdayPopoverPresentationTests.now))!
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
            readAt: WorkdayPopoverPresentationTests.now,
            since: AppModel.gitLinesWindowStart(now: WorkdayPopoverPresentationTests.now, calendar: calendar),
            repositories: ["/repo": commits]
        )
    }

    private static func windowStart(_ index: Int, todayEnd: Date) -> Date {
        let calendar = WorkdayPopoverPresentationTests.calendar
        return calendar.date(byAdding: .day, value: -7 * (series.count - index), to: todayEnd)!
    }
}
