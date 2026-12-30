import CGtk
import Foundation
import TokenboardAppLogic
import TokenboardCore
import XCTest

@testable import TokenboardLinuxSystem

@MainActor
final class SystemPartsTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "tokenboard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    // MARK: Main loop

    /// The two undocumented calls the app depends on. A changed Swift must fail here, not on someone's desktop.
    /// Not `async`: an async test is itself a job on the main queue, which runs one at a time.
    func testTheMainActorRunsOnGLibsLoopAndLetsItSleep() throws {
        MainLoop.serveMainQueue()
        let loop = g_main_loop_new(nil, 0)
        var ran = 0
        Task { @MainActor in
            ran += 1
            try? await Task.sleep(for: .milliseconds(50))
            ran += 1
            g_main_loop_quit(loop)
        }
        g_main_loop_run(loop)
        XCTAssertEqual(ran, 2)

        // Asleep, the loop must not be woken: an unread wake-up would spin it.
        var before = timespec(), after = timespec()
        _ = g_timeout_add(300, { data in
            g_main_loop_quit(OpaquePointer(data))
            return 0
        }, gpointer(loop))
        clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &before)
        g_main_loop_run(loop)
        clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &after)
        let busy = Double(after.tv_sec - before.tv_sec) + Double(after.tv_nsec - before.tv_nsec) / 1e9
        XCTAssertLessThan(busy, 0.1, "300 ms of waiting")
        g_main_loop_unref(loop)
    }

    func testMidnightIsFoundAcrossAClockChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Amsterdam"))
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 23, minute: 59)))
        XCTAssertEqual(SystemEvents.secondsToMidnight(from: evening, calendar: calendar), 61)
        // The night the clock goes back has 25 hours.
        let long = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 25)))
        XCTAssertEqual(SystemEvents.secondsToMidnight(from: long, calendar: calendar), 25 * 3_600 + 1)
    }

    // MARK: Notifications

    func testANotificationIsShownReplacedAndAnswered() async throws {
        let bus = TestBus()
        defer { bus.stop() }
        let name = "org.freedesktop.Notifications", path = "/org/freedesktop/Notifications"
        let desktop = try bus.connect()
        let service = FakeService()
        service.answers = [
            "GetCapabilities": .tuple([.strings(["actions", "body-markup"])]),
            "Notify": .tuple([.uint32(7)]),
        ]
        try desktop.register(service, at: path, interface: """
        <node><interface name="\(name)">
          <method name="GetCapabilities"><arg type="as" direction="out"/></method>
          <method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/>
            <arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/>
            <arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/></method>
          <method name="CloseNotification"><arg type="u" direction="in"/></method>
        </interface></node>
        """)
        desktop.own(name)
        let notifier = DesktopNotifier(bus: try bus.connect())
        var responses: [NotificationResponse] = []
        notifier.setResponseHandler { responses.append($0) }
        let content = NotificationContent(
            identifier: "break", kind: .workload(.breakDue), title: "Time for a short break", body: "2h & <more>"
        )

        let delivered = try await pumping { await notifier.deliver(content) }
        XCTAssertTrue(delivered)
        let sent = try XCTUnwrap(service.calls.last?.arguments)
        XCTAssertEqual(sent[1]?.uint32, 0)
        XCTAssertEqual(sent[4]?.string, "2h &amp; &lt;more&gt;", "never read as markup")
        XCTAssertEqual(sent[5]?.children.compactMap(\.string), [
            "default", "Open Tokenboard", "workload.\(WorkloadNudgeKind.breakDue.rawValue)", "Snooze 30 min",
        ])
        _ = try await pumping { await notifier.deliver(content) }
        XCTAssertEqual(service.calls.last?.arguments[1]?.uint32, 7, "the same notification takes its own place")

        for action in ["default", "workload.\(WorkloadNudgeKind.breakDue.rawValue)"] {
            desktop.emit("ActionInvoked", interface: name, path: path, .tuple([.uint32(7), .string(action)]))
        }
        await eventually("the answers") { responses.count == 2 }
        XCTAssertEqual(responses, [.open, .action(.workload(.breakDue))])

        try await pumping { await notifier.withdrawAll() }
        XCTAssertEqual(service.calls.last?.method, "CloseNotification")
        XCTAssertEqual(service.calls.last?.arguments[0]?.uint32, 7)
        let count = service.calls.count
        try await pumping { await notifier.withdrawAll() }
        XCTAssertEqual(service.calls.count, count, "nothing is left to take down")
    }

    func testWithoutANotificationServiceNothingCountsAsDelivered() async throws {
        let bus = TestBus()
        defer { bus.stop() }
        let notifier = DesktopNotifier(bus: try bus.connect())
        let permission = try await pumping { await notifier.permission() }
        XCTAssertEqual(permission, .denied)
        let delivered = try await pumping {
            await notifier.deliver(NotificationContent(identifier: "x", kind: .alert(.weeklyInsight), title: "", body: ""))
        }
        XCTAssertFalse(delivered)
    }

    // MARK: Screen lock

    func testTheLockIsReadAtTheStartAndFollowed() async throws {
        let bus = TestBus()
        defer { bus.stop() }
        let service = "org.freedesktop.login1", session = "/org/freedesktop/login1/session/_31"
        let system = try bus.connect()
        let manager = FakeService(), object = FakeService()
        manager.answers = ["GetSession": .tuple([.objectPath(session)])]
        object.properties = ["LockedHint": .bool(true)]
        try system.register(manager, at: "/org/freedesktop/login1", interface: """
        <node><interface name="org.freedesktop.login1.Manager"><method name="GetSession">
          <arg type="s" direction="in"/><arg type="o" direction="out"/></method></interface></node>
        """)
        try system.register(object, at: session, interface: """
        <node><interface name="org.freedesktop.login1.Session"><property name="LockedHint" type="b" access="read"/>
        </interface></node>
        """)
        system.own(service)
        let monitor = SessionLockMonitor(bus: try bus.connect(), environment: ["XDG_SESSION_ID": "1"])
        var changes: [Bool] = []
        monitor.start { changes.append($0) }
        await eventually("the first state") { changes == [true] }
        XCTAssertTrue(monitor.isLocked)
        system.emit("PropertiesChanged", interface: "org.freedesktop.DBus.Properties", path: session, .tuple([
            .string("org.freedesktop.login1.Session"), .properties(["LockedHint": .bool(false)]), .strings([]),
        ]))
        await eventually("the change") { changes == [true, false] }
        XCTAssertFalse(monitor.isLocked)
    }

    // MARK: Start at Login

    func testStartAtLoginIsAFileTheDesktopReads() throws {
        let entry = AutostartEntry(
            executable: URL(fileURLWithPath: #"/opt/my "apps"/100% $HOME/tokenboard-app"#), configuration: folder
        )
        let file = folder.appending(path: "autostart/com.tokenboard.Tokenboard.desktop")
        XCTAssertFalse(entry.isEnabled)
        try entry.setEnabled(true)
        XCTAssertTrue(entry.isEnabled)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains(#"Exec="/opt/my \\"apps\\"/100%% \\$HOME/tokenboard-app" --background"#), text)

        try Data((text + "Hidden=true\n").utf8).write(to: file)
        XCTAssertFalse(entry.isEnabled, "turned off in the desktop's own settings")
        try entry.setEnabled(false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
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

    func testAnInstalledCopyFindsItsFilesAndKnowsWhetherItsIconsAreFound() {
        let system = Installation(executable: URL(fileURLWithPath: "/usr/bin/tokenboard-app"))
        XCTAssertEqual(system.pricingCatalog.path, "/usr/share/tokenboard-app/tokenboard-pricing.json")
        XCTAssertNil(system.iconThemePath(searched: ["/usr/local/share", "/usr/share/"]))
        let unpacked = Installation(executable: URL(fileURLWithPath: "/opt/tokenboard/bin/tokenboard-app"))
        XCTAssertEqual(unpacked.iconThemePath(searched: ["/usr/share"]), "/opt/tokenboard/share/icons")
        XCTAssertNil(unpacked.about, "not packaged")
    }

    // MARK: GitHub

    func testTheChecksAskFixedAddressesAndRefuseEverythingButAPlainAnswer() async throws {
        let runner = FakeRunner()
        let checks = try XCTUnwrap(GitHubChecks(
            curl: URL(fileURLWithPath: "/bin/true"), runner: runner,
            environment: ["HOME": "/home/someone", "HTTPS_PROXY": "http://proxy"]
        ))
        runner.outcome = .exited(status: 0, output: Data(#"{"tag_name":"v0.11.0"}200"#.utf8))
        let release = try await checks.latestRelease()
        XCTAssertEqual(release, ReleaseVersion("0.11.0"))
        let request = try XCTUnwrap(runner.requests.last)
        XCTAssertEqual(request.arguments.first, "--disable", "the user's own curl settings stay out of it")
        XCTAssertEqual(request.arguments.suffix(2), ["--url", PublishedRelease.url.absoluteString])
        XCTAssertFalse(request.arguments.contains("--location"))
        XCTAssertEqual(request.environment, ["HTTPS_PROXY": "http://proxy"])

        for (outcome, error) in [
            (ProcessOutcome.exited(status: 0, output: Data("moved301".utf8)), GitHubCheckError.unexpectedStatus(301)),
            (.exited(status: 6, output: Data("000".utf8)), .unexpectedStatus(0)),
            (.exited(status: 63, output: Data("200".utf8)), .tooLarge),
            (.outputLimitExceeded, .tooLarge),
            (.timedOut, .unexpectedStatus(nil)),
            (.exited(status: 0, output: Data("not json200".utf8)), .unreadableRelease),
        ] {
            runner.outcome = outcome
            await assertThrows(error) { try await checks.latestRelease() }
        }
        XCTAssertNil(GitHubChecks(curl: folder.appending(path: "curl")), "unavailable without curl")
    }

    private func assertThrows(_ expected: GitHubCheckError, _ body: () async throws -> ReleaseVersion) async {
        do {
            _ = try await body()
            XCTFail("expected \(expected)")
        } catch {
            XCTAssertEqual(error as? GitHubCheckError, expected)
        }
    }
}

private final class FakeRunner: ProcessRunning, @unchecked Sendable {
    var outcome = ProcessOutcome.launchFailed
    private(set) var requests: [ProcessRequest] = []

    func run(_ request: ProcessRequest) async -> ProcessOutcome {
        requests.append(request)
        return outcome
    }
}
