import Foundation
import TokenboardCore

/// Imports the named log folders into the ledger, if any, and reads today back from it, through the same scanner,
/// pricing and queries as the app.
struct TodayCommand {
    let options: Options
    /// Where an installed copy keeps its price catalog.
    let installedCatalog: URL
    var now = Date()
    var calendar = Calendar.current

    struct Failure: Error, Equatable, CustomStringConvertible {
        let description: String
    }

    struct Output: Equatable {
        let report: String
        /// Sources that were imported only in part.
        var warnings: [String] = []
    }

    func run() async throws -> Output {
        let ledgerURL = options.dataDirectory.appending(path: "ledger.sqlite")
        if options.logFolders.isEmpty, !FileManager.default.fileExists(atPath: ledgerURL.path) {
            throw Failure(description: "no ledger in \(options.dataDirectory.path); import logs with --claude or --codex")
        }
        let catalogURL = options.catalog ?? installedCatalog
        guard let catalog = try? Data(contentsOf: catalogURL) else {
            throw Failure(description: "cannot read the price catalog \(catalogURL.path); name one with --catalog")
        }
        if options.choseDataDirectory {
            try FileManager.default.createDirectory(
                at: options.dataDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            try UserDirectories.makePrivate(options.dataDirectory)
        }

        // The ledger refuses to work through symbolic links, and some systems keep home folders behind one.
        let dataDirectory = options.dataDirectory.resolvingSymlinksInPath()
        let ledger = try SQLiteLedger(
            databaseURL: dataDirectory.appending(path: "ledger.sqlite"),
            backupDirectory: dataDirectory.appending(path: "Backups")
        )
        do {
            let output = try await read(from: ledger, in: dataDirectory, catalog: catalog)
            try await ledger.shutdown()
            return output
        } catch {
            try? await ledger.shutdown()
            throw error
        }
    }

    private func read(from ledger: SQLiteLedger, in dataDirectory: URL, catalog: Data) async throws -> Output {
        try await ledger.migrate()
        let pricing = PricingInbox(
            ledger: ledger,
            applicationSupportDirectory: dataDirectory,
            bundledCatalogData: catalog
        )
        try await pricing.start()
        try await pricing.stop()

        let warnings = try await importLogs(into: ledger)
        let today = try await UsageQueryService(ledger: ledger).history(range: .today, now: now, calendar: calendar)
        return Output(
            report: TodayReport.text(today.breakdown, day: now, calendar: calendar),
            warnings: warnings
        )
    }

    private func importLogs(into ledger: SQLiteLedger) async throws -> [String] {
        guard !options.logFolders.isEmpty else { return [] }
        for folder in options.logFolders.values {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw Failure(description: "\(folder.path) is not a folder")
            }
        }
        let coordinator = IngestionCoordinator(scanner: IncrementalScanner(ledger: ledger))
        let result: IngestionBatchResult
        do {
            result = try await coordinator.startMonitoring(roots: options.logFolders)
        } catch IngestionCoordinatorError.overlappingRoots {
            await coordinator.stop()
            throw Failure(description: "the --claude and --codex folders must not contain one another")
        } catch {
            await coordinator.stop()
            throw error
        }
        await coordinator.stop()
        return options.logFolders.keys.sorted { $0.rawValue < $1.rawValue }.compactMap { provider in
            switch result.providers[provider] {
            case .success: nil
            case let .attention(discovered, scanned):
                "\(provider.rawValue): read \(scanned) of \(discovered) files; some records were skipped"
            case let .failure(discovered, scanned):
                "\(provider.rawValue): import failed after \(scanned) of \(discovered) files"
            case nil: "\(provider.rawValue): not imported"
            }
        }
    }
}
