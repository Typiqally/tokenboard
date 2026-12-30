import AppKit
import SwiftUI
import Foundation
import XCTest
@testable import TokenboardApp
@testable import TokenboardAppLogic
import TokenboardAppLogicTestSupport
import TokenboardCore

/// Draws at two pixels per point on any display, so the README images come out the same everywhere.
private final class RetinaWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
}

@MainActor
final class NativePresentationTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        // The app creates the shared application in main.swift before any status item exists. Status items now
        // render the dial image, which needs the window-server connection NSApplication sets up; without it a
        // headless CI runner aborts in CGSConnectionByID.
        _ = NSApplication.shared
    }

    func testPopoverLetsTheHostedViewDriveItsSizeSoContentNeverOffsets() async throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        let controller = StatusItemController(model: setup.model)

        // AppKit owns the content view's geometry; the hosting controller
        // publishes the SwiftUI frame as preferredContentSize and NSPopover
        // tracks it. Managing frames by hand shifted the content.
        XCTAssertEqual(controller.renderedSizingOptions, .preferredContentSize)
        XCTAssertFalse(controller.renderedPopoverAnimates)
        XCTAssertEqual(controller.renderedPopoverBehavior, .transient)
    }

    func testRichPopoverTogglesOnMouseDownSoASecondStatusItemClickOnlyClosesIt() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        let controller = StatusItemController(model: setup.model)

        XCTAssertEqual(
            controller.renderedStatusButtonActionMask,
            NSEvent.EventTypeMask.leftMouseDown
        )
    }

    func testRichPopoverActivatesTheAccessoryAppBeforeShowingForClickAwayDismissal() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        var activationCount = 0
        let controller = StatusItemController(
            model: setup.model,
            activateApplication: { activationCount += 1 }
        )

        _ = controller.perform(NSSelectorFromString("togglePopover"))

        XCTAssertEqual(activationCount, 1)
    }

    func testCalendarDayChangePostedOffMainThreadDoesNotCrashThePopoverObserver() async throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        var state = setup.model.state
        state.lifecycle = .ready
        setup.model.commitState(state)
        let controller = StatusItemController(model: setup.model)
        let notificationPosted = expectation(description: "calendar day change posted")

        DispatchQueue.global(qos: .userInitiated).async {
            NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
            notificationPosted.fulfill()
        }

        await fulfillment(of: [notificationPosted], timeout: 1)
        try await Task.sleep(for: .milliseconds(50))
        withExtendedLifetime(controller) {}
    }

    func testCalendarDayChangePostedOffMainThreadDoesNotCrashTheCalendarObserver() async throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        let calendarCenter = NotificationCenter()
        let delegate = AppDelegate(model: setup.model)
        delegate.observeCalendarChanges(model: setup.model, calendarCenter: calendarCenter)
        let notificationPosted = expectation(description: "calendar day change posted")

        DispatchQueue.global(qos: .userInitiated).async {
            calendarCenter.post(name: .NSCalendarDayChanged, object: nil)
            notificationPosted.fulfill()
        }

        await fulfillment(of: [notificationPosted], timeout: 1)
        try await Task.sleep(for: .milliseconds(50))
        withExtendedLifetime(delegate) {}
    }

    func testSystemZoneChangeWhileRunningMovesTheModelToTheNewZone() async throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        let calendarCenter = NotificationCenter()
        let delegate = AppDelegate(model: setup.model)
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        delegate.observeCalendarChanges(
            model: setup.model,
            calendarCenter: calendarCenter,
            currentCalendar: { tokyo }
        )
        XCTAssertNotEqual(setup.model.calendar.timeZone.identifier, "Asia/Tokyo")

        calendarCenter.post(name: .NSSystemTimeZoneDidChange, object: nil)

        for _ in 0..<100 where setup.model.calendar.timeZone.identifier != "Asia/Tokyo" {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(setup.model.calendar.timeZone.identifier, "Asia/Tokyo")
        withExtendedLifetime(delegate) {}
    }

    func testPopoverClickAwayDismissalClosesForGlobalMouseDownAndStopsAfterClose() {
        let monitorToken = NSObject()
        var registeredMask: NSEvent.EventTypeMask = []
        var registeredClick: (() -> Void)?
        var removedToken: Any?
        let monitor = GlobalMouseDownMonitor(
            install: { mask, click in
                registeredMask = mask
                registeredClick = click
                return monitorToken
            },
            remove: { removedToken = $0 }
        )
        var dismissalCount = 0
        let dismissal = PopoverClickAwayDismissal(
            monitor: monitor,
            dismiss: { dismissalCount += 1 }
        )

        dismissal.popoverDidShow()

        XCTAssertEqual(registeredMask, [.leftMouseDown, .rightMouseDown])
        XCTAssertNotNil(registeredClick)

        registeredClick?()

        XCTAssertEqual(dismissalCount, 1)

        dismissal.popoverDidClose()

        XCTAssertIdentical(removedToken as AnyObject, monitorToken)
    }

    func testStartupFailurePopoverUsesTheSameStableDismissalConfiguration() {
        let controller = StatusItemController(startupError: SyntheticStartupError())

        XCTAssertEqual(controller.renderedPopoverBehavior, .transient)
        XCTAssertEqual(
            controller.renderedStatusButtonActionMask,
            NSEvent.EventTypeMask.leftMouseDown
        )
    }

    func testTheFirstRunWindowFollowsWhatIsRequiredAndApprovesNothing() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        let controller = OnboardingWindowController(firstRun: FirstRun(model: setup.model, home: URL(filePath: "/nowhere")))
        controller.update(isRequired: true)
        XCTAssertTrue(controller.window?.isVisible == true)
        controller.update(isRequired: false)
        XCTAssertFalse(controller.window?.isVisible == true)
        XCTAssertFalse(setup.preferences.historicalImportApproved)
    }

    /// The app is not sandboxed, so a folder found without the system's picker can be remembered and read all the same.
    func testAFolderFoundWithoutThePickerCanBeReadAndIsRememberedReadOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "found-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "NativePresentationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SourceGrantStore(defaults: defaults)
        let prepared = try store.prepareGrant(url: folder, for: .codex)
        store.activate(prepared, for: .codex).close()
        store.commitBookmark(prepared, for: .codex)
        let reopened = try XCTUnwrap(store.openGrant(for: .codex))
        XCTAssertEqual(reopened.root.resolvingSymlinksInPath().path, folder.resolvingSymlinksInPath().path)
        reopened.close()
    }

    /// Ten tools would fill the menu, so only those in use are listed and the rest wait in a submenu.
    func testLogFoldersListsToolsInUseAndOffersTheOthers() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        try grant(.pi, to: setup.model)
        // Its folder was deleted: it stays in the list its alert points to.
        var published = AppPublishedState.initial()
        published.sourceHealth[.codex] = .warning(issue: .missingRoot, message: "gone")
        setup.model.commitState(published)
        let state = SettingsMenuState.make(model: setup.model, launchAtLogin: true)
        let menu = SettingsMenuBuilder { _ in }.makeMenu(state)
        let folders = try XCTUnwrap(menu.items.first { $0.title == "Log Folders" }?.submenu)

        XCTAssertEqual(folders.items.filter { !$0.isSeparatorItem }.map(\.title), [
            "Codex: Unavailable", "Choose Codex Folder…",
            "Pi: Granted", "Choose Pi Folder…", "Revoke Pi Access",
            "Add Log Folder", "Show Local Data in Finder"
        ])
        let offered = try XCTUnwrap(folders.items.first { $0.title == "Add Log Folder" }?.submenu)
        XCTAssertEqual(
            offered.items.map(\.title),
            Provider.allCases.filter { ![.codex, .pi].contains($0) }.map { "\($0.displayName)…" }
        )
    }

    /// The window is as tall as what it lists, and a long list scrolls so Show My Day stays in sight.
    /// Opt-in: set TOKENBOARD_ONBOARDING_SNAPSHOT_DIR to an existing directory to look at it.
    func testTheFirstRunWindowFitsWhatItLists() throws {
        var heights: [String: CGFloat] = [:]
        let lists: [(String, [Provider])] = [
            ("none", []), ("two", [.claudeCode, .codex]), ("all", Provider.allCases),
        ]
        for (name, found) in lists {
            let setup = try makeModel(onlineChecks: FakeGitHub())
            defer { setup.cleanup() }
            var ready = setup.model.state
            ready.lifecycle = .ready
            setup.model.commitState(ready)
            let home = URL(filePath: "/Users/someone")
            let folders = Set(found.map { home.appending(path: $0.defaultLogDirectory).path })
            let firstRun = FirstRun(model: setup.model, home: home) { folders.contains($0.path) }
            let controller = OnboardingWindowController(firstRun: firstRun)
            defer { controller.update(isRequired: false) }
            controller.present()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let window = try XCTUnwrap(controller.window), view = try XCTUnwrap(window.contentView)
            XCTAssertEqual(firstRun.tools.map(\.provider), found)
            XCTAssertEqual(view.bounds.width, OnboardingView.width, name)
            XCTAssertEqual(view.bounds.height, view.fittingSize.height, accuracy: 1, name)
            XCTAssertEqual(firstScrollView(in: view) != nil, name == "all")
            heights[name] = view.bounds.height
            guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_ONBOARDING_SNAPSHOT_DIR"] else { continue }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                window.appearance = NSAppearance(named: appearance)
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                let representation = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: representation)
                try XCTUnwrap(representation.representation(using: .png, properties: [:])).write(
                    to: URL(filePath: directory).appending(path: "onboarding-\(name)-\(appearance == .aqua ? "light" : "dark").png")
                )
            }
        }
        XCTAssertLessThan(try XCTUnwrap(heights["none"]), try XCTUnwrap(heights["two"]))
        XCTAssertLessThan(try XCTUnwrap(heights["all"]), 640, "it fits a small laptop's screen")
    }

    private func firstScrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(firstScrollView).first
    }

    private func grant(_ provider: Provider, to model: AppModel) throws {
        model.activeGrants[provider] = try ActiveSourceGrant(
            root: URL(fileURLWithPath: "/tmp/synthetic-root"), access: PresentationBookmarkAccess()
        )
    }

    func testSettingsMenuOffersEveryDurablePreferenceAsNativeItems() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        var commands: [SettingsMenuCommand] = []
        let builder = SettingsMenuBuilder { commands.append($0) }
        let state = SettingsMenuState.make(model: setup.model, launchAtLogin: true)
        let menu = builder.makeMenu(state)

        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), [
            "Menu Bar Shows", "Headline", "Tokens", "Currency", "Density Colors", "Pricing", "Online Checks", "Log Folders", "Workload",
            "Notifications", "Launch at Login", "Track projects", "Delete project detail…", "Count lines from git",
            "Share Activity on Discord", "About Tokenboard", "Quit Tokenboard",
        ])
        let menuBar = try XCTUnwrap(menu.item(withTitle: "Menu Bar Shows")?.submenu)
        XCTAssertEqual(menuBar.items.map(\.title), ["Focus Time", "Tokens", "API Equivalent"])
        XCTAssertEqual(menuBar.items.map(\.state), [.on, .off, .off])

        let currencies = try XCTUnwrap(menu.item(withTitle: "Currency")?.submenu)
        XCTAssertEqual(currencies.item(withTitle: "US Dollar (USD)")?.isEnabled, true)
        XCTAssertEqual(currencies.item(withTitle: "Euro (EUR)")?.isEnabled, false,
                       "a currency without installed exchange rates stays visible but disabled")

        XCTAssertEqual(menu.item(withTitle: "Launch at Login")?.state, .on)
        XCTAssertEqual(menu.item(withTitle: "Share Activity on Discord")?.isEnabled, false,
                       "an unconfigured build cannot share")
        XCTAssertNil(menu.item(withTitle: "Database Recovery…"))
        XCTAssertEqual(menu.item(withTitle: "Quit Tokenboard")?.keyEquivalent, "q")

        XCTAssertEqual(menu.item(withTitle: "Track projects")?.state, .off, "project tracking is opt-in")
        XCTAssertEqual(menu.item(withTitle: "Delete project detail…")?.isEnabled, true)

        let apiValue = try XCTUnwrap(menuBar.item(withTitle: "API Equivalent"))
        _ = (apiValue.target as? NSObject)?.perform(apiValue.action, with: apiValue)
        for title in ["Track projects", "Delete project detail…"] {
            let item = try XCTUnwrap(menu.item(withTitle: title))
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        XCTAssertEqual(commands, [.menuBarValue(.apiValue), .toggleProjectTracking, .deleteProjectDetail])
        XCTAssertEqual(menu.item(withTitle: "Count lines from git")?.isEnabled, false,
                       "a model without git line counting cannot turn it on")
    }

    func testSettingsMenuOffersDensityColourSchemesWithSwatchesAndSendsTheChoice() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        var commands: [SettingsMenuCommand] = []
        var state = SettingsMenuState.make(model: setup.model, launchAtLogin: false)
        XCTAssertEqual(state.densityColors, .aurora, "the approved ramp is the default")
        state.densityColors = .ocean
        let builder = SettingsMenuBuilder { commands.append($0) }
        let menu = builder.makeMenu(state)
        let parent = try XCTUnwrap(menu.item(withTitle: "Density Colors"))
        let schemes = try XCTUnwrap(parent.submenu)

        XCTAssertEqual(parent.badge?.stringValue, "Ocean")
        XCTAssertEqual(schemes.items.map(\.title), ["Aurora", "Ember", "Ocean", "Graphite"])
        XCTAssertEqual(schemes.items.map(\.state), [.off, .off, .on, .off])
        XCTAssertTrue(schemes.items.allSatisfy { $0.image != nil && $0.isEnabled })
        let ember = try XCTUnwrap(schemes.item(withTitle: "Ember"))
        _ = (ember.target as? NSObject)?.perform(ember.action, with: ember)
        XCTAssertEqual(commands, [.densityColors(.ember)])
    }

    func testChoosingTheHeadlinePersistsPublishesAndLeavesTheMenuBarAlone() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        var commands: [SettingsMenuCommand] = []
        let builder = SettingsMenuBuilder { commands.append($0) }
        let menu = builder.makeMenu(SettingsMenuState.make(model: setup.model, launchAtLogin: false))
        let parent = try XCTUnwrap(menu.item(withTitle: "Headline"))
        XCTAssertEqual(parent.badge?.stringValue, "Focus Time")
        XCTAssertEqual(parent.submenu?.items.map(\.title), ["Focus Time", "Tokens"])
        XCTAssertEqual(parent.submenu?.items.map(\.state), [.on, .off])
        let tokens = try XCTUnwrap(parent.submenu?.item(withTitle: "Tokens"))
        _ = (tokens.target as? NSObject)?.perform(tokens.action, with: tokens)
        XCTAssertEqual(commands, [.headline(.tokens)])

        setup.model.select(headlineValue: .tokens)

        XCTAssertEqual(setup.model.state.headlineValue, .tokens)
        XCTAssertEqual(setup.preferences.headlineValue, .tokens)
        XCTAssertEqual(setup.model.menuBarValue, .focusTime)
        XCTAssertEqual(SettingsMenuState.make(model: setup.model, launchAtLogin: false).headline, .tokens)
    }

    func testChoosingADensityColourSchemePersistsAndPublishes() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        XCTAssertEqual(setup.model.state.densityColorScheme, .aurora)

        setup.model.select(densityColorScheme: .graphite)

        XCTAssertEqual(setup.model.state.densityColorScheme, .graphite)
        XCTAssertEqual(setup.preferences.densityColorScheme, .graphite)
        XCTAssertEqual(SettingsMenuState.make(model: setup.model, launchAtLogin: false).densityColors, .graphite)
    }

    func testSettingsMenuChecksCountLinesFromGitAndSendsItsToggle() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        var commands: [SettingsMenuCommand] = []
        var state = SettingsMenuState.make(model: setup.model, launchAtLogin: false)
        state.gitLineCounting = true
        state.gitLineCountingAvailable = true
        let builder = SettingsMenuBuilder { commands.append($0) }
        let menu = builder.makeMenu(state)
        let item = try XCTUnwrap(menu.item(withTitle: "Count lines from git"))

        _ = (item.target as? NSObject)?.perform(item.action, with: item)

        XCTAssertEqual(item.state, .on)
        XCTAssertTrue(item.isEnabled)
        XCTAssertEqual(commands, [.toggleGitLineCounting])
    }

    func testSettingsMenuChecksTrackProjectsAndLocksItDuringRecovery() async throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        let tracking = SettingsMenuState(
            copying: SettingsMenuState.make(model: setup.model, launchAtLogin: false),
            projectTracking: true,
            isLocked: false
        )
        var menu = SettingsMenuBuilder { _ in }.makeMenu(tracking)
        XCTAssertEqual(menu.item(withTitle: "Track projects")?.state, .on)

        menu = SettingsMenuBuilder { _ in }.makeMenu(SettingsMenuState(copying: tracking, projectTracking: true, isLocked: true))
        XCTAssertEqual(menu.item(withTitle: "Track projects")?.isEnabled, false)
        XCTAssertEqual(menu.item(withTitle: "Delete project detail…")?.isEnabled, false)
        XCTAssertTrue(ProjectDetailDeletionPrompt.message.contains("Token totals, focus, and pricing are kept"))
        XCTAssertTrue(ProjectDetailDeletionPrompt.message.contains("Recovery backups"))
    }

    func testSettingsMenuOffersRecoveryOnlyWhenTheDatabaseNeedsIt() throws {
        let setup = try makeModel()
        defer { setup.cleanup() }
        var state = setup.model.state
        state.health = state.health.replacing(database: .recoveryRequired(message: "damaged"))
        setup.model.commitState(state)

        let menu = SettingsMenuBuilder { _ in }.makeMenu(
            SettingsMenuState.make(model: setup.model, launchAtLogin: false)
        )
        XCTAssertNotNil(menu.item(withTitle: "Database Recovery…"))
        XCTAssertEqual(menu.item(withTitle: "Launch at Login")?.state, .off)
    }

    func testLogosLoadAsVectorImages() {
        XCTAssertNotNil(ModelLogoView.image(for: .claude))
        XCTAssertEqual(ModelLogoView.image(for: .openAI)?.isTemplate, true, "follows the label colour")
        XCTAssertEqual(ModelLogoView.image(for: .claude)?.isTemplate, false, "keeps its brand colour")
        XCTAssertNil(ModelLogoView.image(for: .other))
    }

    func testOnlineChecksMenuShowsTheChoicesAndSendsCommands() throws {
        var commands: [SettingsMenuCommand] = []
        let builder = SettingsMenuBuilder { commands.append($0) }
        let item = builder.makeItem(SettingsMenu.onlineChecks(OnlineChecksMenuState(
            settings: OnlineCheckSettings(updatesPrices: true, checksForNewVersions: false),
            canChange: true, canCheckNow: true, status: "Not checked yet"
        )))
        let menu = try XCTUnwrap(item.submenu)
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), [
            "About once a day, from Tokenboard’s GitHub page", "Sends nothing about you or your usage",
            "Update Prices", "Check for New Versions", "Not checked yet", "Check Now",
        ])
        XCTAssertEqual(menu.item(withTitle: "Update Prices")?.state, .on)
        XCTAssertEqual(menu.item(withTitle: "Check for New Versions")?.state, .off)
        for title in ["Update Prices", "Check for New Versions", "Check Now"] {
            let item = try XCTUnwrap(menu.item(withTitle: title))
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        XCTAssertEqual(commands, [.online(.togglePrices), .online(.toggleNewVersions), .online(.checkNow)])
        withExtendedLifetime(builder) {}
    }

    func testEveryProjectColourSlotHasAColour() {
        XCTAssertEqual(WorkdayProjectPalette.colors.count, WorkdayPopoverPresentation.projectColorSlotCount)
    }

    func testMenuBarGlyphIsAnEighteenPointTemplate() {
        let image = TokenboardMark.menuBarImage(progress: 0.5)
        XCTAssertTrue(image.isTemplate)
        XCTAssertEqual(image.size, NSSize(width: 18, height: 18))
        XCTAssertNotNil(TokenboardMark.pngData(pixels: 128))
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


    /// Renders the real popover with fixture data for visual review against the approved mockup.
    /// Opt-in: set TOKENBOARD_POPOVER_SNAPSHOT_DIR to an existing directory.
    func testRenderPopoverSnapshotsForDesignReview() throws {
        guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_POPOVER_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TOKENBOARD_POPOVER_SNAPSHOT_DIR to render popover snapshots")
        }
        let setup = try makeModel(calendar: WorkdayFixtures.calendar)
        defer { setup.cleanup() }
        for (variant, state) in [
            ("", try WorkdayFixtures.readyState()),
            ("-projects", try WorkdayFixtures.projectState()),
        ] {
        setup.model.commitState(state)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let view = NSHostingView(rootView: WorkdayPopoverView(
                model: setup.model,
                visibility: PopoverVisibility(),
                showSettingsMenu: { _ in }
            ))
            view.appearance = NSAppearance(named: appearance)
            let size = view.fittingSize
            view.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearance)
            window.backgroundColor = appearance == .darkAqua
                ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.93, alpha: 1)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let representation = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: representation)
            let data = try XCTUnwrap(representation.representation(using: .png, properties: [:]))
            let name = "popover\(variant)-\(appearance == .darkAqua ? "dark" : "light").png"
            try data.write(to: URL(fileURLWithPath: directory).appending(path: name))
        }
        }
    }

    /// Clicks through the popover the way a person does. Each page is told apart by its height.
    func testRowsOpenTheirPageAndBackReturnsToTheFrontPage() async throws {
        let setup = try makeModel(calendar: ReadmeScreenshotFixture.calendar)
        defer { setup.cleanup() }
        setup.model.commitState(try ReadmeScreenshotFixture.state())
        await setup.model.workload.historyDidLoad(
            try ReadmeScreenshotFixture.workloadHistory(), calendar: ReadmeScreenshotFixture.calendar
        ).value
        let visibility = PopoverVisibility()
        visibility.isPresented = true
        let view = NSHostingView(rootView: WorkdayPopoverView(
            model: setup.model, visibility: visibility, showSettingsMenu: { _ in }, fixedNow: ReadmeScreenshotFixture.now
        ))
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        // SwiftUI only handles clicks in an ordered window; far off screen, nobody sees it.
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func settle() async throws {
            try await Task.sleep(for: .milliseconds(150))
            window.setContentSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
        }
        /// `y` counts down from the top, or up from the bottom when negative.
        func click(x: CGFloat, y: CGFloat) async throws {
            let point = NSPoint(x: x, y: y < 0 ? -y : view.bounds.height - y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )))
            }
            try await settle()
        }
        try await settle()
        let front = view.fittingSize.height

        // The four rows from the bottom up, then the timeline.
        var heights: Set<CGFloat> = [front]
        for (name, y) in [("week", -30), ("output", -70), ("projects", -110), ("usage", -150), ("pace", 190)] as [(String, CGFloat)] {
            try await click(x: 150, y: y)
            let page = view.fittingSize.height
            XCTAssertTrue(heights.insert(page).inserted, "\(name) shows a page of its own (\(page) pt)")
            try await click(x: 25, y: 25)
            XCTAssertEqual(view.fittingSize.height, front, "back from \(name)")
        }

        // Closing on a page starts the next opening at the front.
        try await click(x: 150, y: -30)
        XCTAssertNotEqual(view.fittingSize.height, front)
        visibility.isPresented = false
        try await settle()
        XCTAssertEqual(view.fittingSize.height, front)
    }

    /// Renders the README screenshots from `ReadmeScreenshotFixture`'s synthetic week.
    /// Opt-in: set TOKENBOARD_README_SNAPSHOT_DIR to an existing directory, such as `docs/images`.
    func testRenderReadmeScreenshots() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_README_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TOKENBOARD_README_SNAPSHOT_DIR to render the README screenshots")
        }
        let setup = try makeModel(calendar: ReadmeScreenshotFixture.calendar)
        defer { setup.cleanup() }
        setup.model.commitState(try ReadmeScreenshotFixture.state())
        await setup.model.workload.historyDidLoad(
            try ReadmeScreenshotFixture.workloadHistory(), calendar: ReadmeScreenshotFixture.calendar
        ).value
        for page in [nil, PopoverPage.week] {
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = NSHostingView(rootView: WorkdayPopoverView(
                    model: setup.model,
                    visibility: PopoverVisibility(),
                    showSettingsMenu: { _ in },
                    fixedNow: ReadmeScreenshotFixture.now,
                    initialPage: page
                ))
                view.appearance = NSAppearance(named: appearance)
                view.frame = NSRect(origin: .zero, size: view.fittingSize)
                let window = RetinaWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.backgroundColor = appearance == .darkAqua
                    ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.93, alpha: 1)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(300))
                // Always two pixels per point, whichever display the render runs on.
                let representation = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
                representation.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: representation)
                let data = try XCTUnwrap(representation.representation(using: .png, properties: [:]))
                let name = "popover-\(page.map { "\($0)" } ?? "today")-\(appearance == .darkAqua ? "dark" : "light").png"
                try data.write(to: URL(fileURLWithPath: directory).appending(path: name))
            }
        }
    }

    /// Renders the Usage page over the README fixture's day: priced, unpriced, partly priced, free and folded
    /// models, and the Projects page without tracking. Opt-in: set TOKENBOARD_POPOVER_SNAPSHOT_DIR to an existing directory.
    func testRenderModelSplitForDesignReview() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TOKENBOARD_POPOVER_SNAPSHOT_DIR"] else {
            throw XCTSkip("set TOKENBOARD_POPOVER_SNAPSHOT_DIR to render popover snapshots")
        }
        let model = ReadmeScreenshotFixture.model
        let usual = [
            model(.claudeCode, "claude-opus-5-5", 214_306_118, "61.40", 0),
            model(.codex, "gpt-6.3-astra", 71_920_455, "12.90", 0),
            model(.claudeCode, "claude-opus-5-6", 18_404_212, "0", 18_404_212),
            model(.claudeCode, "claude-haiku-5-5", 7_817_118, "2.50", 0),
        ]
        let many = [
            model(.claudeCode, "claude-opus-5-5", 168_220_400, "48.20", 0),
            model(.codex, "gpt-6.3-astra", 61_904_118, "11.10", 0),
            model(.claudeCode, "claude-haiku-4-5-20251001", 34_118_052, "4.30", 0),
            model(.codex, "gpt-5.1-codex-max", 21_770_900, "1.95", 6_300_000),
            model(.claudeCode, "claude-sonnet-5-5", 12_210_000, "3.05", 0),
            model(.codex, "mystery-model", 8_400_000, "0", 8_400_000),
            model(.codex, "gpt-oss-20b", 4_120_000, "0", 0),
            model(.claudeCode, "claude-opus-5-6", 1_704_433, "0", 1_704_433),
        ]
        let setup = try makeModel(calendar: ReadmeScreenshotFixture.calendar)
        defer { setup.cleanup() }
        for (name, models, page) in [
            ("usual", usual, PopoverPage.usage), ("many", many, .usage), ("projects-off", usual, .projects),
            ("unknown", [model(.codex, "mystery-model", 312_447_903, "0", 312_447_903)], .usage),
        ] {
            setup.model.commitState(try ReadmeScreenshotFixture.state(
                todayModels: models, tracksProjects: name != "projects-off"
            ))
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = NSHostingView(rootView: WorkdayPopoverView(
                    model: setup.model,
                    visibility: PopoverVisibility(),
                    showSettingsMenu: { _ in },
                    fixedNow: ReadmeScreenshotFixture.now,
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
                let suffix = appearance == .darkAqua ? "dark" : "light"
                try data.write(to: URL(fileURLWithPath: directory).appending(path: "models-\(name)-\(suffix).png"))
            }
        }
    }

    private func makeModel(
        calendar: Calendar = .current,
        onlineChecks: (any OnlineCheckFetching)? = nil
    ) throws -> (model: AppModel, preferences: AppPreferences, cleanup: () -> Void) {
        let suite = "NativePresentationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let preferences = AppPreferences(defaults: defaults)
        let model = AppModel(
            ledger: PresentationLedger(),
            queryService: PresentationQuery(),
            coordinator: PresentationCoordinator(),
            pricingInbox: PresentationInbox(),
            grantStore: SourceGrantStore(defaults: defaults, bookmarkAccess: PresentationBookmarkAccess()),
            preferences: preferences,
            bundledCatalogData: Data(),
            applicationPaths: ApplicationPaths(
                root: URL(fileURLWithPath: "/tmp/\(suite)-support", isDirectory: true)
            ),
            onlineChecks: onlineChecks,
            calendar: calendar
        )
        return (model, preferences, { defaults.removePersistentDomain(forName: suite) })
    }

    private func historySnapshot(tokenTotal: Int64) -> UsageHistorySnapshot {
        let interval = DateInterval(start: .distantPast, duration: 1)
        return UsageHistorySnapshot(
            range: .today,
            provider: nil,
            currentInterval: interval,
            previousInterval: interval,
            points: [],
            comparison: UsageComparison(
                currentTokenTotal: tokenTotal,
                previousTokenTotal: 0,
                tokenDelta: tokenTotal,
                percentChange: nil
            ),
            breakdown: UsageBreakdown(
                tokenTotal: tokenTotal,
                knownAPIEquivalentUSD: 0,
                unpricedTokens: 0,
                exchangeRates: nil,
                providers: [],
                models: [],
                tokenTypes: []
            )
        )
    }
}

private struct SyntheticStartupError: Error {}

private actor PresentationLedger: AppLedgerRuntime {
    func migrate() {}
    func integrityCheck() {}
    func latestAppliedPricingCatalogJSON() -> Data? { Data() }
    func applyPricingCatalog(
        _ catalog: ValidatedPricingCatalog,
        canonicalJSON: Data,
        origin: String,
        validationSummary: String
    ) {}
    func pricingSnapshot() -> PricingSnapshot {
        PricingSnapshot(catalogIDs: [], rates: [], aliases: [])
    }
    func usageRows(in interval: DateInterval?, calendar: Calendar) -> [DailyUsageRow] { [] }
    func skippedRecordCount() -> Int { 0 }
    func skippedRecordCountsByProvider() -> [Provider: Int] { [:] }
    func shutdown() {}
}

private actor PresentationQuery: AppUsageQuerying {
    func summary(period: CalendarPeriod, now: Date, calendar: Calendar, tokenScope: UsageTokenScope) -> UsageSummary {
        UsageSummary(period: period, tokenTotal: 0, knownAPIEquivalentUSD: 0, unpricedTokens: 0)
    }
}

private actor PresentationCoordinator: AppIngestionCoordinating {
    func results() -> AsyncStream<IngestionBatchResult> {
        AsyncStream { _ in }
    }
    func start(roots: [Provider: URL]) throws -> IngestionBatchResult {
        IngestionBatchResult(runID: 1, sequence: 1, scope: .inventory, providers: [:])
    }
    func startMonitoring(roots: [Provider: URL]) throws -> IngestionBatchResult {
        try start(roots: roots)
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
    func replaceSource(
        _ provider: Provider,
        with root: URL,
        roots: [Provider: URL]
    ) -> IngestionBatchResult {
        IngestionBatchResult(runID: 2, sequence: 1, scope: .inventory, providers: [:])
    }
    func revokeSource(_ provider: Provider, remainingRoots: [Provider: URL]) -> UInt64? {
        remainingRoots.isEmpty ? nil : 2
    }
    func stop() {}
}

private actor PresentationInbox: AppPricingInboxWatching {
    func installPublishedCatalog(_ data: Data, now: Date) -> PublishedCatalogResult { .alreadyCurrent }

    func start() {}
    func quiesce() {}
    func stop() {}
    func status() -> PricingCatalogStatus? { nil }
    func updates() -> AsyncStream<PricingCatalogStatus> { AsyncStream { $0.finish() } }
    func exportCurrentSnapshot() {}
}

private final class PresentationBookmarkAccess: SourceBookmarkAccessing, @unchecked Sendable {
    func makeBookmark(for url: URL) -> Data { Data() }
    func resolveBookmark(_ data: Data) -> ResolvedSourceBookmark {
        ResolvedSourceBookmark(url: URL(fileURLWithPath: "/tmp"), isStale: false)
    }
    func startAccessing(_ url: URL) -> Bool { true }
    func stopAccessing(_ url: URL) {}
}

private extension SettingsMenuState {
    init(copying state: SettingsMenuState, projectTracking: Bool, isLocked: Bool) {
        self.init(
            menuBarValue: state.menuBarValue,
            tokenScope: state.tokenScope,
            currencies: state.currencies,
            pricingStatus: state.pricingStatus,
            unpricedModels: state.unpricedModels,
            sources: state.sources,
            canChangeSources: state.canChangeSources,
            launchAtLogin: state.launchAtLogin,
            projectTracking: projectTracking,
            discordEnabled: state.discordEnabled,
            discordAvailable: state.discordAvailable,
            discordStatus: state.discordStatus,
            offersDiscordRetry: state.offersDiscordRetry,
            needsDatabaseRecovery: state.needsDatabaseRecovery,
            isLocked: isLocked
        )
    }
}
