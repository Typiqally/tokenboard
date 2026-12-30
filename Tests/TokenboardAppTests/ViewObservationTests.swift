import AppKit
import SwiftUI
import XCTest
@testable import TokenboardApp
@testable import TokenboardAppLogic
import TokenboardAppLogicTestSupport
import TokenboardCore

/// An open window follows the model by observation alone; nothing rebuilds it.
@MainActor
final class ViewObservationTests: XCTestCase {
    func testAnOpenPopoverIsRedrawnWhenTheModelsStateChanges() throws {
        let harness = try GuardHarness(scenario: GuardScenario.allCases[0])
        harness.model.commitState(.initial())
        let popover = host(popover(harness.model, now: WorkdayFixtures.now))
        defer { popover.close() }
        let empty = popover.settledHeight()

        harness.model.commitState(try WorkdayFixtures.readyState())
        let ready = popover.settledHeight()
        XCTAssertGreaterThan(ready, empty + 100, "the day, its timeline and the week appear")

        let withoutProjects = try popover.settledPixels()
        XCTAssertEqual(try popover.settledPixels(), withoutProjects, "nothing else moves")
        harness.model.commitState(try WorkdayFixtures.projectState())
        XCTAssertNotEqual(try popover.settledPixels(), withoutProjects, "the Projects row names the leading project")
    }

    func testAnOpenPopoverShowsTheWorkloadOnceItsHistoryIsRead() async throws {
        let scenario = GuardScenario.allCases[0]
        let harness = try GuardHarness(scenario: scenario)
        let popover = host(popover(harness.model, now: scenario.now))
        defer { popover.close() }
        let before = popover.settledHeight()

        await harness.load()
        XCTAssertNotNil(harness.model.workload.presentation(selectedDay: scenario.now, now: scenario.now))
        XCTAssertGreaterThan(popover.settledHeight(), before, "the week appears on its row")
    }

    func testTheOpenFirstRunWindowFollowsTheModelAndTheOnlineChecks() async throws {
        let harness = try GuardHarness(scenario: GuardScenario.allCases[0], onlineChecks: FakeGitHub())
        let home = URL(filePath: "/Users/someone")
        let firstRun = FirstRun(model: harness.model, home: home) { $0.path.hasSuffix(".claude/projects") }
        firstRun.look()
        let window = host(OnboardingView(firstRun: firstRun).frame(width: 520, height: 900))
        defer { window.close() }
        let first = try window.settledPixels()
        XCTAssertEqual(try window.settledPixels(), first, "nothing else moves")
        XCTAssertEqual(window.switches(), [.on, .on], "the tool and the online checks")

        await harness.model.online.update(.offline)
        let offline = try window.settledPixels()
        XCTAssertEqual(window.switches(), [.on, .off], "the online switch turns off")

        var next = harness.model.state
        next.onboardingRequired = true
        next.historicalImportApproved = false
        next.sourceHealth = [:]
        next.isImporting.toggle()
        harness.model.commitState(next)
        XCTAssertNotEqual(try window.settledPixels(), offline, "the state is drawn")
    }

    private func popover(_ model: AppModel, now: Date) -> WorkdayPopoverView {
        WorkdayPopoverView(model: model, visibility: PopoverVisibility(), showSettingsMenu: { _ in }, fixedNow: now)
    }

    private func host(_ view: some View) -> HostedView { HostedView(NSHostingView(rootView: AnyView(view))) }
}

@MainActor
private struct HostedView {
    private let view: NSView
    private let window: NSWindow

    init(_ view: NSView) {
        self.view = view
        window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setContentSize(view.fittingSize)
    }

    /// Read from the controls: AppKit draws a switch in layers that a cached picture leaves out.
    func switches() -> [NSControl.StateValue] {
        func all(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return all(in: view).compactMap { ($0 as? NSSwitch)?.state }
    }

    func close() { window.close() }

    func settledHeight() -> CGFloat {
        settle()
        return view.fittingSize.height
    }

    func settledPixels() throws -> Data {
        settle()
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        return try XCTUnwrap(image.tiffRepresentation)
    }

    /// Shorter than the popover's own 30-second clock, which would redraw it anyway.
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        view.layoutSubtreeIfNeeded()
    }
}
