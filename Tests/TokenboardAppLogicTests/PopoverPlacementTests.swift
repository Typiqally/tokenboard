import XCTest

@testable import TokenboardAppLogic

final class PopoverPlacementTests: XCTestCase {
    private typealias Area = PopoverPlacement.Area
    private typealias Point = PopoverPlacement.Point
    private let screen = Area(x: 0, y: 0, width: 1280, height: 800)
    private let belowBar = Area(x: 0, y: 32, width: 1280, height: 768)
    private let abovePanel = Area(x: 0, y: 0, width: 1280, height: 756)

    func testAClickOnTheTrayPutsItUnderThePointer() {
        let bottom = place(abovePanel, pointer: Point(x: 900, y: 780), usual: .bottom)
        XCTAssertEqual(bottom.origin(width: 360, height: 480), Point(x: 720, y: 268))
        let top = place(belowBar, pointer: Point(x: 600, y: 10), usual: .bottom)
        XCTAssertEqual(top.origin(width: 360, height: 480), Point(x: 420, y: 40), "the bar that was clicked, not the usual one")
        let left = place(Area(x: 48, y: 0, width: 1232, height: 800), pointer: Point(x: 20, y: 700), usual: .bottom)
        XCTAssertEqual(left.origin(width: 360, height: 480), Point(x: 56, y: 312))
        let right = place(Area(x: 0, y: 0, width: 1232, height: 800), pointer: Point(x: 1260, y: 300), usual: .bottom)
        XCTAssertEqual(right.origin(width: 360, height: 480), Point(x: 864, y: 60))
    }

    func testNearACornerItStaysOnTheScreen() {
        let end = place(abovePanel, pointer: Point(x: 1270, y: 790), usual: .bottom)
        XCTAssertEqual(end.origin(width: 360, height: 480), Point(x: 912, y: 268))
        let start = place(abovePanel, pointer: Point(x: 3, y: 790), usual: .bottom)
        XCTAssertEqual(start.origin(width: 360, height: 480), Point(x: 8, y: 268))
    }

    /// Wayland tells no app where the pointer is, and after a choice in the tray's menu it is on the menu.
    func testWithoutAClickOnABarItTakesTheTraysCorner() {
        for pointer in [nil, Point(x: 500, y: 300), Point(x: 5_000, y: 10)] {
            XCTAssertEqual(place(belowBar, pointer: pointer, usual: .top).origin(width: 360, height: 480), Point(x: 912, y: 40))
            XCTAssertEqual(place(abovePanel, pointer: pointer, usual: .bottom).origin(width: 360, height: 480), Point(x: 912, y: 268))
        }
    }

    func testTheUsualSideDecidesOnlyWhenItHasABar() {
        let ubuntu = Area(x: 70, y: 32, width: 1210, height: 768)
        XCTAssertEqual(place(ubuntu, usual: .top).edge, .top, "the dock is wider than the bar")
        XCTAssertEqual(place(belowBar, usual: .bottom).edge, .top, "a panel moved to the top")
        XCTAssertEqual(place(screen, usual: .bottom).edge, .bottom, "a panel that hides")
        XCTAssertEqual(place(screen, usual: .top).edge, .top)
    }

    func testABottomPopoverGrowsUpwards() {
        let placement = place(abovePanel, pointer: Point(x: 900, y: 780), usual: .bottom)
        for height in [200, 480, 700] {
            XCTAssertEqual(placement.origin(width: 360, height: height).y + height, 748)
        }
    }

    func testOneTooTallForTheScreenShowsItsTop() {
        XCTAssertEqual(place(abovePanel, usual: .bottom).origin(width: 360, height: 900), Point(x: 912, y: 8))
        XCTAssertEqual(place(belowBar, usual: .top).origin(width: 2_000, height: 900), Point(x: 8, y: 40))
    }

    func testAnOrdinaryWindowStandsInTheMiddleOfTheSameScreen() {
        XCTAssertEqual(place(abovePanel, usual: .bottom).middle(width: 360, height: 480), Point(x: 460, y: 138))
        XCTAssertEqual(place(belowBar, usual: .top).middle(width: 360, height: 480), Point(x: 460, y: 176))
        XCTAssertEqual(place(belowBar, usual: .top).middle(width: 2_000, height: 900), Point(x: 0, y: 32), "too large")
    }

    func testAScreenBesideAnotherKeepsItsOwnPlace() {
        let second = Area(x: 1280, y: -200, width: 1920, height: 1080)
        let free = Area(x: 1280, y: -200, width: 1920, height: 1036)
        let placement = PopoverPlacement(screen: second, free: free, pointer: Point(x: 3_100, y: 860), usualEdge: .bottom)
        XCTAssertEqual(placement.origin(width: 360, height: 480), Point(x: 2_832, y: 348))
    }

    private func place(_ free: Area, pointer: Point? = nil, usual: PopoverPlacement.Edge) -> PopoverPlacement {
        PopoverPlacement(screen: screen, free: free, pointer: pointer, usualEdge: usual)
    }
}
