import Foundation
import CSQLite
import Darwin
import XCTest
@testable import TokenboardCore

final class SQLiteLedgerTests: XCTestCase {
    func testFixedRecoveryImageFailsWithSQLiteFullBeforeGrowingPastCapacity() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appending(path: "growth.sqlite")
        let source = try SQLiteConnection(url: database)
        try source.execute("PRAGMA journal_mode = DELETE;")
        try source.execute("CREATE TABLE growth(value BLOB NOT NULL);")
        try source.close()
        let descriptor = Darwin.open(database.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw SQLiteGrowthInvariantError.openFailed }
        defer { Darwin.close(descriptor) }
        var information = stat()
        guard fstat(descriptor, &information) == 0,
              let byteCount = Int(exactly: information.st_size) else {
            throw SQLiteGrowthInvariantError.statFailed
        }
        let recovery = try SQLiteConnection.recoveryConnection(
            descriptor: descriptor,
            byteCount: byteCount,
            maximumBytes: byteCount
        )
        defer { try? recovery.close() }

        do {
            try recovery.execute("INSERT INTO growth VALUES(zeroblob(1048576));")
            throw SQLiteGrowthInvariantError.growthEscapedLimit
        } catch let failure as SQLiteFailure {
            guard failure.code == SQLITE_FULL else { throw failure }
        }
    }

    func testTruncateCheckpointAcceptsOnlyDocumentedCompleteResultShapes() {
        XCTAssertTrue(SQLiteConnection.isCompleteTruncateCheckpoint(
            result: SQLITE_OK,
            logFrames: -1,
            checkpointedFrames: -1
        ))
        XCTAssertTrue(SQLiteConnection.isCompleteTruncateCheckpoint(
            result: SQLITE_OK,
            logFrames: 0,
            checkpointedFrames: 0
        ))
        XCTAssertFalse(SQLiteConnection.isCompleteTruncateCheckpoint(
            result: SQLITE_OK,
            logFrames: 3,
            checkpointedFrames: 3
        ))
        XCTAssertFalse(SQLiteConnection.isCompleteTruncateCheckpoint(
            result: SQLITE_BUSY,
            logFrames: 0,
            checkpointedFrames: 0
        ))
    }

    private let fingerprintA = String(repeating: "a", count: 64)
    private let fingerprintB = String(repeating: "b", count: 64)
    private let recordHash = String(repeating: "c", count: 64)
    private let lineHash = String(repeating: "d", count: 64)

    private func makeDirectory() throws -> URL {
        let directory = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeLedger(in directory: URL? = nil) throws -> (SQLiteLedger, URL) {
        let directory = try directory ?? makeDirectory()
        return (
            try SQLiteLedger(
                databaseURL: directory.appending(path: "ledger.sqlite"),
                backupDirectory: directory.appending(path: "Backups")
            ),
            directory
        )
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        value.firstWeekday = 2
        return value
    }

    private func timestamp(_ value: String = "2026-08-05T10:00:00Z") -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func usage(
        timestamp: Date? = nil,
        modelID: String = "gpt-test",
        quantity: Int64 = 100
    ) throws -> NormalizedUsage {
        try NormalizedUsage(
            provider: .codex,
            observedModelID: modelID,
            timestamp: timestamp ?? self.timestamp(),
            metrics: [.inputUncached: quantity],
            stableSourceID: "session-a",
            stableUsageID: "turn-a"
        )
    }

    private func checkpoint(
        fingerprint: String? = nil,
        provider: Provider = .codex,
        timestamp: Date? = nil,
        byteOffset: Int64 = 120,
        lastUsageIdentityHash: String? = nil,
        lastCommittedLineHash: String? = nil,
        adapterState: [String: String] = ["current_model": "gpt-test"]
    ) -> SourceCheckpoint {
        SourceCheckpoint(
            fingerprint: fingerprint ?? fingerprintA,
            provider: provider,
            parserVersion: 1,
            byteOffset: byteOffset,
            fileSize: 120,
            modificationTime: timestamp ?? self.timestamp(),
            lastUsageIdentityHash: lastUsageIdentityHash,
            lastCommittedLineHash: lastCommittedLineHash ?? lineHash,
            cumulativeMetrics: [.inputUncached: 100, .output: 20],
            adapterState: adapterState
        )
    }

    private func skippedRecord(
        fingerprint: String? = nil,
        recordHash: String? = nil,
        reason: String = "malformed_record"
    ) -> SkippedRecord {
        SkippedRecord(
            sourceFingerprint: fingerprint ?? fingerprintA,
            byteOffset: 12,
            recordHash: recordHash ?? self.recordHash,
            parserVersion: 1,
            reason: reason
        )
    }

    func testIntegrityCheckAcceptsAMigratedLedger() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()

        try await ledger.integrityCheck()
    }

    func testIntegrityCheckRejectsATruncatedLedger() async throws {
        let (ledger, directory) = try makeLedger()
        try await ledger.migrate()
        let database = directory.appending(path: "ledger.sqlite")
        let connection = try SQLiteConnection(url: database)
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        let handle = try FileHandle(forWritingTo: database)
        try handle.truncate(atOffset: 512)
        try handle.close()

        do {
            try await ledger.integrityCheck()
            XCTFail("expected a truncated ledger to fail its integrity check")
        } catch is SQLiteFailure {
        } catch is LedgerError {
        }
    }

    private func assertStorageValidationError(
        _ operation: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("Expected storage validation failure", file: file, line: line)
        } catch is LedgerValidationError {
        } catch {
            XCTFail("Expected LedgerValidationError, received \(error)", file: file, line: line)
        }
    }

    func testCommitAggregatesSameDayAndStoresCheckpointAtomically() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let timestamp = timestamp()
        let usage = try NormalizedUsage(
            provider: .codex,
            observedModelID: "gpt-test",
            timestamp: timestamp,
            metrics: [.inputUncached: 100, .output: 20, .detailReasoningOutput: 5],
            stableSourceID: "session-a",
            stableUsageID: "turn-a"
        )
        let checkpoint = checkpoint(timestamp: timestamp)

        try await ledger.commit([usage, usage], skipped: [], checkpoint: checkpoint)

        let rows = try await ledger.usageRows(in: nil, calendar: calendar)
        XCTAssertEqual(rows.first(where: { $0.metric == .inputUncached })?.quantity, 200)
        XCTAssertEqual(rows.first(where: { $0.metric == .detailReasoningOutput })?.aggregation, .informationalSubset)
        let storedCheckpoint = try await ledger.checkpoint(for: fingerprintA)
        XCTAssertEqual(storedCheckpoint, checkpoint)
    }

    func testCommitAggregatesUsageIntoCalendarHourBuckets() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let usage = try [
            self.usage(timestamp: timestamp("2026-08-11T07:05:00Z"), quantity: 100),
            self.usage(timestamp: timestamp("2026-08-11T07:55:00Z"), quantity: 50),
            self.usage(timestamp: timestamp("2026-08-11T08:00:00Z"), quantity: 25),
        ]

        try await ledger.commit(
            usage,
            skipped: [],
            checkpoint: checkpoint()
        )

        let rows = try await ledger.hourlyUsageRows(in: nil, calendar: calendar)

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map(\.quantity), [150, 25])
        XCTAssertEqual(rows.map { calendar.component(.hour, from: $0.hourStart) }, [9, 10])
    }

    func testCommitStoresProviderOnlyFiveMinuteActivitySlices() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let codexUsage = try [
            usage(timestamp: timestamp("2026-08-11T07:01:00Z"), quantity: 100),
            usage(timestamp: timestamp("2026-08-11T07:04:59Z"), quantity: 50),
            usage(timestamp: timestamp("2026-08-11T07:05:00Z"), quantity: 25),
        ]
        let informationalOnly = try NormalizedUsage(
            provider: .codex,
            observedModelID: "gpt-test",
            timestamp: timestamp("2026-08-11T07:10:00Z"),
            metrics: [.detailReasoningOutput: 500],
            stableSourceID: "session-a",
            stableUsageID: "turn-informational"
        )

        try await ledger.commit(
            codexUsage + [informationalOnly],
            skipped: [],
            checkpoint: checkpoint()
        )

        let rows = try await ledger.activitySliceRows(in: nil, calendar: calendar)

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map(\.sliceStart), [
            timestamp("2026-08-11T07:00:00Z"),
            timestamp("2026-08-11T07:05:00Z"),
        ])
        XCTAssertEqual(rows.map(\.provider), [.codex, .codex])
    }

    func testActivitySliceCoverageBeginsAtMigrationUntilOlderHistoryIsImported() async throws {
        let (ledger, directory) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let beforeMigration = Date()
        try await ledger.migrate()

        let queriedInitialCoverage = try await ledger.activitySliceCoverageStart()
        let initialCoverage = try XCTUnwrap(queriedInitialCoverage)
        XCTAssertGreaterThanOrEqual(initialCoverage, beforeMigration.addingTimeInterval(-1))

        let historical = timestamp("2020-01-02T10:17:00Z")
        try await ledger.commit(
            [try usage(timestamp: historical)],
            skipped: [],
            checkpoint: checkpoint(timestamp: historical)
        )

        let queriedImportedCoverage = try await ledger.activitySliceCoverageStart()
        XCTAssertEqual(
            queriedImportedCoverage,
            timestamp("2020-01-02T10:15:00Z")
        )
    }

    func testHourlyCoverageBeginsAtMigrationUntilOlderHistoryIsImported() async throws {
        let (ledger, directory) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        let beforeMigration = Date()
        try await ledger.migrate()
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        XCTAssertEqual(
            try connection.queryStrings("SELECT version FROM schema_migrations ORDER BY version;"),
            Migrations.all.map { String($0.version) }
        )
        XCTAssertEqual(
            try connection.queryStrings("SELECT applied_at FROM schema_migrations WHERE version = 4;" ).count,
            1
        )
        let queriedInitialCoverage = try await ledger.hourlyUsageCoverageStart()
        let initialCoverage = try XCTUnwrap(queriedInitialCoverage)

        XCTAssertGreaterThanOrEqual(initialCoverage, beforeMigration.addingTimeInterval(-1))

        let historical = timestamp("2020-01-02T10:15:00Z")
        try await ledger.commit(
            [try usage(timestamp: historical)],
            skipped: [],
            checkpoint: checkpoint(timestamp: historical)
        )

        let queriedImportedCoverage = try await ledger.hourlyUsageCoverageStart()
        let importedCoverage = try XCTUnwrap(queriedImportedCoverage)
        XCTAssertEqual(importedCoverage, Date(timeIntervalSince1970: TimeInterval(UsageBucket.start(of: historical))))
    }

    func testMissingSourceNeverDeletesCommittedRows() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let expectedUsage = try usage()
        try await ledger.commit([expectedUsage], skipped: [], checkpoint: checkpoint())

        let firstRead = try await ledger.usageRows(in: nil, calendar: calendar)
        let secondRead = try await ledger.usageRows(in: nil, calendar: calendar)
        let storedCheckpoint = try await ledger.checkpoint(for: fingerprintA)
        XCTAssertEqual(firstRead, secondRead)
        XCTAssertEqual(firstRead.first?.quantity, 100)
        XCTAssertEqual(storedCheckpoint, checkpoint())
    }

    func testInvalidCheckpointRollsBackUsageAndSkippedRecords() async throws {
        let (ledger, directory) = try makeLedger()
        try await ledger.migrate()
        let invalidCheckpoint = checkpoint(byteOffset: -1)

        do {
            try await ledger.commit([try usage()], skipped: [skippedRecord()], checkpoint: invalidCheckpoint)
            XCTFail("Expected invalid checkpoint to fail its SQLite constraint")
        } catch let failure as SQLiteFailure {
            XCTAssertEqual(failure.code, 19)
        } catch {
            XCTFail("Expected SQLiteFailure, received \(error)")
        }

        let rows = try await ledger.usageRows(in: nil, calendar: calendar)
        let activity = try await ledger.activitySliceRows(in: nil, calendar: calendar)
        let checkpoint = try await ledger.checkpoint(for: fingerprintA)
        XCTAssertEqual(rows, [])
        XCTAssertEqual(activity, [])
        XCTAssertNil(checkpoint)
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        XCTAssertEqual(try connection.queryStrings("SELECT record_hash FROM skipped_records;"), [])
    }

    func testSkippedRecordCountReportsOnlyCommittedUniqueDiagnostics() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let first = skippedRecord()
        let second = SkippedRecord(
            sourceFingerprint: fingerprintA,
            byteOffset: 13,
            recordHash: String(repeating: "e", count: 64),
            parserVersion: 1,
            reason: "missing_model"
        )

        try await ledger.commit(
            [],
            skipped: [first, first, second],
            checkpoint: checkpoint()
        )

        let skippedRecordCount = try await ledger.skippedRecordCount()
        XCTAssertEqual(skippedRecordCount, 2)
    }

    func testSkippedRecordCountsPersistByCheckpointProvider() async throws {
        let (ledger, directory) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await ledger.migrate()
        try await ledger.commit(
            [],
            skipped: [skippedRecord()],
            checkpoint: checkpoint(provider: .codex)
        )
        try await ledger.commit(
            [],
            skipped: [skippedRecord(
                fingerprint: fingerprintB,
                recordHash: String(repeating: "e", count: 64)
            )],
            checkpoint: checkpoint(fingerprint: fingerprintB, provider: .claudeCode)
        )
        try await ledger.shutdown()

        let reopened = try SQLiteLedger(
            databaseURL: directory.appending(path: "ledger.sqlite"),
            backupDirectory: directory.appending(path: "Backups")
        )
        try await reopened.migrate()
        let counts = try await reopened.skippedRecordCountsByProvider()

        XCTAssertEqual(counts, [.codex: 1, .claudeCode: 1])
        try await reopened.shutdown()
    }

    /// The counts are remembered between reads, so every write that can change them has to be seen.
    func testSkippedRecordCountsFollowEveryWriteThatChangesThem() async throws {
        let (ledger, directory) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await ledger.migrate()
        let empty = try await ledger.skippedRecordCountsByProvider()
        XCTAssertEqual(empty, [:])

        try await ledger.commit([], skipped: [skippedRecord()], checkpoint: checkpoint(provider: .codex))
        var total = try await ledger.skippedRecordCount()
        var counts = try await ledger.skippedRecordCountsByProvider()
        XCTAssertEqual(total, 1)
        XCTAssertEqual(counts, [.codex: 1])

        try await ledger.commit([], skipped: [], checkpoint: checkpoint(provider: .codex, byteOffset: 240))
        counts = try await ledger.skippedRecordCountsByProvider()
        XCTAssertEqual(counts, [.codex: 1])

        // A record whose source has no checkpoint yet counts in the total, and joins its provider with the checkpoint.
        try await ledger.commit(
            [],
            skipped: [skippedRecord(fingerprint: fingerprintB, recordHash: String(repeating: "e", count: 64))],
            checkpoint: checkpoint(provider: .codex, byteOffset: 360)
        )
        total = try await ledger.skippedRecordCount()
        counts = try await ledger.skippedRecordCountsByProvider()
        XCTAssertEqual(total, 2)
        XCTAssertEqual(counts, [.codex: 1])
        try await ledger.commit([], skipped: [], checkpoint: checkpoint(fingerprint: fingerprintB, provider: .claudeCode))
        counts = try await ledger.skippedRecordCountsByProvider()
        XCTAssertEqual(counts, [.codex: 1, .claudeCode: 1])
    }

    /// Opt-in: reads the counts after each of many log writes, over a synthetic ledger with a long history.
    func testSkippedRecordCountReadsStayCheapAfterEachWrite() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["TOKENBOARD_RUN_BENCHMARK"] == "1",
            "Set TOKENBOARD_RUN_BENCHMARK=1 to run the skipped-record benchmark"
        )
        let (ledger, directory) = try makeLedger()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await ledger.migrate()
        for source in 0..<2_000 {
            let fingerprint = String(format: "%064x", source + 1)
            try await ledger.commit(
                [],
                skipped: (0..<50).map { index in
                    SkippedRecord(
                        sourceFingerprint: fingerprint,
                        byteOffset: Int64(index),
                        recordHash: String(format: "%064x", index),
                        parserVersion: 1,
                        reason: "malformed_record"
                    )
                },
                checkpoint: checkpoint(fingerprint: fingerprint)
            )
        }
        let clock = ContinuousClock()
        var reading = Duration.zero
        for write in 0..<20 {
            try await ledger.commit(
                [], skipped: [], checkpoint: checkpoint(fingerprint: String(format: "%064x", 1), byteOffset: Int64(write))
            )
            let start = clock.now
            let total = try await ledger.skippedRecordCount()
            let counts = try await ledger.skippedRecordCountsByProvider()
            reading += clock.now - start
            XCTAssertEqual(total, 100_000)
            XCTAssertEqual(counts, [.codex: 100_000])
        }
        print("skipped-record counts: \(reading / 20) per write over 100,000 records")
        XCTAssertLessThan(reading / 20, .milliseconds(1))
    }

    func testExistingQuantityOverflowRollsBackUsageSkippedRecordsAndCheckpoint() async throws {
        let (ledger, directory) = try makeLedger()
        try await ledger.migrate()
        try await ledger.commit(
            [try usage(quantity: .max)],
            skipped: [],
            checkpoint: checkpoint()
        )

        do {
            try await ledger.commit(
                [try usage(quantity: 1)],
                skipped: [skippedRecord()],
                checkpoint: checkpoint(fingerprint: fingerprintB)
            )
            XCTFail("Expected SQLite integer-storage constraint to reject overflow")
        } catch let failure as SQLiteFailure {
            XCTAssertNotEqual(failure.code, 0)
        }

        let rows = try await ledger.usageRows(in: nil, calendar: calendar)
        XCTAssertEqual(rows.first?.quantity, .max)
        let overflowCheckpoint = try await ledger.checkpoint(for: fingerprintB)
        XCTAssertNil(overflowCheckpoint)
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        XCTAssertEqual(try connection.queryStrings("SELECT record_hash FROM skipped_records;"), [])
    }

    func testPrivacyBoundaryRejectsUnsafeContentBeforePersistence() async throws {
        let (ledger, directory) = try makeLedger()
        try await ledger.migrate()
        let calendar = calendar

        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage(modelID: "prompt\ncontents")],
                skipped: [],
                checkpoint: self.checkpoint()
            )
        }
        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage()],
                skipped: [self.skippedRecord(reason: "/private/session/path")],
                checkpoint: self.checkpoint()
            )
        }
        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage()],
                skipped: [],
                checkpoint: self.checkpoint(fingerprint: "fingerprint-a")
            )
        }
        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage()],
                skipped: [],
                checkpoint: self.checkpoint(lastCommittedLineHash: "line-hash")
            )
        }
        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage()],
                skipped: [SkippedRecord(
                    sourceFingerprint: self.fingerprintA,
                    byteOffset: 12,
                    recordHash: "record-hash",
                    parserVersion: 1,
                    reason: "malformed_record"
                )],
                checkpoint: self.checkpoint()
            )
        }
        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage()],
                skipped: [SkippedRecord(
                    sourceFingerprint: "source-fingerprint",
                    byteOffset: 12,
                    recordHash: self.recordHash,
                    parserVersion: 1,
                    reason: "malformed_record"
                )],
                checkpoint: self.checkpoint()
            )
        }
        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage()],
                skipped: [],
                checkpoint: self.checkpoint(lastUsageIdentityHash: "identity-hash")
            )
        }
        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage()],
                skipped: [],
                checkpoint: self.checkpoint(adapterState: ["source_path": "/private/session/path"])
            )
        }
        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage(modelID: "gpt\u{0000}test")],
                skipped: [],
                checkpoint: self.checkpoint()
            )
        }

        let rows = try await ledger.usageRows(in: nil, calendar: calendar)
        let storedCheckpoint = try await ledger.checkpoint(for: fingerprintA)
        XCTAssertEqual(rows, [])
        XCTAssertNil(storedCheckpoint)
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        XCTAssertEqual(try connection.queryStrings("SELECT record_hash FROM skipped_records;"), [])
    }

    func testPrivacyBoundaryRejectsUnsafeCurrentModelValuesWithoutPersistence() async throws {
        let (ledger, directory) = try makeLedger()
        try await ledger.migrate()
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        let unsafeModels = [
            "/private/session/path",
            "../session-a",
            "https://example.test/repo",
            "raw prompt words",
            "<not-synthetic>"
        ]

        for (index, modelID) in unsafeModels.enumerated() {
            let fingerprint = String(repeating: String(index), count: 64)
            await assertStorageValidationError {
                try await ledger.commit(
                    [try self.usage()],
                    skipped: [self.skippedRecord()],
                    checkpoint: self.checkpoint(
                        fingerprint: fingerprint,
                        adapterState: ["current_model": modelID]
                    )
                )
            }

            let rows = try await ledger.usageRows(in: nil, calendar: calendar)
            let checkpoint = try await ledger.checkpoint(for: fingerprint)
            XCTAssertEqual(rows, [])
            XCTAssertNil(checkpoint)
            XCTAssertEqual(try connection.queryStrings("SELECT record_hash FROM skipped_records;"), [])
        }
    }

    func testIdentifierShapedCurrentModelsRemainCountable() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let models = ["gpt-5.6-sol", "claude-opus-5", "<synthetic>"]
        let fingerprints = ["e", "f", "0"].map { String(repeating: $0, count: 64) }

        for (modelID, fingerprint) in zip(models, fingerprints) {
            try await ledger.commit(
                [try usage(modelID: modelID)],
                skipped: [],
                checkpoint: checkpoint(
                    fingerprint: fingerprint,
                    adapterState: ["current_model": modelID]
                )
            )
        }

        let rows = try await ledger.usageRows(in: nil, calendar: calendar)
        XCTAssertEqual(Set(rows.map(\.observedModelID)), Set(models))
    }

    func testSaltIsStableAfterReopeningAndProviderFingerprintsAreSeparated() async throws {
        let directory = try makeDirectory()
        let (ledger, _) = try makeLedger(in: directory)
        try await ledger.migrate()
        let codexFingerprint = try await ledger.sourceFingerprint(provider: .codex, stableID: "session-a")
        let claudeFingerprint = try await ledger.sourceFingerprint(provider: .claudeCode, stableID: "session-a")
        XCTAssertNotEqual(codexFingerprint, claudeFingerprint)

        let (reopened, _) = try makeLedger(in: directory)
        try await reopened.migrate()
        let reopenedFingerprint = try await reopened.sourceFingerprint(provider: .codex, stableID: "session-a")
        XCTAssertEqual(codexFingerprint, reopenedFingerprint)
    }

    func testIntervalUsesLocalDaysAcrossDSTBoundary() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let firstTimestamp = timestamp("2026-03-29T00:30:00Z")
        let secondTimestamp = timestamp("2026-03-30T00:30:00Z")
        try await ledger.commit(
            [try usage(timestamp: firstTimestamp)],
            skipped: [],
            checkpoint: checkpoint(timestamp: firstTimestamp)
        )
        try await ledger.commit(
            [try usage(timestamp: secondTimestamp)],
            skipped: [],
            checkpoint: checkpoint(timestamp: secondTimestamp)
        )

        var dayComponents = DateComponents()
        dayComponents.year = 2026
        dayComponents.month = 3
        dayComponents.day = 29
        let start = calendar.date(from: dayComponents)!
        let followingDay = calendar.date(byAdding: .day, value: 1, to: start)!
        let end = calendar.date(byAdding: .day, value: 2, to: start)!
        let firstDay = try await ledger.usageRows(in: DateInterval(start: start, end: followingDay), calendar: calendar)
        let bothDays = try await ledger.usageRows(in: DateInterval(start: start, end: end), calendar: calendar)
        XCTAssertEqual(firstDay.count, 1)
        XCTAssertEqual(bothDays.count, 2)
    }

    func testTextBinderPreservesEmbeddedNULAndMultibyteValues() throws {
        let directory = try makeDirectory()
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        let value = "safe\u{0000}multibyte-✓"
        XCTAssertEqual(try connection.textBindingRoundTripForTesting(value), value)
    }

    private func agentActivity(
        modelID: String = "gpt-test",
        timestamp: Date? = nil,
        delta: AgentActivityDelta
    ) -> AgentActivityObservation {
        AgentActivityObservation(
            provider: .codex,
            observedModelID: modelID,
            timestamp: timestamp ?? self.timestamp(),
            delta: delta
        )
    }

    private func agentActivityQuantities(
        _ rows: [AgentActivityRow]
    ) -> [AgentActivityCounter: Int64] {
        rows.reduce(into: [:]) { result, row in result[row.counter, default: 0] += row.quantity }
    }

    func testCommitStoresAgentActivityFromUsageAndObservationsWithTheCheckpoint() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let request = try NormalizedUsage(
            provider: .codex,
            observedModelID: "gpt-test",
            timestamp: timestamp(),
            metrics: [.inputUncached: 100, .inputCacheRead: 400, .output: 20],
            stableSourceID: "session-a",
            stableUsageID: "turn-a"
        )

        try await ledger.commit(
            [request, try usage(quantity: 50)],
            agentActivity: [
                agentActivity(delta: .init(tasks: 1, toolCalls: 3)),
                agentActivity(delta: .init(linesAdded: 12, linesRemoved: 5))
            ],
            skipped: [],
            checkpoint: checkpoint()
        )

        let rows = try await ledger.agentActivityRows(in: nil, calendar: calendar)
        XCTAssertEqual(agentActivityQuantities(rows), [
            .tasks: 1, .toolCalls: 3, .linesAdded: 12, .linesRemoved: 5,
            .requests: 2, .contextTokens: 550, .contextPeak: 500, .activityTokens: 570
        ])
        XCTAssertEqual(Set(rows.map(\.localDay.value)), ["2026-08-05"])
        let storedCheckpoint = try await ledger.checkpoint(for: fingerprintA)
        XCTAssertEqual(storedCheckpoint, checkpoint())
    }

    func testToolCallQuarterHoursSumModelsPerProviderAndCoverageStartsAtTheFirstCountedOne() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let emptyCoverage = try await ledger.agentActivityCoverageStart(.toolCalls)
        XCTAssertNil(emptyCoverage)
        try await ledger.commit(
            [],
            agentActivity: [
                agentActivity(timestamp: timestamp("2026-08-05T09:50:00Z"), delta: .init(tasks: 1)),
                agentActivity(modelID: "gpt-a", timestamp: timestamp("2026-08-05T10:01:00Z"), delta: .init(toolCalls: 3)),
                agentActivity(modelID: "gpt-b", timestamp: timestamp("2026-08-05T10:14:00Z"), delta: .init(toolCalls: 4)),
                AgentActivityObservation(
                    provider: .claudeCode,
                    observedModelID: "claude-test",
                    timestamp: timestamp("2026-08-05T10:05:00Z"),
                    delta: .init(toolCalls: 5)
                ),
                agentActivity(timestamp: timestamp("2026-08-05T11:00:00Z"), delta: .init(toolCalls: 9)),
            ],
            skipped: [],
            checkpoint: checkpoint()
        )

        let rows = try await ledger.agentActivityQuarterHours(
            .toolCalls,
            in: DateInterval(start: timestamp("2026-08-05T10:00:00Z"), end: timestamp("2026-08-05T11:00:00Z"))
        )
        let bucket = UsageBucket.start(of: timestamp("2026-08-05T10:00:00Z"))
        XCTAssertEqual(rows, [
            AgentActivityQuarterHour(bucketStart: bucket, provider: .claudeCode, quantity: 5),
            AgentActivityQuarterHour(bucketStart: bucket, provider: .codex, quantity: 7),
        ])
        let coverage = try await ledger.agentActivityCoverageStart(.toolCalls)
        XCTAssertEqual(coverage, timestamp("2026-08-05T10:00:00Z"), "a task without tool calls does not start coverage")
        do {
            _ = try await ledger.agentActivityQuarterHours(.contextPeak, in: DateInterval(start: timestamp(), duration: 900))
            XCTFail("Expected a maximum counter to be refused")
        } catch LedgerError.corruptData {}
    }

    func testHumanPromptCoverageStartsAtTheFirstTaskInALedgerThatNeverCountedInjectedMessages() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let empty = try await ledger.humanPromptCoverageStart()
        XCTAssertNil(empty)
        try await ledger.commit(
            [],
            agentActivity: [agentActivity(timestamp: timestamp("2026-08-05T09:50:00Z"), delta: .init(tasks: 1))],
            skipped: [],
            checkpoint: checkpoint()
        )
        let coverage = try await ledger.humanPromptCoverageStart()
        XCTAssertEqual(coverage, timestamp("2026-08-05T09:45:00Z"))
    }

    func testHumanPromptCoverageStartsAtTheUpgradeWhenTasksWereCountedBeforeIt() async throws {
        let root = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appending(path: "ledger.sqlite")
        let backups = root.appending(path: "Backups")
        let connection = try SQLiteConnection(url: database)
        try DatabaseMigrator(
            connection: connection,
            backupDirectory: backups,
            migrations: Array(Migrations.all.prefix(14))
        ).migrate()
        try connection.execute("""
        INSERT INTO agent_activity_buckets VALUES(1785923100, 'claude_code', 'claude-test', 'tasks', 3);
        """)
        try connection.close()

        let before = Date()
        let ledger = try SQLiteLedger(databaseURL: database, backupDirectory: backups)
        try await ledger.migrate()
        let coverage = try await ledger.humanPromptCoverageStart()
        let tasks = try await ledger.agentActivityCoverageStart(.tasks)
        try await ledger.shutdown()

        XCTAssertEqual(tasks, Date(timeIntervalSince1970: 1_785_923_100))
        let mark = try XCTUnwrap(coverage)
        XCTAssertGreaterThanOrEqual(mark.timeIntervalSince1970, before.timeIntervalSince1970.rounded(.down))
        XCTAssertLessThanOrEqual(mark.timeIntervalSince1970, Date().timeIntervalSince1970)
    }

    func testContextPeakKeepsTheLargestRequestAcrossCommitsWhileOtherCountersSum() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        for quantity: Int64 in [300, 100, 200] {
            try await ledger.commit(
                [try usage(quantity: quantity)],
                agentActivity: [agentActivity(delta: .init(toolCalls: 1))],
                skipped: [],
                checkpoint: checkpoint()
            )
        }

        let rows = try await ledger.agentActivityRows(in: nil, calendar: calendar)
        XCTAssertEqual(agentActivityQuantities(rows), [
            .toolCalls: 3, .requests: 3, .contextTokens: 600, .contextPeak: 300, .activityTokens: 600
        ])
    }

    func testAgentActivityOverflowRollsBackUsageAndCheckpoint() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        try await ledger.commit(
            [],
            agentActivity: [agentActivity(delta: .init(toolCalls: .max))],
            skipped: [],
            checkpoint: checkpoint()
        )

        do {
            try await ledger.commit(
                [try usage(quantity: 1)],
                agentActivity: [agentActivity(delta: .init(toolCalls: 1))],
                skipped: [],
                checkpoint: checkpoint(fingerprint: fingerprintB)
            )
            XCTFail("Expected the integer-storage constraint to reject overflow")
        } catch let failure as SQLiteFailure {
            XCTAssertNotEqual(failure.code, 0)
        }

        let usageRows = try await ledger.usageRows(in: nil, calendar: calendar)
        XCTAssertEqual(usageRows, [])
        let rows = try await ledger.agentActivityRows(in: nil, calendar: calendar)
        XCTAssertEqual(agentActivityQuantities(rows), [.toolCalls: .max])
        let overflowCheckpoint = try await ledger.checkpoint(for: fingerprintB)
        XCTAssertNil(overflowCheckpoint)
    }

    func testPrivacyBoundaryRejectsUnsafeAgentActivityModelsBeforePersistence() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let calendar = calendar

        await assertStorageValidationError {
            try await ledger.commit(
                [try self.usage()],
                agentActivity: [self.agentActivity(modelID: "prompt\ncontents", delta: .init(tasks: 1))],
                skipped: [],
                checkpoint: self.checkpoint()
            )
        }
        await assertStorageValidationError {
            try await ledger.commitAgentActivityBackfill(
                [AgentActivityBucketRow(
                    bucketStart: UsageBucket.start(of: self.timestamp()),
                    provider: .codex,
                    observedModelID: "/private/session/path",
                    counter: .tasks,
                    quantity: 1
                )],
                fingerprint: self.fingerprintA,
                expected: AgentActivityBackfillPrefix(usageEnd: 120, adapterEnd: 0)
            )
        }

        let rows = try await ledger.agentActivityRows(in: nil, calendar: calendar)
        let usageRows = try await ledger.usageRows(in: nil, calendar: calendar)
        let storedCheckpoint = try await ledger.checkpoint(for: fingerprintA)
        XCTAssertEqual(rows, [])
        XCTAssertEqual(usageRows, [])
        XCTAssertNil(storedCheckpoint)
    }

    func testAgentActivityRowsFilterByLocalDay() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        try await ledger.commit(
            [],
            agentActivity: [
                agentActivity(timestamp: timestamp("2026-08-04T10:00:00Z"), delta: .init(tasks: 1)),
                agentActivity(timestamp: timestamp("2026-08-05T10:00:00Z"), delta: .init(tasks: 2))
            ],
            skipped: [],
            checkpoint: checkpoint()
        )
        let start = calendar.startOfDay(for: timestamp("2026-08-05T10:00:00Z"))
        let interval = DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start)!)

        let rows = try await ledger.agentActivityRows(in: interval, calendar: calendar)

        XCTAssertEqual(rows.map(\.quantity), [2])
    }

    func testNewSourcesAreCountedFromTheirFirstByte() async throws {
        let (ledger, _) = try makeLedger()
        try await ledger.migrate()
        let missing = try await ledger.agentActivityBackfillPrefix(for: fingerprintA)
        XCTAssertNil(missing)

        try await ledger.commit([try usage()], skipped: [], checkpoint: checkpoint())
        try await ledger.commit(
            [try usage()],
            skipped: [],
            checkpoint: checkpoint(byteOffset: 240)
        )

        let offset = try await ledger.agentActivityBackfillPrefix(for: fingerprintA)
        XCTAssertEqual(offset, .counted)
        let pending = try await ledger.agentActivityBackfillPendingCountsByProvider()
        XCTAssertEqual(pending, [:])
    }

    func testAgentActivityBackfillCommitsExactlyOnceAndRejectsStaleOffsets() async throws {
        let (ledger, directory) = try makeLedger()
        try await ledger.migrate()
        try await ledger.commit([try usage()], skipped: [], checkpoint: checkpoint())
        try await ledger.commit(
            [try usage()],
            skipped: [],
            checkpoint: checkpoint(fingerprint: fingerprintB, provider: .claudeCode)
        )
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        try connection.execute(
            "UPDATE source_checkpoints SET agent_activity_counted_from_offset = 120;"
        )
        let pending = try await ledger.agentActivityBackfillPendingCountsByProvider()
        XCTAssertEqual(pending, [.codex: 1, .claudeCode: 1])
        let backfilledRow = AgentActivityBucketRow(
            bucketStart: UsageBucket.start(of: timestamp()),
            provider: .codex,
            observedModelID: "gpt-test",
            counter: .tasks,
            quantity: 4
        )

        do {
            try await ledger.commitAgentActivityBackfill([backfilledRow], fingerprint: fingerprintA, expected: .init(usageEnd: 60, adapterEnd: 0))
            XCTFail("Expected a stale offset to be rejected")
        } catch let error as LedgerError {
            XCTAssertEqual(error, .staleAgentActivityBackfill)
        }
        try await ledger.commitAgentActivityBackfill([backfilledRow], fingerprint: fingerprintA, expected: .init(usageEnd: 120, adapterEnd: 0))
        do {
            try await ledger.commitAgentActivityBackfill([backfilledRow], fingerprint: fingerprintA, expected: .init(usageEnd: 120, adapterEnd: 0))
            XCTFail("Expected a repeated backfill to be rejected")
        } catch let error as LedgerError {
            XCTAssertEqual(error, .staleAgentActivityBackfill)
        }

        let rows = try await ledger.agentActivityRows(in: nil, calendar: calendar)
        XCTAssertEqual(rows.filter { $0.counter == .tasks }.map(\.quantity), [4])
        let offset = try await ledger.agentActivityBackfillPrefix(for: fingerprintA)
        XCTAssertEqual(offset, .counted)
        let remaining = try await ledger.agentActivityBackfillPendingCountsByProvider()
        XCTAssertEqual(remaining, [.claudeCode: 1])
    }

    func testReleasingUncountableHistoryClearsOnlyThatProviderAndKeepsStoredRows() async throws {
        let (ledger, directory) = try makeLedger()
        try await ledger.migrate()
        try await ledger.commit([try usage()], skipped: [], checkpoint: checkpoint())
        try await ledger.commit(
            [try usage()],
            skipped: [],
            checkpoint: checkpoint(fingerprint: fingerprintB, provider: .claudeCode)
        )
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        try connection.execute("UPDATE source_checkpoints SET agent_activity_counted_from_offset = 120;")
        let rowsBefore = try await ledger.agentActivityRows(in: nil, calendar: calendar)

        let released = try await ledger.releaseUncountedAgentActivity(provider: .codex)
        let releasedAgain = try await ledger.releaseUncountedAgentActivity(provider: .codex)

        XCTAssertEqual(released, 1)
        XCTAssertEqual(releasedAgain, 0)
        let pending = try await ledger.agentActivityBackfillPendingCountsByProvider()
        XCTAssertEqual(pending, [.claudeCode: 1])
        let rowsAfter = try await ledger.agentActivityRows(in: nil, calendar: calendar)
        XCTAssertEqual(rowsAfter, rowsBefore)
    }

    func testUnknownAgentActivityCounterIsReportedAsCorruptData() async throws {
        let (ledger, directory) = try makeLedger()
        try await ledger.migrate()
        let connection = try SQLiteConnection(url: directory.appending(path: "ledger.sqlite"))
        try connection.execute(
            """
            INSERT INTO agent_activity_buckets VALUES(
              1786269600, 'codex', 'gpt-test', 'future_counter', 1
            );
            """
        )

        do {
            _ = try await ledger.agentActivityRows(in: nil, calendar: calendar)
            XCTFail("Expected an unknown counter to be rejected")
        } catch let error as LedgerError {
            XCTAssertEqual(error, .corruptData("agent activity enum value is invalid"))
        }
    }
}

private enum SQLiteGrowthInvariantError: Error {
    case openFailed
    case statFailed
    case growthEscapedLimit
}
