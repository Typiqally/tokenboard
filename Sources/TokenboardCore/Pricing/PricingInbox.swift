import Dispatch
import Foundation

public enum PricingCatalogInvalidReason: Equatable, Sendable {
    case invalidCatalog
    case unsafeFile
    case catalogTooLarge
    case unreadableCatalog
    case couldNotApply
}

public enum PricingCatalogStatus: Equatable, Sendable {
    case current(catalogID: String)
    case invalid(PricingCatalogInvalidReason)
}

public enum PricingCatalogError: Error, Equatable, Sendable {
    case invalidApplicationSupportDirectory
    case insecureManagedDirectory(String)
    case couldNotMonitor(Int32)
    case startInProgress
    case quiescing
    case noActiveCatalog
    case catalogUnavailable
    case catalogNotRegularFile
    case catalogHasMultipleLinks
    case catalogTooLarge
    case fileOperationFailed(String)
}

public actor PricingInbox {
    public static let currentCatalogFilename = "current-tokenboard-pricing.json"
    /// The last local list that did not validate, kept when a published one takes its place.
    static let rejectedCatalogFilename = "rejected-tokenboard-pricing.json"
    public static let temporaryCatalogFilename = "current-tokenboard-pricing.json.tmp"

    private let ledger: any LedgerStore
    private let applicationSupportDirectory: URL
    private let bundledCatalogData: Data
    private let fileSystem: any PricingCatalogFileSystem
    private var directoryMonitor: DirectoryChangeMonitor?
    private var activeCatalog: ValidatedPricingCatalog?
    private var catalogStatus: PricingCatalogStatus?
    private var updateContinuations: [UUID: AsyncStream<PricingCatalogStatus>.Continuation] = [:]
    private var started = false
    private var isStarting = false
    private var isDetecting = false
    private var detectionRequested = false
    private var detectionWaiters: [CheckedContinuation<Void, Never>] = []
    private var isQuiescing = false
    private var activeOperations = 0
    private var quiescenceWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        ledger: any LedgerStore,
        applicationSupportDirectory: URL,
        bundledCatalogData: Data
    ) {
        self.ledger = ledger
        self.applicationSupportDirectory = applicationSupportDirectory.standardizedFileURL
        self.bundledCatalogData = bundledCatalogData
        fileSystem = LocalPricingCatalogFileSystem()
    }

    init(
        ledger: any LedgerStore,
        applicationSupportDirectory: URL,
        bundledCatalogData: Data,
        fileSystem: any PricingCatalogFileSystem
    ) {
        self.ledger = ledger
        self.applicationSupportDirectory = applicationSupportDirectory.standardizedFileURL
        self.bundledCatalogData = bundledCatalogData
        self.fileSystem = fileSystem
    }

    deinit {
        directoryMonitor?.cancel()
        fileSystem.close()
    }

    public static func applicationSupport(
        ledger: any LedgerStore,
        bundledCatalogData: Data
    ) throws -> PricingInbox {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return PricingInbox(
            ledger: ledger,
            applicationSupportDirectory: support,
            bundledCatalogData: bundledCatalogData
        )
    }

    public func start() async throws {
        guard !started else { return }
        guard !isStarting else { throw PricingCatalogError.startInProgress }
        guard !isQuiescing else { throw PricingCatalogError.quiescing }
        isStarting = true
        activeOperations += 1
        defer {
            isStarting = false
            finishOperation()
        }

        do {
            guard applicationSupportDirectory.isFileURL,
                  LocalPath.isAbsolute(applicationSupportDirectory.path) else {
                throw PricingCatalogError.invalidApplicationSupportDirectory
            }
            try fileSystem.open(rootPath: applicationSupportDirectory.path)
            let latestData = try await ledger.latestAppliedPricingCatalogJSON()
            let fallback = try validate(latestData ?? bundledCatalogData)
            let storedPricing = try await ledger.pricingSnapshot()
            let requiresAuthoritativeRewrite = storedPricing.catalogIDs != [fallback.catalogID]
            activeCatalog = fallback

            do {
                if let opened = try fileSystem.readIfPresent(name: Self.currentCatalogFilename) {
                    if let current = try? validate(opened.data),
                       PricingCatalogUpgradePolicy.shouldReplaceRepositoryCatalog(
                           current,
                           with: fallback
                       ) {
                        try fileSystem.replaceCanonical(
                            fallback.canonicalJSON,
                            name: Self.currentCatalogFilename
                        )
                        publish(.current(catalogID: fallback.catalogID))
                    } else {
                        await applyCurrentFile(
                            opened.data,
                            force: requiresAuthoritativeRewrite
                        )
                    }
                } else {
                    if requiresAuthoritativeRewrite {
                        await applyCurrentFile(fallback.canonicalJSON, force: true)
                    }
                    try fileSystem.replaceCanonical(
                        fallback.canonicalJSON,
                        name: Self.currentCatalogFilename
                    )
                    if case .invalid = catalogStatus {} else {
                        publish(.current(catalogID: fallback.catalogID))
                    }
                }
            } catch {
                publish(.invalid(Self.invalidReason(for: error)))
            }

            let descriptor = try fileSystem.duplicatePricingDescriptor()
            let monitor: DirectoryChangeMonitor
            do {
                monitor = try DirectoryChangeMonitor(
                    descriptor: descriptor,
                    queue: DispatchQueue(label: "com.tokenboard.pricing-catalog")
                ) { [weak self] in
                    guard let inbox = self else { return }
                    Task { await inbox.requestDetection() }
                }
            } catch {
                throw PricingCatalogError.couldNotMonitor(error.code)
            }
            directoryMonitor = monitor
            started = true
            monitor.start()
        } catch {
            directoryMonitor?.cancel()
            directoryMonitor = nil
            fileSystem.close()
            activeCatalog = nil
            catalogStatus = nil
            throw error
        }
    }

    public func stop() throws {
        guard started || isStarting else { return }
        directoryMonitor?.cancel()
        directoryMonitor = nil
        fileSystem.close()
        started = false
        activeCatalog = nil
        catalogStatus = nil
        isDetecting = false
        detectionRequested = false
    }

    public func quiesce() async {
        isQuiescing = true
        guard activeOperations > 0 else { return }
        await withCheckedContinuation { continuation in
            quiescenceWaiters.append(continuation)
        }
    }

    public func status() -> PricingCatalogStatus? {
        catalogStatus
    }

    public func updates() -> AsyncStream<PricingCatalogStatus> {
        let id = UUID()
        return AsyncStream { continuation in
            updateContinuations[id] = continuation
            if let catalogStatus { continuation.yield(catalogStatus) }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    public func exportCurrentSnapshot() throws {
        guard started, let activeCatalog else {
            throw PricingCatalogError.noActiveCatalog
        }
        _ = try fileSystem.installCanonicalIfAbsent(
            activeCatalog.canonicalJSON,
            name: Self.currentCatalogFilename
        )
    }

    /// Installs the price list published on GitHub, joined with what is installed here. It is written to the current
    /// file and applied from there, the one way any list becomes active.
    public func installPublishedCatalog(_ data: Data, now: Date) async throws -> PublishedCatalogResult {
        guard !isQuiescing else { throw PricingCatalogError.quiescing }
        guard started, let activeCatalog else { throw PricingCatalogError.noActiveCatalog }
        activeOperations += 1
        defer { finishOperation() }

        let published = try PublishedPricingCatalog.load(data, now: now)
        // The file may hold a list an agent has just written and that is not applied yet.
        let onDisk = try fileSystem.readIfPresent(name: Self.currentCatalogFilename)
        let installed = onDisk.flatMap { try? validate($0.data) }
        guard let next = try PublishedPricingCatalog.combine(
            installed: installed ?? activeCatalog,
            published: published,
            now: now
        ) else {
            // Written by an earlier check, but the ledger did not take it then.
            if let installed, installed.canonicalJSON != activeCatalog.canonicalJSON { try await applyWrittenFile() }
            return .alreadyCurrent
        }
        guard next.canonicalJSON.count <= PricingCatalogLoader.maximumBytes else {
            throw PricingCatalogError.catalogTooLarge
        }
        // Someone may still want to repair it, and the ledger never saw it.
        if let onDisk, installed == nil {
            try fileSystem.replaceCanonical(onDisk.data, name: Self.rejectedCatalogFilename)
        }
        try fileSystem.replaceCanonical(next.canonicalJSON, name: Self.currentCatalogFilename)
        try await applyWrittenFile()
        return .installed(catalogID: next.catalogID)
    }

    private func applyWrittenFile() async throws {
        await requestDetection()
        if case .invalid = catalogStatus {
            throw PricingCatalogError.fileOperationFailed("could not apply the published pricing catalog")
        }
    }

    public var currentCatalogURL: URL {
        applicationSupportDirectory
            .appending(path: "Pricing", directoryHint: .isDirectory)
            .appending(path: Self.currentCatalogFilename)
    }

    /// Returns once the file as it is now has been read, also when a read was already under way.
    private func requestDetection() async {
        guard started, !isQuiescing else { return }
        if isDetecting {
            detectionRequested = true
            await withCheckedContinuation { detectionWaiters.append($0) }
            return
        }
        isDetecting = true
        activeOperations += 1
        defer {
            isDetecting = false
            let waiters = detectionWaiters
            detectionWaiters.removeAll()
            waiters.forEach { $0.resume() }
            finishOperation()
        }
        repeat {
            detectionRequested = false
            do {
                if let opened = try fileSystem.readIfPresent(name: Self.currentCatalogFilename) {
                    await applyCurrentFile(opened.data)
                } else {
                    publish(.invalid(.unreadableCatalog))
                }
            } catch {
                publish(.invalid(Self.invalidReason(for: error)))
            }
        } while detectionRequested && !isQuiescing
    }

    private func applyCurrentFile(_ data: Data, force: Bool = false) async {
        let catalog: ValidatedPricingCatalog
        do {
            catalog = try validate(data)
        } catch {
            publish(.invalid(Self.invalidReason(for: error)))
            return
        }
        if !force, activeCatalog?.canonicalJSON == catalog.canonicalJSON {
            publish(.current(catalogID: catalog.catalogID))
            return
        }
        do {
            guard let validationSummary = PricingImportMetadata.validationSummary(
                for: catalog.schemaVersion
            ) else {
                throw PricingLedgerError.invalidImportMetadata
            }
            try await ledger.applyPricingCatalog(
                catalog,
                canonicalJSON: catalog.canonicalJSON,
                origin: PricingImportMetadata.agentCatalogOrigin,
                validationSummary: validationSummary
            )
            activeCatalog = catalog
            publish(.current(catalogID: catalog.catalogID))
        } catch {
            publish(.invalid(.couldNotApply))
        }
    }

    private func publish(_ status: PricingCatalogStatus) {
        guard catalogStatus != status else { return }
        catalogStatus = status
        updateContinuations.values.forEach { $0.yield(status) }
    }

    private func removeContinuation(_ id: UUID) {
        updateContinuations[id] = nil
    }

    private func validate(_ data: Data) throws -> ValidatedPricingCatalog {
        try PricingCatalogValidator().validate(PricingCatalogLoader().load(data))
    }

    private static func invalidReason(for error: Error) -> PricingCatalogInvalidReason {
        if let catalogError = error as? PricingCatalogError {
            switch catalogError {
            case .catalogNotRegularFile, .catalogHasMultipleLinks:
                return .unsafeFile
            case .catalogTooLarge:
                return .catalogTooLarge
            case .catalogUnavailable:
                return .unreadableCatalog
            default:
                return .unreadableCatalog
            }
        }
        if error is PricingCatalogValidationError || error is PricingCatalogLoadingError {
            return .invalidCatalog
        }
        return .unreadableCatalog
    }

    private func finishOperation() {
        precondition(activeOperations > 0)
        activeOperations -= 1
        guard activeOperations == 0 else { return }
        let waiters = quiescenceWaiters
        quiescenceWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}
