import Foundation
import Observation
import XCTest
@testable import TokenboardAppLogic
import TokenboardCore

/// What a drawn view and the menu bar rely on to follow the model.
@MainActor
final class ObservationTests: XCTestCase {
    func testAStateObserverHearsTheCurrentStateAtOnceAndEveryLaterOneInOrder() throws {
        let model = try makeModel()
        var heard: [MenuBarValue] = []
        model.observeState { heard.append($0.menuBarValue) }
        XCTAssertEqual(heard, [.focusTime])

        model.select(menuBarValue: .tokens)
        XCTAssertEqual(heard, [.focusTime, .tokens], "the menu bar is redrawn before the call returns")
        model.select(menuBarValue: .apiValue)
        XCTAssertEqual(heard, [.focusTime, .tokens, .apiValue])
        XCTAssertEqual(model.menuBarValue, .apiValue)
    }

    func testAPartOfTheStateIsHeardAtOnceAndThenOnlyWhenItChanges() throws {
        let model = try makeModel()
        var heard: [Bool] = []
        model.observeChanges(of: \.onboardingRequired) { heard.append($0) }
        XCTAssertEqual(heard.count, 1)
        let first = try XCTUnwrap(heard.first)

        model.select(menuBarValue: .tokens)
        XCTAssertEqual(heard, [first], "another change must not reopen a window the user closed")
        for required in [!first, !first, first] {
            var next = model.state
            next.onboardingRequired = required
            model.commitState(next)
        }
        XCTAssertEqual(heard, [first, !first, first])
    }

    func testAViewThatReadStateIsInvalidatedByTheNextOne() throws {
        let model = try makeModel()
        XCTAssertTrue(invalidates { _ = model.state.menuBarValue } when: { model.select(menuBarValue: .tokens) })
    }

    func testReadingAnAssessmentNeverInvalidatesTheViewThatReadsItButNewSettingsDo() async throws {
        let model = try makeModel()
        let workload = model.workload
        let now = Date(timeIntervalSince1970: 1_786_000_000)
        XCTAssertFalse(invalidates { _ = workload.assessment(at: now) } when: {
            _ = workload.assessment(at: now.addingTimeInterval(120))
        })

        let changed = Flag()
        withObservationTracking { _ = workload.assessment(at: now) } onChange: { changed.isSet = true }
        await workload.apply(.weeklyLimit(WorkloadSettings.weeklyLimitChoices[0]))
        XCTAssertTrue(changed.isSet)
    }

    func testAWorkloadObserverHearsTheSettingsNowAndAfterEveryChange() async throws {
        let workload = try makeModel().workload
        var heard: [Int] = []
        workload.observeSettings { heard.append($0.dailyLimitMinutes) }
        await workload.apply(.dailyLimit(6))
        XCTAssertEqual(heard, [WorkloadSettings().dailyLimitMinutes, 360])
    }

    private func invalidates(_ read: () -> Void, when change: () -> Void) -> Bool {
        let changed = Flag()
        withObservationTracking(read) { changed.isSet = true }
        change()
        return changed.isSet
    }

    private func makeModel() throws -> AppModel {
        let suiteName = "ObservationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: suiteName)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let ledger = try SQLiteLedger(
            databaseURL: root.appending(path: "ledger.sqlite"),
            backupDirectory: root.appending(path: "Backups")
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return AppModel(
            ledger: ledger,
            queryService: UsageQueryService(ledger: ledger),
            coordinator: IngestionCoordinator(scanner: IncrementalScanner(ledger: ledger)),
            pricingInbox: PricingInbox(ledger: ledger, applicationSupportDirectory: root, bundledCatalogData: Data()),
            grantStore: SourceGrantStore(defaults: defaults, bookmarkAccess: NoBookmarks()),
            preferences: AppPreferences(defaults: defaults),
            bundledCatalogData: Data(),
            applicationPaths: ApplicationPaths(root: root)
        )
    }
}

private final class Flag: @unchecked Sendable {
    var isSet = false
}

private struct NoBookmarks: SourceBookmarkAccessing {
    func makeBookmark(for url: URL) throws -> Data { Data() }
    func resolveBookmark(_ data: Data) throws -> ResolvedSourceBookmark { throw SourceGrantError.accessDenied }
    func startAccessing(_ url: URL) -> Bool { false }
    func stopAccessing(_ url: URL) {}
}
