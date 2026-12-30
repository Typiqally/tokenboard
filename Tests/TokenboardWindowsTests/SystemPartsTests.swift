import CWindowsUI
import Foundation
import TokenboardAppLogic
import TokenboardCore
import XCTest
#if os(Windows)
import WinSDK
#endif

@testable import TokenboardWindows
@testable import TokenboardWindowsSystem

@MainActor
final class SystemPartsTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "tokenboard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    // MARK: Main loop

    #if os(Windows)
    /// The two undocumented calls the app depends on. A changed Swift must fail here, not on someone's desktop.
    /// Not `async`: an async test is itself a job on the main queue, which runs one at a time.
    func testTheMainActorRunsOnWindowsLoopAndLetsItSleep() throws {
        XCTAssertNotNil(SystemEvents())
        var ran = 0
        Task { @MainActor in
            ran += 1
            try? await Task.sleep(for: .milliseconds(50))
            ran += 1
            tbw_quit(3)
        }
        XCTAssertEqual(tbw_run(), 3)
        XCTAssertEqual(ran, 2)

        // Asleep, the loop must not be woken: an unread wake-up would spin it.
        let before = processorSeconds()
        let timer = MainLoop.Timer(milliseconds: 300, tolerance: 0) { tbw_quit(0) }
        XCTAssertEqual(tbw_run(), 0)
        timer.stop()
        XCTAssertLessThan(processorSeconds() - before, 0.1, "300 ms of waiting")
    }

    private func processorSeconds() -> Double {
        var started = FILETIME(), ended = FILETIME(), kernel = FILETIME(), user = FILETIME()
        XCTAssertTrue(GetProcessTimes(GetCurrentProcess(), &started, &ended, &kernel, &user))
        return [kernel, user].map { Double(UInt64($0.dwHighDateTime) << 32 | UInt64($0.dwLowDateTime)) / 1e7 }.reduce(0, +)
    }

    /// While a menu is open Windows runs a loop of its own; tasks must go on in it.
    func testTasksGoOnWhileSomethingElseRunsTheLoop() throws {
        XCTAssertNotNil(SystemEvents())
        var ran = false
        MainLoop.post {
            Task { @MainActor in ran = true }
            for _ in 0..<100 where !ran { tbw_pump(10) }
            tbw_quit(0)
        }
        _ = tbw_run()
        XCTAssertTrue(ran)
    }

    func testThereIsOneCopyAtATime() {
        let name = "com.tokenboard.test.\(UUID().uuidString)"
        XCTAssertEqual(tbw_claim_single_instance(name, 0), 0)
        XCTAssertEqual(tbw_claim_single_instance(name, 0), 1)
    }

    func testCurlComesWithWindows() { XCTAssertNotNil(CurlChecks.system) }
    #endif

    func testMidnightIsFoundAcrossAClockChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Amsterdam"))
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 23, minute: 59)))
        XCTAssertEqual(SystemEvents.millisecondsToMidnight(from: evening, calendar: calendar), 61_000)
        // The night the clock goes back has 25 hours.
        let long = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 25)))
        XCTAssertEqual(SystemEvents.millisecondsToMidnight(from: long, calendar: calendar), (25 * 3_600 + 1) * 1_000)
    }

    func testTheLockIsToldOncePerChangeAndOnlyWhileSomeoneListens() {
        let lock = ScreenLock()
        lock.update(true)
        XCTAssertFalse(lock.isLocked)
        var changes: [Bool] = []
        lock.start { changes.append($0) }
        [true, true, false].forEach(lock.update)
        lock.stop()
        lock.update(true)
        XCTAssertEqual(changes, [true, false])
    }

    // MARK: Start with Windows

    func testStartWithWindowsIsALineInTheUsersOwnList() throws {
        let list = #"Software\Microsoft\Windows\CurrentVersion\Run"#, name = "Tokenboard test \(UUID().uuidString)"
        func line() -> String? {
            tbw_registry_text(list, name).map { text in
                defer { free(text) }
                return String(cString: text)
            }
        }
        let entry = StartupEntry(executable: URL(fileURLWithPath: "/Apps/My Tokenboard/tokenboard-app.exe"), name: name)
        defer { _ = tbw_registry_set_text(list, name, nil) }
        XCTAssertFalse(entry.isEnabled)
        entry.refresh()
        XCTAssertNil(line(), "never added on its own")
        try entry.setEnabled(true)
        XCTAssertTrue(entry.isEnabled)
        let command = try XCTUnwrap(line())
        XCTAssertTrue(command.hasPrefix("\"") && command.hasSuffix(#"\Apps\My Tokenboard\tokenboard-app.exe" --background"#), command)

        XCTAssertEqual(tbw_registry_set_text(list, name, "somewhere else"), 0)
        entry.refresh()
        XCTAssertEqual(line(), command, "it follows the program")
        try entry.setEnabled(false)
        XCTAssertFalse(entry.isEnabled)
        XCTAssertNil(line())
    }

    // MARK: Folders and files

    func testAChosenFolderIsRememberedByItsPath() throws {
        let access = PathAccess()
        let resolved = try access.resolveBookmark(access.makeBookmark(for: folder))
        XCTAssertEqual(resolved.url.path, folder.path)
        XCTAssertTrue(access.startAccessing(folder))
        XCTAssertFalse(access.startAccessing(folder.appending(path: "gone")))
        XCTAssertThrowsError(try access.resolveBookmark(Data("relative".utf8)))
    }

    func testAnInstalledCopyFindsItsFilesBesideTheProgram() throws {
        let installation = Installation(executable: folder.appending(path: "tokenboard-app.exe"))
        XCTAssertEqual(installation.pricingCatalog.lastPathComponent, "tokenboard-pricing.json")
        XCTAssertNil(installation.about, "not packaged")
        try Data(#"{"version":"1.2.3","discordApplicationID":null}"#.utf8).write(to: folder.appending(path: "about.json"))
        XCTAssertEqual(installation.about, .init(version: "1.2.3", discordApplicationID: nil))
    }

    // MARK: Notifications and the tray

    func testAClickOnANotificationSaysWhatItWasAbout() {
        XCTAssertEqual(ToastNotifier.response(to: ""), .open)
        XCTAssertEqual(ToastNotifier.response(to: "unknown"), .open)
        let kind = NotificationKind.workload(.breakDue)
        XCTAssertEqual(ToastNotifier.response(to: kind.rawValue), .action(kind))
    }

    func testTheDialIsDrawnInTheTaskbarsInkAndFillsWithTheDay() {
        func ink(_ progress: Double, isDark: Bool) -> (count: Int, isLight: Bool) {
            let pixels = DialPicture.pixels(progress: progress, size: 32, isDark: isDark)
            let strong = pixels.filter { $0 >> 24 > 200 }
            return (strong.count, strong.allSatisfy { $0 & 0xFF > 127 })
        }
        XCTAssertEqual(DialPicture.pixels(progress: 0.5, size: 16, isDark: true).count, 256)
        XCTAssertGreaterThan(ink(0.9, isDark: true).count, ink(0.1, isDark: true).count)
        XCTAssertTrue(ink(0.9, isDark: true).isLight)
        XCTAssertFalse(ink(0.9, isDark: false).isLight)
        // Windows fades the color itself; faded twice, the empty part of the ring is lost on a dark taskbar.
        let empty = DialPicture.pixels(progress: 0, size: 32, isDark: true).filter { $0 != 0 }
        XCTAssertTrue(empty.allSatisfy { $0 & 0xFFFFFF == 0xFFFFFF })
    }

    func testTheTrayMenuStartsWithWhatAClickDoes() {
        let entries = TrayCommand.entries([.item("Quit", .quit), .separator])
        XCTAssertEqual(entries.count, 5)
        guard case let .choice(open) = entries[0], case let .choice(quit) = entries[3] else { return XCTFail("\(entries)") }
        XCTAssertEqual(open.command, .tray(.open(nil)))
        XCTAssertEqual(quit.command, .settings(.quit))
    }
}
