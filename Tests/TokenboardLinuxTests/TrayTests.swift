import Foundation
import TokenboardAppLogic
import XCTest

@testable import TokenboardLinuxSystem

@MainActor
final class TrayTests: XCTestCase {
    private static let watcherName = "org.kde.StatusNotifierWatcher"
    private static let watcherInterface = """
    <node><interface name="org.kde.StatusNotifierWatcher">
      <method name="RegisterStatusNotifierItem"><arg type="s" name="service" direction="in"/></method>
    </interface></node>
    """

    private var bus: TestBus!
    private var entries: [TrayMenu.Entry] = []
    private var performed: [TrayMenuCommand] = []
    private var activations: [String?] = []

    override func setUp() async throws { bus = TestBus() }
    override func tearDown() async throws { bus.stop() }

    /// As a desktop does it: the item gives its name, and everything else is read from there.
    func testADesktopFindsTheIconItsLabelAndItsMenu() async throws {
        entries = [.item("my_app", .open(.projects)), .separator, .submenu(title: "More", entries: [.item("Quit", .quit)])]
        let (watcher, desktop) = try startDesktop()
        let tray = try makeTray(desktop: "ubuntu:GNOME")
        await eventually("the icon") { tray.isShown }
        let name = try XCTUnwrap(watcher.calls.first?.arguments[0]?.string)

        let item = "org.kde.StatusNotifierItem"
        for (property, expected) in [
            ("Id", "tokenboard"), ("Status", "Active"), ("IconName", "tokenboard-dial-03-symbolic"),
            ("XAyatanaLabel", "1h 10m"), ("Title", "Tokenboard, 1 hour 10 minutes"), ("Menu", "/MenuBar"),
        ] {
            let value = try await pumping { await desktop.property(name, "/StatusNotifierItem", item, property)?.string }
            XCTAssertEqual(value, expected, property)
        }

        let layout = try await pumping {
            try await desktop.call(name, "/MenuBar", "com.canonical.dbusmenu", "GetLayout", .tuple([
                .int32(0), .int32(-1), .strings([]),
            ]))
        }
        XCTAssertEqual(layout.type, "(u(ia{sv}av))")
        let lines = try XCTUnwrap(layout[1]?[2]?.children.map(\.unboxed))
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0][1]?["label"]?.string, "my__app", "one underscore would mark a shortcut")
        XCTAssertEqual(lines[1][1]?["type"]?.string, "separator")
        XCTAssertEqual(lines[2][1]?["children-display"]?.string, "submenu")
        let quit = try XCTUnwrap(lines[2][2]?[0]?.unboxed[0]?.int32)

        _ = try await click(quit, name, desktop)
        XCTAssertEqual(performed, [.quit])
    }

    func testTheMenuIsWorkedOutOnlyWhenItIsAboutToShow() async throws {
        entries = [.item("old", .refresh)]
        let (watcher, desktop) = try startDesktop()
        let tray = try makeTray()
        await eventually("the icon") { tray.isShown }
        let name = try XCTUnwrap(watcher.calls.first?.arguments[0]?.string)
        let first = try await firstLine(name, desktop)
        XCTAssertEqual(first.label, "old")

        entries = [.item("new", .quit)]
        let unchanged = try await firstLine(name, desktop)
        XCTAssertEqual(unchanged.label, "old", "a closed menu costs nothing")
        let needsUpdate = try await aboutToShow(name, desktop)
        XCTAssertTrue(needsUpdate)
        let updated = try await firstLine(name, desktop)
        XCTAssertEqual(updated.label, "new")
        let again = try await aboutToShow(name, desktop)
        XCTAssertFalse(again)

        _ = try await click(first.id, name, desktop)
        XCTAssertEqual(performed, [], "a line that is gone does nothing, whatever took its place")
    }

    /// Every program on the session's bus can ask.
    func testAnyDepthAskedForIsAnswered() async throws {
        entries = [.submenu(title: "More", entries: [.item("Quit", .quit)])]
        let (watcher, desktop) = try startDesktop()
        let tray = try makeTray()
        await eventually("the icon") { tray.isShown }
        let name = try XCTUnwrap(watcher.calls.first?.arguments[0]?.string)
        for (depth, lines, below) in [(Int32.min, 1, 1), (-1, 1, 1), (0, 0, 0), (1, 1, 0), (Int32.max, 1, 1)] {
            let layout = try await pumping {
                try await desktop.call(name, "/MenuBar", "com.canonical.dbusmenu", "GetLayout", .tuple([
                    .int32(0), .int32(depth), .strings([]),
                ]))
            }
            let top = layout[1]?[2]?.children.map(\.unboxed) ?? []
            XCTAssertEqual(top.count, lines, "\(depth)")
            XCTAssertEqual(top.first?[2]?.children.count ?? 0, below, "\(depth)")
        }
    }

    func testAClickOpensTheAppExceptOnGnome() async throws {
        let (watcher, desktop) = try startDesktop()
        let tray = try makeTray(desktop: "KDE")
        await eventually("the icon") { tray.isShown }
        let name = try XCTUnwrap(watcher.calls.first?.arguments[0]?.string)
        let item = "org.kde.StatusNotifierItem"
        _ = try await pumping {
            _ = try await desktop.call(name, "/StatusNotifierItem", item, "ProvideXdgActivationToken", .tuple([.string("token")]))
            _ = try await desktop.call(name, "/StatusNotifierItem", item, "Activate", .tuple([.int32(1), .int32(2)]))
        }
        XCTAssertEqual(activations, ["token"])

        XCTAssertFalse(TrayItemObject.interface(opensOnClick: Desktop(current: "ubuntu:GNOME").trayClickOpensApp)
            .contains(#"name="Activate""#), "GNOME would hold the menu back to wait for a second click")
    }

    func testTheIconComesBackAfterTheShellRestarts() async throws {
        let tray = try makeTray()
        var presence: [Bool] = []
        tray.onPresenceChange = { presence.append($0) }
        XCTAssertFalse(tray.isShown, "no desktop shows tray icons yet")
        let (first, _) = try startDesktop()
        await eventually("the icon") { tray.isShown }
        XCTAssertEqual(first.calls.count, 1)
        XCTAssertEqual(presence, [true])
    }

    /// At login the desktop can be there and still be too busy to answer.
    func testTheIconIsOfferedAgainToADesktopThatWasNotReady() async throws {
        let (watcher, _) = try startDesktop(refusals: 2)
        let tray = try makeTray(retryDelays: [.milliseconds(20), .milliseconds(20), .milliseconds(20)])
        var presence: [Bool] = []
        tray.onPresenceChange = { presence.append($0) }
        await eventually("the icon") { tray.isShown }
        XCTAssertEqual(watcher.calls.count, 3)
        XCTAssertEqual(presence, [true])
        await pump(milliseconds: 100)
        XCTAssertEqual(watcher.calls.count, 3, "accepted, it is not offered again")
    }

    func testADesktopThatKeepsRefusingIsLeftAlone() async throws {
        let (watcher, _) = try startDesktop(refusals: .max)
        let tray = try makeTray(retryDelays: [.milliseconds(10), .milliseconds(10)])
        await eventually("every try") { watcher.calls.count == 3 }
        await pump(milliseconds: 100)
        XCTAssertEqual(watcher.calls.count, 3)
        XCTAssertFalse(tray.isShown)
    }

    // MARK: Helpers

    private func startDesktop(refusals: Int = 0) throws -> (FakeService, DBusConnection) {
        let connection = try bus.connect()
        let watcher = FakeService()
        watcher.refusals = refusals
        try connection.register(watcher, at: "/StatusNotifierWatcher", interface: Self.watcherInterface)
        connection.own(Self.watcherName)
        return (watcher, connection)
    }

    private func makeTray(desktop: String = "KDE", retryDelays: [Duration] = []) throws -> TrayIcon {
        try TrayIcon(
            bus: bus.connect(),
            desktop: Desktop(current: desktop),
            iconThemePath: nil,
            appearance: TrayAppearance(
                iconName: "tokenboard-dial-03-symbolic", label: "1h 10m", spoken: "Tokenboard, 1 hour 10 minutes"
            ),
            toolTip: { TrayToolTip(title: "1h 10m estimated focus", body: "3M tokens") },
            menu: { self.entries },
            onActivate: { self.activations.append($0) },
            perform: { self.performed.append($0) },
            retryDelays: retryDelays
        )
    }

    private func firstLine(_ name: String, _ desktop: DBusConnection) async throws -> (id: Int32, label: String?) {
        let layout = try await pumping {
            try await desktop.call(name, "/MenuBar", "com.canonical.dbusmenu", "GetLayout", .tuple([
                .int32(0), .int32(-1), .strings([]),
            ]))
        }
        let line = try XCTUnwrap(layout[1]?[2]?[0]?.unboxed)
        return (try XCTUnwrap(line[0]?.int32), line[1]?["label"]?.string)
    }

    private func aboutToShow(_ name: String, _ desktop: DBusConnection) async throws -> Bool {
        try await pumping {
            try await desktop.call(name, "/MenuBar", "com.canonical.dbusmenu", "AboutToShow", .tuple([.int32(0)]))
        }[0]?.bool == true
    }

    private func click(_ id: Int32, _ name: String, _ desktop: DBusConnection) async throws {
        _ = try await pumping {
            try await desktop.call(name, "/MenuBar", "com.canonical.dbusmenu", "Event", .tuple([
                .int32(id), .string("clicked"), .boxed(.int32(0)), .uint32(0),
            ]))
        }
    }
}
