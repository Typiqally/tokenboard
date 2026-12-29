import Foundation
import XCTest
@testable import TokenboardAppLogic
@testable import TokenboardAppLogicTestSupport
import TokenboardCore

@MainActor
final class WorkdayInsightsPresentationTests: XCTestCase {
    private let now = WorkdayFixtures.now
    private let calendar = WorkdayFixtures.calendar

    func testInsightsPairTheStatsCompareThemWithTheTypicalAndLeadWithTheDeepStretchNote() throws {
        var state = try WorkdayFixtures.readyState()
        state.insightHistory = WorkdayFixtures.insightHistory()
        state.gitLines = .counted(WorkdayFixtures.gitLines())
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
        var state = try WorkdayFixtures.readyState()
        state.insightHistory = WorkdayFixtures.insightHistory()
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
            state: try WorkdayFixtures.readyState(),
            dayOffset: 0,
            now: now,
            calendar: calendar
        )
        XCTAssertNil(presentation.insights)
    }

    func testANewLedgerLearnsForThreeWeeks() throws {
        var state = try WorkdayFixtures.readyState()
        state.insightHistory = WorkdayFixtures.insightHistory(coveredFromWindow: 3)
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

}
