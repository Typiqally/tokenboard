import Foundation
import XCTest
@testable import TokenboardCore

/// Synthetic activity only: slices are laid down as instants and every day, hour and week is cut by the
/// injected calendar. Nothing here reads the host's zone or real logs.
final class WorkloadGuardTests: XCTestCase {
    // MARK: Daily measures

    func testWorkSpanLeavesOutGapsOfAnHourOrMoreButKeepsShorterOnes() throws {
        var fixture = WorkloadFixture()
        fixture.work("2026-12-01", "09:00", "11:00")
        fixture.work("2026-12-01", "12:00", "13:00") // 60 min idle: lunch, left out
        fixture.work("2026-12-01", "13:55", "15:00") // 55 min idle: kept
        let assessment = try fixture.evaluate(now: fixture.at("2026-12-01", "15:00"))

        XCTAssertEqual(assessment.today.spanMinutes, 120 + 180)
        XCTAssertEqual(assessment.today.focusMinutes, 120 + 60 + 65)
        XCTAssertEqual(assessment.days.count, WorkloadPolicy.historyDayCount)
        XCTAssertEqual(assessment.days.last?.finishMinute, 15 * 60)
    }

    func testWorkAfterMidnightIsTheEveningBeforesFinishNotAnEarlyOne() throws {
        var fixture = WorkloadFixture()
        fixture.work("2026-11-29", "20:00", "23:30")
        fixture.work("2026-11-30", "00:00", "00:45")
        fixture.work("2026-11-30", "09:00", "17:00")
        let assessment = try fixture.evaluate(now: fixture.at("2026-12-01", "08:00"))

        let sunday = try XCTUnwrap(assessment.day(containing: fixture.at("2026-11-29", "12:00")))
        let monday = try XCTUnwrap(assessment.day(containing: fixture.at("2026-11-30", "12:00")))
        XCTAssertEqual(sunday.finishMinute, 24 * 60 + 45, "00:45 counts as 24:45 on Sunday")
        XCTAssertEqual(sunday.focusMinutes, 210 + 45, "the night's tail is Sunday's workday")
        XCTAssertEqual(sunday.spanMinutes, 285, "the 30-minute pause stays in the span")
        XCTAssertEqual(monday.finishMinute, 17 * 60, "the night's tail is not Monday's finish")
        XCTAssertEqual(monday.focusMinutes, 480)
    }

    func testANightPastMidnightBeforeASundayOffKeepsTheRestDay() throws {
        var fixture = WorkloadFixture()
        for day in ["2026-11-23", "2026-11-24", "2026-11-25", "2026-11-26", "2026-11-27"] {
            fixture.work(day, "09:00", "10:00")
        }
        fixture.work("2026-11-28", "20:00", "23:55") // Saturday evening …
        fixture.work("2026-11-29", "00:00", "00:45") // … into Sunday night, then Sunday off
        fixture.settings.breakReminders = false
        let assessment = try fixture.evaluate(now: fixture.at("2026-11-29", "15:00"))

        let sunday = try XCTUnwrap(assessment.days.last)
        XCTAssertEqual(sunday.weekday, .sunday)
        XCTAssertFalse(sunday.isWorkDay, "00:00–00:45 belongs to Saturday's workday")
        XCTAssertEqual(assessment.day(containing: fixture.at("2026-11-28", "21:00"))?.focusMinutes, 285, "one block from 20:00 to 00:45")
        XCTAssertEqual(assessment.week.consecutiveWorkDays, 6)
        XCTAssertFalse(assessment.week.lacksRestDay)
        XCTAssertNil(assessment.nudge)
    }

    func testAGapOfTenMinutesIsARealBreakAndEndsTheBlock() throws {
        var fixture = WorkloadFixture()
        fixture.work("2026-12-01", "09:00", "10:00")
        fixture.work("2026-12-01", "10:05", "11:00") // 5 min idle: same block
        fixture.work("2026-12-01", "11:10", "11:40") // 10 min idle: a real break
        let now = fixture.at("2026-12-01", "11:40")
        let assessment = try fixture.evaluate(now: now)

        XCTAssertEqual(assessment.today.block?.start, fixture.at("2026-12-01", "11:10"))
        XCTAssertEqual(assessment.today.blockMinutes, 30)
        XCTAssertEqual(
            try fixture.evaluate(now: fixture.at("2026-12-01", "10:58")).today.block?.start,
            fixture.at("2026-12-01", "09:00")
        )
        XCTAssertNil(try fixture.evaluate(now: fixture.at("2026-12-01", "11:50")).today.block, "idle 10 min")
    }

    // MARK: Baselines

    func testBaselineLearnsTheTypicalBandHeavyDayUsualFinishAndRhythmFromWorkDaysOnly() throws {
        var fixture = WorkloadFixture()
        fixture.typicalDays(count: 12, endingBefore: "2026-12-01")
        fixture.work("2026-11-15", "09:00", "09:25") // 25 min: not a work day, ignored
        fixture.work("2026-12-01", "09:00", "09:30") // today: never part of its own baseline
        let baseline = try fixture.evaluate(now: fixture.at("2026-12-01", "09:30")).baseline

        XCTAssertFalse(baseline.isLearning)
        XCTAssertEqual(baseline.sampleDayCount, 12)
        // Focus 200…420 in steps of 20: p25 255, median 310, p75 365, MAD 60.
        XCTAssertEqual(baseline.typicalFocusMinutes, 255...365)
        XCTAssertEqual(baseline.medianFocusMinutes, 310)
        XCTAssertEqual(baseline.heavyFocusMinutes, 488, "310 + 2 × 1.4826 × 60")
        XCTAssertEqual(baseline.usualFinishMinute, 9 * 60 + 365)
        XCTAssertEqual(baseline.breakRhythmMinutes, 90, "a 310 min median block is clamped to 90")
        XCTAssertTrue(baseline.isBreakRhythmPersonal)
    }

    func testATwoDayAWeekWorkerFillsTheBaselineFromTheLastTwentyEightWorkDays() throws {
        var fixture = WorkloadFixture()
        var date = fixture.at("2026-11-30", "12:00")
        var placed = 0
        while placed < 30 {
            let weekday = WorkWeekday.of(date, calendar: fixture.calendar)
            if weekday == .tuesday || weekday == .thursday {
                let day = fixture.day(offset: 0, from: fixture.isoDay(date))
                fixture.work(day, "09:00", fixture.clock(9 * 60 + 200 + 10 * placed))
                placed += 1
            }
            date = fixture.calendar.date(byAdding: .day, value: -1, to: date)!
        }
        let baseline = try fixture.evaluate(now: fixture.at("2026-12-01", "08:00")).baseline
        XCTAssertEqual(baseline.sampleDayCount, 28, "15 weeks back, beyond a 35-day window")
        XCTAssertFalse(baseline.isLearning)
        // Focus 200…470 in steps of 10 over the newest 28 work days.
        XCTAssertEqual(baseline.medianFocusMinutes, 335)

        var newcomer = WorkloadFixture()
        newcomer.typicalDays(count: 4, endingBefore: "2026-12-01")
        XCTAssertEqual(try newcomer.evaluate(now: newcomer.at("2026-12-01", "08:00")).baseline.sampleDayCount, 4)
    }

    func testShortBlocksClampTheBreakRhythmToFiftyMinutes() throws {
        var fixture = WorkloadFixture()
        for offset in 1...10 {
            let day = fixture.day(offset: -offset, from: "2026-12-01")
            fixture.work(day, "09:00", "09:20")
            fixture.work(day, "10:00", "10:20")
        }
        let baseline = try fixture.evaluate(now: fixture.at("2026-12-01", "08:00")).baseline
        XCTAssertFalse(baseline.isLearning)
        XCTAssertEqual(baseline.breakRhythmMinutes, 50)
    }

    func testLearningUntilTenWorkDaysUsesOnlyResearchLimits() throws {
        var fixture = WorkloadFixture()
        fixture.typicalDays(count: 3, endingBefore: "2026-12-01")
        fixture.work("2026-12-01", "20:00", "21:40")
        let early = try fixture.evaluate(now: fixture.at("2026-12-01", "21:40"))

        XCTAssertTrue(early.baseline.isLearning)
        XCTAssertEqual(early.baseline.sampleDayCount, 3)
        XCTAssertNil(early.baseline.typicalFocusMinutes)
        XCTAssertNil(early.baseline.usualFinishMinute)
        XCTAssertEqual(early.baseline.breakRhythmMinutes, 60)
        XCTAssertEqual(early.today.lateThresholdMinute, 22 * 60)
        XCTAssertEqual(early.nudge, .breakDue(blockMinutes: 100), "not late before 22:00 while learning")

        fixture.work("2026-12-01", "21:40", "22:10")
        let late = try fixture.evaluate(now: fixture.at("2026-12-01", "22:10"))
        XCTAssertEqual(late.nudge, .lateEvening(usualFinishMinute: nil, overTypicalMinutes: nil))
    }

    func testUsualWeekIsTheMedianOfTheLastFourCompleteWeeks() throws {
        var fixture = WorkloadFixture()
        // Weeks starting Mon 2 Nov, 9 Nov, 16 Nov, 23 Nov: 10h, 20h, 30h, 40h.
        for (week, hours) in [("2026-11-02", 10), ("2026-11-09", 20), ("2026-11-16", 30), ("2026-11-23", 40)] {
            for offset in 0..<5 {
                let day = fixture.day(offset: offset, from: week)
                fixture.work(day, "09:00", fixture.clock(9 * 60 + hours * 12))
            }
        }
        fixture.work("2026-10-28", "09:00", "09:40") // an older week: only the last four complete weeks count
        let baseline = try fixture.evaluate(now: fixture.at("2026-12-01", "08:00")).baseline
        XCTAssertEqual(baseline.usualWeekMinutes, 25 * 60)
    }

    func testWeeksBeforeActivityCoverageAreUnknownNotLight() throws {
        var fixture = WorkloadFixture()
        fixture.typicalDays(count: 12, endingBefore: "2026-12-01")
        fixture.coverageStart = fixture.at("2026-11-16", "00:00")
        let assessment = try fixture.evaluate(now: fixture.at("2026-12-01", "08:00"))
        // Only the weeks of 16 and 23 Nov are covered; the earlier ones are left out.
        XCTAssertEqual(assessment.baseline.usualWeekMinutes, fixture.expectedTypicalWeekLoad(weeks: ["2026-11-16", "2026-11-23"]))
        let uncovered = try XCTUnwrap(assessment.day(containing: fixture.at("2026-11-10", "12:00")))
        XCTAssertFalse(uncovered.isCovered)
    }

    // MARK: Research limits and priority

    func testAHeavyWeekOutranksLateAndBreakAndOnlyOneNudgeShows() throws {
        var fixture = WorkloadFixture()
        for day in ["2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03"] {
            fixture.work(day, "08:00", "19:00")
        }
        fixture.work("2026-12-04", "09:00", "14:00")
        let now = fixture.at("2026-12-04", "14:00")
        let assessment = try fixture.evaluate(now: now)

        XCTAssertEqual(assessment.week.loadMinutes, 49 * 60)
        XCTAssertEqual(assessment.nudge, .heavyWeek(
            loadMinutes: 49 * 60, limitMinutes: 48 * 60, consecutiveWorkDays: 5, lacksRestDay: false
        ))

        fixture.state.applyAction(for: try XCTUnwrap(fixture.evaluate(now: now).nudge), now: now, calendar: fixture.calendar)
        XCTAssertEqual(try fixture.evaluate(now: now).nudge, .breakDue(blockMinutes: 300))
        // Plan a day off holds until the local week ends: Sunday 6 Dec, 24:00.
        fixture.work("2026-12-06", "23:00", "23:55")
        XCTAssertEqual(try fixture.evaluate(now: fixture.at("2026-12-06", "23:55")).nudge?.kind, .late)
    }

    func testAPlannedDayOffComesBackWhenTheWeekReachesFiftyFiveHoursOrLosesItsRestDay() throws {
        var fixture = WorkloadFixture()
        fixture.settings.breakReminders = false
        fixture.settings.eveningWindDown = false
        fixture.settings.dailyLimitHours = 10
        for day in ["2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04"] {
            fixture.work(day, "08:00", "17:50") // 9h 50m a day
        }
        let friday = fixture.at("2026-12-04", "17:50")
        let heavy = try XCTUnwrap(fixture.evaluate(now: friday).nudge)
        XCTAssertEqual(heavy.weekConcerns, [.overLimit])
        fixture.state.applyAction(for: heavy, now: friday, calendar: fixture.calendar)
        XCTAssertNil(try fixture.evaluate(now: friday).nudge)

        // Saturday, a rest day: still muted at 51h, back once the week crosses 55h.
        fixture.work("2026-12-05", "09:00", "10:30")
        XCTAssertNil(try fixture.evaluate(now: fixture.at("2026-12-05", "10:30")).nudge)
        fixture.work("2026-12-05", "10:30", "15:00")
        let hard = try XCTUnwrap(fixture.evaluate(now: fixture.at("2026-12-05", "15:00")).nudge)
        XCTAssertEqual(hard.weekConcerns, [.overLimit, .hardWarning])

        // Dismissed again at 55h; working Sunday too loses the rest day and brings it back once more.
        fixture.state.applyAction(for: hard, now: fixture.at("2026-12-05", "15:00"), calendar: fixture.calendar)
        fixture.work("2026-12-06", "10:00", "11:00")
        let noRest = try XCTUnwrap(fixture.evaluate(now: fixture.at("2026-12-06", "11:00")).nudge)
        XCTAssertEqual(noRest.weekConcerns, [.overLimit, .hardWarning, .restDay])
    }

    func testWeeklyLimitFollowsTheUsersChoice() throws {
        var fixture = WorkloadFixture()
        for day in ["2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04"] {
            fixture.work(day, "09:00", "18:00")
        }
        let now = fixture.at("2026-12-04", "18:00")
        fixture.settings.breakReminders = false
        fixture.settings.dailyLimitHours = 10
        fixture.settings.weeklyLimitHours = 45
        XCTAssertEqual(try fixture.evaluate(now: now).nudge, .heavyWeek(
            loadMinutes: 45 * 60, limitMinutes: 45 * 60, consecutiveWorkDays: 5, lacksRestDay: false
        ))
        fixture.settings.weeklyLimitHours = 48
        XCTAssertNil(try fixture.evaluate(now: now).nudge)
    }

    func testSevenWorkDaysInARowAskForARestDay() throws {
        var fixture = WorkloadFixture()
        for offset in 0..<7 {
            fixture.work(fixture.day(offset: -offset, from: "2026-12-01"), "09:00", "10:00")
        }
        fixture.settings.breakReminders = false
        let assessment = try fixture.evaluate(now: fixture.at("2026-12-01", "10:00"))
        XCTAssertEqual(assessment.week.consecutiveWorkDays, 7)
        XCTAssertTrue(assessment.week.lacksRestDay)
        XCTAssertEqual(assessment.nudge, .restDay(consecutiveWorkDays: 7))

        // Six days, then today not started yet: the run counts up to yesterday.
        let morning = try fixture.evaluate(now: fixture.at("2026-12-01", "08:00"))
        XCTAssertEqual(morning.week.consecutiveWorkDays, 6)
    }

    func testWorkingDaysTellRestDaysFromWeekends() throws {
        var fixture = WorkloadFixture()
        fixture.work("2026-11-28", "10:00", "11:00") // Saturday
        fixture.work("2026-11-29", "10:00", "11:00") // Sunday
        fixture.settings.breakReminders = false
        let sunday = fixture.at("2026-11-29", "11:00")
        XCTAssertTrue(try fixture.evaluate(now: sunday).week.lacksRestDay, "both weekend days were worked")

        fixture.settings.workingDays = Set(WorkWeekday.allCases).subtracting([.friday])
        XCTAssertFalse(try fixture.evaluate(now: sunday).week.lacksRestDay, "Friday, the rest day, was free")
    }

    func testPastTheUsualFinishIsLateAndOutranksABreak() throws {
        var fixture = WorkloadFixture()
        fixture.typicalDays(count: 12, endingBefore: "2026-12-01") // usual finish 15:05
        fixture.work("2026-12-01", "09:00", "12:00")
        fixture.work("2026-12-01", "14:00", "16:30")
        let now = fixture.at("2026-12-01", "16:30")
        let assessment = try fixture.evaluate(now: now)

        XCTAssertEqual(assessment.today.lateThresholdMinute, 16 * 60 + 5)
        XCTAssertEqual(assessment.nudge, .lateEvening(usualFinishMinute: 15 * 60 + 5, overTypicalMinutes: nil))

        fixture.state.finishForToday(now: now)
        XCTAssertNil(try fixture.evaluate(now: now).nudge, "Done for today mutes every nudge")
        fixture.work("2026-12-02", "00:00", "01:00")
        XCTAssertNil(try fixture.evaluate(now: fixture.at("2026-12-02", "01:00")).nudge, "still the same work day")
        fixture.work("2026-12-02", "09:00", "10:30")
        XCTAssertEqual(try fixture.evaluate(now: fixture.at("2026-12-02", "10:30")).nudge?.kind, .breakDue)
    }

    func testAWorkSpanPastTheDailyLimitIsALongDay() throws {
        var fixture = WorkloadFixture()
        fixture.work("2026-12-01", "08:00", "16:10")
        fixture.settings.breakReminders = false
        let assessment = try fixture.evaluate(now: fixture.at("2026-12-01", "16:10"))
        XCTAssertEqual(assessment.nudge, .longDay(spanMinutes: 490, limitMinutes: 480))
        fixture.settings.dailyLimitHours = 9
        XCTAssertNil(try fixture.evaluate(now: fixture.at("2026-12-01", "16:10")).nudge)
    }

    func testTogglesSilenceBreakAndEveningNudges() throws {
        var fixture = WorkloadFixture()
        fixture.work("2026-12-01", "21:00", "22:30")
        let now = fixture.at("2026-12-01", "22:30")
        XCTAssertEqual(try fixture.evaluate(now: now).nudge?.kind, .late)
        fixture.settings.eveningWindDown = false
        XCTAssertEqual(try fixture.evaluate(now: now).nudge, .breakDue(blockMinutes: 90))
        fixture.settings.breakReminders = false
        XCTAssertNil(try fixture.evaluate(now: now).nudge)
    }

    // MARK: Snooze, dismissal and adaptation

    func testSnoozeHidesABreakForThirtyMinutes() throws {
        var fixture = WorkloadFixture()
        fixture.work("2026-12-01", "09:00", "11:00")
        let now = fixture.at("2026-12-01", "10:05")
        XCTAssertEqual(try fixture.evaluate(now: now).nudge?.kind, .breakDue)
        fixture.state.snooze(.breakDue, now: now, calendar: fixture.calendar)
        XCTAssertNil(try fixture.evaluate(now: fixture.at("2026-12-01", "10:34")).nudge)
        XCTAssertEqual(try fixture.evaluate(now: fixture.at("2026-12-01", "10:35")).nudge?.kind, .breakDue)
    }

    func testSnoozingOnThreeConsecutiveDaysRaisesTheThresholdTenPercentUpToTheResearchCap() throws {
        let calendar = WorkloadFixture.calendar("Europe/Amsterdam")
        var state = WorkloadNudgeState()
        let fixture = WorkloadFixture()
        for (day, time) in [("2026-11-28", "10:00"), ("2026-11-30", "10:00"), ("2026-12-01", "10:00")] {
            state.snooze(.breakDue, now: fixture.at(day, time), calendar: calendar)
        }
        XCTAssertEqual(state.breakDue.adaptationSteps, 0, "a gap day breaks the run")

        state = WorkloadNudgeState()
        for (day, time) in [("2026-11-29", "10:00"), ("2026-11-30", "23:50"), ("2026-12-01", "00:10")] {
            state.snooze(.breakDue, now: fixture.at(day, time), calendar: calendar)
        }
        XCTAssertEqual(state.breakDue.adaptationSteps, 0, "00:10 is still the workday of 30 Nov")

        // Many snoozes on one workday count once and never push the earlier days out.
        state = WorkloadNudgeState()
        for day in ["2026-11-29", "2026-11-30"] {
            for hour in 8...19 {
                state.snooze(.breakDue, now: fixture.at(day, fixture.clock(hour * 60)), calendar: calendar)
            }
        }
        XCTAssertEqual(state.breakDue.recentSnoozes.count, 2)
        state.snooze(.breakDue, now: fixture.at("2026-12-01", "10:00"), calendar: calendar)
        XCTAssertEqual(state.breakDue.adaptationSteps, 1)
        XCTAssertEqual(state.late.adaptationSteps, 0, "adaptation is per kind")
    }

    func testAdaptationWaitsForTheBaselineAndStopsAtSixtyMinutes() throws {
        var learning = WorkloadFixture()
        learning.state.breakDue.adaptationSteps = 3
        learning.work("2026-12-01", "09:00", "10:00")
        XCTAssertEqual(
            try learning.evaluate(now: learning.at("2026-12-01", "10:00")).today.breakThresholdMinutes,
            60,
            "no adaptation while learning"
        )

        var short = WorkloadFixture() // a personal rhythm of 50 minutes
        for offset in 1...10 {
            let day = short.day(offset: -offset, from: "2026-12-01")
            short.work(day, "09:00", "09:20")
            short.work(day, "10:00", "10:20")
        }
        let now = short.at("2026-12-01", "08:00")
        short.state.breakDue.adaptationSteps = 1
        XCTAssertEqual(try short.evaluate(now: now).today.breakThresholdMinutes, 55)
        short.state.breakDue.adaptationSteps = WorkloadPolicy.maximumAdaptationSteps
        XCTAssertEqual(try short.evaluate(now: now).today.breakThresholdMinutes, 60, "HSE's upper bound")

        var long = WorkloadFixture() // a personal rhythm of 90 minutes stays 90
        long.typicalDays(count: 12, endingBefore: "2026-12-01")
        long.state.breakDue.adaptationSteps = WorkloadPolicy.maximumAdaptationSteps
        XCTAssertEqual(try long.evaluate(now: now).today.breakThresholdMinutes, 90)
    }

    func testAtTheTwentyTwoHundredCapTheLateNudgeDoesNotCiteALaterUsualFinish() throws {
        var fixture = WorkloadFixture()
        fixture.typicalDays(count: 12, endingBefore: "2026-12-01", start: "15:30") // usual finish 21:35
        fixture.work("2026-12-01", "21:30", "22:05")
        let assessment = try fixture.evaluate(now: fixture.at("2026-12-01", "22:05"))
        XCTAssertEqual(assessment.today.lateThresholdMinute, 22 * 60)
        XCTAssertFalse(assessment.today.isLateThresholdPersonal)
        XCTAssertEqual(assessment.nudge, .lateEvening(usualFinishMinute: nil, overTypicalMinutes: nil))
    }

    func testLateAdaptationNeverPassesTwentyTwoHundred() throws {
        var fixture = WorkloadFixture()
        fixture.typicalDays(count: 12, endingBefore: "2026-12-01", start: "14:30") // usual finish 20:35
        let now = fixture.at("2026-12-01", "08:00")
        XCTAssertEqual(try fixture.evaluate(now: now).today.lateThresholdMinute, 21 * 60 + 35)
        fixture.state.late.adaptationSteps = 2
        XCTAssertEqual(try fixture.evaluate(now: now).today.lateThresholdMinute, 20 * 60 + 35 + 73, "60 × 1.21")
        fixture.state.late.adaptationSteps = 5
        XCTAssertEqual(try fixture.evaluate(now: now).today.lateThresholdMinute, 22 * 60)
    }

    func testNotificationsFireOncePerWorkDayAndBreaksOncePerBlock() {
        let fixture = WorkloadFixture()
        let calendar = fixture.calendar
        var state = WorkloadNudgeState()
        let evening = fixture.at("2026-12-01", "22:30")
        XCTAssertFalse(state.hasNotified(.late, blockStart: nil, now: evening, calendar: calendar))
        state.recordNotification(.late, blockStart: nil, at: evening)
        XCTAssertTrue(state.hasNotified(.late, blockStart: nil, now: fixture.at("2026-12-02", "01:00"), calendar: calendar))
        XCTAssertFalse(state.hasNotified(.late, blockStart: nil, now: fixture.at("2026-12-02", "22:30"), calendar: calendar))

        let block = fixture.at("2026-12-01", "09:00")
        state.recordNotification(.breakDue, blockStart: block, at: fixture.at("2026-12-01", "10:00"))
        XCTAssertTrue(state.hasNotified(.breakDue, blockStart: block, now: evening, calendar: calendar))
        XCTAssertFalse(state.hasNotified(.breakDue, blockStart: fixture.at("2026-12-01", "11:00"), now: evening, calendar: calendar))
    }

    func testStoredStateAndSettingsAreBoundedWhenRead() {
        let now = WorkloadFixture().at("2026-12-01", "12:00")
        var state = WorkloadNudgeState(doneForTodayAt: now.addingTimeInterval(3600))
        state.breakDue = WorkloadKindRecord(snoozedUntil: now.addingTimeInterval(86_400), adaptationSteps: 99)
        let valid = state.validated(now: now)
        XCTAssertNil(valid.doneForTodayAt)
        XCTAssertNil(valid.breakDue.snoozedUntil)
        XCTAssertEqual(valid.breakDue.adaptationSteps, WorkloadPolicy.maximumAdaptationSteps)

        let settings = WorkloadSettings(dailyLimitHours: 13, weeklyLimitHours: 99).validated()
        XCTAssertNil(settings.dailyLimitHours)
        XCTAssertEqual(settings.weeklyLimitHours, 48)
        XCTAssertEqual(settings.dailyLimitMinutes, 480)
    }

    // MARK: Calendars

    func testWeeksFollowTheCalendarsFirstWeekday() throws {
        var fixture = WorkloadFixture()
        fixture.work("2026-11-29", "09:00", "12:00") // Sunday
        fixture.work("2026-12-01", "09:00", "10:00")
        let now = fixture.at("2026-12-01", "10:00")
        XCTAssertEqual(try fixture.evaluate(now: now).week.loadMinutes, 60, "Monday-first week starts 30 Nov")
        fixture.calendar.firstWeekday = 1
        XCTAssertEqual(try fixture.evaluate(now: now).week.loadMinutes, 240, "Sunday-first week starts 29 Nov")

        let rest = WorkloadNudgeReason.restDay(consecutiveWorkDays: 7)
        fixture.state.planDayOff(now: fixture.at("2026-12-01", "10:00"), concerns: rest.weekConcerns)
        XCTAssertTrue(fixture.state.isMuted(rest, now: fixture.at("2026-12-05", "23:00"), calendar: fixture.calendar))
        XCTAssertFalse(fixture.state.isMuted(rest, now: fixture.at("2026-12-06", "09:00"), calendar: fixture.calendar))
    }

    func testDaylightSavingDaysAreTwentyThreeAndTwentyFiveHoursAndSpansUseRealTime() throws {
        var spring = WorkloadFixture()
        // 01:30–03:30 on 29 March is one real hour: the clock jumps from 02:00 to 03:00. It is the night of the
        // workday that began at 04:00 on 28 March, which is 23 hours long.
        spring.work(instant: "2026-03-29T00:30:00Z", until: "2026-03-29T01:30:00Z")
        let springDays = try spring.evaluate(now: spring.instant("2026-03-29T12:00:00Z")).days
        XCTAssertEqual(springDays.last?.focusMinutes, 0)
        let springDay = try XCTUnwrap(springDays.dropLast().last)
        XCTAssertEqual(springDay.end.timeIntervalSince(springDay.start), 23 * 3600)
        XCTAssertEqual(springDay.spanMinutes, 60)
        XCTAssertEqual(springDay.focusMinutes, 60)
        XCTAssertEqual(springDay.finishMinute, 27 * 60 + 30)

        var autumn = WorkloadFixture()
        // 01:30 CEST to 02:30 CET on 25 October is two real hours, in the 25-hour workday of 24 October.
        autumn.work(instant: "2026-10-24T23:30:00Z", until: "2026-10-25T01:30:00Z")
        let autumnDay = try XCTUnwrap(autumn.evaluate(now: autumn.instant("2026-10-25T12:00:00Z")).days.dropLast().last)
        XCTAssertEqual(autumnDay.end.timeIntervalSince(autumnDay.start), 25 * 3600)
        XCTAssertEqual(autumnDay.spanMinutes, 120)
        XCTAssertEqual(autumnDay.focusMinutes, 120)
    }

    func testAZoneChangeMidDayReCutsDaysAndDismissals() throws {
        var fixture = WorkloadFixture()
        // 05:00–06:00 on 1 Dec in Amsterdam is 23:00–24:00 on 30 Nov in New York.
        fixture.work("2026-12-01", "05:00", "06:00")
        let now = fixture.instant("2026-12-01T13:32:00Z")
        XCTAssertEqual(try fixture.evaluate(now: now).today.focusMinutes, 60)

        // History read in Amsterdam, evaluated after the Mac moved to New York: blocks are re-cut there.
        let newYork = try WorkloadGuard.evaluate(
            history: fixture.history(now: now),
            settings: fixture.settings,
            state: fixture.state,
            now: now,
            calendar: WorkloadFixture.calendar("America/New_York")
        )
        XCTAssertEqual(newYork.today.focusMinutes, 0)
        XCTAssertEqual(newYork.day(containing: fixture.instant("2026-12-01T04:30:00Z"))?.focusMinutes, 60)

        // Done for today at 10:00 in Amsterdam (09:00Z). Its work day ends at 04:00 local: 03:00Z in Amsterdam,
        // 19:00Z after a move to Tokyo. At 20:00Z only Tokyo has started a new day.
        var state = WorkloadNudgeState()
        state.finishForToday(now: fixture.instant("2026-12-01T09:00:00Z"))
        let later = fixture.instant("2026-12-01T20:00:00Z")
        let late = WorkloadNudgeReason.lateEvening(usualFinishMinute: nil, overTypicalMinutes: nil)
        XCTAssertTrue(state.isMuted(late, now: later, calendar: fixture.calendar))
        XCTAssertFalse(state.isMuted(late, now: later, calendar: WorkloadFixture.calendar("Asia/Tokyo")))
    }

    func testHalfAndQuarterHourZonesCutDaysAndLateAtTheirOwnLocalClock() throws {
        for zone in ["Asia/Kolkata", "Asia/Kathmandu", "Australia/Lord_Howe"] {
            var fixture = WorkloadFixture(zone: zone)
            fixture.work("2026-12-01", "21:40", "22:10")
            fixture.work("2026-12-01", "23:50", "23:55")
            let assessment = try fixture.evaluate(now: fixture.at("2026-12-01", "23:55"))
            XCTAssertEqual(assessment.today.focusMinutes, 35, zone)
            XCTAssertEqual(assessment.days.last?.start, fixture.at("2026-12-01", "04:00"), zone)
            XCTAssertEqual(assessment.days.last?.finishMinute, 23 * 60 + 55, zone)

            let late = try fixture.evaluate(now: fixture.at("2026-12-01", "22:10"))
            XCTAssertEqual(late.nudge?.kind, .late, zone)
            let before = try fixture.evaluate(now: fixture.at("2026-12-01", "21:55"))
            XCTAssertNil(before.nudge, zone)
        }
    }

    func testNextEvaluationIsTheBreakDueTimeWhileABlockRunsAndNothingWhenIdle() throws {
        var fixture = WorkloadFixture()
        fixture.work("2026-12-01", "09:00", "09:30")
        let running = try fixture.evaluate(now: fixture.at("2026-12-01", "09:30"))
        XCTAssertEqual(running.today.breakDueAt, fixture.at("2026-12-01", "10:00"))
        XCTAssertEqual(running.nextEvaluation, fixture.at("2026-12-01", "09:40"), "the block may end in a break first")
        XCTAssertNil(try fixture.evaluate(now: fixture.at("2026-12-01", "12:00")).nextEvaluation)
    }

    // MARK: Query

    func testWorkloadQueryReadsTheLast120LocalDaysOfSlices() async throws {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = try SQLiteLedger(
            databaseURL: directory.appending(path: "ledger.sqlite"),
            backupDirectory: directory.appending(path: "Backups")
        )
        try await ledger.migrate()
        let fixture = WorkloadFixture()
        let inside = fixture.at("2026-08-04", "09:00")
        let outside = fixture.at("2026-08-03", "23:55")
        try await ledger.backfillActivitySlices([
            ActivityObservation(timestamp: outside, provider: .codex),
            ActivityObservation(timestamp: inside, provider: .codex),
            ActivityObservation(timestamp: inside.addingTimeInterval(60), provider: .claudeCode),
            ActivityObservation(timestamp: fixture.at("2026-12-01", "09:00"), provider: .codex),
        ])

        let history = try await UsageQueryService(ledger: ledger).workloadHistory(
            now: fixture.at("2026-12-01", "12:00"),
            calendar: fixture.calendar
        )
        XCTAssertEqual(history.interval.start, fixture.at("2026-08-04", "00:00"), "120 workdays")
        XCTAssertEqual(history.sliceStarts, [inside, fixture.at("2026-12-01", "09:00")])
        XCTAssertEqual(history.focusBlocks.map(\.start), [inside, fixture.at("2026-12-01", "09:00")])
        XCTAssertEqual(history.focusBlocks.first?.providers, [.codex, .claudeCode])
        XCTAssertNotNil(history.coverageStart)
        try await ledger.shutdown()
    }
}

/// Builds synthetic slice histories in a chosen zone.
struct WorkloadFixture {
    var calendar: Calendar
    var slices: [Date] = []
    var settings = WorkloadSettings()
    var state = WorkloadNudgeState()
    var coverageStart: Date?

    init(zone: String = "Europe/Amsterdam") {
        calendar = Self.calendar(zone)
    }

    static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.locale = Locale(identifier: "en_GB")
        calendar.firstWeekday = 2
        return calendar
    }

    func at(_ day: String, _ time: String) -> Date {
        let d = day.split(separator: "-").map { Int($0)! }
        let t = time.split(separator: ":").map { Int($0)! }
        return calendar.date(from: DateComponents(
            timeZone: calendar.timeZone, year: d[0], month: d[1], day: d[2], hour: t[0], minute: t[1]
        ))!
    }

    func instant(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    func isoDay(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    func day(offset: Int, from day: String) -> String {
        let date = calendar.date(byAdding: .day, value: offset, to: at(day, "12:00"))!
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }

    /// Activity every five minutes in `[from, to)`, local time.
    mutating func work(_ day: String, _ from: String, _ to: String) {
        work(from: at(day, from), until: at(day, to))
    }

    mutating func work(instant from: String, until to: String) {
        work(from: instant(from), until: instant(to))
    }

    mutating func work(from: Date, until: Date) {
        var slice = from
        while slice < until {
            slices.append(slice)
            slice.addTimeInterval(300)
        }
    }

    /// `count` weekdays before `day`, newest first, one block each from `start`, with focus 200, 220, … minutes.
    /// Weekends stay free so the run never asks for a rest day.
    mutating func typicalDays(count: Int, endingBefore day: String, start: String = "09:00") {
        let startMinute = Int(start.prefix(2))! * 60 + Int(start.suffix(2))!
        var offset = 0
        var index = 0
        while index < count {
            offset -= 1
            let date = self.day(offset: offset, from: day)
            guard ![.saturday, .sunday].contains(WorkWeekday.of(at(date, "12:00"), calendar: calendar)) else { continue }
            work(date, start, clock(startMinute + 200 + 20 * index))
            index += 1
        }
    }

    func expectedTypicalWeekLoad(weeks: [String]) -> Int? {
        let loads = weeks.map { week -> Double in
            let start = at(week, "00:00")
            let end = calendar.date(byAdding: .day, value: 7, to: start)!
            var daily: [Date: [Date]] = [:]
            for slice in slices where start <= slice && slice < end {
                daily[calendar.startOfDay(for: slice), default: []].append(slice)
            }
            return Double(daily.values.reduce(0) { $0 + WorkloadMeasures.spanMinutes($1.sorted()) })
        }
        return WorkloadStatistics.median(loads).map { Int($0.rounded()) }
    }

    func history(now: Date) throws -> WorkloadHistory {
        let interval = try WorkloadHistory.interval(endingAt: now, calendar: calendar)
        let rows = slices.filter { $0 < now }.map {
            ActivitySliceRow(sliceStart: $0, localDay: LocalDay(date: $0, calendar: calendar), provider: .codex)
        }
        return try WorkloadHistory(
            interval: interval,
            coverageStart: coverageStart ?? interval.start,
            activity: rows,
            calendar: calendar
        )
    }

    func evaluate(now: Date) throws -> WorkloadAssessment {
        try WorkloadGuard.evaluate(
            history: history(now: now),
            settings: settings,
            state: state,
            now: now,
            calendar: calendar
        )
    }
}
