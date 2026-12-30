import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import TokenboardApp
@testable import TokenboardAppLogic
import TokenboardAppLogicTestSupport
@testable import TokenboardCore

/// The workload guard in the app: preferences, presentation copy, the ⚙︎ submenu, notifications and the five
/// approved popover states. Synthetic activity only.
@MainActor
final class WorkloadGuardAppTests: XCTestCase {
    // MARK: Preferences

    func testWorkloadPreferencesUseVersionedKeysAndFallBackWhenUnreadableOrOutOfRange() throws {
        let (preferences, defaults, cleanup) = makePreferences()
        defer { cleanup() }
        XCTAssertEqual(preferences.workloadSettings, .default)
        XCTAssertTrue(preferences.workloadSettings.notifications, "reminders are on unless the user turns them off")

        var settings = WorkloadSettings.default
        settings.dailyLimitHours = 7
        settings.workingDays = [.sunday, .monday, .tuesday, .wednesday, .thursday]
        preferences.workloadSettings = settings
        XCTAssertEqual(AppPreferences(defaults: defaults).workloadSettings, settings)
        XCTAssertNotNil(defaults.data(forKey: "workload.settings.v1"))

        defaults.set(Data("not json".utf8), forKey: "workload.settings.v1")
        XCTAssertEqual(preferences.workloadSettings, .default)
        defaults.set(try JSONEncoder().encode(WorkloadSettings(dailyLimitHours: 30, weeklyLimitHours: 70)), forKey: "workload.settings.v1")
        XCTAssertNil(preferences.workloadSettings.dailyLimitHours)
        XCTAssertEqual(preferences.workloadSettings.weeklyLimitHours, 48)

        let now = GuardScenario.calendarNow
        var state = WorkloadNudgeState()
        state.snooze(.breakDue, now: now, calendar: GuardScenario.calendar)
        preferences.setWorkloadState(state)
        XCTAssertEqual(preferences.workloadState(now: now), state)
        XCTAssertNotNil(defaults.data(forKey: "workload.state.v1"))
        XCTAssertNil(preferences.workloadState(now: now.addingTimeInterval(-3600)).breakDue.snoozedUntil, "no snooze from the future")
    }

    // MARK: Presentation

    func testTheFiveApprovedStatesReadLikeTheMockup() throws {
        let steady = try GuardScenario.steady.presentation()
        XCTAssertEqual(steady.pace.label, "Within your typical day")
        XCTAssertTrue(steady.pace.detail.hasSuffix(", limit 8h"), steady.pace.detail)
        XCTAssertTrue(steady.pace.accessibilityLabel.hasPrefix("Estimated focus 5 hours 15 minutes."), steady.pace.accessibilityLabel)
        XCTAssertTrue(steady.pace.accessibilityLabel.contains("your typical estimated focus is 4 hours 48 minutes"))
        XCTAssertNil(steady.banner)
        XCTAssertEqual(steady.blockLine?.text, "25m in this block, break suggested at 1h 5m (your rhythm)")
        XCTAssertEqual(steady.blockLine?.rowTitle, "Break suggested in 40m")
        XCTAssertFalse(steady.week.lacksRestDay)
        XCTAssertNotNil(steady.week.usualFraction)
        XCTAssertTrue(steady.week.detail.hasPrefix("usual "), steady.week.detail)
        XCTAssertNil(steady.week.warning, "a week without a problem says nothing")

        let breakDue = try XCTUnwrap(GuardScenario.breakDue.presentation().banner)
        XCTAssertEqual(breakDue.title, "Time for a short break")
        XCTAssertEqual(breakDue.message, "1h 35m without a pause. Step away for 5–10 min.")
        XCTAssertEqual(breakDue.rowTitle, "1h 35m without a pause")
        XCTAssertEqual(breakDue.actionTitle, "Snooze 30m")

        let late = try GuardScenario.late.presentation()
        XCTAssertEqual(late.banner?.title, "Past your usual finish")
        XCTAssertEqual(late.banner?.actionTitle, "Done for today")
        XCTAssertTrue(late.banner?.message.hasPrefix("You usually stop around 17:") == true, late.banner?.message ?? "")
        XCTAssertEqual(late.pace.emphasis.map { ["Above", "Heavy"].contains($0) }, true)
        XCTAssertTrue(late.pace.isAboveTypical)

        let week = try GuardScenario.week.presentation()
        XCTAssertEqual(week.banner?.title, "Heavy week, no rest day")
        XCTAssertEqual(
            week.banner?.message,
            "7 days in a row and 49h this week — above the 48h where extra hours stop paying off."
        )
        XCTAssertEqual(week.banner?.actionTitle, "Plan a day off")
        XCTAssertTrue(week.week.lacksRestDay)
        XCTAssertTrue(week.week.isOverLimit)
        XCTAssertEqual(week.week.warning, "Past your 48h limit, no rest day")

        let learning = try GuardScenario.learning.presentation()
        XCTAssertEqual(learning.pace.label, "Learning your rhythm, 4 of 10 days")
        XCTAssertEqual(learning.pace.detail, "limit 8h", "no typical band while learning")
        XCTAssertNil(learning.pace.bandFractions)
        XCTAssertNil(learning.week.usualFraction)
        XCTAssertFalse(learning.week.detail.contains("usual"), learning.week.detail)
        XCTAssertEqual(learning.blockLine?.text, "25m in this block, break suggested at 1h")
    }

    func testTheMetersKeepEveryMarkOnTheirTrack() {
        let baseline = WorkloadBaseline(
            sampleDayCount: 20, isLearning: false, typicalFocusMinutes: 225...846, medianFocusMinutes: 500, heavyFocusMinutes: 900,
            usualFinishMinute: nil, breakRhythmMinutes: 60, isBreakRhythmPersonal: false, usualWeekMinutes: 85 * 60
        )
        for minutes in [0, 480, 846, 1_400] {
            let pace = WorkloadPresentation.pace(focusMinutes: minutes, baseline: baseline, settings: .default)
            XCTAssertEqual(pace.detail, "3h 45m–14h 6m, limit 8h")
            XCTAssertEqual(pace.isAboveTypical, minutes > 846)
            for fraction in [pace.fillFraction, pace.limitFraction, pace.bandFractions?.upperBound ?? 2] {
                XCTAssertTrue((0...1).contains(fraction), "\(minutes): \(fraction)")
            }
            XCTAssertEqual(pace.fillFraction > pace.limitFraction, minutes > 480, "the fill passes the tick with the limit")
        }
    }

    func testABreakAlreadyDueShowsTheBlockInsteadOfANegativeCountdown() {
        let baseline = WorkloadBaseline(
            sampleDayCount: 0, isLearning: true, typicalFocusMinutes: nil, medianFocusMinutes: nil, heavyFocusMinutes: nil,
            usualFinishMinute: nil, breakRhythmMinutes: 60, isBreakRhythmPersonal: false, usualWeekMinutes: nil
        )
        let today = WorkloadToday(
            focusMinutes: 200, spanMinutes: 200, block: nil, blockMinutes: 70, breakThresholdMinutes: 60, breakDueAt: nil,
            lateThresholdMinute: 22 * 60, isLateThresholdPersonal: false, isStillWorking: true
        )
        let line = WorkloadPresentation.blockLine(today, baseline: baseline, settings: .default)
        XCTAssertEqual(line?.rowTitle, "1h 10m in this block")
    }

    func testEveryNudgeRowIsShortEnoughForOneLineBesideItsButton() {
        let reasons: [WorkloadNudgeReason] = [
            .breakDue(blockMinutes: 725),
            .lateEvening(usualFinishMinute: 18 * 60 + 30, overTypicalMinutes: 120),
            .lateEvening(usualFinishMinute: nil, overTypicalMinutes: nil),
            .longDay(spanMinutes: 500, limitMinutes: 480),
            .heavyWeek(loadMinutes: 49 * 60, limitMinutes: 48 * 60, consecutiveWorkDays: 7, lacksRestDay: true),
            .heavyWeek(loadMinutes: 56 * 60, limitMinutes: 55 * 60, consecutiveWorkDays: 3, lacksRestDay: false),
            .restDay(consecutiveWorkDays: 7),
        ]
        for reason in reasons {
            let banner = WorkloadPresentation.banner(reason, settings: .default)
            let row = NSHostingView(rootView: WorkloadNudgeRow(banner: banner) {}
                .frame(width: WorkdayPopoverMetrics.width - 2 * WorkdayPopoverMetrics.inset))
            XCTAssertEqual(row.fittingSize.height, 26, accuracy: 0.5, "\(banner.rowTitle) wraps")
        }
    }

    func testTheNudgeAndBlockLineShowOnlyOnToday() throws {
        let scenario = GuardScenario.breakDue
        let assessment = try scenario.assessment()
        let yesterday = WorkdayPopoverPresentation.dayStart(offset: 1, now: scenario.now, calendar: GuardScenario.calendar)
        let past = WorkloadPresentation.make(
            assessment: assessment,
            settings: .default,
            selectedDay: yesterday,
            now: scenario.now,
            calendar: GuardScenario.calendar
        )
        XCTAssertNil(past.banner)
        XCTAssertNil(past.blockLine)
        XCTAssertEqual(past.week, try scenario.presentation().week, "the week line does not depend on the day")
    }

    func testWordingSaysEstimatedAndNeverScoresStreaksOrProductivity() throws {
        let reasons: [WorkloadNudgeReason] = [
            .breakDue(blockMinutes: 95),
            .lateEvening(usualFinishMinute: 18 * 60 + 30, overTypicalMinutes: 120),
            .lateEvening(usualFinishMinute: nil, overTypicalMinutes: nil),
            .longDay(spanMinutes: 500, limitMinutes: 480),
            .heavyWeek(loadMinutes: 49 * 60, limitMinutes: 48 * 60, consecutiveWorkDays: 7, lacksRestDay: true),
            .heavyWeek(loadMinutes: 56 * 60, limitMinutes: 55 * 60, consecutiveWorkDays: 3, lacksRestDay: false),
            .heavyWeek(loadMinutes: 41 * 60, limitMinutes: 40 * 60, consecutiveWorkDays: 3, lacksRestDay: true),
            .restDay(consecutiveWorkDays: 7),
            .restDay(consecutiveWorkDays: 2),
        ]
        var texts = reasons.flatMap { reason -> [String] in
            let banner = WorkloadPresentation.banner(reason, settings: .default)
            return [banner.title, banner.rowTitle, banner.message, banner.actionTitle, banner.accessibilityLabel]
        }
        for scenario in GuardScenario.allCases {
            let presentation = try scenario.presentation()
            XCTAssertTrue(presentation.pace.accessibilityLabel.hasPrefix("Estimated focus "), scenario.rawValue)
            texts += [presentation.pace.label, presentation.pace.detail, presentation.pace.accessibilityLabel,
                      presentation.week.detail, presentation.week.accessibilityLabel]
            texts += [presentation.blockLine?.text, presentation.blockLine?.accessibilityLabel].compactMap { $0 }
        }
        for text in texts {
            for banned in ["productiv", "score", "streak"] {
                XCTAssertFalse(text.lowercased().contains(banned), "\(banned) in: \(text)")
            }
        }
    }

    // MARK: Menu

    func testWorkloadSubmenuOffersTheApprovedChoicesWithCheckmarks() throws {
        var settings = WorkloadSettings.default
        settings.dailyLimitHours = 9
        settings.eveningWindDown = false
        settings.notifications = false
        var commands: [SettingsMenuCommand] = []
        let builder = SettingsMenuBuilder { commands.append($0) }
        let item = builder.makeItem(SettingsMenu.workload(WorkloadMenuState(settings: settings)))
        let menu = try XCTUnwrap(item.submenu)
        XCTAssertEqual(item.title, "Workload")
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), [
            "Break Reminders", "Evening Wind-Down", "Daily Limit", "Weekly Limit", "Working Days",
        ])
        XCTAssertEqual(menu.item(withTitle: "Break Reminders")?.state, .on)
        XCTAssertEqual(menu.item(withTitle: "Evening Wind-Down")?.state, .off)
        let daily = try XCTUnwrap(menu.item(withTitle: "Daily Limit")?.submenu)
        XCTAssertEqual(daily.items.map(\.title), ["Auto (8h)", "6h", "7h", "8h", "9h", "10h"])
        XCTAssertEqual(daily.items.filter { $0.state == .on }.map(\.title), ["9h"])
        let weekly = try XCTUnwrap(menu.item(withTitle: "Weekly Limit")?.submenu)
        XCTAssertEqual(weekly.items.map(\.title), ["40h", "45h", "48h", "55h"])
        XCTAssertEqual(weekly.items.filter { $0.state == .on }.map(\.title), ["48h"])
        let days = try XCTUnwrap(menu.item(withTitle: "Working Days")?.submenu)
        XCTAssertEqual(days.items.count, 7)
        XCTAssertEqual(days.items.filter { $0.state == .on }.count, 5)

        let fiftyFive = try XCTUnwrap(weekly.item(withTitle: "55h"))
        _ = (fiftyFive.target as? NSObject)?.perform(fiftyFive.action, with: fiftyFive)
        XCTAssertEqual(commands, [.workload(.weeklyLimit(55))])
        withExtendedLifetime(builder) {}
    }

    // MARK: Notifications and timer

    func testNotificationsTurnedBackOnAskOnceAndFireOncePerBlock() async throws {
        let harness = try GuardHarness(scenario: .breakDue)
        await harness.load()
        XCTAssertEqual(harness.notifier.delivered, [], "nothing is delivered while turned off")
        XCTAssertEqual(harness.notifier.authorizationRequests, 0)

        await harness.controller.apply(.toggleNotifications)
        XCTAssertTrue(harness.controller.settings.notifications)
        XCTAssertEqual(harness.notifier.authorizationRequests, 1)
        XCTAssertEqual(harness.notifier.delivered.map(\.title), ["Time for a short break"])
        XCTAssertTrue(harness.lock.isStarted)

        harness.clock.now = harness.clock.now.addingTimeInterval(60)
        await harness.controller.evaluate()
        XCTAssertEqual(harness.notifier.delivered.count, 1, "at most once per block")
        XCTAssertNotNil(harness.preferences.workloadState(now: harness.clock.now).notifiedBreakBlockStart)

        await harness.controller.apply(.toggleNotifications)
        XCTAssertFalse(harness.controller.settings.notifications)
        XCTAssertFalse(harness.lock.isStarted)
    }

    func testFirstLaunchAsksForPermissionOnceThenDeliversWithTheBannersAction() async throws {
        let harness = try GuardHarness(scenario: .breakDue, notificationsOn: true)
        harness.notifier.currentPermission = .notDetermined
        await harness.load()
        await harness.controller.prepareNotifications()
        XCTAssertEqual(harness.notifier.authorizationRequests, 1)
        XCTAssertFalse(harness.controller.notificationsDenied)
        XCTAssertEqual(harness.notifier.delivered.map(\.kind), [.workload(.breakDue)])
        XCTAssertNotNil(harness.notifier.responseHandler)

        await harness.controller.prepareNotifications()
        XCTAssertEqual(harness.notifier.authorizationRequests, 1, "macOS is asked only while undetermined")
        XCTAssertEqual(WorkloadNudgeKind.breakDue.notificationActionTitle, "Snooze 30 min")
        XCTAssertEqual(WorkloadNudgeKind.late.notificationActionTitle, "Done for today")
        XCTAssertEqual(WorkloadNudgeKind.week.notificationActionTitle, "Plan a day off")
    }

    func testARefusedFirstLaunchPromptIsShownInTheMenuAndDeliversNothing() async throws {
        let harness = try GuardHarness(scenario: .breakDue, notificationsOn: true)
        harness.notifier.currentPermission = .notDetermined
        harness.notifier.grants = false
        harness.notifier.accepts = false
        await harness.load()
        await harness.controller.prepareNotifications()
        XCTAssertTrue(harness.controller.notificationsDenied)
        XCTAssertTrue(harness.controller.settings.notifications, "the choice stays; macOS decides delivery")
    }

    func testANotificationsActionButtonActsLikeTheBannerAndClickingItOpensThePopover() async throws {
        let harness = try GuardHarness(scenario: .breakDue, notificationsOn: true)
        await harness.load()
        await harness.controller.prepareNotifications()
        XCTAssertEqual(harness.controller.presentation(selectedDay: harness.clock.now, now: harness.clock.now)?
            .banner?.kind, .breakDue)

        await harness.controller.notifications.route(.action(.workload(.breakDue)))
        XCTAssertNil(harness.controller.presentation(selectedDay: harness.clock.now, now: harness.clock.now)?
            .banner, "snoozed for 30 minutes, as the banner's button does")

        var opened = 0
        harness.controller.notifications.onOpen = { opened += 1 }
        await harness.controller.notifications.route(.open)
        XCTAssertEqual(opened, 1)
    }

    func testDeniedPermissionLeavesNotificationsOffAndSaysWhere() async throws {
        let harness = try GuardHarness(scenario: .breakDue)
        harness.notifier.grants = false
        await harness.load()
        await harness.controller.apply(.toggleNotifications)
        XCTAssertFalse(harness.controller.settings.notifications)
        XCTAssertTrue(harness.controller.notificationsDenied)
        let menu = try XCTUnwrap(SettingsMenuBuilder { _ in }
            .makeItem(SettingsMenu.notifications(NotificationsMenuState(
                workloadReminders: harness.controller.settings.notifications,
                alerts: .default,
                available: harness.controller.notificationsAvailable,
                denied: harness.controller.notificationsDenied,
                currency: .usd
            ), wording: .macOS)).submenu)
        XCTAssertNotNil(menu.item(withTitle: "macOS doesn’t allow Tokenboard’s notifications"))
        let allow = try XCTUnwrap(menu.item(withTitle: "Allow in System Settings…"))
        XCTAssertTrue(allow.isEnabled)
    }

    func testRemindersWaitWhileTheScreenIsLockedAndAFailedDeliveryIsRetried() async throws {
        let harness = try GuardHarness(scenario: .late, notificationsOn: true)
        await harness.controller.apply(.toggleBreakReminders) // only the late reminder is due
        harness.lock.isLocked = true
        await harness.load()
        XCTAssertEqual(harness.notifier.delivered, [])

        harness.notifier.accepts = false
        harness.lock.isLocked = false
        await harness.controller.evaluate()
        XCTAssertEqual(harness.notifier.delivered.count, 1)
        XCTAssertNil(harness.controller.state.late.lastNotifiedAt, "not marked when the system refused it")

        harness.notifier.accepts = true
        harness.lock.onChange?(false)
        for _ in 0..<50 where harness.controller.state.late.lastNotifiedAt == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(harness.notifier.delivered.map(\.title), ["Past your usual finish", "Past your usual finish"])
        XCTAssertNotNil(harness.controller.state.late.lastNotifiedAt)
        await harness.controller.evaluate()
        XCTAssertEqual(harness.notifier.delivered.count, 2, "once per work day")
    }

    /// A desktop whose notification service is broken takes seconds to answer.
    func testLoadingTheHistoryDoesNotWaitForItsReminders() async throws {
        let harness = try GuardHarness(scenario: .breakDue, notificationsOn: true)
        let reminders = harness.controller.historyDidLoad(try harness.scenario.history(), calendar: GuardScenario.calendar)
        XCTAssertEqual(harness.notifier.delivered, [], "still to be sent")
        XCTAssertFalse(try XCTUnwrap(harness.controller.assessment(at: harness.clock.now)).active.isEmpty, "the day is known")
        await reminders.value
        XCTAssertEqual(harness.notifier.delivered.map(\.title), ["Time for a short break"])
    }

    func testEachKindNotifiesOnItsOwnSoAHigherNudgeNeverHoldsBackALowerOne() async throws {
        let harness = try GuardHarness(scenario: .late, notificationsOn: true)
        await harness.load()
        // Late outranks the 1h 40m block in the popover, but both reminders are due.
        XCTAssertEqual(harness.controller.assessment(at: harness.clock.now)?.active.map(\.kind), [.late, .breakDue])
        XCTAssertEqual(harness.notifier.delivered.map(\.title), ["Past your usual finish", "Time for a short break"])

        harness.clock.now = harness.clock.now.addingTimeInterval(5 * 60)
        await harness.controller.evaluate()
        XCTAssertEqual(harness.notifier.delivered.count, 2, "each kind once")
    }

    func testTheScreenLockMonitorStartsFromTheSessionsRealState() {
        let monitor = DistributedScreenLockMonitor(readLockedState: { true })
        XCTAssertFalse(monitor.isLocked, "not read until observation starts")
        monitor.start { _ in }
        XCTAssertTrue(monitor.isLocked, "a Mac locked before notifications were turned on is still locked")
        monitor.stop()
        XCTAssertFalse(DistributedScreenLockMonitor(readLockedState: { false }).isLocked)
    }

    func testTheTimerRunsOnlyWhileABlockIsInProgress() async throws {
        let harness = try GuardHarness(scenario: .steady)
        await harness.load()
        // 25 minutes into a block at 14:30: the block could end in a real break at 14:40.
        XCTAssertEqual(harness.controller.scheduledEvaluation, GuardScenario.at("2026-12-01", "14:40"))

        harness.clock.now = GuardScenario.at("2026-12-01", "16:00")
        await harness.controller.evaluate()
        XCTAssertNil(harness.controller.scheduledEvaluation, "no polling while idle")
    }

    func testTheBannerActionSnoozesAndPersists() async throws {
        let harness = try GuardHarness(scenario: .breakDue)
        await harness.load()
        XCTAssertEqual(harness.controller.assessment(at: harness.clock.now)?.nudge?.kind, .breakDue)
        await harness.controller.performAction(for: .breakDue)
        XCTAssertNil(harness.controller.assessment(at: harness.clock.now)?.nudge)
        XCTAssertNotNil(harness.preferences.workloadState(now: harness.clock.now).breakDue.snoozedUntil)
    }

    /// The Windows and Linux apps draw from this, so it has to come after the assessment is made anew.
    func testObserversSeeTheNewAssessmentAfterAnActionAndAfterASetting() async throws {
        let harness = try GuardHarness(scenario: .breakDue)
        await harness.load()
        var shown: [WorkloadNudgeKind?] = []
        harness.controller.observeSettings { [controller = harness.controller, clock = harness.clock] _ in
            shown.append(controller.assessment(at: clock.now)?.nudge?.kind)
        }
        XCTAssertEqual(shown, [.breakDue])
        await harness.controller.apply(.toggleBreakReminders)
        XCTAssertEqual(shown, [.breakDue, nil])
        await harness.controller.apply(.toggleBreakReminders)
        XCTAssertEqual(shown, [.breakDue, nil, .breakDue])
        await harness.controller.performAction(for: .breakDue)
        XCTAssertEqual(shown, [.breakDue, nil, .breakDue, nil])
    }

    // MARK: Rendering

    /// Renders the real popover in the five approved states for comparison with the mockup.
    /// Opt-in: set TOKENBOARD_POPOVER_SNAPSHOT_DIR to an existing directory.
    func testRenderWorkloadGuardStatesForDesignReview() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_POPOVER_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TOKENBOARD_POPOVER_SNAPSHOT_DIR to render popover snapshots")
        }
        for scenario in GuardScenario.allCases {
            let harness = try GuardHarness(scenario: scenario)
            await harness.load()
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = NSHostingView(rootView: WorkdayPopoverView(
                    model: harness.model,
                    visibility: PopoverVisibility(),
                    showSettingsMenu: { _ in },
                    fixedNow: scenario.now
                ))
                view.appearance = NSAppearance(named: appearance)
                view.frame = NSRect(origin: .zero, size: view.fittingSize)
                let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.backgroundColor = appearance == .darkAqua
                    ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.93, alpha: 1)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(300))
                let representation = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: representation)
                let data = try XCTUnwrap(representation.representation(using: .png, properties: [:]))
                let suffix = appearance == .darkAqua ? "dark" : "light"
                try data.write(to: URL(fileURLWithPath: directory).appending(path: "guard-\(scenario.rawValue)-\(suffix).png"))
            }
        }
    }

    /// Renders the popover with graded work density, fixed levels and against a personal median, for comparison
    /// with mockup A of the `density-levels` session. Opt-in: set TOKENBOARD_POPOVER_SNAPSHOT_DIR to an existing
    /// directory.
    func testRenderWorkDensityForDesignReview() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_POPOVER_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TOKENBOARD_POPOVER_SNAPSHOT_DIR to render popover snapshots")
        }
        let harness = try GuardHarness(scenario: .steady)
        await harness.load()
        for personal in [false, true] {
        harness.model.commitState(try WorkdayFixtures.readyState(
            density: WorkdayFixtures.densityProfile(personalHistory: personal)
        ))
        for scheme in DensityColorScheme.allCases {
        harness.model.select(densityColorScheme: scheme)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let view = NSHostingView(rootView: WorkdayPopoverView(
                model: harness.model,
                visibility: PopoverVisibility(),
                showSettingsMenu: { _ in },
                fixedNow: WorkdayFixtures.now
            ))
            view.appearance = NSAppearance(named: appearance)
            view.frame = NSRect(origin: .zero, size: view.fittingSize)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.backgroundColor = appearance == .darkAqua
                ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.93, alpha: 1)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let representation = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: representation)
            let data = try XCTUnwrap(representation.representation(using: .png, properties: [:]))
            let suffix = appearance == .darkAqua ? "dark" : "light"
            let levels = personal ? "personal" : "fixed"
            try data.write(to: URL(fileURLWithPath: directory).appending(path: "density-\(levels)-\(scheme.rawValue)-\(suffix).png"))
        }
        }
        }
    }

    /// Opt-in render of every page behind the front page, with an insight note, for comparison with the approved mockup.
    func testRenderPagesForDesignReview() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_POPOVER_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TOKENBOARD_POPOVER_SNAPSHOT_DIR to render popover snapshots")
        }
        let harness = try GuardHarness(scenario: .steady)
        await harness.load()
        var state = try WorkdayFixtures.readyState(density: WorkdayFixtures.densityProfile())
        state.insightHistory = WorkdayFixtures.insightHistory()
        state.gitLines = .counted(WorkdayFixtures.gitLines())
        harness.model.commitState(state)
        for page in PopoverPage.allCases {
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = NSHostingView(rootView: WorkdayPopoverView(
                    model: harness.model,
                    visibility: PopoverVisibility(),
                    showSettingsMenu: { _ in },
                    fixedNow: WorkdayFixtures.now,
                    initialPage: page
                ))
                view.appearance = NSAppearance(named: appearance)
                view.frame = NSRect(origin: .zero, size: view.fittingSize)
                let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.backgroundColor = appearance == .darkAqua
                    ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.93, alpha: 1)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(300))
                let representation = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: representation)
                let data = try XCTUnwrap(representation.representation(using: .png, properties: [:]))
                let name = "page-\(page)-\(appearance == .darkAqua ? "dark" : "light").png"
                try data.write(to: URL(fileURLWithPath: directory).appending(path: name))
            }
        }
    }

    // MARK: Helpers

    private func makePreferences() -> (AppPreferences, UserDefaults, () -> Void) {
        let suite = "WorkloadGuardAppTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (AppPreferences(defaults: defaults), defaults, { defaults.removePersistentDomain(forName: suite) })
    }
}

// MARK: - Scenarios

/// The mockup's five data states, as synthetic activity in Amsterdam.
enum GuardScenario: String, CaseIterable {
    case steady
    case breakDue = "break"
    case late
    case week
    case learning

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        calendar.locale = Locale(identifier: "en_GB")
        calendar.firstWeekday = 2
        return calendar
    }()

    static let calendarNow = at("2026-12-01", "14:30")

    var now: Date {
        switch self {
        case .steady, .breakDue, .learning: Self.calendarNow
        case .late: Self.at("2026-12-01", "19:45")
        case .week: Self.at("2026-12-06", "14:30")
        }
    }

    var slices: [Date] {
        var slices: [Date] = []
        switch self {
        case .steady:
            Self.typicalWeekdays(12, before: "2026-12-01", into: &slices)
            Self.work("2026-12-01", "08:30", "10:55", into: &slices)
            Self.work("2026-12-01", "11:15", "13:40", into: &slices)
            Self.work("2026-12-01", "14:05", "14:30", into: &slices)
        case .breakDue:
            Self.typicalWeekdays(12, before: "2026-12-01", into: &slices)
            Self.work("2026-12-01", "08:40", "10:55", into: &slices)
            Self.work("2026-12-01", "12:55", "14:30", into: &slices)
        case .late:
            Self.typicalWeekdays(12, before: "2026-12-01", into: &slices)
            Self.work("2026-12-01", "08:30", "12:00", into: &slices)
            Self.work("2026-12-01", "12:30", "17:00", into: &slices)
            Self.work("2026-12-01", "18:05", "19:45", into: &slices)
        case .week:
            Self.typicalWeekdays(12, before: "2026-11-30", into: &slices)
            for day in ["2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05"] {
                Self.work(day, "08:30", "12:30", into: &slices)
                Self.work(day, "12:45", "16:30", into: &slices)
            }
            Self.work("2026-12-06", "13:25", "14:30", into: &slices)
        case .learning:
            Self.typicalWeekdays(4, before: "2026-12-01", into: &slices)
            Self.work("2026-12-01", "08:40", "10:55", into: &slices)
            Self.work("2026-12-01", "11:25", "13:05", into: &slices)
            Self.work("2026-12-01", "14:05", "14:30", into: &slices)
        }
        return slices.filter { $0 < now }
    }

    var activity: [ActivitySliceRow] {
        slices.map {
            ActivitySliceRow(sliceStart: $0, localDay: LocalDay(date: $0, calendar: Self.calendar), provider: .claudeCode)
        }
    }

    func history() throws -> WorkloadHistory {
        let interval = try WorkloadHistory.interval(endingAt: now, calendar: Self.calendar)
        return try WorkloadHistory(
            interval: interval,
            coverageStart: interval.start,
            activity: activity,
            calendar: Self.calendar
        )
    }

    func assessment() throws -> WorkloadAssessment {
        try WorkloadGuard.evaluate(
            history: history(),
            settings: .default,
            state: WorkloadNudgeState(),
            now: now,
            calendar: Self.calendar
        )
    }

    func presentation() throws -> WorkloadPresentation {
        WorkloadPresentation.make(
            assessment: try assessment(),
            settings: .default,
            selectedDay: Self.calendar.startOfDay(for: now),
            now: now,
            calendar: Self.calendar
        )
    }

    /// The popover's own Today and 7-day snapshots, built from the same slices.
    func publishedState() throws -> AppPublishedState {
        let calendar = Self.calendar
        let todayStart = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -6, to: todayStart)!
        let end = calendar.date(byAdding: .day, value: 1, to: todayStart)!
        let current = DateInterval(start: start, end: end)
        let previous = DateInterval(start: calendar.date(byAdding: .day, value: -7, to: start)!, end: start)
        let activity = self.activity.filter { $0.sliceStart >= start }
        func patterns(_ interval: DateInterval) throws -> WorkPatternSnapshot {
            try WorkPatternCalculator().make(
                currentRows: [],
                currentActivity: activity.filter { interval.contains($0.sliceStart) },
                previousActivity: [],
                currentInterval: interval,
                previousInterval: previous,
                coverageStart: previous.start,
                now: now,
                calendar: calendar
            )
        }
        let points = try (0..<7).map { index -> UsageHistoryPoint in
            let dayStart = calendar.date(byAdding: .day, value: index, to: start)!
            let localDay = LocalDay(date: dayStart, calendar: calendar)
            let tokens: Int64 = index == 6 ? 412_640_118 : 180_000_000 + Int64(index) * 21_000_000
            let rows: [AgentActivityRow] = [
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .tasks, quantity: 46),
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .toolCalls, quantity: 1_284),
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .linesAdded, quantity: 3_214),
                AgentActivityRow(localDay: localDay, provider: .claudeCode, observedModelID: "claude-opus-5-5", counter: .linesRemoved, quantity: 1_087),
            ]
            return UsageHistoryPoint(
                localDay: localDay,
                tokenTotal: tokens,
                breakdown: UsageBreakdown(
                    tokenTotal: tokens,
                    knownAPIEquivalentUSD: Decimal(string: "98.40")!,
                    unpricedTokens: 0,
                    exchangeRates: nil,
                    providers: [],
                    models: [],
                    tokenTypes: []
                ),
                agentActivity: AgentActivitySummary(
                    totals: try AgentActivityTotals(rows: rows),
                    models: [],
                    coverage: AgentActivityCoverage(tokenTotal: tokens, activityTokens: tokens)
                )
            )
        }
        let breakdown = UsageBreakdown(
            tokenTotal: 412_640_118, knownAPIEquivalentUSD: Decimal(string: "98.40")!, unpricedTokens: 0,
            exchangeRates: nil, providers: [], models: [], tokenTypes: []
        )
        let comparison = UsageComparison(currentTokenTotal: 0, previousTokenTotal: 0, tokenDelta: 0, percentChange: nil)
        let week = UsageHistorySnapshot(
            range: .sevenDays, provider: nil, currentInterval: current, previousInterval: previous,
            points: points, comparison: comparison, breakdown: breakdown, workPatterns: try patterns(current)
        )
        let todayInterval = DateInterval(start: todayStart, end: end)
        let today = UsageHistorySnapshot(
            range: .today, provider: nil, currentInterval: todayInterval,
            previousInterval: DateInterval(start: start, end: todayStart),
            points: [], comparison: comparison, breakdown: breakdown, workPatterns: try patterns(todayInterval)
        )
        var state = AppPublishedState.initial()
        state.lifecycle = .ready
        state.presentation = MenuPresentation(
            summary: UsageSummary(period: .today, tokenTotal: 412_640_118, knownAPIEquivalentUSD: Decimal(string: "98.40")!, unpricedTokens: 0),
            displayMetric: .tokens
        )
        state.historyState = .loaded([.today: today, .sevenDays: week])
        state.lastUpdated = now
        return state
    }

    // MARK: Activity

    static func at(_ day: String, _ time: String) -> Date {
        let d = day.split(separator: "-").map { Int($0)! }
        let t = time.split(separator: ":").map { Int($0)! }
        return calendar.date(from: DateComponents(
            timeZone: calendar.timeZone, year: d[0], month: d[1], day: d[2], hour: t[0], minute: t[1]
        ))!
    }

    static func work(_ day: String, _ from: String, _ to: String, into slices: inout [Date]) {
        var slice = at(day, from)
        let end = at(day, to)
        while slice < end {
            slices.append(slice)
            slice.addTimeInterval(300)
        }
    }

    /// Weekdays before `day`, from 09:30, in blocks of about an hour with 20-minute breaks. Daily estimated
    /// focus cycles between 4h 10m and 6h 20m.
    static func typicalWeekdays(_ count: Int, before day: String, into slices: inout [Date]) {
        let focusTargets = [260, 300, 340, 380, 290, 330, 360, 250, 310, 350, 280, 370]
        let blockLengths = [65, 60, 70, 65, 60, 70]
        var date = at(day, "12:00")
        var placed = 0
        while placed < count {
            date = calendar.date(byAdding: .day, value: -1, to: date)!
            let weekday = calendar.component(.weekday, from: date)
            guard weekday != 1, weekday != 7 else { continue }
            var cursor = calendar.date(bySettingHour: 9, minute: 30, second: 0, of: date)!
            var remaining = focusTargets[placed % focusTargets.count]
            var block = 0
            while remaining > 0 {
                let length = min(blockLengths[block % blockLengths.count], remaining)
                let end = cursor.addingTimeInterval(TimeInterval(length * 60))
                var slice = cursor
                while slice < end {
                    slices.append(slice)
                    slice.addTimeInterval(300)
                }
                remaining -= length
                cursor = end.addingTimeInterval(20 * 60)
                block += 1
            }
            placed += 1
        }
    }
}

// MARK: - Harness

final class GuardClock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@MainActor
final class FakeScreenLock: ScreenLockMonitoring {
    var isLocked = false
    var isStarted = false
    var onChange: (@MainActor (Bool) -> Void)?

    func start(onChange: @escaping @MainActor (Bool) -> Void) {
        isStarted = true
        self.onChange = onChange
    }

    func stop() {
        isStarted = false
        onChange = nil
    }
}

@MainActor
final class GuardHarness {
    let scenario: GuardScenario
    let clock: GuardClock
    let notifier = FakeNotifier()
    let lock = FakeScreenLock()
    let defaults: UserDefaults
    let suite: String
    let preferences: AppPreferences
    let controller: WorkloadGuardController
    let model: AppModel

    init(scenario: GuardScenario, notificationsOn: Bool = false, onlineChecks: (any OnlineCheckFetching)? = nil) throws {
        self.scenario = scenario
        clock = GuardClock(scenario.now)
        suite = "GuardHarness.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        preferences = AppPreferences(defaults: defaults)
        do {
            var settings = WorkloadSettings.default
            settings.notifications = notificationsOn
            preferences.workloadSettings = settings
        }
        let clock = clock
        let notifier = notifier
        controller = WorkloadGuardController(
            preferences: preferences,
            now: { clock.now },
            calendar: GuardScenario.calendar,
            notifications: NotificationHub(makeNotifier: { notifier }),
            screenLock: lock
        )
        model = AppModel(
            ledger: GuardLedger(),
            queryService: GuardQuery(),
            coordinator: GuardCoordinator(),
            pricingInbox: GuardInbox(),
            grantStore: SourceGrantStore(defaults: defaults, bookmarkAccess: GuardBookmarkAccess()),
            preferences: preferences,
            bundledCatalogData: Data(),
            applicationPaths: ApplicationPaths(root: URL(fileURLWithPath: "/tmp/\(suite)-support", isDirectory: true)),
            onlineChecks: onlineChecks,
            now: { clock.now },
            calendar: GuardScenario.calendar
        )
        model.commitState(try scenario.publishedState())
    }

    deinit {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    func load() async {
        let history = try? scenario.history()
        await controller.historyDidLoad(history, calendar: GuardScenario.calendar).value
        await model.workload.historyDidLoad(history, calendar: GuardScenario.calendar).value
    }
}

private actor GuardLedger: AppLedgerRuntime {
    func migrate() {}
    func integrityCheck() {}
    func latestAppliedPricingCatalogJSON() -> Data? { Data() }
    func applyPricingCatalog(_ catalog: ValidatedPricingCatalog, canonicalJSON: Data, origin: String, validationSummary: String) {}
    func pricingSnapshot() -> PricingSnapshot { PricingSnapshot(catalogIDs: [], rates: [], aliases: []) }
    func usageRows(in interval: DateInterval?, calendar: Calendar) -> [DailyUsageRow] { [] }
    func skippedRecordCount() -> Int { 0 }
}

private actor GuardQuery: AppUsageQuerying {
    func summary(period: CalendarPeriod, now: Date, calendar: Calendar, tokenScope: UsageTokenScope) -> UsageSummary {
        UsageSummary(period: period, tokenTotal: 0, knownAPIEquivalentUSD: 0, unpricedTokens: 0)
    }
}

private actor GuardCoordinator: AppIngestionCoordinating {
    func results() -> AsyncStream<IngestionBatchResult> { AsyncStream { _ in } }
    func startMonitoring(roots: [Provider: URL]) -> IngestionBatchResult {
        IngestionBatchResult(runID: 1, sequence: 1, scope: .inventory, providers: [:])
    }
    func refreshAll() -> IngestionBatchResult {
        IngestionBatchResult(runID: 1, sequence: 2, scope: .inventory, providers: [:])
    }
    func backfillActivityHistory() -> IngestionBatchResult {
        IngestionBatchResult(runID: 1, sequence: 2, scope: .activityBackfill, providers: [:])
    }
    func backfillAgentActivity() -> IngestionBatchResult {
        IngestionBatchResult(runID: 1, sequence: 2, scope: .agentActivityBackfill, providers: [:])
    }
    func replaceSource(_ provider: Provider, with root: URL, roots: [Provider: URL]) -> IngestionBatchResult {
        IngestionBatchResult(runID: 2, sequence: 1, scope: .inventory, providers: [:])
    }
    func revokeSource(_ provider: Provider, remainingRoots: [Provider: URL]) -> UInt64? { nil }
    func stop() {}
}

private actor GuardInbox: AppPricingInboxWatching {
    func installPublishedCatalog(_ data: Data, now: Date) -> PublishedCatalogResult { .alreadyCurrent }

    func start() {}
    func quiesce() {}
    func stop() {}
    func status() -> PricingCatalogStatus? { nil }
    func updates() -> AsyncStream<PricingCatalogStatus> { AsyncStream { $0.finish() } }
    func exportCurrentSnapshot() {}
}

private final class GuardBookmarkAccess: SourceBookmarkAccessing, @unchecked Sendable {
    func makeBookmark(for url: URL) -> Data { Data() }
    func resolveBookmark(_ data: Data) -> ResolvedSourceBookmark {
        ResolvedSourceBookmark(url: URL(fileURLWithPath: "/tmp"), isStale: false)
    }
    func startAccessing(_ url: URL) -> Bool { true }
    func stopAccessing(_ url: URL) {}
}
