import AppKit
import Foundation
import SwiftUI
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
        var state = try Self.readyState()
        state.agentActivityCounted = false
        let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))

        XCTAssertNil(day.taskCountTitle)
        XCTAssertNil(day.toolCallCountTitle)
        XCTAssertNil(day.outputSummary, "never a zero")
        XCTAssertEqual(day.lines.caption, "Git counting off", "lines come from git, not agent activity")
        XCTAssertEqual(day.blockCountTitle, "2", "blocks come from activity slices and are always known")
        XCTAssertEqual(day.longestBlockTitle, "2h 20m")
    }

    func testCountedActivityShowsItsValuesEvenWhenADayIsZero() throws {
        let state = try Self.readyState()
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        let yesterday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: Self.calendar
        )))

        XCTAssertEqual(today.taskCountTitle, "46")
        XCTAssertEqual(yesterday.taskCountTitle, "0", "once activity is counted, a quiet day is a real zero")
        XCTAssertEqual(yesterday.toolCallCountTitle, "0")
    }

    // MARK: Lines from git

    func testLinesShowTheSelectedDaysCommitsFromGitWithTheirRepositoryCount() throws {
        var state = try Self.readyState()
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
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        let yesterday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: Self.calendar
        )))
        let quiet = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 2, now: now, calendar: Self.calendar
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

    func testLinesNeverReadAsZeroWhileOffLoadingOrWithoutGit() throws {
        var state = try Self.readyState()
        for (gitLines, caption) in [
            (GitLinesLoadState.off, "Git counting off"),
            (.loading, "Reading git…"),
            (.unavailable, "Git unavailable"),
        ] {
            state.gitLines = gitLines
            let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
                state: state, dayOffset: 0, now: now, calendar: Self.calendar
            )))
            XCTAssertNil(day.lines.addedTitle, caption)
            XCTAssertNil(day.lines.removedTitle, caption)
            XCTAssertEqual(day.lines.caption, caption)
        }
    }

    static func commit(_ hash: String, at time: String, added: Int64, removed: Int64) -> GitCommit {
        GitCommit(
            hash: String(repeating: hash, count: 40),
            authorTime: Int64(date(time).timeIntervalSince1970),
            linesAdded: added,
            linesRemoved: removed,
            changeSignature: hash
        )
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
        XCTAssertEqual(today.timeline.blocks[1].title, "08:40–11:00, 2h 20m")
        XCTAssertEqual(today.timeline.idleSpans.count, 2, "between the blocks and after the last; none before midnight's")
        XCTAssertEqual(today.timeline.idleSpans.first?.upperBound, today.timeline.blocks[1].startFraction)
        XCTAssertEqual(today.timeline.idleSpans.last?.upperBound, 1)
        XCTAssertEqual(try XCTUnwrap(today.timeline.nowFraction), (14 * 60 + 32) / 1440.0, accuracy: 0.0001)

        let yesterday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: Self.calendar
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
        XCTAssertEqual(day.paceTitle, "No focus")
        XCTAssertNil(day.longestBlockTitle)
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

    func testDensityGradesTheHeadlineTimelineLegendWeekAndMenuBar() throws {
        let state = try Self.readyState(density: Self.densityProfile())
        let presentation = WorkdayPopoverPresentation.make(state: state, dayOffset: 0, now: now, calendar: Self.calendar)
        let day = try XCTUnwrap(readyDay(presentation))

        // Trickle 25m (×0.10), peak 75m, steady 60m (×0.65): 116.5m of 160m active, rounded half up.
        XCTAssertEqual(day.focusTitle, "1h 57m")
        XCTAssertEqual(day.focusDetail, "of 2h 40m active")
        XCTAssertEqual(day.focusAccessibilityTitle, "1 hour 57 minutes estimated focus, of 2 hours 40 minutes active")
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
            state: try Self.readyState(), dayOffset: 0, now: now, calendar: Self.calendar
        )
        let day = try XCTUnwrap(readyDay(presentation))
        XCTAssertNil(day.focusDetail)
        XCTAssertEqual(day.densityLegend, [])
        XCTAssertNil(day.densityBaselineTitle)
        XCTAssertEqual(day.paceTitle, "2h 40m of focus", "focus without grades has a length but no level")
        XCTAssertEqual(day.timeline.blocks.flatMap(\.density), [])
        XCTAssertEqual(presentation.week.last?.density.map(\.tier), [nil])
    }

    func testACurrencyWithoutARateShowsADashAndKeepsTheReasonForTheTooltip() throws {
        var state = try Self.readyState()
        state.selectedDisplayCurrency = .jpy
        let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        XCTAssertEqual(day.compactAPIValueTitle, "—")
        XCTAssertEqual(day.apiValueTitle, "JPY estimate unavailable")
    }

    func testTheRefreshTooltipSaysHowFreshTheDayIs() {
        func make(_ lastUpdated: Date?) -> RefreshPresentation {
            .make(lastUpdated: lastUpdated, relativeTo: now, isRefreshPending: false, isImporting: false)
        }
        XCTAssertEqual(make(nil).helpTitle, "Never updated. Refresh local usage")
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
        XCTAssertEqual(StatusItemPresentation.make(state: importing, now: now, dailyLimitMinutes: 480).symbol, .system("hourglass"))

        var broken = try Self.readyState()
        broken.health = broken.health.replacing(database: .recoveryRequired(message: "Ledger is damaged."))
        let failed = WorkdayPopoverPresentation.make(state: broken, dayOffset: 0, now: now, calendar: Self.calendar)
        XCTAssertEqual(failed.content, .failed(message: "Ledger is damaged.", offersRecovery: true))
        XCTAssertEqual(StatusItemPresentation.make(state: broken, now: now, dailyLimitMinutes: 480).title, "Unavailable")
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
        XCTAssertEqual(StatusItemPresentation.make(state: state, now: now, dailyLimitMinutes: 480), StatusItemPresentation(
            title: "2h 40m",
            symbol: .dial(progress: 1.0 / 3),
            accessibilityLabel: "Tokenboard, 2 hours 40 minutes estimated focus today",
            toolTip: "2h 40m of focus today. The ring is full at your 8h limit."
        ))
        state.menuBarValue = .tokens
        XCTAssertEqual(StatusItemPresentation.make(state: state, now: now, dailyLimitMinutes: 480).title, "413M")
        state.menuBarValue = .apiValue
        state.presentation = MenuPresentation(summary: Self.summary, displayMetric: .apiValue)
        XCTAssertEqual(StatusItemPresentation.make(state: state, now: now, dailyLimitMinutes: 480).title, "$98.40")
    }

    // MARK: - Projects

    private static let alpha = String(repeating: "a", count: 64)
    private static let beta = String(repeating: "b", count: 64)
    private static let alphaTwin = String(repeating: "c", count: 64)

    func testProjectsListFocusAndTokensByFocusAndColourBlocksByTheirMajority() throws {
        let state = try Self.projectState()
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))

        guard case let .rows(trailing, rows) = today.projects else {
            return XCTFail("expected project rows, got \(today.projects)")
        }
        XCTAssertEqual(trailing, "focus, tokens")
        XCTAssertEqual(rows.map(\.name), ["alpha", "beta", "Unattributed"])
        XCTAssertEqual(rows.map(\.id), [Self.alpha, Self.beta, WorkdayProjectRow.unattributedID])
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
        var state = try Self.projectState()
        guard case let .on(usage?) = state.projectDetail else { return XCTFail("expected project detail") }
        var buckets = usage.buckets
        var labels = usage.labels
        for (index, tokens) in [Int64(300_000), 200_000, 100_000].enumerated() {
            let id = "minor-\(index)"
            labels[id] = "minor\(index)"
            buckets.append(ProjectTokenBucket(
                bucketStart: Int64(Self.date("2026-12-01T09:15:00Z").timeIntervalSince1970),
                projectID: id,
                attributionTokens: tokens,
                scopedTokens: tokens
            ))
        }
        state.projectDetail = .on(ProjectUsageSnapshot(
            interval: usage.interval, tokenScope: usage.tokenScope, buckets: buckets, labels: labels
        ))
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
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
        let state = try Self.projectState()
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        let sunday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 2, now: now, calendar: Self.calendar
        )))
        guard case let .rows(_, todayRows) = today.projects, case let .rows(_, sundayRows) = sunday.projects else {
            return XCTFail("expected rows on both days")
        }

        XCTAssertEqual(todayRows.first?.name, "alpha")
        XCTAssertEqual(sundayRows.first?.name, "beta", "beta leads on Sunday")
        XCTAssertEqual(
            sundayRows.first { $0.id == Self.alpha }?.projectIndex,
            todayRows.first { $0.id == Self.alpha }?.projectIndex
        )
        XCTAssertEqual(
            sundayRows.first { $0.id == Self.beta }?.projectIndex,
            todayRows.first { $0.id == Self.beta }?.projectIndex
        )
    }

    func testAProjectDisplacedByARivalKeepsItsColourOnDaysWithoutTheRival() throws {
        var state = try Self.projectState()
        guard case let .on(usage?) = state.projectDetail else { return XCTFail("fixture has detail") }
        let alphaSlot = try XCTUnwrap(
            WorkdayPopoverPresentation.projectColorSlots(for: [Self.alpha], slotCount: 6)[Self.alpha]
        )
        // A rival with a smaller id that prefers alpha's slot, working only on Sunday: alpha is displaced.
        let rival = try XCTUnwrap((0..<1_000).lazy.map { String(format: "%064x", $0) }.first {
            WorkdayPopoverPresentation.projectColorSlots(for: [$0], slotCount: 6)[$0] == alphaSlot
        })
        state.projectDetail = .on(ProjectUsageSnapshot(
            interval: usage.interval,
            tokenScope: usage.tokenScope,
            buckets: usage.buckets + [ProjectTokenBucket(
                bucketStart: Int64(Self.date("2026-11-29T12:00:00Z").timeIntervalSince1970),
                projectID: rival, attributionTokens: 5, scopedTokens: 5
            )],
            labels: usage.labels.merging([rival: "rival"]) { first, _ in first }
        ))
        func rows(_ offset: Int) throws -> [WorkdayProjectRow] {
            let day = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
                state: state, dayOffset: offset, now: now, calendar: Self.calendar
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
        XCTAssertEqual(today.first { $0.id == Self.alpha }?.projectIndex,
                       sunday.first { $0.id == Self.alpha }?.projectIndex)
        XCTAssertNotEqual(sunday.first { $0.id == Self.alpha }?.projectIndex, alphaSlot)
    }

    func testColourSlotsDependOnIdsOnlyAndResolveCollisions() throws {
        let slots = WorkdayPopoverPresentation.self
        XCTAssertEqual(WorkdayProjectPalette.colors.count, slots.projectColorSlotCount)
        let alone = slots.projectColorSlots(for: [Self.alpha], slotCount: 6)
        XCTAssertEqual(
            slots.projectColorSlots(for: [Self.alpha, Self.beta], slotCount: 6),
            slots.projectColorSlots(for: [Self.beta, Self.alpha], slotCount: 6)
        )
        // Find another id that prefers alpha's slot: both must still get distinct slots.
        let preferred = try XCTUnwrap(alone[Self.alpha])
        let rival = try XCTUnwrap((0..<1_000).lazy.map { String(format: "%064x", $0) }.first {
            $0 != Self.alpha && slots.projectColorSlots(for: [$0], slotCount: 6)[$0] == preferred
        })
        let shared = slots.projectColorSlots(for: [Self.alpha, rival], slotCount: 6)
        XCTAssertNotEqual(shared[Self.alpha], shared[rival])
        XCTAssertEqual(Set(slots.projectColorSlots(for: (0..<6).map { String(format: "%064x", $0) }, slotCount: 6).values).count, 6)
    }

    func testTwoFoldersWithTheSameNameStayTwoRows() throws {
        var state = try Self.projectState()
        guard case let .on(usage?) = state.projectDetail else { return XCTFail("fixture has detail") }
        state.projectDetail = .on(ProjectUsageSnapshot(
            interval: usage.interval,
            tokenScope: usage.tokenScope,
            buckets: usage.buckets + [ProjectTokenBucket(
                bucketStart: Int64(Self.date("2026-12-01T12:00:00Z").timeIntervalSince1970),
                projectID: Self.alphaTwin, attributionTokens: 5, scopedTokens: 5
            )],
            labels: usage.labels.merging([Self.alphaTwin: "alpha"]) { first, _ in first }
        ))
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        guard case let .rows(_, rows) = today.projects else { return XCTFail("expected rows") }
        XCTAssertEqual(rows.filter { $0.name == "alpha" }.map(\.id), [Self.alpha, Self.alphaTwin])
    }

    func testTrackingWithoutDetailForTheDayOrBeforeTheFirstReadStaysQuiet() throws {
        var state = try Self.projectState()
        let yesterday = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: Self.calendar
        )))
        XCTAssertEqual(yesterday.projects, .empty(message: "No project detail for this day."))
        XCTAssertEqual(yesterday.timeline.blocks.map(\.projectIndex), [nil])

        state.isImporting = true
        let collecting = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 1, now: now, calendar: Self.calendar
        )))
        XCTAssertEqual(collecting.projects, .empty(message: "Collecting project detail…"))

        let emptyDay = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 6, now: now, calendar: Self.calendar
        )))
        XCTAssertEqual(emptyDay.projects, .hidden, "a day without work has nothing to split")

        state.projectDetail = .on(nil)
        let loading = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        XCTAssertEqual(loading.projects, .hidden)
        XCTAssertEqual(loading.timeline.blocks.map(\.projectIndex), [nil, nil])
    }

    func testProjectTokensFollowTheScopeButFocusDoesNot() throws {
        var state = try Self.projectState(scope: .output)
        state.selectedTokenScope = .output
        let today = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        guard case let .rows(trailing, rows) = today.projects else { return XCTFail("expected rows") }
        XCTAssertEqual(trailing, "focus, output tokens")
        XCTAssertEqual(rows.prefix(2).map(\.focusTitle), ["1h 20m", "1h"])
        XCTAssertEqual(rows.prefix(2).map(\.tokenTitle), ["600", "400"].map { ValueFormatter.compactTokens(Int64($0)!) })

        // Detail read for another scope is not mixed into this one.
        state.selectedTokenScope = .input
        let mismatched = try XCTUnwrap(readyDay(WorkdayPopoverPresentation.make(
            state: state, dayOffset: 0, now: now, calendar: Self.calendar
        )))
        XCTAssertEqual(mismatched.projects, .hidden)
    }

    /// Today's 08:40–11:00 block (07:40–10:00Z): alpha leads every quarter to 08:45Z, beta from 09:00Z. Sunday's
    /// 20:00–21:15 block (19:00–20:15Z): beta leads 19:00–19:45Z, alpha 20:00–20:15Z. No detail on Monday.
    static func projectState(scope: UsageTokenScope = .all) throws -> AppPublishedState {
        var state = try readyState()
        var buckets: [ProjectTokenBucket] = []
        func add(_ start: String, quarters: Int, project: String, tokens: Int64) {
            let first = Int64(date(start).timeIntervalSince1970)
            for quarter in 0..<quarters {
                buckets.append(ProjectTokenBucket(
                    bucketStart: first + Int64(quarter) * 900,
                    projectID: project,
                    attributionTokens: tokens,
                    scopedTokens: scope == .all ? tokens : tokens / 10_000
                ))
            }
        }
        add("2026-12-01T07:30:00Z", quarters: 6, project: alpha, tokens: 1_000_000)
        add("2026-12-01T09:00:00Z", quarters: 4, project: beta, tokens: 1_000_000)
        add("2026-11-29T19:00:00Z", quarters: 4, project: beta, tokens: 1_000_000)
        add("2026-11-29T20:00:00Z", quarters: 2, project: alpha, tokens: 1_000_000)
        let week = try XCTUnwrap(state.historyState.snapshots?[.sevenDays])
        state.projectDetail = .on(ProjectUsageSnapshot(
            interval: week.currentInterval,
            tokenScope: scope,
            buckets: buckets,
            labels: [alpha: "alpha", beta: "beta"]
        ))
        return state
    }

    func testMenuBarGlyphIsAnEighteenPointTemplate() {
        let image = TokenboardMark.menuBarImage(progress: 0.5)
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
        XCTAssertNotNil(TokenboardMark.pngData(pixels: 128))
    }

    func testTheDialFillsWithTodaysFocusWhicheverValueStandsBesideIt() throws {
        var state = try Self.readyState()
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

    func testOnlyAFullDialIsAClosedRing() {
        func degrees(_ progress: Double) -> CGFloat {
            TokenboardMark.arcDegrees(progress: progress, radius: 6.5, lineWidth: 2.2)
        }
        XCTAssertEqual(degrees(0), 0)
        XCTAssertEqual(degrees(0.25), 90)
        XCTAssertEqual(degrees(TokenboardMark.brandProgress), 270)
        XCTAssertLessThan(degrees(0.99), 340, "the round caps would close it")
        XCTAssertEqual(degrees(1), 360)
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

    /// Opt-in: the menu bar dial from empty to past full, on a light and a dark bar, eight times its size.
    func testRenderMenuBarDialForDesignReview() throws {
        guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_POPOVER_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TOKENBOARD_POPOVER_SNAPSHOT_DIR to render the dial")
        }
        let steps = [0, 0.02, 0.1, 0.25, 0.5, 0.75, 0.9, 0.99, 1]
        let row = { (scheme: ColorScheme) in
            HStack(spacing: 6) {
                ForEach(steps, id: \.self) { Image(nsImage: TokenboardMark.menuBarImage(progress: $0)) }
            }
            .padding(6)
            .foregroundStyle(scheme == .dark ? .white : .black)
            .background(scheme == .dark ? Color(white: 0.15) : Color(white: 0.92))
        }
        let renderer = ImageRenderer(content: VStack(spacing: 0) { row(.dark); row(.light) })
        renderer.scale = 8
        let image = try XCTUnwrap(renderer.cgImage)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appending(path: "dial.png"))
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

    /// Tool calls from Monday 30 Nov (UTC) on, under a week of history so the default baseline (30) stands in:
    /// Sunday stays ungraded. Monday's late block and today's midnight tail have none (trickle); today 08:40 local
    /// is trickle, 08:45–10:00 peak (50 a quarter hour), 10:00–11:00 steady (15).
    ///
    /// With `personalHistory`, counting starts on 1 Nov and 14–28 Nov hold a quarter hour of 40 calls a day, so
    /// today is graded against a personal median of 40: 50 is dense, 70 (08:45–09:15) peak, 15 light.
    static func densityProfile(personalHistory: Bool = false) -> WorkDensityProfile {
        let today = stride(from: 0, to: 9, by: 1).map { index -> AgentActivityQuarterHour in
            let start = date("2026-12-01T07:45:00Z").addingTimeInterval(TimeInterval(index * 900))
            return AgentActivityQuarterHour(
                bucketStart: UsageBucket.start(of: start),
                provider: .claudeCode,
                quantity: index < 5 ? (personalHistory && (1...2).contains(index) ? 70 : 50) : 15
            )
        }
        let history = personalHistory ? (13...27).map { day in
            AgentActivityQuarterHour(
                bucketStart: UsageBucket.start(of: date("2026-11-01T10:00:00Z").addingTimeInterval(TimeInterval(day) * 86_400)),
                provider: .claudeCode,
                quantity: 40
            )
        } : []
        return WorkDensityProfile(
            coverageStart: date(personalHistory ? "2026-11-01T00:00:00Z" : "2026-11-30T00:00:00Z"),
            quarterHours: history + today,
            provider: nil,
            now: now,
            calendar: calendar
        )
    }

    static func readyState(
        todayUnpricedTokens: Int64 = 0,
        todayModels: [ModelUsageBreakdown] = [],
        density: WorkDensityProfile = .ungraded
    ) throws -> AppPublishedState {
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
            calendar: calendar,
            density: density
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
                    models: isToday ? todayModels : [],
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
                calendar: calendar,
                density: density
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
