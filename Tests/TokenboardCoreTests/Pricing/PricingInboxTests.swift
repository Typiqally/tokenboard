import Foundation
import XCTest
@testable import TokenboardCore

final class PricingInboxTests: XCTestCase {
    func testExistingCurrentCatalogAutomaticallyAppliesOnStart() async throws {
        let setup = try makeSetup()
        try FileManager.default.createDirectory(
            at: setup.currentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try catalogData(id: "authoritative-current").write(to: setup.currentURL)

        try await setup.catalogStore.start()

        let appliedID = await setup.ledger.lastAppliedCatalogID()
        let status = await setup.catalogStore.status()
        XCTAssertEqual(appliedID, "authoritative-current")
        XCTAssertEqual(status, .current(catalogID: "authoritative-current"))
    }

    func testCurrentCatalogPermissionsAreRestrictedToTheOwnerBeforeUse() async throws {
        let setup = try makeSetup()
        try FileManager.default.createDirectory(
            at: setup.currentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try catalogData(id: "private-current").write(to: setup.currentURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: setup.currentURL.path
        )

        try await setup.catalogStore.start()

        let attributes = try FileManager.default.attributesOfItem(
            atPath: setup.currentURL.path
        )
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        let status = await setup.catalogStore.status()
        XCTAssertEqual(permissions, 0o600)
        XCTAssertEqual(status, .current(catalogID: "private-current"))
    }

    func testReplacingCurrentCatalogAutomaticallyAppliesWhileRunning() async throws {
        let setup = try makeSetup()
        try await setup.catalogStore.start()

        try catalogData(id: "authoritative-update").write(
            to: setup.currentURL,
            options: .atomic
        )

        let applied = await eventually {
            await setup.ledger.lastAppliedCatalogID() == "authoritative-update"
        }
        let status = await setup.catalogStore.status()
        XCTAssertTrue(applied)
        XCTAssertEqual(status, .current(catalogID: "authoritative-update"))
    }

    func testInvalidReplacementKeepsLastValidCatalogActive() async throws {
        let setup = try makeSetup()
        try await setup.catalogStore.start()
        try catalogData(id: "valid-update").write(to: setup.currentURL, options: .atomic)
        let applied = await eventually {
            await setup.ledger.lastAppliedCatalogID() == "valid-update"
        }
        XCTAssertTrue(applied)

        try Data("{not-json".utf8).write(to: setup.currentURL, options: .atomic)

        let invalidPublished = await eventually {
            await setup.catalogStore.status() == .invalid(.invalidCatalog)
        }
        let appliedID = await setup.ledger.lastAppliedCatalogID()
        let applyCalls = await setup.ledger.applyCallCount()
        XCTAssertTrue(invalidPublished)
        XCTAssertEqual(appliedID, "valid-update")
        XCTAssertEqual(applyCalls, 1)
    }

    func testUnsafeCurrentFileDoesNotReplaceLastValidCatalog() async throws {
        let setup = try makeSetup()
        try FileManager.default.createDirectory(
            at: setup.currentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let outside = setup.root.appending(path: "outside.json")
        try catalogData(id: "outside").write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: setup.currentURL,
            withDestinationURL: outside
        )

        try await setup.catalogStore.start()

        let status = await setup.catalogStore.status()
        let appliedID = await setup.ledger.lastAppliedCatalogID()
        XCTAssertEqual(status, .invalid(.unreadableCatalog))
        XCTAssertNil(appliedID)
    }

    func testMissingCurrentFileExportsLatestAppliedCatalog() async throws {
        let latest = try validatedCatalog(id: "latest-applied").canonicalJSON
        let setup = try makeSetup(
            latestApplied: latest,
            storedCatalogIDs: ["latest-applied"]
        )

        try await setup.catalogStore.start()

        let exported = try PricingCatalogLoader().load(Data(contentsOf: setup.currentURL))
        let status = await setup.catalogStore.status()
        XCTAssertEqual(exported.catalogID, "latest-applied")
        XCTAssertEqual(status, .current(catalogID: "latest-applied"))
    }

    func testStartupCompactsLegacyAccumulatedCatalogsOnlyWhenNeeded() async throws {
        let latest = try validatedCatalog(id: "authoritative").canonicalJSON
        let setup = try makeSetup(
            latestApplied: latest,
            storedCatalogIDs: ["older", "authoritative"]
        )
        try FileManager.default.createDirectory(
            at: setup.currentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try latest.write(to: setup.currentURL)

        try await setup.catalogStore.start()

        let applyCalls = await setup.ledger.applyCallCount()
        let status = await setup.catalogStore.status()
        XCTAssertEqual(applyCalls, 1)
        XCTAssertEqual(status, .current(catalogID: "authoritative"))
    }

    func testNewerRepositoryFallbackReplacesAnOlderRepositoryCurrentFile() async throws {
        let latest = repositoryCatalogData(
            id: "bundled-new",
            generatedAt: "2026-08-10T00:00:00Z"
        )
        let setup = try makeSetup(
            latestApplied: latest,
            storedCatalogIDs: ["bundled-new"],
            bundledCatalogData: latest
        )
        try FileManager.default.createDirectory(
            at: setup.currentURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try repositoryCatalogData(
            id: "bundled-old",
            generatedAt: "2026-08-07T00:00:00Z"
        ).write(to: setup.currentURL)

        try await setup.catalogStore.start()

        let exported = try PricingCatalogLoader().load(Data(contentsOf: setup.currentURL))
        let applyCalls = await setup.ledger.applyCallCount()
        let status = await setup.catalogStore.status()
        XCTAssertEqual(exported.catalogID, "bundled-new")
        XCTAssertEqual(applyCalls, 0)
        XCTAssertEqual(status, .current(catalogID: "bundled-new"))
    }

    func testLegacyReviewDirectoriesAreNeverCreated() async throws {
        let setup = try makeSetup()

        try await setup.catalogStore.start()

        for name in ["Inbox", "Applied", "Rejected"] {
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: setup.root.appending(path: "Pricing/\(name)").path
            ))
        }
    }

    // MARK: The list published on GitHub

    private let publishedAt = ISO8601DateFormatter().date(from: "2026-12-29T12:00:00Z")!

    func testAPublishedListIsWrittenAndAppliedOnce() async throws {
        let setup = try makeSetup()
        try await setup.catalogStore.start()
        let data = publishedCatalogData(
            id: "published", generatedAt: "2026-12-29T00:00:00Z", models: [publishedCatalogModel("gpt-test"), publishedCatalogModel("gpt-new")]
        )

        let first = try await setup.catalogStore.installPublishedCatalog(data, now: publishedAt)
        let second = try await setup.catalogStore.installPublishedCatalog(data, now: publishedAt)

        let onDisk = try PricingCatalogLoader().load(Data(contentsOf: setup.currentURL))
        let status = await setup.catalogStore.status()
        let applied = await setup.ledger.lastAppliedCatalogID()
        XCTAssertEqual(first, .installed(catalogID: "published"))
        XCTAssertEqual(second, .alreadyCurrent)
        XCTAssertEqual(onDisk.catalogID, "published")
        XCTAssertEqual(applied, "published")
        XCTAssertEqual(status, .current(catalogID: "published"))
    }

    func testARefusedPublishedListChangesNothing() async throws {
        let setup = try makeSetup()
        try await setup.catalogStore.start()
        let before = try Data(contentsOf: setup.currentURL)

        for data in [
            Data("<html>rate limited</html>".utf8), Data(), Data(repeating: 0x20, count: PricingCatalogLoader.maximumBytes + 1),
            catalogData(id: "not-ours"),
        ] {
            do {
                _ = try await setup.catalogStore.installPublishedCatalog(data, now: publishedAt)
                XCTFail("accepted \(data.count) bytes")
            } catch {}
        }

        let status = await setup.catalogStore.status()
        let applyCalls = await setup.ledger.applyCallCount()
        XCTAssertEqual(try Data(contentsOf: setup.currentURL), before)
        XCTAssertEqual(status, .current(catalogID: "bundled-test"), "a bad download is not a broken local list")
        XCTAssertEqual(applyCalls, 0)
    }

    func testAPublishedListReplacesABrokenLocalFile() async throws {
        let setup = try makeSetup()
        try await setup.catalogStore.start()
        try Data("{not-json".utf8).write(to: setup.currentURL, options: .atomic)
        let broken = await eventually { await setup.catalogStore.status() == .invalid(.invalidCatalog) }
        XCTAssertTrue(broken)

        _ = try await setup.catalogStore.installPublishedCatalog(
            publishedCatalogData(id: "published", generatedAt: "2026-12-29T00:00:00Z", models: [publishedCatalogModel("gpt-test")]),
            now: publishedAt
        )

        let status = await setup.catalogStore.status()
        XCTAssertEqual(status, .current(catalogID: "published"))
        let kept = setup.currentURL.deletingLastPathComponent().appending(path: PricingInbox.rejectedCatalogFilename)
        XCTAssertEqual(try Data(contentsOf: kept), Data("{not-json".utf8), "it can still be repaired")
    }

    func testAPublishedListTheLedgerRefusedIsAppliedByTheNextCheck() async throws {
        let setup = try makeSetup()
        try await setup.catalogStore.start()
        await setup.ledger.failApplying(true)
        let data = publishedCatalogData(id: "published", generatedAt: "2026-12-29T00:00:00Z", models: [publishedCatalogModel("gpt-test")])
        for _ in 0..<2 {
            do {
                _ = try await setup.catalogStore.installPublishedCatalog(data, now: publishedAt)
                XCTFail("reported success without applying")
            } catch {}
        }

        await setup.ledger.failApplying(false)
        _ = try await setup.catalogStore.installPublishedCatalog(data, now: publishedAt)

        let applied = await setup.ledger.lastAppliedCatalogID()
        let status = await setup.catalogStore.status()
        XCTAssertEqual(applied, "published")
        XCTAssertEqual(status, .current(catalogID: "published"))
    }

    func testAPublishedListIsRefusedBeforeStartAndAfterQuiescing() async throws {
        let setup = try makeSetup()
        let data = publishedCatalogData(id: "p", generatedAt: "2026-12-29T00:00:00Z", models: [publishedCatalogModel("gpt-test")])
        do {
            _ = try await setup.catalogStore.installPublishedCatalog(data, now: publishedAt)
            XCTFail("installed before start")
        } catch { XCTAssertEqual(error as? PricingCatalogError, .noActiveCatalog) }
        try await setup.catalogStore.start()
        await setup.catalogStore.quiesce()
        do {
            _ = try await setup.catalogStore.installPublishedCatalog(data, now: publishedAt)
            XCTFail("installed while stopping")
        } catch { XCTAssertEqual(error as? PricingCatalogError, .quiescing) }
    }

    private func makeSetup(
        latestApplied: Data? = nil,
        storedCatalogIDs: [String]? = nil,
        bundledCatalogData: Data? = nil
    ) throws -> CatalogSetup {
        let root = canonicalTestTemporaryDirectory.appending(
            path: "TokenboardPricingCatalogTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaultCatalogID = try latestApplied.map {
            try PricingCatalogLoader().load($0).catalogID
        } ?? "bundled-test"
        let ledger = PricingCatalogTestLedger(
            latestApplied: latestApplied,
            storedCatalogIDs: storedCatalogIDs ?? [defaultCatalogID]
        )
        let store = PricingInbox(
            ledger: ledger,
            applicationSupportDirectory: root,
            bundledCatalogData: bundledCatalogData ?? catalogData(id: "bundled-test")
        )
        return CatalogSetup(root: root, ledger: ledger, catalogStore: store)
    }

    private func validatedCatalog(id: String) throws -> ValidatedPricingCatalog {
        try PricingCatalogValidator().validate(PricingCatalogLoader().load(catalogData(id: id)))
    }

    private func catalogData(id: String) -> Data {
        Data(#"{"schemaVersion":1,"catalogID":"\#(id)","generatedAt":"2026-08-05T00:00:00Z","origin":{"kind":"official_research","url":"https://openai.com/api/pricing/"},"models":[{"provider":"codex","canonicalModelID":"gpt-test","aliases":[{"observedModelID":"gpt-test","effectiveFrom":"2026-01-01","effectiveTo":null}],"rates":[{"effectiveFrom":"2026-01-01","effectiveTo":null,"prices":{"input_uncached":"5.00","output":"30.00"},"provenanceURL":"https://openai.com/api/pricing/","verifiedAt":"2026-08-05"}]}]}"#.utf8)
    }

    private func repositoryCatalogData(id: String, generatedAt: String) -> Data {
        Data(#"{"schemaVersion":1,"catalogID":"\#(id)","generatedAt":"\#(generatedAt)","origin":{"kind":"tokenboard_repository","url":"https://raw.githubusercontent.com/Typiqally/tokenboard/main/Resources/tokenboard-pricing.json"},"models":[{"provider":"codex","canonicalModelID":"gpt-test","aliases":[{"observedModelID":"gpt-test","effectiveFrom":"2026-01-01","effectiveTo":null}],"rates":[{"effectiveFrom":"2026-01-01","effectiveTo":null,"prices":{"input_uncached":"5.00","output":"30.00"},"provenanceURL":"https://openai.com/api/pricing/","verifiedAt":"2026-08-05"}]}]}"#.utf8)
    }

}

private final class CatalogSetup: @unchecked Sendable {
    let root: URL
    let ledger: PricingCatalogTestLedger
    let catalogStore: PricingInbox

    init(root: URL, ledger: PricingCatalogTestLedger, catalogStore: PricingInbox) {
        self.root = root
        self.ledger = ledger
        self.catalogStore = catalogStore
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    var currentURL: URL {
        root.appending(path: "Pricing/\(PricingInbox.currentCatalogFilename)")
    }
}

private actor PricingCatalogTestLedger: LedgerStore {
    private var latestApplied: Data?
    private var appliedCatalogID: String?
    private var applyCalls = 0
    private var storedCatalogIDs: [String]

    init(latestApplied: Data?, storedCatalogIDs: [String]) {
        self.latestApplied = latestApplied
        self.storedCatalogIDs = storedCatalogIDs
    }

    func migrate() {}
    func commit(
        _ usage: [NormalizedUsage],
        agentActivity: [AgentActivityObservation],
        skipped: [SkippedRecord],
        checkpoint: SourceCheckpoint
    ) {}
    func agentActivityBackfillPrefix(for fingerprint: String) -> AgentActivityBackfillPrefix? { nil }
    func commitAgentActivityBackfill(
        _ rows: [AgentActivityBucketRow],
        fingerprint: String,
        expected: AgentActivityBackfillPrefix
    ) {}
    func backfillActivitySlices(
        _ observations: [ActivityObservation]
    ) {}
    func usageRows(in interval: DateInterval?, calendar: Calendar) -> [DailyUsageRow] { [] }
    func checkpoint(for fingerprint: String) -> SourceCheckpoint? { nil }
    func sourceFingerprint(provider: Provider, stableID: String) -> String { "unused" }
    func recordIdentityHash(_ value: String) -> String { "unused" }
    func pricingSnapshot() -> PricingSnapshot {
        PricingSnapshot(catalogIDs: storedCatalogIDs, rates: [], aliases: [])
    }
    func latestAppliedPricingCatalogJSON() -> Data? { latestApplied }
    func applyPricingCatalog(
        _ catalog: ValidatedPricingCatalog,
        canonicalJSON: Data,
        origin: String,
        validationSummary: String
    ) throws {
        if failsApplying { throw PricingLedgerError.invalidImportMetadata }
        applyCalls += 1
        latestApplied = canonicalJSON
        appliedCatalogID = catalog.catalogID
        storedCatalogIDs = [catalog.catalogID]
    }

    private var failsApplying = false
    func failApplying(_ fails: Bool) { failsApplying = fails }
    func lastAppliedCatalogID() -> String? { appliedCatalogID }
    func applyCallCount() -> Int { applyCalls }
}

private func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<100 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}
