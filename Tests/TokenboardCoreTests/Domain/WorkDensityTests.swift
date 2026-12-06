import Foundation
import XCTest
@testable import TokenboardCore

final class WorkDensityTests: XCTestCase {
    // MARK: - Policy

    func testPolicyGradesQuarterHoursAtItsThresholds() {
        let policy = WorkDensityPolicy.standard
        XCTAssertEqual(policy.tier(toolCalls: 0), .light)
        XCTAssertEqual(policy.tier(toolCalls: 9), .light)
        XCTAssertEqual(policy.tier(toolCalls: 10), .steady)
        XCTAssertEqual(policy.tier(toolCalls: 39), .steady)
        XCTAssertEqual(policy.tier(toolCalls: 40), .dense)
        XCTAssertEqual(policy.percent(for: .light), 25)
        XCTAssertEqual(policy.percent(for: .steady), 60)
        XCTAssertEqual(policy.percent(for: .dense), 100)
        XCTAssertEqual(policy.percent(for: nil), 100)
    }

    func testGradedMinutesWeighEachTierAndRoundOnceHalfUp() {
        let minutes = WorkDensityMinutes(light: 65, steady: 5, dense: 30, ungraded: 10)
        XCTAssertEqual(minutes.totalMinutes, 110)
        // 65 × 25 + 5 × 60 + 30 × 100 + 10 × 100 = 5925 hundredths → 59.25 → 59
        XCTAssertEqual(minutes.weightedHundredths(), 5_925)
        XCTAssertEqual(minutes.gradedMinutes(), 59)
        XCTAssertEqual(WorkDensityMinutes(light: 10, steady: 0, dense: 0, ungraded: 0).gradedMinutes(), 3)
    }

    // MARK: - Profile

    func testProfileIsUngradedWithoutCoverageAndBeforeIt() {
        let quarter = quarterHour("2026-08-03T08:00:00Z", toolCalls: 50)
        let never = WorkDensityProfile(coverageStart: nil, quarterHours: [quarter], provider: nil, now: date("2026-08-04T00:00:00Z"))
        XCTAssertFalse(never.isGraded)
        XCTAssertNil(never.tier(at: date("2026-08-03T08:05:00Z")))

        let profile = WorkDensityProfile(
            coverageStart: date("2026-08-03T08:07:00Z"),
            quarterHours: [quarter],
            provider: nil,
            now: date("2026-08-04T00:00:00Z")
        )
        XCTAssertTrue(profile.isGraded)
        XCTAssertNil(profile.tier(at: date("2026-08-03T07:55:00Z")), "history before counting is unknown, not light")
        XCTAssertEqual(profile.tier(at: date("2026-08-03T08:00:00Z")), .dense, "coverage starts at its quarter hour")
        XCTAssertEqual(profile.tier(at: date("2026-08-03T08:30:00Z")), .light, "a counted quarter hour without tool calls")
    }

    func testProfileSumsProvidersOrKeepsOnlyTheFilteredOne() {
        let quarters = [
            quarterHour("2026-08-03T08:00:00Z", toolCalls: 25, provider: .claudeCode),
            quarterHour("2026-08-03T08:00:00Z", toolCalls: 20, provider: .codex),
        ]
        let now = date("2026-08-04T00:00:00Z")
        let coverage = date("2026-08-01T00:00:00Z")
        let all = WorkDensityProfile(coverageStart: coverage, quarterHours: quarters, provider: nil, now: now)
        let codex = WorkDensityProfile(coverageStart: coverage, quarterHours: quarters, provider: .codex, now: now)
        XCTAssertEqual(all.tier(at: date("2026-08-03T08:10:00Z")), .dense)
        XCTAssertEqual(codex.tier(at: date("2026-08-03T08:10:00Z")), .steady)
    }

    func testQuarterHourInProgressIsProjectedFromItsElapsedPart() {
        let quarters = [quarterHour("2026-08-03T08:00:00Z", toolCalls: 4)]
        let coverage = date("2026-08-01T00:00:00Z")
        func tier(now: String) -> WorkDensityTier? {
            WorkDensityProfile(coverageStart: coverage, quarterHours: quarters, provider: nil, now: date(now))
                .tier(at: date("2026-08-03T08:00:00Z"))
        }
        // Four calls in the first five minutes project to twelve in the quarter hour.
        XCTAssertEqual(tier(now: "2026-08-03T08:05:00Z"), .steady)
        // A quarter hour that just began is judged on at least five minutes, not one.
        XCTAssertEqual(tier(now: "2026-08-03T08:01:00Z"), .steady)
        // Once it has ended, the count stands.
        XCTAssertEqual(tier(now: "2026-08-03T08:15:00Z"), .light)
    }

    // MARK: - Focus estimate

    func testBackgroundTrickleBridgesIntoLightFocusThatCountsForLess() throws {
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
                now: now
            ),
            now: now,
            calendar: calendar
        )

        let workDay = try XCTUnwrap(snapshot.days.first { $0.localDay.value == "2026-08-03" })
        XCTAssertEqual(workDay.focusMinuteCount, 95, "raw focus is unchanged")
        XCTAssertEqual(workDay.density, WorkDensityMinutes(light: 65, steady: 15, dense: 15, ungraded: 0))
        XCTAssertEqual(workDay.density.totalMinutes, workDay.focusMinuteCount)
        // 65 × 25 + 15 × 60 + 15 × 100 = 4025 hundredths → 40
        XCTAssertEqual(workDay.gradedFocusMinuteCount, 40)
        XCTAssertEqual(snapshot.totalGradedFocusMinutes, 40)
        XCTAssertEqual(snapshot.density, workDay.density)

        XCTAssertEqual(snapshot.focusBlocks.count, 2)
        XCTAssertEqual(snapshot.focusBlocks[0].densitySegments, [
            WorkDensitySegment(start: date("2026-08-03T02:00:00Z"), end: date("2026-08-03T03:05:00Z"), tier: .light),
        ])
        XCTAssertEqual(snapshot.focusBlocks[1].densitySegments, [
            WorkDensitySegment(start: date("2026-08-03T10:00:00Z"), end: date("2026-08-03T10:15:00Z"), tier: .dense),
            WorkDensitySegment(start: date("2026-08-03T10:15:00Z"), end: date("2026-08-03T10:30:00Z"), tier: .steady),
        ])
        XCTAssertEqual(snapshot.focusBlocks.map(\.density.totalMinutes), snapshot.focusBlocks.map(\.minuteCount))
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
        XCTAssertEqual(snapshot.density, WorkDensityMinutes(light: 0, steady: 0, dense: 0, ungraded: 20))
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
                WorkDensitySegment(start: date("2026-08-03T22:00:00Z"), end: date("2026-08-03T22:10:00Z"), tier: .light),
            ]
        )
        let nextDay = DateInterval(start: date("2026-08-03T22:05:00Z"), end: date("2026-08-04T22:00:00Z"))

        let clipped = block.clipped(to: nextDay)

        XCTAssertEqual(clipped?.start, date("2026-08-03T22:05:00Z"))
        XCTAssertEqual(clipped?.activitySliceStarts, [date("2026-08-03T22:05:00Z")])
        XCTAssertEqual(clipped?.densitySegments, [
            WorkDensitySegment(start: date("2026-08-03T22:05:00Z"), end: date("2026-08-03T22:10:00Z"), tier: .light),
        ])
        XCTAssertNil(block.clipped(to: DateInterval(start: date("2026-08-05T00:00:00Z"), duration: 60)))
    }

    // MARK: - Helpers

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
