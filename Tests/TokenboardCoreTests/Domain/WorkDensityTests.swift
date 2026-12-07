import Foundation
import XCTest
@testable import TokenboardCore

final class WorkDensityTests: XCTestCase {
    // MARK: - Policy

    func testPolicyGradesAgainstTheBaselineAtExactEdges() {
        let policy = WorkDensityPolicy.standard
        // Baseline 40: light from 4 (10%), steady from 16 (40%), dense from 32 (80%), peak from 60 (150%).
        let grades = [0, 3, 4, 15, 16, 31, 32, 59, 60].map { policy.tier(toolCalls: $0, baseline: 40) }
        XCTAssertEqual(grades, [.trickle, .trickle, .light, .light, .steady, .steady, .dense, .dense, .peak])
        XCTAssertEqual(policy.tier(toolCalls: .max, baseline: 40), .peak, "saturates instead of overflowing")
        XCTAssertEqual(policy.tier(toolCalls: 1, baseline: .max), .trickle)
        XCTAssertEqual(WorkDensityTier.allCases.map { policy.percent(for: $0) }, [10, 35, 65, 100, 100])
        XCTAssertEqual(policy.percent(for: nil), 100)
    }

    func testGradedMinutesWeighEachTierAndRoundOnceHalfUp() {
        let minutes = WorkDensityMinutes([.trickle: 65, .light: 5, .steady: 5, .dense: 20, .peak: 10], ungraded: 10)
        XCTAssertEqual(minutes.totalMinutes, 115)
        XCTAssertEqual(minutes.denseOrAbove, 30)
        // 65 × 10 + 5 × 35 + 5 × 65 + 20 × 100 + 10 × 100 + 10 × 100 = 5150 hundredths → 51.5 → 52
        XCTAssertEqual(minutes.weightedHundredths(), 5_150)
        XCTAssertEqual(minutes.gradedMinutes(), 52)
        XCTAssertEqual(WorkDensityMinutes([.trickle: 10], ungraded: 0).gradedMinutes(), 1)
    }

    // MARK: - Baseline

    func testBaselineIsThePlainMedianOfWorkingQuartersNotTheSkewedWeightedOne() {
        // A skewed working week with no trickle: the plain median is 40, while the call-weighted median would be
        // 100 and grade the ordinary quarter hour steady.
        let week = (3...9).flatMap { day in
            [25, 30, 35, 40, 45, 60, 100, 200].enumerated().map { index, calls in
                quarterHour(day: day, minute: 600 + index * 15, toolCalls: Int64(calls))
            }
        }
        let profile = profile(week + [quarterHour(day: 10, minute: 600, toolCalls: 40)])

        XCTAssertEqual(profile.baseline(forDayStartingAt: dayStart(10))?.toolCalls, 40)
        XCTAssertEqual(profile.tier(at: at(day: 10, minute: 600)), .dense, "an ordinary quarter hour is dense")
    }

    func testBaselineLeavesOutTrickleSoQuietOvernightQuartersDoNotDragItDown() {
        // Seven days, each with 20 overnight quarter hours of 1 call and 4 working ones of 40. The plain median of
        // all active quarter hours would be 1; under 20% of the call-weighted median (40) they are left out.
        let history = (3...9).flatMap { day in
            (0..<20).map { quarterHour(day: day, minute: $0 * 15, toolCalls: 1) }
                + (0..<4).map { quarterHour(day: day, minute: 600 + $0 * 15, toolCalls: 40) }
        }
        let profile = profile(history + [
            quarterHour(day: 10, minute: 0, toolCalls: 1),
            quarterHour(day: 10, minute: 600, toolCalls: 30),
            quarterHour(day: 10, minute: 615, toolCalls: 60),
        ])

        XCTAssertEqual(
            profile.baseline(forDayStartingAt: dayStart(10)),
            WorkDensityBaseline(toolCalls: 40, activeDayCount: 7, isPersonal: true)
        )
        XCTAssertEqual(profile.tier(at: at(day: 10, minute: 0)), .trickle, "1 of 40 stays trickle")
        XCTAssertEqual(profile.tier(at: at(day: 10, minute: 600)), .steady, "30 is 75% of 40")
        XCTAssertEqual(profile.tier(at: at(day: 10, minute: 615)), .peak, "60 is 150%")
    }

    func testBaselineStaysTheDefaultUntilSevenActiveDays() {
        let profile = profile((4...9).map { quarterHour(day: $0, minute: 600, toolCalls: 80) }
            + [quarterHour(day: 10, minute: 600, toolCalls: 30)])

        XCTAssertEqual(
            profile.baseline(forDayStartingAt: dayStart(10)),
            WorkDensityBaseline(toolCalls: 30, activeDayCount: 6, isPersonal: false)
        )
        XCTAssertEqual(profile.tier(at: at(day: 10, minute: 600)), .dense, "30 is 100% of the default 30")
    }

    func testBaselineUsesOnlyTheDaysBeforeTheDayWithinItsLookback() {
        let week = (3...9).map { quarterHour(day: $0, minute: 600, toolCalls: 20) }
        let profile = profile(week + [
            quarterHour(day: -26, minute: 600, toolCalls: 5_000),
            quarterHour(day: 10, minute: 600, toolCalls: 5_000),
            quarterHour(day: 10, minute: 615, toolCalls: 20),
        ])

        // Day -26 is 36 days back, outside the 28-day lookback; the day's own calls never set its baseline.
        XCTAssertEqual(profile.baseline(forDayStartingAt: dayStart(10))?.toolCalls, 20)
        XCTAssertEqual(profile.tier(at: at(day: 10, minute: 615)), .dense)
        // The next day's baseline does include day 10.
        XCTAssertEqual(profile.baseline(forDayStartingAt: dayStart(11))?.activeDayCount, 8)
        XCTAssertEqual(profile.baseline(forDayStartingAt: dayStart(11))?.toolCalls, 5_000)
    }

    func testBaselineHasAFloorSoAQuietHistoryStillSpreadsOverTheLevels() {
        let profile = profile((3...9).map { quarterHour(day: $0, minute: 600, toolCalls: 2) }
            + [quarterHour(day: 10, minute: 600, toolCalls: 2)])

        XCTAssertEqual(profile.baseline(forDayStartingAt: dayStart(10))?.toolCalls, 10)
        XCTAssertEqual(profile.tier(at: at(day: 10, minute: 600)), .light, "2 is 20% of the floor; against a median of 2 it would be dense")
    }

    func testBaselineIsPerLocalDayAndUngradedProfilesHaveNone() {
        XCTAssertNil(WorkDensityProfile.ungraded.baseline(forDayStartingAt: dayStart(10)))
        // 01:00 local on day 10 is still the previous UTC day; it belongs to day 10, so only day 11 counts it.
        let profile = profile((3...8).map { quarterHour(day: $0, minute: 600, toolCalls: 20) }
            + [quarterHour(day: 9, minute: 1_410, toolCalls: 20), quarterHour(day: 10, minute: 60, toolCalls: 20)])
        XCTAssertEqual(profile.baseline(forDayStartingAt: dayStart(10))?.activeDayCount, 7)
        XCTAssertEqual(profile.baseline(forDayStartingAt: dayStart(9))?.activeDayCount, 6)
    }

    func testLookbackStartIsTheLocalDayStartTwentyEightDaysBefore() throws {
        XCTAssertEqual(
            try WorkDensityProfile.lookbackStart(for: at(day: 30, minute: 600), calendar: amsterdamCalendar()),
            dayStart(2)
        )
    }

    // MARK: - Profile

    func testProfileIsUngradedWithoutCoverageAndBeforeIt() {
        let quarter = quarterHour("2026-08-03T08:00:00Z", toolCalls: 50)
        let never = WorkDensityProfile(
            coverageStart: nil,
            quarterHours: [quarter],
            provider: nil,
            now: date("2026-08-04T00:00:00Z"),
            calendar: amsterdamCalendar()
        )
        XCTAssertFalse(never.isGraded)
        XCTAssertNil(never.tier(at: date("2026-08-03T08:05:00Z")))

        let profile = WorkDensityProfile(
            coverageStart: date("2026-08-03T08:07:00Z"),
            quarterHours: [quarter],
            provider: nil,
            now: date("2026-08-04T00:00:00Z"),
            calendar: amsterdamCalendar()
        )
        XCTAssertTrue(profile.isGraded)
        XCTAssertNil(profile.tier(at: date("2026-08-03T07:55:00Z")), "history before counting is unknown, not trickle")
        XCTAssertEqual(profile.tier(at: date("2026-08-03T08:00:00Z")), .peak, "coverage starts at its quarter hour")
        XCTAssertEqual(profile.tier(at: date("2026-08-03T08:30:00Z")), .trickle, "a counted quarter hour without tool calls")
    }

    func testProfileSumsProvidersOrKeepsOnlyTheFilteredOne() {
        let quarters = [
            quarterHour("2026-08-03T08:00:00Z", toolCalls: 25, provider: .claudeCode),
            quarterHour("2026-08-03T08:00:00Z", toolCalls: 20, provider: .codex),
        ]
        let now = date("2026-08-04T00:00:00Z")
        let coverage = date("2026-08-01T00:00:00Z")
        let all = WorkDensityProfile(coverageStart: coverage, quarterHours: quarters, provider: nil, now: now, calendar: amsterdamCalendar())
        let codex = WorkDensityProfile(coverageStart: coverage, quarterHours: quarters, provider: .codex, now: now, calendar: amsterdamCalendar())
        // Against the default baseline of 30: 45 is peak, 20 steady.
        XCTAssertEqual(all.tier(at: date("2026-08-03T08:10:00Z")), .peak)
        XCTAssertEqual(codex.tier(at: date("2026-08-03T08:10:00Z")), .steady)
    }

    func testQuarterHourInProgressIsProjectedFromItsElapsedPart() {
        let quarters = [quarterHour("2026-08-03T08:00:00Z", toolCalls: 4)]
        let coverage = date("2026-08-01T00:00:00Z")
        func tier(now: String) -> WorkDensityTier? {
            WorkDensityProfile(coverageStart: coverage, quarterHours: quarters, provider: nil, now: date(now), calendar: amsterdamCalendar())
                .tier(at: date("2026-08-03T08:00:00Z"))
        }
        // Four calls in the first five minutes project to twelve in the quarter hour: 40% of the default 30.
        XCTAssertEqual(tier(now: "2026-08-03T08:05:00Z"), .steady)
        // A quarter hour that just began is judged on at least five minutes, not one.
        XCTAssertEqual(tier(now: "2026-08-03T08:01:00Z"), .steady)
        // Once it has ended, the count stands.
        XCTAssertEqual(tier(now: "2026-08-03T08:15:00Z"), .light)
    }

    // MARK: - Focus estimate

    func testBackgroundTrickleBridgesIntoTrickleFocusThatCountsForLess() throws {
        let calendar = amsterdamCalendar()
        let night = ["02:00", "02:15", "02:30", "02:45", "03:00"].map { slice("2026-08-03T\($0):00Z") }
        let day = ["10:00", "10:05", "10:10", "10:15", "10:20", "10:25"].map { slice("2026-08-03T\($0):00Z") }
        let quarters = ["02:00", "02:15", "02:30", "02:45", "03:00"].map {
            quarterHour("2026-08-03T\($0):00Z", toolCalls: 2)
        } + [
            quarterHour("2026-08-03T10:00:00Z", toolCalls: 50),
            quarterHour("2026-08-03T10:15:00Z", toolCalls: 15),
        ]
        let now = date("2026-08-03T20:00:00Z")
        let snapshot = try snapshot(
            activity: night + day,
            density: WorkDensityProfile(
                coverageStart: date("2026-08-01T00:00:00Z"),
                quarterHours: quarters,
                provider: nil,
                now: now,
                calendar: calendar
            ),
            now: now,
            calendar: calendar
        )

        let workDay = try XCTUnwrap(snapshot.days.first { $0.localDay.value == "2026-08-03" })
        XCTAssertEqual(workDay.focusMinuteCount, 95, "raw focus is unchanged")
        XCTAssertEqual(workDay.density, WorkDensityMinutes([.trickle: 65, .steady: 15, .peak: 15], ungraded: 0))
        XCTAssertEqual(workDay.density.totalMinutes, workDay.focusMinuteCount)
        // 65 × 10 + 15 × 65 + 15 × 100 = 3125 hundredths → 31
        XCTAssertEqual(workDay.gradedFocusMinuteCount, 31)
        XCTAssertEqual(snapshot.totalGradedFocusMinutes, 31)
        XCTAssertEqual(snapshot.density, workDay.density)
        XCTAssertEqual(workDay.densityBaseline, WorkDensityBaseline(toolCalls: 30, activeDayCount: 0, isPersonal: false))

        XCTAssertEqual(snapshot.focusBlocks.count, 2)
        XCTAssertEqual(snapshot.focusBlocks[0].densitySegments, [
            WorkDensitySegment(start: date("2026-08-03T02:00:00Z"), end: date("2026-08-03T03:05:00Z"), tier: .trickle),
        ])
        XCTAssertEqual(snapshot.focusBlocks[1].densitySegments, [
            WorkDensitySegment(start: date("2026-08-03T10:00:00Z"), end: date("2026-08-03T10:15:00Z"), tier: .peak),
            WorkDensitySegment(start: date("2026-08-03T10:15:00Z"), end: date("2026-08-03T10:30:00Z"), tier: .steady),
        ])
        XCTAssertEqual(
            snapshot.focusBlocks.map { $0.density.totalMinutes },
            snapshot.focusBlocks.map { $0.minuteCount }
        )
    }

    func testWithoutDensityFocusCountsInFullAsBefore() throws {
        let calendar = amsterdamCalendar()
        let now = date("2026-08-03T20:00:00Z")
        let snapshot = try snapshot(
            activity: [slice("2026-08-03T02:00:00Z"), slice("2026-08-03T02:15:00Z")],
            density: .ungraded,
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(snapshot.totalFocusMinutes, 20)
        XCTAssertEqual(snapshot.totalGradedFocusMinutes, 20)
        XCTAssertEqual(snapshot.density, WorkDensityMinutes(ungraded: 20))
        XCTAssertNil(snapshot.days.first { $0.focusMinuteCount > 0 }?.densityBaseline)
        XCTAssertEqual(snapshot.focusBlocks.first?.densitySegments, [])
        XCTAssertEqual(snapshot.focusBlocks.first?.density.ungraded, 20)
    }

    func testClippingABlockAtMidnightCutsItsDensitySegments() {
        let block = WorkPatternFocusBlock(
            start: date("2026-08-03T21:50:00Z"),
            end: date("2026-08-03T22:10:00Z"),
            providers: [.claudeCode],
            activitySliceStarts: [date("2026-08-03T21:50:00Z"), date("2026-08-03T22:05:00Z")],
            densitySegments: [
                WorkDensitySegment(start: date("2026-08-03T21:50:00Z"), end: date("2026-08-03T22:00:00Z"), tier: .dense),
                WorkDensitySegment(start: date("2026-08-03T22:00:00Z"), end: date("2026-08-03T22:10:00Z"), tier: .trickle),
            ]
        )
        let nextDay = DateInterval(start: date("2026-08-03T22:05:00Z"), end: date("2026-08-04T22:00:00Z"))

        let clipped = block.clipped(to: nextDay)

        XCTAssertEqual(clipped?.start, date("2026-08-03T22:05:00Z"))
        XCTAssertEqual(clipped?.activitySliceStarts, [date("2026-08-03T22:05:00Z")])
        XCTAssertEqual(clipped?.densitySegments, [
            WorkDensitySegment(start: date("2026-08-03T22:05:00Z"), end: date("2026-08-03T22:10:00Z"), tier: .trickle),
        ])
        XCTAssertNil(block.clipped(to: DateInterval(start: date("2026-08-05T00:00:00Z"), duration: 60)))
    }

    // MARK: - Helpers

    /// A profile over synthetic history, counted from 1 July and graded on 1 September.
    private func profile(_ quarterHours: [AgentActivityQuarterHour]) -> WorkDensityProfile {
        WorkDensityProfile(
            coverageStart: date("2026-06-01T00:00:00Z"),
            quarterHours: quarterHours,
            provider: nil,
            now: date("2026-09-01T00:00:00Z"),
            calendar: amsterdamCalendar()
        )
    }

    /// Local midnight in Amsterdam of 1 August plus `day` days (UTC+2 in summer).
    private func dayStart(_ day: Int) -> Date {
        date("2026-07-31T22:00:00Z").addingTimeInterval(TimeInterval(day) * 86_400)
    }

    private func at(day: Int, minute: Int) -> Date {
        dayStart(day).addingTimeInterval(TimeInterval(minute * 60))
    }

    private func quarterHour(day: Int, minute: Int, toolCalls: Int64) -> AgentActivityQuarterHour {
        AgentActivityQuarterHour(bucketStart: UsageBucket.start(of: at(day: day, minute: minute)), provider: .claudeCode, quantity: toolCalls)
    }

    private func snapshot(
        activity: [ActivitySliceRow],
        density: WorkDensityProfile,
        now: Date,
        calendar: Calendar
    ) throws -> WorkPatternSnapshot {
        try WorkPatternCalculator().make(
            currentRows: [],
            currentActivity: activity,
            previousActivity: [],
            currentInterval: DateInterval(start: date("2026-08-02T22:00:00Z"), end: date("2026-08-03T22:00:00Z")),
            previousInterval: DateInterval(start: date("2026-08-01T22:00:00Z"), end: date("2026-08-02T22:00:00Z")),
            coverageStart: date("2026-07-01T00:00:00Z"),
            now: now,
            calendar: calendar,
            density: density
        )
    }

    private func quarterHour(
        _ value: String,
        toolCalls: Int64,
        provider: Provider = .claudeCode
    ) -> AgentActivityQuarterHour {
        AgentActivityQuarterHour(bucketStart: UsageBucket.start(of: date(value)), provider: provider, quantity: toolCalls)
    }

    private func slice(_ value: String, provider: Provider = .claudeCode) -> ActivitySliceRow {
        let timestamp = date(value)
        return ActivitySliceRow(
            sliceStart: timestamp,
            localDay: LocalDay(date: timestamp, calendar: amsterdamCalendar()),
            provider: provider
        )
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func amsterdamCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        calendar.firstWeekday = 2
        return calendar
    }
}
