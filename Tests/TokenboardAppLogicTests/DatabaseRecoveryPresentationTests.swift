import Foundation
import TokenboardCore
import XCTest

@testable import TokenboardAppLogic

@MainActor
final class DatabaseRecoveryPresentationTests: XCTestCase {
    private var model: AppModel!
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "recovery-\(UUID().uuidString)")
        let services = try AppServices(
            paths: ApplicationPaths(root: folder),
            bundledCatalog: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appending(path: "../../Resources/tokenboard-pricing.json")
        )
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DatabaseRecoveryPresentationTests.\(UUID().uuidString)"))
        model = AppModel(
            ledger: services.ledger, queryService: services.queryService, coordinator: services.coordinator,
            pricingInbox: services.pricingInbox,
            grantStore: SourceGrantStore(defaults: defaults, bookmarkAccess: NoAccess()),
            preferences: AppPreferences(defaults: defaults), bundledCatalogData: services.bundledCatalogData,
            applicationPaths: services.paths
        )
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testAHealthyLedgerHasNoScreen() {
        XCTAssertNil(DatabaseRecoveryPresentation.make(model: model))
    }

    func testNoBackupIsSaidOnlyAfterLooking() throws {
        damage()
        var screen = try XCTUnwrap(DatabaseRecoveryPresentation.make(model: model))
        XCTAssertEqual(screen.headline, "Your history needs repair")
        XCTAssertNil(screen.note)

        settle { $0.hasLoadedRecoveryBackups = true }
        screen = try XCTUnwrap(DatabaseRecoveryPresentation.make(model: model))
        XCTAssertEqual(screen.note, "There is no backup to go back to. Your tools' own logs are untouched.")
        XCTAssertNil(screen.next)
        XCTAssertTrue(screen.canShowFiles && screen.offersQuit && screen.canQuit)
    }

    func testEachOutcomeSaysWhatHappenedAndOffersTheStepThatLeadsOn() throws {
        damage()
        settle { $0.isRestoringDatabase = true; $0.statusMessage = "Stopping local writers before restore…" }
        var screen = try XCTUnwrap(DatabaseRecoveryPresentation.make(model: model))
        XCTAssertEqual(screen.explanation, "Stopping local writers before restore…")
        XCTAssertTrue(screen.isWorking)
        XCTAssertNil(screen.next)
        XCTAssertFalse(screen.canShowFiles || screen.canQuit)

        let steps: [(DatabaseRecoveryDisposition, DatabaseRecoveryPresentation.Action, Bool)] = [
            (.requiresRelaunch, .quit, false), (.preservationFailed, .quit, false),
            (.preservationRetryRequired, .retryPreservation, true),
        ]
        for (disposition, next, offersQuit) in steps {
            settle {
                $0.isRestoringDatabase = false
                $0.databaseRecoveryDisposition = disposition
                $0.statusMessage = "What happened"
            }
            screen = try XCTUnwrap(DatabaseRecoveryPresentation.make(model: model))
            XCTAssertEqual(screen.explanation, "What happened.")
            XCTAssertEqual(screen.next, next)
            XCTAssertEqual(screen.offersQuit, offersQuit)
        }
        XCTAssertFalse(screen.canQuit, "the recovery snapshot would be lost")
    }

    func testSettingsObserversHearEachStep() {
        var heard = 0
        model.observeSettings { heard += 1 }
        settle { $0.isRestoringDatabase = true }
        XCTAssertEqual(heard, 1)
    }

    private func damage() {
        var next = model.state
        next.health = next.health.replacing(database: .recoveryRequired(message: "damaged"))
        model.commitState(next)
    }

    private func settle(_ change: (inout AppSettingsState) -> Void) {
        var next = model.settingsState
        change(&next)
        model.commitSettingsState(next)
    }
}

private struct NoAccess: SourceBookmarkAccessing {
    func makeBookmark(for url: URL) throws -> Data { Data() }
    func resolveBookmark(_ data: Data) throws -> ResolvedSourceBookmark { throw SourceGrantError.accessDenied }
    func startAccessing(_ url: URL) -> Bool { false }
    func stopAccessing(_ url: URL) {}
}
