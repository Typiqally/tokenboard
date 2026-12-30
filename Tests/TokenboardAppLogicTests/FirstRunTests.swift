import Foundation
import TokenboardAppLogicTestSupport
import TokenboardCore
import XCTest

@testable import TokenboardAppLogic

/// The first-run screen over a real ledger and reader, in a made-up home folder.
@MainActor
final class FirstRunTests: XCTestCase {
    private var folder: URL!
    private var home: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private var model: AppModel!
    private var access: FolderAccess!
    private var picker: Picker!
    private var github: FakeGitHub!
    private var firstRun: FirstRun!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "first-run-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        home = folder.appending(path: "home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        suite = "FirstRunTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        access = FolderAccess()
        picker = Picker()
        github = FakeGitHub()
        let services = try AppServices(
            paths: ApplicationPaths(root: folder.appending(path: "data")),
            bundledCatalog: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appending(path: "../../Resources/tokenboard-pricing.json")
        )
        model = AppModel(
            ledger: services.ledger, queryService: services.queryService, coordinator: services.coordinator,
            pricingInbox: services.pricingInbox,
            grantStore: SourceGrantStore(defaults: defaults, bookmarkAccess: access),
            preferences: AppPreferences(defaults: defaults), bundledCatalogData: services.bundledCatalogData,
            applicationPaths: services.paths, onlineChecks: github, sourcePicker: picker
        )
        firstRun = FirstRun(model: model, home: home)
    }

    override func tearDown() async throws {
        _ = await model?.shutdown()
        if let suite { defaults?.removePersistentDomain(forName: suite) }
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testListsTheToolsWhoseFolderExistsSwitchedOnAndOpensNone() async throws {
        try addLog(.codex)
        try addLog(.claudeCode)
        // A file where a folder belongs is not a tool.
        try FileManager.default.createDirectory(at: home.appending(path: ".gemini"), withIntermediateDirectories: true)
        try Data().write(to: home.appending(path: ".gemini/tmp"))
        await model.start()
        firstRun.look()

        XCTAssertTrue(model.onboardingRequired)
        XCTAssertEqual(firstRun.tools.map(\.provider), [.claudeCode, .codex])
        XCTAssertEqual(firstRun.tools.map(\.folder), ["~/.claude/projects", "~/.codex/sessions"])
        XCTAssertTrue(firstRun.tools.allSatisfy(\.isOn))
        XCTAssertEqual(firstRun.headline, "Found 2 tools")
        XCTAssertTrue(firstRun.canStart)
        XCTAssertEqual(access.opened, [], "looking is not reading")
        XCTAssertEqual(github.requests, [])
    }

    func testStartReadsOnlyTheToolsThatAreOn() async throws {
        try addLog(.claudeCode)
        try addLog(.codex)
        await model.start()
        firstRun.look()
        firstRun.set(.codex, isOn: false)
        await firstRun.start()

        XCTAssertFalse(model.onboardingRequired)
        XCTAssertTrue(model.preferences.historicalImportApproved)
        XCTAssertEqual(model.state.grantedProviders, [.claudeCode])
        XCTAssertEqual(model.sourceFileCounts, [.claudeCode: 1])
        XCTAssertEqual(access.opened, [root(.claudeCode)])
        XCTAssertFalse(firstRun.isStarting)
        XCTAssertNil(firstRun.problem)
    }

    func testNothingFoundAsksForAFolderAndFindsAToolUsedSince() async throws {
        await model.start()
        firstRun.look()
        XCTAssertEqual(firstRun.headline, "No logs found yet")
        XCTAssertEqual(firstRun.addFolderTitle, "Choose a folder…")
        XCTAssertFalse(firstRun.canStart)

        try addLog(.pi)
        firstRun.look()
        XCTAssertEqual(firstRun.headline, "Found one tool")
        XCTAssertEqual(firstRun.addFolderTitle, "Add another folder…")
        XCTAssertTrue(firstRun.canStart)
    }

    func testLookingAgainKeepsWhatTheUserSwitchedAndPicked() async throws {
        try addLog(.claudeCode)
        let elsewhere = folder.appending(path: "elsewhere/codex")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        await model.start()
        firstRun.look()
        firstRun.set(.claudeCode, isOn: false)
        picker.answer = elsewhere
        await firstRun.chooseFolder(for: .codex)
        XCTAssertEqual(access.opened, [], "picking is not reading")
        try addLog(.codex)
        firstRun.look()

        XCTAssertEqual(firstRun.tools.map(\.provider), [.claudeCode, .codex])
        XCTAssertEqual(firstRun.tools.map(\.isOn), [false, true])
        XCTAssertEqual(firstRun.tools[1].root, elsewhere.standardizedFileURL)
        XCTAssertEqual(firstRun.tools[1].folder, elsewhere.path, "outside the home folder it is written in full")

        picker.answer = nil
        await firstRun.chooseFolder(for: .codex)
        XCTAssertEqual(firstRun.tools[1].root, elsewhere.standardizedFileURL, "a cancelled picker changes nothing")
        await firstRun.start()
        XCTAssertEqual(access.opened, [elsewhere.standardizedFileURL])
    }

    func testAFolderThatCannotBeReadIsNamedBeforeAnythingStarts() async throws {
        try addLog(.claudeCode)
        try addLog(.codex)
        access.refused = [root(.codex)]
        await model.start()
        firstRun.look()
        await firstRun.start()

        XCTAssertTrue(model.onboardingRequired)
        XCTAssertFalse(model.preferences.historicalImportApproved)
        XCTAssertEqual(firstRun.tools.map(\.isOn), [true, false])
        let problem = try XCTUnwrap(firstRun.problem)
        XCTAssertTrue(problem.hasPrefix("~/.codex/sessions could not be read, so Codex is off."), problem)

        await firstRun.start()
        XCTAssertFalse(model.onboardingRequired)
        XCTAssertEqual(model.state.grantedProviders, [.claudeCode])
    }

    /// An earlier version granted folders one by one before the import.
    func testAFolderGrantedBeforeIsListedAndSwitchingItOffRevokesIt() async throws {
        let earlier = folder.appending(path: "earlier")
        try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: true)
        try addLog(.claudeCode)
        await model.start()
        let used = await model.useSource(.codex, at: earlier)
        XCTAssertTrue(used)
        firstRun.look()
        XCTAssertEqual(firstRun.tools.map(\.root), [root(.claudeCode), earlier.standardizedFileURL])
        firstRun.set(.codex, isOn: false)
        await firstRun.start()
        XCTAssertEqual(model.state.grantedProviders, [.claudeCode])
        XCTAssertFalse(model.onboardingRequired)
    }

    func testRevokingAFolderBeforeTheImportKeepsTheFirstRunScreen() async throws {
        try addLog(.claudeCode)
        try addLog(.codex)
        await model.start()
        for provider in [Provider.claudeCode, .codex] {
            let used = await model.useSource(provider, at: root(provider))
            XCTAssertTrue(used)
        }
        await model.revokeSource(.codex)
        XCTAssertTrue(model.onboardingRequired, "nothing has been approved yet")
    }

    func testTheOnlineSwitchIsBothChecksAndNothingIsRequestedBeforeStart() async throws {
        try addLog(.claudeCode)
        await model.start()
        firstRun.look()
        XCTAssertTrue(firstRun.offersOnlineChecks)
        XCTAssertTrue(firstRun.checksOnline)
        await firstRun.setChecksOnline(false)
        XCTAssertEqual(model.online.settings, .offline)
        await firstRun.setChecksOnline(true)
        XCTAssertEqual(model.online.settings, .default)
        XCTAssertEqual(github.requests, [])

        await firstRun.setChecksOnline(false)
        await firstRun.start()
        XCTAssertTrue(model.online.isDisclosed)
        XCTAssertEqual(github.requests, [], "switched off, it stays offline")
    }

    func testDrawnWithoutSwiftUIItHearsEveryChange() async throws {
        try addLog(.claudeCode)
        await model.start()
        var changes = 0
        firstRun.onChange = { changes += 1 }
        firstRun.look()
        firstRun.set(.claudeCode, isOn: false)
        await firstRun.setChecksOnline(false)
        XCTAssertEqual(changes, 3)
    }

    // MARK: Helpers

    private func root(_ provider: Provider) -> URL {
        home.appending(path: provider.defaultLogDirectory, directoryHint: .isDirectory).standardizedFileURL
    }

    private func addLog(_ provider: Provider) throws {
        let project = root(provider).appending(path: "project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: project.appending(path: "\(UUID().uuidString.lowercased()).jsonl"))
    }
}

private final class FolderAccess: SourceBookmarkAccessing, @unchecked Sendable {
    var refused: Set<URL> = []
    private(set) var opened: [URL] = []

    func makeBookmark(for url: URL) throws -> Data { Data(url.path.utf8) }
    func resolveBookmark(_ data: Data) throws -> ResolvedSourceBookmark {
        ResolvedSourceBookmark(url: URL(fileURLWithPath: String(decoding: data, as: UTF8.self)), isStale: false)
    }
    func startAccessing(_ url: URL) -> Bool {
        guard !refused.contains(url) else { return false }
        opened.append(url)
        return true
    }
    func stopAccessing(_ url: URL) {}
}

@MainActor
private final class Picker: AppSourcePicking {
    var answer: URL?
    func select(provider: Provider) async throws -> URL? { answer }
}
