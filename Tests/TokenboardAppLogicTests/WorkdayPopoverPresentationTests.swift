import Foundation
import XCTest
@testable import TokenboardAppLogic
import TokenboardAppLogicTestSupport
import TokenboardCore

@MainActor
final class WorkdayPopoverPresentationTests: XCTestCase {
    // Tuesday 1 December 2026, 14:32 in Amsterdam.
    private let now = WorkdayFixtures.now

    func testTodayLeadsWithFocusTokensAndAPIValueFromTheSevenDaySnapshot() throws {
        let presentation = WorkdayPopoverPresentation.make(
            state: try WorkdayFixtures.readyState(),
            dayOffset: 0,
            now: now,
            calendar: WorkdayFixtures.calendar
        )

        XCTAssertEqual(presentation.dayTitle, "Today")
        XCTAssertFalse(presentation.canSelectNextDay)
        XCTAssertTrue(presentation.canSelectPreviousDay)
        let day = try XCTUnwrap(readyDay(presentation))
        XCTAssertEqual(day.focusTitle, "2h 40m")
        XCTAssertEqual(day.tokenTitle, "412,640,118 tokens")
        XCTAssertEqual(day.compactTokenTitle, "413M")
        XCTAssertEqual(day.apiValueTitle, "≈ $98.40")
        XCTAssertEqual(day.compactAPIValueTitle, "≈ $98.40")
        XCTAssertNil(day.pricingWarning)
        XCTAssertEqual(day.taskCountTitle, "46")
        XCTAssertEqual(day.outputSummary, "46 tasks")
        XCTAssertEqual(day.toolCallCountTitle, "1,284")
        XCTAssertEqual(day.lines.caption, "Git counting off", "the state's default; agent edit counters are not shown")
        XCTAssertNil(day.lines.addedTitle)
        XCTAssertEqual(day.blockCountTitle, "2", "core splits a block at local midnight, so the 00:00–00:20 tail counts today")
        XCTAssertEqual(day.longestBlockTitle, "2h 20m")
        XCTAssertEqual(day.projects, .offer(title: "Show time per project"), "project tracking is opt-in")
        XCTAssertEqual(day.timeline.blocks.map(\.projectIndex), [nil, nil], "blocks stay neutral without detail")
        XCTAssertNil(day.emptyMessage)
    }

    func testActivityNeverCountedShowsDashesAndACaptionInsteadOfZeros() throws {
        var state = try WorkdayFixtures.readyState()
        state.agentActivityCounted = false
        let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))

        XCTAssertNil(day.taskCountTitle)
        XCTAssertNil(day.toolCallCountTitle)
        XCTAssertNil(day.outputSummary, "never a zero")
        XCTAssertEqual(day.lines.caption, "Git counting off", "lines come from git, not agent activity")
        XCTAssertEqual(day.blockCountTitle, "2", "blocks come from activity slices and are always known")
        XCTAssertEqual(day.longestBlockTitle, "2h 20m")
    }

    func testCountedActivityShowsItsValuesEvenWhenADayIsZero() throws {
        let state = try WorkdayFixtures.readyState()
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        let yesterday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: WorkdayFixtures.calendar
        )))

        XCTAssertEqual(today.taskCountTitle, "46")
        XCTAssertEqual(yesterday.taskCountTitle, "0", "once activity is counted, a quiet day is a real zero")
        XCTAssertEqual(yesterday.toolCallCountTitle, "0")
    }

    // MARK: Lines from git

    func testLinesShowTheSelectedDaysCommitsFromGitWithTheirRepositoryCount() throws {
        var state = try WorkdayFixtures.readyState()
        // 08:00 and 09:00 today in Amsterdam in two repositories, 23:30 yesterday in one.
        state.gitLines = .counted(GitLineSnapshot(
            readAt: now,
            since: now.addingTimeInterval(-8 * 86_400),
            repositories: [
                "/synthetic/alpha": [
                    Self.commit("a", at: "2026-12-01T07:00:00Z", added: 3_000, removed: 90),
                    Self.commit("b", at: "2026-11-30T22:30:00Z", added: 1, removed: 0),
                ],
                "/synthetic/beta": [Self.commit("c", at: "2026-12-01T08:00:00Z", added: 210, removed: 1_000)],
            ]
        ))

        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        let yesterday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: WorkdayFixtures.calendar
        )))
        let quiet = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 2, now: now, calendar: WorkdayFixtures.calendar
        )))

        XCTAssertEqual(today.lines, WorkdayLinesPresentation(
            addedTitle: "+3.21K", removedTitle: "−1.09K", hasChanges: true, caption: "in 2 repos",
            accessibilityLabel: "Lines, 3,210 added, 1,090 removed in 2 repositories"
        ))
        XCTAssertEqual(yesterday.lines.caption, "in 1 repo")
        XCTAssertEqual(yesterday.lines.addedTitle, "+1")
        XCTAssertEqual(quiet.lines, WorkdayLinesPresentation(
            addedTitle: "+0", removedTitle: "−0", hasChanges: false, caption: "No commits",
            accessibilityLabel: "Lines, no commits"
        ))
    }

    func testCommitsThatChangeNoLinesSaySoInsteadOfNamingARepository() throws {
        var state = try WorkdayFixtures.readyState()
        state.gitLines = .counted(GitLineSnapshot(
            readAt: now,
            since: now.addingTimeInterval(-8 * 86_400),
            repositories: ["/synthetic/alpha": [Self.commit("a", at: "2026-12-01T07:00:00Z", added: 0, removed: 0)]]
        ))

        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))

        XCTAssertFalse(today.lines.hasChanges)
        XCTAssertEqual(today.lines.caption, "None changed")
    }

    func testLinesNeverReadAsZeroWhileOffLoadingOrWithoutGit() throws {
        var state = try WorkdayFixtures.readyState()
        for (gitLines, caption) in [
            (GitLinesLoadState.off, "Git counting off"),
            (.loading, "Reading git…"),
            (.unavailable, "Git unavailable"),
        ] {
            state.gitLines = gitLines
            let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
                state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
            )))
            XCTAssertNil(day.lines.addedTitle, caption)
            XCTAssertNil(day.lines.removedTitle, caption)
            XCTAssertEqual(day.lines.caption, caption)
        }
    }

    static func commit(_ hash: String, at time: String, added: Int64, removed: Int64) -> GitCommit {
        GitCommit(
            hash: String(repeating: hash, count: 40),
            authorTime: Int64(WorkdayFixtures.date(time).timeIntervalSince1970),
            linesAdded: added,
            linesRemoved: removed,
            changeSignature: hash
        )
    }

    func testTimelineClipsABlockThatCrossesMidnightToEachDayAndStartsAtMidnightWhenNeeded() throws {
        let state = try WorkdayFixtures.readyState()
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        // 00:00–00:20 from last night's block plus the 08:40–11:00 morning block.
        XCTAssertEqual(today.timeline.startHour, 0)
        XCTAssertEqual(today.timeline.marks.map(\.label), ["00", "06", "12", "18", "24"])
        XCTAssertEqual(today.timeline.blocks.count, 2)
        XCTAssertEqual(today.timeline.blocks[0].startFraction, 0, accuracy: 0.0001)
        XCTAssertEqual(today.timeline.blocks[0].endFraction, 20.0 / 1440, accuracy: 0.0001)
        XCTAssertEqual(today.timeline.blocks[1].startFraction, (8 * 60 + 40) / 1440.0, accuracy: 0.0001)
        XCTAssertEqual(today.timeline.blocks[1].title, "08:40–11:00, 2h 20m")
        XCTAssertEqual(try XCTUnwrap(today.timeline.nowFraction), (14 * 60 + 32) / 1440.0, accuracy: 0.0001)

        let yesterday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: WorkdayFixtures.calendar
        )))
        // Yesterday's 23:40 start ends at its own midnight, and the default 06–24 span applies.
        XCTAssertEqual(yesterday.timeline.startHour, 6)
        XCTAssertEqual(yesterday.timeline.marks.map(\.label), ["06", "12", "18", "24"])
        XCTAssertEqual(yesterday.timeline.blocks.count, 1)
        XCTAssertEqual(yesterday.timeline.blocks[0].startFraction, (23 * 60 + 40 - 360) / 1080.0, accuracy: 0.0001)
        XCTAssertEqual(yesterday.timeline.blocks[0].endFraction, 1, accuracy: 0.0001)
        XCTAssertNil(yesterday.timeline.nowFraction)
    }

    func testDaySelectionWalksBackSixDaysAndClampsOutOfRangeOffsets() throws {
        let state = try WorkdayFixtures.readyState()
        let yesterday = WorkdayPopoverPresentation.make(state: state, dayOffset: 1, now: now, calendar: WorkdayFixtures.calendar)
        XCTAssertEqual(yesterday.dayTitle, "Yesterday")
        XCTAssertTrue(yesterday.canSelectNextDay)

        let oldest = WorkdayPopoverPresentation.make(state: state, dayOffset: 9, now: now, calendar: WorkdayFixtures.calendar)
        XCTAssertEqual(oldest.dayOffset, 6)
        XCTAssertFalse(oldest.canSelectPreviousDay)
        let day = try XCTUnwrap(readyDay(oldest))
        XCTAssertEqual(day.focusTitle, "0m")
        XCTAssertEqual(day.emptyMessage, "No AI work recorded on this day.")
        XCTAssertEqual(day.paceTitle, "No focus")
        XCTAssertNil(day.longestBlockTitle)
        XCTAssertEqual(day.timeline.blocks, [])
    }

    func testWeekStripRunsOldestToTodayAndMarksTheSelectedDay() throws {
        let presentation = WorkdayPopoverPresentation.make(
            state: try WorkdayFixtures.readyState(),
            dayOffset: 2,
            now: now,
            calendar: WorkdayFixtures.calendar
        )

        XCTAssertEqual(presentation.week.map(\.dayOffset), [6, 5, 4, 3, 2, 1, 0])
        XCTAssertEqual(presentation.week.map(\.letter), ["W", "T", "F", "S", "S", "M", "T"])
        XCTAssertEqual(presentation.week.filter(\.isSelected).map(\.dayOffset), [2])
        XCTAssertEqual(presentation.week.map(\.focusMinutes), [0, 0, 0, 0, 75, 20, 160])
        XCTAssertEqual(presentation.week.last?.heightFraction, 1)
        XCTAssertEqual(presentation.week.last?.accessibilityTitle, "Today, 2 hours 40 minutes estimated focus")
    }

    func testDensityGradesTheHeadlineTimelineLegendWeekAndMenuBar() throws {
        let state = try WorkdayFixtures.readyState(density: WorkdayFixtures.densityProfile())
        let presentation = WorkdayPopoverPresentation.make(state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar)
        let day = try XCTUnwrap(readyDay(presentation))

        // Trickle 25m (×0.10), peak 75m, steady 60m (×0.65): 116.5m of 160m active, rounded half up.
        XCTAssertEqual(day.focusTitle, "1h 57m")
        XCTAssertEqual(day.headline.title, "1h 57m")
        XCTAssertEqual(day.headline.caption, "Estimated focus, of 2h 40m active")
        XCTAssertEqual(day.headline.accessibilityTitle, "1 hour 57 minutes estimated focus, of 2 hours 40 minutes active")
        XCTAssertEqual(
            day.densityLegend.map(\.title),
            ["Trickle 25m", "Light none", "Steady 1h", "Dense none", "Peak 1h 15m"]
        )
        XCTAssertEqual(day.densityLegend.map(\.durationTitle), ["25m", "—", "1h", "—", "1h 15m"])
        XCTAssertEqual(day.densityLegend.map(\.hasMinutes), [true, false, true, false, true])
        XCTAssertEqual(day.densityBaselineTitle, "Fixed levels until 7 days of history (0 so far)")
        XCTAssertEqual(day.paceTitle, "1h 15m at peak pace")
        let block = try XCTUnwrap(day.timeline.blocks.last)
        XCTAssertEqual(block.density.map(\.tier), [.trickle, .peak, .steady])
        XCTAssertEqual(block.density.first?.startFraction, 0)
        XCTAssertEqual(block.density.last?.endFraction, 1)
        XCTAssertEqual(try XCTUnwrap(block.density.first?.endFraction), 5.0 / 140, accuracy: 1e-9)
        XCTAssertTrue(block.title.hasSuffix("(1h 15m peak, 1h steady, 5m trickle)"), block.title)

        XCTAssertEqual(presentation.week.map(\.focusMinutes), [0, 0, 0, 0, 75, 2, 117])
        XCTAssertEqual(presentation.week[4].density.map(\.tier), [nil], "Sunday predates tool-call counting")
        XCTAssertEqual(presentation.week.last?.density.map(\.tier), [.peak, .steady, .trickle])
        XCTAssertEqual(
            presentation.week.last?.accessibilityTitle,
            "Today, 1 hour 57 minutes estimated focus, including 25 minutes of trickle or light background work"
        )
        XCTAssertEqual(StatusItemPresentation.todayFocusMinutes(state: state, now: now), 117)
    }

    func testTheHeadlineLeadsWithTokensWhenChosenAndKeepsTheFocusBelow() throws {
        var state = try WorkdayFixtures.readyState(density: WorkdayFixtures.densityProfile())
        state.headlineValue = .tokens
        func headline(dayOffset: Int = 0) throws -> WorkdayHeadline {
            try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
                state: state, dayOffset: dayOffset, now: now, calendar: WorkdayFixtures.calendar
            ))).headline
        }
        XCTAssertEqual(try headline(), WorkdayHeadline(
            title: "413M",
            caption: "Tokens, 1h 57m estimated focus",
            note: nil,
            help: "412,640,118 tokens",
            accessibilityTitle: "412,640,118 tokens, 1 hour 57 minutes estimated focus"
        ))
        XCTAssertEqual(try headline(dayOffset: 6).title, "0", "a day without work")

        state.selectedTokenScope = .output
        XCTAssertEqual(try headline().caption, "Output tokens, 1h 57m estimated focus")
        XCTAssertEqual(try headline().help, "412,640,118 output tokens")
    }

    func testADayBeforeFocusWasTimedStillHasItsTokens() throws {
        // Focus timing starts today, so yesterday has tokens but no focus.
        var state = try WorkdayFixtures.readyState(
            coverageStart: WorkdayFixtures.calendar.startOfDay(for: now)
        )
        func yesterday() throws -> WorkdayHeadline {
            try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
                state: state, dayOffset: 1, now: now, calendar: WorkdayFixtures.calendar
            ))).headline
        }
        XCTAssertEqual(try yesterday().title, "—")
        XCTAssertEqual(try yesterday().note?.hasPrefix("Focus timing starts "), true)
        XCTAssertEqual(try yesterday().accessibilityTitle, "Estimated focus unavailable")

        state.headlineValue = .tokens
        XCTAssertNotEqual(try yesterday().title, "—")
        XCTAssertEqual(try yesterday().caption, "Tokens")
        XCTAssertNil(try yesterday().note)
    }

    func testTheFocusTooltipNamesTheWeightsTheGradingUses() {
        XCTAssertEqual(
            WorkdayPopoverPresentation.densityWeightHelp,
            "Focus counts each level by how much work happened: trickle 10%, light 35%, steady 65%, dense 100%, peak 100% of its time."
        )
    }

    func testBaselineTitleNamesThePersonalMedianOrHowLongTheFixedLevelsLast() {
        XCTAssertEqual(
            WorkdayPopoverPresentation.densityBaselineTitle(WorkDensityBaseline(toolCalls: 38, activeDayCount: 20, isPersonal: true)),
            "Compared with your median: 38 tool calls per 15 min"
        )
        XCTAssertEqual(
            WorkdayPopoverPresentation.densityBaselineTitle(WorkDensityBaseline(toolCalls: 30, activeDayCount: 3, isPersonal: false)),
            "Fixed levels until 7 days of history (3 so far)"
        )
        XCTAssertEqual(
            WorkdayPopoverPresentation.densityScaleHelp,
            "Each quarter hour is graded by its tool calls against your median: trickle under 10%, light 10–40%, "
                + "steady 40–80%, dense 80–150%, peak 150%+."
        )
    }

    func testUngradedDaysKeepTheirFocusAndShowNoDensity() throws {
        let presentation = WorkdayPopoverPresentation.make(
            state: try WorkdayFixtures.readyState(), dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )
        let day = try XCTUnwrap(readyDay(presentation))
        XCTAssertEqual(day.headline.caption, "Estimated focus")
        XCTAssertEqual(day.densityLegend, [])
        XCTAssertNil(day.densityBaselineTitle)
        XCTAssertEqual(day.paceTitle, "2h 40m of focus", "focus without grades has a length but no level")
        XCTAssertEqual(day.timeline.blocks.flatMap(\.density), [])
        XCTAssertEqual(presentation.week.last?.density.map(\.tier), [nil])
    }

    func testACurrencyWithoutARateShowsADashAndKeepsTheReasonForTheTooltip() throws {
        var state = try WorkdayFixtures.readyState()
        state.selectedDisplayCurrency = .jpy
        let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        XCTAssertEqual(day.compactAPIValueTitle, "—")
        XCTAssertEqual(day.apiValueTitle, "JPY estimate unavailable")
    }

    func testTheRefreshTooltipSaysHowFreshTheDayIs() {
        func make(_ lastUpdated: Date?) -> RefreshPresentation {
            .make(lastUpdated: lastUpdated, relativeTo: now, isRefreshPending: false, isImporting: false)
        }
        XCTAssertEqual(make(nil).helpTitle, "Never updated. Refresh local usage")
        XCTAssertEqual(make(now).helpTitle, "Updated just now. Refresh local usage")
        XCTAssertEqual(make(now).accessibilityTitle, "Updated just now. Refresh local usage.")
        let fresh = make(now.addingTimeInterval(-120)).helpTitle
        XCTAssertTrue(fresh.hasPrefix("Updated "), fresh)
        XCTAssertTrue(fresh.contains("2"), fresh)
    }

    func testBetweenEqualLevelsTheDenserOneLeads() {
        var density = WorkDensityMinutes.zero
        XCTAssertNil(WorkdayPopoverPresentation.mainDensity(density))
        density.add(minutes: 30, tier: .steady)
        density.add(minutes: 30, tier: .dense)
        XCTAssertEqual(WorkdayPopoverPresentation.mainDensity(density)?.tier, .dense)
    }

    func testBeforeTheFirstRunNothingClaimsToBeImporting() {
        var state = AppPublishedState.initial()
        state.lifecycle = .ready
        state.onboardingRequired = true
        let waiting = WorkdayPopoverPresentation.make(state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar)
        XCTAssertEqual(waiting.content, .loading(
            title: "Not set up yet", detail: "Choose which tools to read and your day appears here."
        ))
        XCTAssertEqual(
            StatusItemPresentation.make(state: state, now: now, dailyLimitMinutes: 480).accessibilityLabel,
            "Tokenboard is not set up yet"
        )
    }

    func testImportingAndFailedStatesStayHonest() throws {
        var importing = AppPublishedState.initial()
        importing.lifecycle = .ready
        importing.isImporting = true
        let loading = WorkdayPopoverPresentation.make(state: importing, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar)
        XCTAssertEqual(loading.content, .loading(
            title: "Importing usage…",
            detail: "Your day appears as soon as local records are parsed."
        ))
        XCTAssertEqual(loading.week, [])
        XCTAssertEqual(StatusItemPresentation.make(state: importing, now: now, dailyLimitMinutes: 480).symbol, .system("hourglass"))

        var broken = try WorkdayFixtures.readyState()
        broken.health = broken.health.replacing(database: .recoveryRequired(message: "Ledger is damaged."))
        let failed = WorkdayPopoverPresentation.make(state: broken, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar)
        XCTAssertEqual(failed.content, .failed(message: "Ledger is damaged.", offersRecovery: true))
        XCTAssertEqual(StatusItemPresentation.make(state: broken, now: now, dailyLimitMinutes: 480).title, "Unavailable")
    }

    func testUnpricedTokensRaiseAWarningAndScopedTokensSayWhichScope() throws {
        var state = try WorkdayFixtures.readyState(todayUnpricedTokens: 2_000_000)
        state.selectedTokenScope = .output
        let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        XCTAssertEqual(day.tokenTitle, "412,640,118 output tokens")
        XCTAssertEqual(day.pricingWarning?.hasPrefix("This estimate excludes 2M unpriced tokens."), true)
    }

    func testMenuBarShowsTodaysFocusTokensOrAPIValueWithTheDial() throws {
        var state = try WorkdayFixtures.readyState()
        state.menuBarValue = .focusTime
        XCTAssertEqual(StatusItemPresentation.make(state: state, now: now, dailyLimitMinutes: 480), StatusItemPresentation(
            title: "2h 40m",
            symbol: .dial(progress: 1.0 / 3),
            accessibilityLabel: "Tokenboard, 2 hours 40 minutes estimated focus today",
            toolTip: "2h 40m of focus today. The ring is full at your 8h limit."
        ))
        state.menuBarValue = .tokens
        XCTAssertEqual(StatusItemPresentation.make(state: state, now: now, dailyLimitMinutes: 480).title, "413M")
        state.menuBarValue = .apiValue
        state.presentation = MenuPresentation(summary: WorkdayFixtures.summary, displayMetric: .apiValue)
        XCTAssertEqual(StatusItemPresentation.make(state: state, now: now, dailyLimitMinutes: 480).title, "$98.40")
    }

    // MARK: - Projects

    private static let alphaTwin = String(repeating: "c", count: 64)

    func testProjectsListFocusAndTokensByFocusAndColourBlocksByTheirMajority() throws {
        let state = try WorkdayFixtures.projectState()
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))

        guard case let .rows(trailing, rows) = today.projects else {
            return XCTFail("expected project rows, got \(today.projects)")
        }
        XCTAssertEqual(trailing, "focus, tokens")
        XCTAssertEqual(rows.map(\.name), ["alpha", "beta", "Unattributed"])
        XCTAssertEqual(rows.map(\.id), [WorkdayFixtures.alpha, WorkdayFixtures.beta, WorkdayProjectRow.unattributedID])
        XCTAssertEqual(rows.map(\.focusTitle), ["1h 20m", "1h", "20m"], "rows add up to the 2h 40m hero")
        XCTAssertEqual(rows.map(\.tokenTitle), [
            ValueFormatter.compactTokens(6_000_000),
            ValueFormatter.compactTokens(4_000_000),
            ValueFormatter.compactTokens(412_640_118 - 10_000_000),
        ])
        XCTAssertNil(rows[2].projectIndex)
        XCTAssertEqual(rows[0].accessibilityTitle, "alpha, 1 hour 20 minutes estimated focus, 6,000,000 tokens")

        // The midnight tail has no project detail; the morning block is mostly alpha.
        XCTAssertEqual(today.timeline.blocks.map(\.projectIndex), [nil, rows[0].projectIndex])
        XCTAssertEqual(today.timeline.blocks[1].title, "08:40–11:00, 2h 20m, alpha")
        XCTAssertNotEqual(rows[0].projectIndex, rows[1].projectIndex)
    }

    func testOnlyTheTopProjectsGetRowsAndTheRestShareOneSoTheListStillAddsUp() throws {
        var state = try WorkdayFixtures.projectState()
        guard case let .on(usage?) = state.projectDetail else { return XCTFail("expected project detail") }
        var buckets = usage.buckets
        var labels = usage.labels
        for (index, tokens) in [Int64(300_000), 200_000, 100_000].enumerated() {
            let id = "minor-\(index)"
            labels[id] = "minor\(index)"
            buckets.append(ProjectTokenBucket(
                bucketStart: Int64(WorkdayFixtures.date("2026-12-01T09:15:00Z").timeIntervalSince1970),
                projectID: id,
                attributionTokens: tokens,
                scopedTokens: tokens
            ))
        }
        state.projectDetail = .on(ProjectUsageSnapshot(
            interval: usage.interval, tokenScope: usage.tokenScope, buckets: buckets, labels: labels
        ))
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))

        guard case let .rows(_, rows) = today.projects else {
            return XCTFail("expected project rows, got \(today.projects)")
        }
        XCTAssertEqual(rows.map(\.name), ["alpha", "beta", "minor0", "2 other projects", "Unattributed"])
        XCTAssertEqual(rows[3].id, WorkdayProjectRow.otherProjectsID)
        XCTAssertNil(rows[3].projectIndex, "the folded row is neutral, not a project colour")
        XCTAssertEqual(rows[3].tokenTitle, ValueFormatter.compactTokens(300_000))
        XCTAssertEqual(rows.map(\.focusTitle), ["1h 20m", "1h", "0m", "0m", "20m"], "rows add up to the 2h 40m hero")
    }

    func testAProjectKeepsItsColourOnADayWhereItRanksLower() throws {
        let state = try WorkdayFixtures.projectState()
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        let sunday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 2, now: now, calendar: WorkdayFixtures.calendar
        )))
        guard case let .rows(_, todayRows) = today.projects, case let .rows(_, sundayRows) = sunday.projects else {
            return XCTFail("expected rows on both days")
        }

        XCTAssertEqual(todayRows.first?.name, "alpha")
        XCTAssertEqual(sundayRows.first?.name, "beta", "beta leads on Sunday")
        XCTAssertEqual(
            sundayRows.first { $0.id == WorkdayFixtures.alpha }?.projectIndex,
            todayRows.first { $0.id == WorkdayFixtures.alpha }?.projectIndex
        )
        XCTAssertEqual(
            sundayRows.first { $0.id == WorkdayFixtures.beta }?.projectIndex,
            todayRows.first { $0.id == WorkdayFixtures.beta }?.projectIndex
        )
    }

    func testAProjectDisplacedByARivalKeepsItsColourOnDaysWithoutTheRival() throws {
        var state = try WorkdayFixtures.projectState()
        guard case let .on(usage?) = state.projectDetail else { return XCTFail("fixture has detail") }
        let alphaSlot = try XCTUnwrap(
            WorkdayPopoverPresentation.projectColorSlots(for: [WorkdayFixtures.alpha], slotCount: 6)[WorkdayFixtures.alpha]
        )
        // A rival with a smaller id that prefers alpha's slot, working only on Sunday: alpha is displaced.
        let rival = try XCTUnwrap((0..<1_000).lazy.map { String(format: "%064x", $0) }.first {
            WorkdayPopoverPresentation.projectColorSlots(for: [$0], slotCount: 6)[$0] == alphaSlot
        })
        state.projectDetail = .on(ProjectUsageSnapshot(
            interval: usage.interval,
            tokenScope: usage.tokenScope,
            buckets: usage.buckets + [ProjectTokenBucket(
                bucketStart: Int64(WorkdayFixtures.date("2026-11-29T12:00:00Z").timeIntervalSince1970),
                projectID: rival, attributionTokens: 5, scopedTokens: 5
            )],
            labels: usage.labels.merging([rival: "rival"]) { first, _ in first }
        ))
        func rows(_ offset: Int) throws -> [WorkdayProjectRow] {
            let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
                state: state, dayOffset: offset, now: now, calendar: WorkdayFixtures.calendar
            )))
            guard case let .rows(_, rows) = day.projects else {
                XCTFail("expected rows, got \(day.projects)")
                return []
            }
            return rows
        }
        let sunday = try rows(2)
        let today = try rows(0)

        XCTAssertFalse(today.contains { $0.id == rival })
        XCTAssertEqual(sunday.first { $0.id == rival }?.projectIndex, alphaSlot)
        XCTAssertEqual(today.first { $0.id == WorkdayFixtures.alpha }?.projectIndex,
                       sunday.first { $0.id == WorkdayFixtures.alpha }?.projectIndex)
        XCTAssertNotEqual(sunday.first { $0.id == WorkdayFixtures.alpha }?.projectIndex, alphaSlot)
    }

    func testColourSlotsDependOnIdsOnlyAndResolveCollisions() throws {
        let slots = WorkdayPopoverPresentation.self
        let alone = slots.projectColorSlots(for: [WorkdayFixtures.alpha], slotCount: 6)
        XCTAssertEqual(
            slots.projectColorSlots(for: [WorkdayFixtures.alpha, WorkdayFixtures.beta], slotCount: 6),
            slots.projectColorSlots(for: [WorkdayFixtures.beta, WorkdayFixtures.alpha], slotCount: 6)
        )
        // Find another id that prefers alpha's slot: both must still get distinct slots.
        let preferred = try XCTUnwrap(alone[WorkdayFixtures.alpha])
        let rival = try XCTUnwrap((0..<1_000).lazy.map { String(format: "%064x", $0) }.first {
            $0 != WorkdayFixtures.alpha && slots.projectColorSlots(for: [$0], slotCount: 6)[$0] == preferred
        })
        let shared = slots.projectColorSlots(for: [WorkdayFixtures.alpha, rival], slotCount: 6)
        XCTAssertNotEqual(shared[WorkdayFixtures.alpha], shared[rival])
        XCTAssertEqual(Set(slots.projectColorSlots(for: (0..<6).map { String(format: "%064x", $0) }, slotCount: 6).values).count, 6)
    }

    func testTwoFoldersWithTheSameNameStayTwoRows() throws {
        var state = try WorkdayFixtures.projectState()
        guard case let .on(usage?) = state.projectDetail else { return XCTFail("fixture has detail") }
        state.projectDetail = .on(ProjectUsageSnapshot(
            interval: usage.interval,
            tokenScope: usage.tokenScope,
            buckets: usage.buckets + [ProjectTokenBucket(
                bucketStart: Int64(WorkdayFixtures.date("2026-12-01T12:00:00Z").timeIntervalSince1970),
                projectID: Self.alphaTwin, attributionTokens: 5, scopedTokens: 5
            )],
            labels: usage.labels.merging([Self.alphaTwin: "alpha"]) { first, _ in first }
        ))
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        guard case let .rows(_, rows) = today.projects else { return XCTFail("expected rows") }
        XCTAssertEqual(rows.filter { $0.name == "alpha" }.map(\.id), [WorkdayFixtures.alpha, Self.alphaTwin])
    }

    func testTrackingWithoutDetailForTheDayOrBeforeTheFirstReadStaysQuiet() throws {
        var state = try WorkdayFixtures.projectState()
        let yesterday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: WorkdayFixtures.calendar
        )))
        XCTAssertEqual(yesterday.projects, .empty(message: "No project detail for this day."))
        XCTAssertEqual(yesterday.timeline.blocks.map(\.projectIndex), [nil])

        state.isImporting = true
        let collecting = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: WorkdayFixtures.calendar
        )))
        XCTAssertEqual(collecting.projects, .empty(message: "Collecting project detail…"))

        let emptyDay = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 6, now: now, calendar: WorkdayFixtures.calendar
        )))
        XCTAssertEqual(emptyDay.projects, .hidden, "a day without work has nothing to split")

        state.projectDetail = .on(nil)
        let loading = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        XCTAssertEqual(loading.projects, .hidden)
        XCTAssertEqual(loading.timeline.blocks.map(\.projectIndex), [nil, nil])
    }

    func testProjectTokensFollowTheScopeButFocusDoesNot() throws {
        var state = try WorkdayFixtures.projectState(scope: .output)
        state.selectedTokenScope = .output
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        guard case let .rows(trailing, rows) = today.projects else { return XCTFail("expected rows") }
        XCTAssertEqual(trailing, "focus, output tokens")
        XCTAssertEqual(rows.prefix(2).map(\.focusTitle), ["1h 20m", "1h"])
        XCTAssertEqual(rows.prefix(2).map(\.tokenTitle), ["600", "400"].map { ValueFormatter.compactTokens(Int64($0)!) })

        // Detail read for another scope is not mixed into this one.
        state.selectedTokenScope = .input
        let mismatched = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: WorkdayFixtures.calendar
        )))
        XCTAssertEqual(mismatched.projects, .hidden)
    }

    func testTheDialFillsWithTodaysFocusWhicheverValueStandsBesideIt() throws {
        var state = try WorkdayFixtures.readyState()
        for value in MenuBarValue.allCases {
            state.menuBarValue = value
            let item = StatusItemPresentation.make(state: state, now: now, dailyLimitMinutes: 320)
            XCTAssertEqual(item.symbol, .dial(progress: 0.5), "160 of 320 minutes beside \(value)")
        }
        func progress(_ focus: Int?, limit: Int = 480) -> Double {
            StatusItemPresentation.dialProgress(focusMinutes: focus, dailyLimitMinutes: limit)
        }
        XCTAssertEqual(progress(nil), 0, "unknown focus never looks like work")
        XCTAssertEqual(progress(0), 0)
        XCTAssertEqual(progress(480), 1)
        XCTAssertEqual(progress(900), 1, "past the limit it stays full")
        XCTAssertEqual(progress(60, limit: 0), 0)
    }

    func testTheProjectsRowNamesTheLeadingProjectOrWhyThereIsNone() {
        func summary(_ projects: WorkdayProjectsPresentation, empty: Bool = false) -> WorkdayTopicSummary {
            WorkdayPopoverPresentation.projectsSummary(projects, isEmptyDay: empty)
        }
        let row = WorkdayProjectRow(
            id: "a", name: "app", focusTitle: "2h 48m", tokenTitle: "148M", projectIndex: 0, accessibilityTitle: ""
        )
        XCTAssertEqual(summary(.rows(trailingTitle: "", rows: [row])), WorkdayTopicSummary(detail: "app", value: "2h 48m"))
        XCTAssertEqual(summary(.offer(title: "")), WorkdayTopicSummary(detail: "Off"))
        XCTAssertEqual(summary(.hidden), WorkdayTopicSummary(detail: "Loading…"))
        XCTAssertEqual(summary(.hidden, empty: true), WorkdayTopicSummary(detail: "None"))
        XCTAssertEqual(summary(.empty(message: "")), WorkdayTopicSummary(detail: "None"))
    }

    private func readyDay(_ presentation: WorkdayPopoverPresentation) -> WorkdayDayPresentation? {
        guard case let .ready(day) = presentation.content else { return nil }
        return day
    }
}
