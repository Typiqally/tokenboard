import Foundation

public struct DatabaseBackup: Equatable, Identifiable, Sendable {
    public let id: String
    public let modificationDate: Date

    let filename: String
    fileprivate let identity: RecoveryFileIdentity

    fileprivate init(filename: String, identity: RecoveryFileIdentity) {
        self.filename = filename
        self.identity = identity
        id = identity.token(filename: filename)
        modificationDate = identity.modificationDate
    }
}

public enum DatabaseRecoveryError: Error, Equatable, Sendable {
    case invalidDatabaseLocation
    case noBackupAvailable
    case databaseMissing
    case restoreInProgress
    case backupChanged
    case unsafeBackup
    case unsafeDatabase
    case unsafeSidecar
    case restoreFailed
    case rollbackFailed
    case cleanupPending
    case restoreFailedCleanupPending
    case rollbackCompleted
    case preservationRetryRequired
    case preservationFailed
    case backupTooLarge(maximumBytes: Int)
    case backupInventoryTooLarge(maximumCandidates: Int)
    case backupDirectoryTooLarge(maximumEntries: Int)
}

enum DatabaseRecoveryStage: Equatable, Sendable {
    case beforeReplacement
    case afterReplacement
    case afterValidation
    case beforeRollback
    case afterRollback
}

enum DatabaseRecoveryFileOperation: Equatable, Sendable {
    case restoreCopyChunk
    case rollbackCopyChunk
    case syncStagedRestore
    case syncRollbackSnapshot
    case removeSidecar
    case syncBeforeReplacement
    case syncAfterReplacement
    case syncCleanup
    case syncRollbackInstall
    case syncBeforeRollback
    case syncAfterRollback
    case retainSnapshotDescriptor
    case retainParentDescriptor
    case preservationCopyChunk
    case beforePreservationPublish
    case syncPreservationArtifact
    case syncSnapshotPruning
}

public actor DatabaseRecoveryService {
    /// Recovery is intentionally capped so a selected file cannot force an
    /// unbounded allocation while it is migrated in a private SQLite image.
    public static let maximumRecoveryImageBytes = 256 * 1_024 * 1_024
    static let maximumBackupCandidates = 64
    static let maximumBackupDirectoryEntries = 4_096
    private static let databaseFilename = "ledger.sqlite"
    private static let backupDirectoryName = "Backups"
    private static let recoverySnapshotPrefix = ".tokenboard-pre-restore-"
    private static let preservationStagePrefix = ".tokenboard-preservation-stage-"
    private static let sidecarNames = ["ledger.sqlite-wal", "ledger.sqlite-shm"]

    private let databaseURL: URL
    private let backupDirectory: URL
    private let hasValidLexicalNamespace: Bool
    private let stageHandler: @Sendable (DatabaseRecoveryStage) async throws -> Void
    private let fileOperationHandler: @Sendable (DatabaseRecoveryFileOperation) throws -> Void
    private let maximumRecoveryImageBytes: Int
    private var restoreInProgress = false
    private var pendingPreservation: PendingRecoveryPreservation?

    public init(databaseURL: URL, backupDirectory: URL) {
        let standardizedDatabase = databaseURL.standardizedFileURL
        let standardizedBackups = backupDirectory.standardizedFileURL
        let canonicalDatabase = SystemCall.resolvingSystemLinks(standardizedDatabase)
        let canonicalBackups = SystemCall.resolvingSystemLinks(standardizedBackups)
        self.databaseURL = canonicalDatabase
        self.backupDirectory = canonicalBackups
        hasValidLexicalNamespace = databaseURL.isFileURL
            && backupDirectory.isFileURL
            && databaseURL.path == standardizedDatabase.path
            && backupDirectory.path == standardizedBackups.path
            && standardizedDatabase.lastPathComponent == Self.databaseFilename
            && standardizedBackups.lastPathComponent == Self.backupDirectoryName
            && standardizedBackups.deletingLastPathComponent() == standardizedDatabase
                .deletingLastPathComponent()
            && canonicalBackups.deletingLastPathComponent() == canonicalDatabase
                .deletingLastPathComponent()
        stageHandler = { _ in }
        fileOperationHandler = { _ in }
        maximumRecoveryImageBytes = Self.maximumRecoveryImageBytes
    }

    init(
        databaseURL: URL,
        backupDirectory: URL,
        stageHandler: @escaping @Sendable (DatabaseRecoveryStage) async throws -> Void,
        fileOperationHandler: @escaping @Sendable (DatabaseRecoveryFileOperation) throws -> Void = { _ in },
        maximumRecoveryImageBytes: Int = DatabaseRecoveryService.maximumRecoveryImageBytes
    ) {
        let standardizedDatabase = databaseURL.standardizedFileURL
        let standardizedBackups = backupDirectory.standardizedFileURL
        let canonicalDatabase = SystemCall.resolvingSystemLinks(standardizedDatabase)
        let canonicalBackups = SystemCall.resolvingSystemLinks(standardizedBackups)
        self.databaseURL = canonicalDatabase
        self.backupDirectory = canonicalBackups
        hasValidLexicalNamespace = databaseURL.isFileURL
            && backupDirectory.isFileURL
            && databaseURL.path == standardizedDatabase.path
            && backupDirectory.path == standardizedBackups.path
            && standardizedDatabase.lastPathComponent == Self.databaseFilename
            && standardizedBackups.lastPathComponent == Self.backupDirectoryName
            && standardizedBackups.deletingLastPathComponent() == standardizedDatabase
                .deletingLastPathComponent()
            && canonicalBackups.deletingLastPathComponent() == canonicalDatabase
                .deletingLastPathComponent()
        self.stageHandler = stageHandler
        self.fileOperationHandler = fileOperationHandler
        self.maximumRecoveryImageBytes = maximumRecoveryImageBytes
    }

    deinit {
        pendingPreservation?.close()
    }

    public func availableBackups() throws -> [DatabaseBackup] {
        let descriptors = try openDirectories(allowMissingBackups: true)
        defer { descriptors.close() }
        guard descriptors.backups >= 0 else { return [] }

        var backups: [DatabaseBackup] = []
        var foundOversized = false
        let names: [String]
        do {
            names = try listNames(in: descriptors.backups)
        } catch RecoveryDirectoryInventoryError.tooManyEntries {
            throw DatabaseRecoveryError.backupDirectoryTooLarge(
                maximumEntries: Self.maximumBackupDirectoryEntries
            )
        }
        var candidateCount = 0
        for filename in names {
            guard Self.isBackupFilename(filename) else { continue }
            candidateCount += 1
            guard candidateCount <= Self.maximumBackupCandidates else {
                throw DatabaseRecoveryError.backupInventoryTooLarge(
                    maximumCandidates: Self.maximumBackupCandidates
                )
            }
            let descriptor: Int32
            do {
                descriptor = try openRegular(
                    in: descriptors.backups,
                    name: filename,
                    missing: .unsafeBackup,
                    unsafe: .unsafeBackup
                )
            } catch DatabaseRecoveryError.unsafeBackup {
                continue
            }
            defer { SystemCall.close(descriptor) }
            do {
                _ = try boundedByteCount(of: descriptor, unsafe: .unsafeBackup)
                let artifactIdentity = try DatabaseBackupArtifact.validate(
                    descriptor: descriptor,
                    maximumBytes: maximumRecoveryImageBytes,
                    migrations: Migrations.all
                )
                backups.append(DatabaseBackup(
                    filename: filename,
                    identity: RecoveryFileIdentity(artifact: artifactIdentity)
                ))
            } catch DatabaseRecoveryError.backupTooLarge {
                foundOversized = true
                continue
            } catch DatabaseBackupArtifactError.tooLarge {
                foundOversized = true
                continue
            } catch {
                continue
            }
        }
        if backups.isEmpty, foundOversized {
            throw DatabaseRecoveryError.backupTooLarge(
                maximumBytes: maximumRecoveryImageBytes
            )
        }
        return backups.sorted { lhs, rhs in
            if lhs.modificationDate != rhs.modificationDate {
                return lhs.modificationDate > rhs.modificationDate
            }
            return lhs.filename > rhs.filename
        }
    }

    @discardableResult
    public func restore(
        _ confirmedBackup: DatabaseBackup,
        afterShutdown: @Sendable () async throws -> Void
    ) async throws -> DatabaseBackup {
        guard pendingPreservation == nil else {
            throw DatabaseRecoveryError.preservationRetryRequired
        }
        guard !restoreInProgress else { throw DatabaseRecoveryError.restoreInProgress }
        restoreInProgress = true
        defer { restoreInProgress = false }

        try Task.checkCancellation()
        try await afterShutdown()
        try Task.checkCancellation()

        let descriptors = try openDirectories(allowMissingBackups: false)
        defer { descriptors.close() }
        let backupDescriptor = try openConfirmedBackup(confirmedBackup, in: descriptors.backups)
        defer { SystemCall.close(backupDescriptor) }
        let databaseDescriptor = try openRegular(
            in: descriptors.parent,
            name: Self.databaseFilename,
            missing: .databaseMissing,
            unsafe: .unsafeDatabase
        )
        defer { SystemCall.close(databaseDescriptor) }
        try validateSidecars(in: descriptors.parent)

        let identifier = UUID().uuidString
        let restoreName = ".tokenboard-restore-\(identifier).sqlite"
        let rollbackName = "\(Self.recoverySnapshotPrefix)\(identifier).sqlite"
        let rollbackInstallName = ".tokenboard-rollback-install-\(identifier).sqlite"
        var replacementBegan = false
        var restoreDescriptor: Int32 = -1
        var rollbackDescriptor: Int32 = -1
        var retainedRollbackIdentity: RecoveryFileIdentity?
        defer {
            if restoreDescriptor >= 0 { SystemCall.close(restoreDescriptor) }
            if rollbackDescriptor >= 0 { SystemCall.close(rollbackDescriptor) }
        }

        do {
            restoreDescriptor = try createRegular(in: descriptors.parent, name: restoreName)
            let copiedDigest = try copy(
                from: backupDescriptor,
                to: restoreDescriptor,
                operation: .restoreCopyChunk,
                syncOperation: .syncStagedRestore,
                expectedByteCount: confirmedBackup.identity.size,
                sourceChanged: .backupChanged
            )
            guard copiedDigest == confirmedBackup.identity.digest,
                  try identity(of: backupDescriptor) == confirmedBackup.identity else {
                throw DatabaseRecoveryError.backupChanged
            }
            try await prepareStagedDatabase(restoreDescriptor)
            let stagedIdentity = try identity(of: restoreDescriptor)

            let databaseIdentity = try identity(of: databaseDescriptor)
            rollbackDescriptor = try createRegular(in: descriptors.parent, name: rollbackName)
            let rollbackDigest = try copy(
                from: databaseDescriptor,
                to: rollbackDescriptor,
                syncOperation: .syncRollbackSnapshot,
                expectedByteCount: databaseIdentity.size,
                sourceChanged: .unsafeDatabase
            )
            guard rollbackDigest == databaseIdentity.digest,
                  try identity(of: databaseDescriptor) == databaseIdentity else {
                throw DatabaseRecoveryError.unsafeDatabase
            }
            guard SystemCall.setAccess(.readOnly, of: rollbackDescriptor) == 0,
                  SystemCall.sync(rollbackDescriptor) == 0 else { throw posixFailure() }
            let rollbackIdentity = try identity(of: rollbackDescriptor)
            retainedRollbackIdentity = rollbackIdentity

            try await stageHandler(.beforeReplacement)
            try Task.checkCancellation()
            try ensureParentDirectoryBinding(descriptors.parent)
            try ensureNameBindsToDescriptor(
                restoreDescriptor,
                expected: stagedIdentity,
                in: descriptors.parent,
                name: restoreName,
                unsafe: .restoreFailed
            )
            try ensureNameBindsToDescriptor(
                databaseDescriptor,
                expected: databaseIdentity,
                in: descriptors.parent,
                name: Self.databaseFilename,
                unsafe: .unsafeDatabase
            )
            try ensureNameBindsToDescriptor(
                rollbackDescriptor,
                expected: rollbackIdentity,
                in: descriptors.parent,
                name: rollbackName,
                unsafe: .restoreFailed
            )
            try removeExactSidecars(
                in: descriptors.parent,
                syncOperation: .syncBeforeReplacement
            )
            guard SystemCall.rename(
                in: descriptors.parent,
                from: restoreName,
                to: Self.databaseFilename
            ) == 0 else { throw posixFailure() }
            replacementBegan = true
            try syncDirectory(descriptors.parent, operation: .syncAfterReplacement)
            try await stageHandler(.afterReplacement)
            try Task.checkCancellation()
            try ensureParentDirectoryBinding(descriptors.parent)
            try ensureNameBindsToDescriptor(
                restoreDescriptor,
                expected: stagedIdentity,
                in: descriptors.parent,
                name: Self.databaseFilename,
                unsafe: .restoreFailed
            )
            try validateDatabase(on: restoreDescriptor, expected: stagedIdentity)
            try await stageHandler(.afterValidation)
            try Task.checkCancellation()
            try ensureParentDirectoryBinding(descriptors.parent)
            try ensureNameBindsToDescriptor(
                restoreDescriptor,
                expected: stagedIdentity,
                in: descriptors.parent,
                name: Self.databaseFilename,
                unsafe: .restoreFailed
            )
            do {
                try syncDirectory(descriptors.parent, operation: .syncCleanup)
                try verifyFinalIdentity(
                    restoreDescriptor,
                    expected: stagedIdentity,
                    in: descriptors.parent,
                    name: Self.databaseFilename,
                    unsafe: .restoreFailed
                )
                try verifyRecoveryArtifact(
                    rollbackDescriptor,
                    expected: rollbackIdentity,
                    in: descriptors.parent,
                    name: rollbackName
                )
                try pruneRecoverySnapshots(
                    in: descriptors.parent,
                    preserving: rollbackName,
                    currentIdentity: rollbackIdentity
                )
            } catch let recovery as DatabaseRecoveryError
                where recovery == .restoreFailed || recovery == .preservationFailed {
                throw recovery
            } catch {
                do {
                    try verifyFinalIdentity(
                        restoreDescriptor,
                        expected: stagedIdentity,
                        in: descriptors.parent,
                        name: Self.databaseFilename,
                        unsafe: .restoreFailed
                    )
                } catch {
                    throw DatabaseRecoveryError.restoreFailed
                }
                do {
                    try verifyRecoveryArtifact(
                        rollbackDescriptor,
                        expected: rollbackIdentity,
                        in: descriptors.parent,
                        name: rollbackName
                    )
                } catch {
                    throw DatabaseRecoveryError.preservationFailed
                }
                throw DatabaseRecoveryError.cleanupPending
            }
            return confirmedBackup
        } catch {
            if let recovery = error as? DatabaseRecoveryError,
               recovery == .cleanupPending || recovery == .preservationFailed {
                if recovery == .preservationFailed, let retainedRollbackIdentity {
                    do {
                        try retainPendingPreservation(
                            snapshot: rollbackDescriptor,
                            identity: retainedRollbackIdentity,
                            parent: descriptors.parent
                        )
                    } catch {
                        throw DatabaseRecoveryError.preservationFailed
                    }
                    throw DatabaseRecoveryError.preservationRetryRequired
                }
                throw recovery
            }
            guard replacementBegan else {
                do {
                    if restoreDescriptor >= 0 {
                        try unlinkIfNameBindsToDescriptor(
                            restoreDescriptor,
                            in: descriptors.parent,
                            name: restoreName
                        )
                    }
                    if rollbackDescriptor >= 0 {
                        try unlinkIfNameBindsToDescriptor(
                            rollbackDescriptor,
                            in: descriptors.parent,
                            name: rollbackName
                        )
                    }
                } catch {
                    throw DatabaseRecoveryError.restoreFailed
                }
                if error is CancellationError { throw error }
                if let recovery = error as? DatabaseRecoveryError { throw recovery }
                throw DatabaseRecoveryError.restoreFailed
            }

            do {
                guard let retainedRollbackIdentity else {
                    throw DatabaseRecoveryError.rollbackFailed
                }
                try await rollback(
                    snapshot: rollbackDescriptor,
                    snapshotIdentity: retainedRollbackIdentity,
                    snapshotName: rollbackName,
                    installName: rollbackInstallName,
                    in: descriptors.parent
                )
            } catch let rollbackError as DatabaseRecoveryError {
                if rollbackError == .restoreFailedCleanupPending { throw rollbackError }
                if rollbackError == .preservationFailed {
                    if let retainedRollbackIdentity {
                        do {
                            try retainPendingPreservation(
                                snapshot: rollbackDescriptor,
                                identity: retainedRollbackIdentity,
                                parent: descriptors.parent
                            )
                        } catch {
                            throw DatabaseRecoveryError.preservationFailed
                        }
                        throw DatabaseRecoveryError.preservationRetryRequired
                    }
                    throw rollbackError
                }
                throw DatabaseRecoveryError.rollbackFailed
            } catch {
                throw DatabaseRecoveryError.rollbackFailed
            }
            throw DatabaseRecoveryError.rollbackCompleted
        }
    }

    /// Re-materializes a descriptor-retained snapshot after a namespace
    /// preservation failure. This never reads or writes the live ledger.
    public func retryPreservation() throws {
        guard let pending = pendingPreservation else {
            throw DatabaseRecoveryError.preservationFailed
        }
        do {
            try ensureParentDirectoryBinding(pending.parent)
            guard try identity(of: pending.snapshot) == pending.identity else {
                throw DatabaseRecoveryError.preservationFailed
            }
            _ = try stableByteCount(
                of: pending.snapshot,
                unsafe: .preservationFailed,
                allowUnlinked: true
            )
        } catch {
            pending.close()
            pendingPreservation = nil
            throw DatabaseRecoveryError.preservationFailed
        }
        let identifier = UUID().uuidString
        let stageName = "\(Self.preservationStagePrefix)\(identifier).sqlite"
        let artifactName = "\(Self.recoverySnapshotPrefix)\(identifier).sqlite"
        let artifact: Int32
        do {
            artifact = try createRegular(in: pending.parent, name: stageName)
        } catch {
            throw DatabaseRecoveryError.preservationRetryRequired
        }
        var published = false
        let artifactIdentity: RecoveryFileIdentity
        do {
            let digest = try copy(
                from: pending.snapshot,
                to: artifact,
                operation: .preservationCopyChunk,
                expectedByteCount: pending.identity.size,
                sourceChanged: .preservationFailed
            )
            guard digest == pending.identity.digest,
                  try identity(of: pending.snapshot) == pending.identity,
                  SystemCall.setAccess(.readOnly, of: artifact) == 0,
                  SystemCall.sync(artifact) == 0 else {
                throw DatabaseRecoveryError.preservationRetryRequired
            }
            artifactIdentity = try identity(of: artifact)
            guard artifactIdentity.digest == pending.identity.digest,
                  artifactIdentity.size == pending.identity.size else {
                throw DatabaseRecoveryError.preservationRetryRequired
            }
            try verifyRecoveryArtifact(
                artifact,
                expected: artifactIdentity,
                in: pending.parent,
                name: stageName
            )
            try fileOperationHandler(.beforePreservationPublish)
            guard SystemCall.renameExclusively(in: pending.parent, from: stageName, to: artifactName) == 0 else {
                throw posixFailure()
            }
            published = true
            try syncDirectory(pending.parent, operation: .syncPreservationArtifact)
            try verifyRecoveryArtifact(
                artifact,
                expected: artifactIdentity,
                in: pending.parent,
                name: artifactName
            )
        } catch {
            let sourceIsStillValid = (try? identity(of: pending.snapshot)) == pending.identity
            let cleanupName = published ? artifactName : stageName
            let removed = (try? unlinkIfNameBindsToDescriptor(
                artifact,
                in: pending.parent,
                name: cleanupName
            )) == true
            if removed { _ = SystemCall.sync(pending.parent) }
            SystemCall.close(artifact)
            if !sourceIsStillValid {
                pending.close()
                pendingPreservation = nil
                throw DatabaseRecoveryError.preservationFailed
            }
            throw DatabaseRecoveryError.preservationRetryRequired
        }
        SystemCall.close(artifact)
        do {
            try pruneRecoverySnapshots(
                in: pending.parent,
                preserving: artifactName,
                currentIdentity: artifactIdentity
            )
        } catch {
            pending.close()
            pendingPreservation = nil
            throw DatabaseRecoveryError.cleanupPending
        }
        pending.close()
        pendingPreservation = nil
    }

    private func rollback(
        snapshot: Int32,
        snapshotIdentity: RecoveryFileIdentity,
        snapshotName: String,
        installName: String,
        in parent: Int32
    ) async throws {
        try await stageHandler(.beforeRollback)
        try ensureNameBindsToDescriptor(
            snapshot,
            expected: snapshotIdentity,
            in: parent,
            name: snapshotName,
            unsafe: .rollbackFailed
        )
        let install = try createRegular(in: parent, name: installName)
        defer { SystemCall.close(install) }
        do {
            let copiedDigest = try copy(
                from: snapshot,
                to: install,
                operation: .rollbackCopyChunk,
                syncOperation: .syncRollbackInstall,
                expectedByteCount: snapshotIdentity.size,
                sourceChanged: .rollbackFailed
            )
            guard copiedDigest == snapshotIdentity.digest,
                  try identity(of: snapshot) == snapshotIdentity else {
                throw DatabaseRecoveryError.rollbackFailed
            }
        } catch { throw error }
        let installIdentity = try identity(of: install)
        try ensureNameBindsToDescriptor(
            install,
            expected: installIdentity,
            in: parent,
            name: installName,
            unsafe: .rollbackFailed
        )
        try removeExactSidecars(in: parent, syncOperation: .syncBeforeRollback)
        guard SystemCall.rename(in: parent, from: installName, to: Self.databaseFilename) == 0 else {
            throw posixFailure()
        }
        try syncDirectory(parent, operation: .syncAfterRollback)
        try ensureNameBindsToDescriptor(
            install,
            expected: installIdentity,
            in: parent,
            name: Self.databaseFilename,
            unsafe: .rollbackFailed
        )
        guard installIdentity.digest == snapshotIdentity.digest else {
            throw DatabaseRecoveryError.rollbackFailed
        }
        try validateDatabase(on: install, expected: installIdentity)
        try await stageHandler(.afterRollback)
        try ensureNameBindsToDescriptor(
            install,
            expected: installIdentity,
            in: parent,
            name: Self.databaseFilename,
            unsafe: .rollbackFailed
        )
        do {
            try syncDirectory(parent, operation: .syncCleanup)
            try ensureNameBindsToDescriptor(
                install,
                expected: installIdentity,
                in: parent,
                name: Self.databaseFilename,
                unsafe: .rollbackFailed
            )
            try verifyRetainedRecoveryArtifact(
                snapshot,
                expected: snapshotIdentity,
                in: parent,
                name: snapshotName
            )
            try pruneRecoverySnapshots(
                in: parent,
                preserving: snapshotName,
                currentIdentity: snapshotIdentity
            )
        } catch let recovery as DatabaseRecoveryError where recovery == .preservationFailed {
            throw recovery
        } catch {
            do {
                try ensureNameBindsToDescriptor(
                    install,
                    expected: installIdentity,
                    in: parent,
                    name: Self.databaseFilename,
                    unsafe: .rollbackFailed
                )
            } catch {
                throw DatabaseRecoveryError.rollbackFailed
            }
            do {
                try verifyRetainedRecoveryArtifact(
                    snapshot,
                    expected: snapshotIdentity,
                    in: parent,
                    name: snapshotName
                )
            } catch {
                throw DatabaseRecoveryError.preservationFailed
            }
            throw DatabaseRecoveryError.restoreFailedCleanupPending
        }
    }

    private func prepareStagedDatabase(_ descriptor: Int32) async throws {
        try validateDatabase(on: descriptor)
        let byteCount = try boundedByteCount(of: descriptor, unsafe: .unsafeBackup)
        let connection = try SQLiteConnection.recoveryConnection(
            descriptor: descriptor,
            byteCount: byteCount,
            maximumBytes: maximumRecoveryImageBytes
        )
        let ledger = SQLiteLedger(
            recoveryConnection: connection,
            backupDirectory: backupDirectory
        )
        do {
            try await ledger.migrateForRecovery()
            try await ledger.integrityCheck()
            try await ledger.writeSerializedRecoveryDatabase(
                to: descriptor,
                maximumBytes: maximumRecoveryImageBytes
            )
            try await ledger.shutdown()
            try fileOperationHandler(.syncStagedRestore)
            guard SystemCall.sync(descriptor) == 0 else { throw posixFailure() }
            try validateDatabase(on: descriptor)
        } catch let validationError {
            do {
                try await ledger.shutdown()
            } catch {
                throw error
            }
            throw validationError
        }
    }

    private func openConfirmedBackup(
        _ confirmed: DatabaseBackup,
        in backups: Int32
    ) throws -> Int32 {
        guard Self.isBackupFilename(confirmed.filename),
              confirmed.id == confirmed.identity.token(filename: confirmed.filename) else {
            throw DatabaseRecoveryError.backupChanged
        }
        let descriptor = try openRegular(
            in: backups,
            name: confirmed.filename,
            missing: .backupChanged,
            unsafe: .unsafeBackup
        )
        do {
            _ = try boundedByteCount(of: descriptor, unsafe: .unsafeBackup)
            guard try identity(of: descriptor) == confirmed.identity else {
                throw DatabaseRecoveryError.backupChanged
            }
            return descriptor
        } catch {
            SystemCall.close(descriptor)
            throw error
        }
    }

    private func openDirectories(allowMissingBackups: Bool) throws -> RecoveryDirectories {
        guard hasValidLexicalNamespace else {
            throw DatabaseRecoveryError.invalidDatabaseLocation
        }
        let parent = try openDirectoryPathNoFollow(
            databaseURL.deletingLastPathComponent().path
        )
        let backups = SystemCall.openDirectory(Self.backupDirectoryName, in: parent)
        if backups < 0 {
            let isMissing = errno == ENOENT
            if allowMissingBackups, isMissing {
                return RecoveryDirectories(parent: parent, backups: -1)
            }
            SystemCall.close(parent)
            if isMissing { throw DatabaseRecoveryError.noBackupAvailable }
            throw DatabaseRecoveryError.invalidDatabaseLocation
        }
        return RecoveryDirectories(parent: parent, backups: backups)
    }

    private func openDirectoryPathNoFollow(_ path: String) throws -> Int32 {
        let descriptor = SystemCall.openCanonicalDirectory(path)
        guard descriptor >= 0 else {
            throw DatabaseRecoveryError.invalidDatabaseLocation
        }
        return descriptor
    }

    private func validateSidecars(in parent: Int32) throws {
        for name in Self.sidecarNames {
            guard let information = SystemCall.information(of: name, in: parent) else {
                if errno == ENOENT { continue }
                throw DatabaseRecoveryError.unsafeSidecar
            }
            guard information.isUnsharedRegularFile else {
                throw DatabaseRecoveryError.unsafeSidecar
            }
        }
    }

    private func ensureParentDirectoryBinding(_ expectedDescriptor: Int32) throws {
        let current = try openDirectoryPathNoFollow(
            databaseURL.deletingLastPathComponent().path
        )
        defer { SystemCall.close(current) }
        guard let expected = SystemCall.information(of: expectedDescriptor),
              let actual = SystemCall.information(of: current),
              expected.isSameFile(as: actual) else {
            throw DatabaseRecoveryError.invalidDatabaseLocation
        }
    }

    private func removeExactSidecars(
        in parent: Int32,
        syncOperation: DatabaseRecoveryFileOperation
    ) throws {
        for name in Self.sidecarNames {
            do {
                try unlinkRegularIfPresent(
                    in: parent,
                    name: name,
                    operation: .removeSidecar
                )
            } catch {
                throw DatabaseRecoveryError.unsafeSidecar
            }
        }
        try syncDirectory(parent, operation: syncOperation)
    }

    private func openRegular(
        in directory: Int32,
        name: String,
        missing: DatabaseRecoveryError,
        unsafe: DatabaseRecoveryError
    ) throws -> Int32 {
        guard LocalPath.isSingleComponent(name) else { throw unsafe }
        let descriptor = SystemCall.openFile(name, in: directory)
        guard descriptor >= 0 else {
            if errno == ENOENT { throw missing }
            throw unsafe
        }
        guard SystemCall.information(of: descriptor)?.isUnsharedRegularFile == true else {
            SystemCall.close(descriptor)
            throw unsafe
        }
        return descriptor
    }

    private func createRegular(in directory: Int32, name: String) throws -> Int32 {
        guard LocalPath.isSingleComponent(name) else {
            throw DatabaseRecoveryError.restoreFailed
        }
        let descriptor = SystemCall.createFile(name, in: directory)
        guard descriptor >= 0 else { throw posixFailure() }
        return descriptor
    }

    private func ensureNameBindsToDescriptor(
        _ descriptor: Int32,
        expected: RecoveryFileIdentity,
        in directory: Int32,
        name: String,
        unsafe: DatabaseRecoveryError
    ) throws {
        guard LocalPath.isSingleComponent(name) else { throw unsafe }
        let currentIdentity: RecoveryFileIdentity
        do {
            currentIdentity = try identity(of: descriptor)
        } catch {
            throw unsafe
        }
        guard let descriptorInformation = SystemCall.information(of: descriptor),
              let nameInformation = SystemCall.information(of: name, in: directory),
              descriptorInformation.isUnsharedRegularFile,
              nameInformation.isUnsharedRegularFile,
              descriptorInformation.hasSameContent(as: nameInformation),
              currentIdentity == expected,
              RecoveryFileIdentity(information: descriptorInformation, digest: currentIdentity.digest) == expected
        else { throw unsafe }
    }

    private func verifyFinalIdentity(
        _ descriptor: Int32,
        expected: RecoveryFileIdentity,
        in directory: Int32,
        name: String,
        unsafe: DatabaseRecoveryError
    ) throws {
        try ensureParentDirectoryBinding(directory)
        try ensureNameBindsToDescriptor(
            descriptor,
            expected: expected,
            in: directory,
            name: name,
            unsafe: unsafe
        )
    }

    private func verifyRecoveryArtifact(
        _ descriptor: Int32,
        expected: RecoveryFileIdentity,
        in directory: Int32,
        name: String
    ) throws {
        try ensureParentDirectoryBinding(directory)
        try verifyRetainedRecoveryArtifact(
            descriptor,
            expected: expected,
            in: directory,
            name: name
        )
    }

    private func verifyRetainedRecoveryArtifact(
        _ descriptor: Int32,
        expected: RecoveryFileIdentity,
        in directory: Int32,
        name: String
    ) throws {
        try ensureNameBindsToDescriptor(
            descriptor,
            expected: expected,
            in: directory,
            name: name,
            unsafe: .preservationFailed
        )
        guard let information = SystemCall.information(of: descriptor),
              information.linkCount == 1,
              information.permissions & 0o777 == OwnerAccess.readOnly.rawValue else {
            throw DatabaseRecoveryError.preservationFailed
        }
    }

    private func retainPendingPreservation(
        snapshot: Int32,
        identity expected: RecoveryFileIdentity,
        parent: Int32
    ) throws {
        guard snapshot >= 0, try identity(of: snapshot) == expected else {
            throw DatabaseRecoveryError.preservationFailed
        }
        try fileOperationHandler(.retainSnapshotDescriptor)
        let retainedSnapshot = SystemCall.duplicate(snapshot)
        guard retainedSnapshot >= 0 else { throw DatabaseRecoveryError.preservationFailed }
        let retainedParent: Int32
        do {
            try fileOperationHandler(.retainParentDescriptor)
            retainedParent = SystemCall.duplicate(parent)
            guard retainedParent >= 0 else {
                throw DatabaseRecoveryError.preservationFailed
            }
        } catch {
            SystemCall.close(retainedSnapshot)
            throw DatabaseRecoveryError.preservationFailed
        }
        pendingPreservation?.close()
        pendingPreservation = PendingRecoveryPreservation(
            snapshot: retainedSnapshot,
            identity: expected,
            parent: retainedParent
        )
    }

    private func boundedByteCount(
        of descriptor: Int32,
        unsafe: DatabaseRecoveryError,
        allowUnlinked: Bool = false
    ) throws -> Int {
        let size = try stableByteCount(
            of: descriptor,
            unsafe: unsafe,
            allowUnlinked: allowUnlinked
        )
        guard size <= Int64(maximumRecoveryImageBytes),
              let count = Int(exactly: size) else {
            throw DatabaseRecoveryError.backupTooLarge(
                maximumBytes: maximumRecoveryImageBytes
            )
        }
        return count
    }

    private func stableByteCount(
        of descriptor: Int32,
        unsafe: DatabaseRecoveryError,
        allowUnlinked: Bool = false
    ) throws -> Int64 {
        guard let before = SystemCall.information(of: descriptor),
              before.kind == .regular,
              (before.linkCount == 1 || (allowUnlinked && before.linkCount == 0)),
              before.size >= 0 else {
            throw unsafe
        }
        // A sparse file could claim any size.
        guard before.size == 0 || before.allocatedSize >= before.size else {
            throw unsafe
        }
        guard let after = SystemCall.information(of: descriptor),
              before.hasSameContent(as: after),
              (after.linkCount == 1 || (allowUnlinked && after.linkCount == 0)) else {
            throw unsafe
        }
        return before.size
    }

    private func unlinkRegularIfPresent(
        in directory: Int32,
        name: String,
        operation: DatabaseRecoveryFileOperation? = nil
    ) throws {
        guard LocalPath.isSingleComponent(name) else { throw posixFailure(EINVAL) }
        guard let information = SystemCall.information(of: name, in: directory) else {
            if errno == ENOENT { return }
            throw posixFailure()
        }
        guard information.isUnsharedRegularFile else {
            throw DatabaseRecoveryError.unsafeSidecar
        }
        if let operation { try fileOperationHandler(operation) }
        guard SystemCall.remove(name, in: directory) == 0 else { throw posixFailure() }
    }

    @discardableResult
    private func unlinkIfNameBindsToDescriptor(
        _ descriptor: Int32,
        in directory: Int32,
        name: String
    ) throws -> Bool {
        guard LocalPath.isSingleComponent(name) else { throw posixFailure(EINVAL) }
        guard let nameInformation = SystemCall.information(of: name, in: directory) else {
            if errno == ENOENT { return false }
            throw posixFailure()
        }
        guard let descriptorInformation = SystemCall.information(of: descriptor),
              descriptorInformation.isUnsharedRegularFile,
              nameInformation.isUnsharedRegularFile,
              descriptorInformation.isSameFile(as: nameInformation) else {
            return false
        }
        guard SystemCall.remove(name, in: directory) == 0 else { throw posixFailure() }
        return true
    }

    private func pruneRecoverySnapshots(
        in parent: Int32,
        preserving currentName: String,
        currentIdentity: RecoveryFileIdentity
    ) throws {
        let directoryNames = try listNames(in: parent)
        var removedAny = false
        for name in directoryNames where Self.isPreservationStageName(name) {
            guard let descriptor = try? openRegular(
                in: parent,
                name: name,
                missing: .cleanupPending,
                unsafe: .cleanupPending
            ) else { continue }
            defer { SystemCall.close(descriptor) }
            removedAny = try unlinkIfNameBindsToDescriptor(
                descriptor,
                in: parent,
                name: name
            ) || removedAny
        }
        let names = directoryNames.filter(Self.isRecoverySnapshotName)
        var candidates: [RecoverySnapshotCandidate] = []
        for name in names {
            if name == currentName {
                candidates.append(RecoverySnapshotCandidate(
                    name: currentName,
                    identity: currentIdentity
                ))
                continue
            }
            if let candidate = try? recoverySnapshotCandidate(in: parent, name: name) {
                candidates.append(candidate)
            }
        }
        let newestOther = candidates
            .filter { $0.name != currentName }
            .sorted { lhs, rhs in
                if lhs.identity.modificationSeconds != rhs.identity.modificationSeconds {
                    return lhs.identity.modificationSeconds > rhs.identity.modificationSeconds
                }
                if lhs.identity.modificationNanoseconds != rhs.identity.modificationNanoseconds {
                    return lhs.identity.modificationNanoseconds > rhs.identity.modificationNanoseconds
                }
                return lhs.name > rhs.name
            }
            .first
        var preserved = Set([currentName])
        if let newestOther { preserved.insert(newestOther.name) }
        for candidate in candidates where !preserved.contains(candidate.name) {
            let descriptor = try openRegular(
                in: parent,
                name: candidate.name,
                missing: .cleanupPending,
                unsafe: .cleanupPending
            )
            defer { SystemCall.close(descriptor) }
            do {
                try verifyRetainedRecoveryArtifact(
                    descriptor,
                    expected: candidate.identity,
                    in: parent,
                    name: candidate.name
                )
            } catch {
                throw DatabaseRecoveryError.cleanupPending
            }
            removedAny = try unlinkIfNameBindsToDescriptor(
                descriptor,
                in: parent,
                name: candidate.name
            ) || removedAny
        }
        if removedAny {
            try syncDirectory(parent, operation: .syncSnapshotPruning)
        }
    }

    private func recoverySnapshotCandidate(
        in parent: Int32,
        name: String
    ) throws -> RecoverySnapshotCandidate {
        guard Self.isRecoverySnapshotName(name) else {
            throw DatabaseRecoveryError.cleanupPending
        }
        let descriptor = try openRegular(
            in: parent,
            name: name,
            missing: .cleanupPending,
            unsafe: .cleanupPending
        )
        defer { SystemCall.close(descriptor) }
        guard let before = SystemCall.information(of: descriptor),
              before.permissions & 0o777 == OwnerAccess.readOnly.rawValue else {
            throw DatabaseRecoveryError.cleanupPending
        }
        let connection = try SQLiteConnection.immutableDescriptor(descriptor)
        do {
            guard try connection.queryStrings("PRAGMA quick_check;") == ["ok"] else {
                throw DatabaseRecoveryError.cleanupPending
            }
            try connection.close()
        } catch {
            try? connection.close()
            throw DatabaseRecoveryError.cleanupPending
        }
        let verified = try identity(of: descriptor)
        guard let after = SystemCall.information(of: descriptor), before.hasSameContent(as: after) else {
            throw DatabaseRecoveryError.cleanupPending
        }
        return RecoverySnapshotCandidate(name: name, identity: verified)
    }

    private func listNames(in directory: Int32) throws -> [String] {
        guard let names = SystemCall.names(in: directory, maximum: Self.maximumBackupDirectoryEntries) else {
            throw posixFailure()
        }
        guard names.count <= Self.maximumBackupDirectoryEntries else {
            throw RecoveryDirectoryInventoryError.tooManyEntries
        }
        return names
    }

    private func identity(of descriptor: Int32) throws -> RecoveryFileIdentity {
        guard let before = SystemCall.information(of: descriptor), before.kind == .regular else {
            throw posixFailure()
        }
        let digest: String
        do {
            digest = try BoundedDescriptorRead.digest(
                descriptor: descriptor,
                exactByteCount: before.size
            )
        } catch is BoundedDescriptorReadError {
            throw DatabaseRecoveryError.backupChanged
        }
        guard let after = SystemCall.information(of: descriptor), before.hasSameContent(as: after) else {
            throw DatabaseRecoveryError.backupChanged
        }
        return RecoveryFileIdentity(information: after, digest: digest)
    }

    private func copy(
        from source: Int32,
        to destination: Int32,
        operation: DatabaseRecoveryFileOperation? = nil,
        syncOperation: DatabaseRecoveryFileOperation? = nil,
        expectedByteCount: Int64,
        sourceChanged: DatabaseRecoveryError
    ) throws -> String {
        var hasher = ContentDigest()
        do {
            try BoundedDescriptorRead.consume(
                descriptor: source,
                exactByteCount: expectedByteCount
            ) { data in
                hasher.update(data)
                let count = data.count
                var written = 0
                while written < count {
                    let result = data.withUnsafeBytes { bytes in
                        SystemCall.write(
                            destination,
                            bytes.baseAddress!.advanced(by: written),
                            count - written
                        )
                    }
                    guard result > 0 else {
                        if result < 0, errno == EINTR { continue }
                        throw posixFailure()
                    }
                    written += result
                    if let operation { try fileOperationHandler(operation) }
                }
            }
        } catch is BoundedDescriptorReadError {
            throw sourceChanged
        }
        if let syncOperation { try fileOperationHandler(syncOperation) }
        guard SystemCall.sync(destination) == 0 else { throw posixFailure() }
        return hasher.hexDigest()
    }

    private func validateDatabase(
        on descriptor: Int32,
        expected: RecoveryFileIdentity? = nil
    ) throws {
        let before = try identity(of: descriptor)
        if let expected, before != expected { throw DatabaseRecoveryError.restoreFailed }
        let connection = try SQLiteConnection.immutableDescriptor(descriptor)
        do {
            let rows = try connection.queryStrings("PRAGMA quick_check;")
            guard rows == ["ok"] else {
                throw LedgerError.integrityCheckFailed(rows.joined(separator: "; "))
            }
            try connection.close()
        } catch {
            try? connection.close()
            throw error
        }
        guard try identity(of: descriptor) == before else {
            throw DatabaseRecoveryError.restoreFailed
        }
    }

    private func syncDirectory(
        _ descriptor: Int32,
        operation: DatabaseRecoveryFileOperation
    ) throws {
        try fileOperationHandler(operation)
        guard SystemCall.sync(descriptor) == 0 else { throw posixFailure() }
    }

    private func posixFailure(_ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    private static func isBackupFilename(_ filename: String) -> Bool {
        DatabaseBackupNaming.isBackupFilename(filename)
    }

    private static func isRecoverySnapshotName(_ name: String) -> Bool {
        isCanonicalUUIDFilename(name, prefix: recoverySnapshotPrefix)
    }

    private static func isPreservationStageName(_ name: String) -> Bool {
        isCanonicalUUIDFilename(name, prefix: preservationStagePrefix)
    }

    private static func isCanonicalUUIDFilename(_ name: String, prefix: String) -> Bool {
        let suffix = ".sqlite"
        guard LocalPath.isSingleComponent(name),
              name.hasPrefix(prefix),
              name.hasSuffix(suffix) else { return false }
        let start = name.index(name.startIndex, offsetBy: prefix.count)
        let end = name.index(name.endIndex, offsetBy: -suffix.count)
        let token = String(name[start..<end])
        return UUID(uuidString: token)?.uuidString == token
    }
}

private enum RecoveryDirectoryInventoryError: Error {
    case tooManyEntries
}

private struct RecoveryDirectories {
    let parent: Int32
    let backups: Int32

    func close() {
        if backups >= 0 { SystemCall.close(backups) }
        SystemCall.close(parent)
    }
}

private struct PendingRecoveryPreservation {
    let snapshot: Int32
    let identity: RecoveryFileIdentity
    let parent: Int32

    func close() {
        SystemCall.close(snapshot)
        SystemCall.close(parent)
    }
}

private struct RecoverySnapshotCandidate {
    let name: String
    let identity: RecoveryFileIdentity
}

private struct RecoveryFileIdentity: Equatable, Sendable {
    let device: UInt64
    let inode: FileNumber
    let size: Int64
    let modificationSeconds: Int64
    let modificationNanoseconds: Int64
    let digest: String

    init(information: FileInformation, digest: String) {
        device = information.device
        inode = information.inode
        size = information.size
        modificationSeconds = information.modificationSeconds
        modificationNanoseconds = information.modificationNanoseconds
        self.digest = digest
    }

    init(artifact: DatabaseBackupArtifactIdentity) {
        device = artifact.device
        inode = artifact.inode
        size = artifact.size
        modificationSeconds = artifact.modificationSeconds
        modificationNanoseconds = artifact.modificationNanoseconds
        digest = artifact.digest
    }

    var modificationDate: Date {
        Date(
            timeIntervalSince1970: TimeInterval(modificationSeconds)
                + TimeInterval(modificationNanoseconds) / 1_000_000_000
        )
    }

    func token(filename: String) -> String {
        let value = "\(filename)|\(device)|\(inode)|\(size)|\(modificationSeconds)|\(modificationNanoseconds)|\(digest)"
        return ContentDigest.hex(of: Data(value.utf8))
    }
}
