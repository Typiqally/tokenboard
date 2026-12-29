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
        let view = NSHostingView(rootView: WorkdayPopoverView(
            model: harness.model,
            visibility: PopoverVisibility(),
            showSettingsMenu: { _ in },
            fixedNow: WorkdayFixtures.now
        ))
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        let empty = settledHeight(of: view)

        harness.model.commitState(try WorkdayFixtures.readyState())
        let ready = settledHeight(of: view)
        XCTAssertGreaterThan(ready, empty + 100, "the day, its timeline and the week appear")

        harness.model.commitState(try WorkdayFixtures.projectState())
        XCTAssertNotEqual(settledHeight(of: view), ready, "the project rows appear")
    }

    private func settledHeight(of view: NSView) -> CGFloat {
        // Shorter than the popover's own 30-second clock, which would redraw it anyway.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        view.layoutSubtreeIfNeeded()
        return view.fittingSize.height
    }
}
