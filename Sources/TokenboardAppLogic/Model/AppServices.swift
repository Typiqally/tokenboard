import Foundation
import TokenboardCore

/// The core parts every system's app model runs on, over one ledger.
package struct AppServices {
    package let paths: ApplicationPaths
    package let ledger: SQLiteLedger
    package let queryService: UsageQueryService
    package let coordinator: IngestionCoordinator
    package let pricingInbox: PricingInbox
    package let gitLines: GitLineService
    package let bundledCatalogData: Data

    /// Opens the ledger, and creates it on the first start.
    package init(paths: ApplicationPaths, bundledCatalog: URL) throws {
        self.paths = paths
        bundledCatalogData = try Data(contentsOf: bundledCatalog)
        // Missing on the first start where the folder is the app's own. What it will hold is only for its user.
        try FileManager.default.createDirectory(
            at: paths.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        ledger = try SQLiteLedger(databaseURL: paths.ledger, backupDirectory: paths.backups)
        queryService = UsageQueryService(ledger: ledger)
        gitLines = GitLineService(counter: GitLineCounter(), store: ledger)
        coordinator = IngestionCoordinator(scanner: IncrementalScanner(
            ledger: ledger,
            projectDetail: ledger,
            repositoryDiscovery: gitLines
        ))
        pricingInbox = PricingInbox(
            ledger: ledger,
            applicationSupportDirectory: paths.root,
            bundledCatalogData: bundledCatalogData
        )
    }
}
