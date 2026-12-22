import CSQLite
import Foundation
import os

/// Billed responses the ledger has counted, so a response Claude Code copied into another log counts once, and
/// the one-time correction of history imported before they were recorded.
extension SQLiteLedger {
    /// Pruning scans the whole table (about 0.15 s at a million rows), so it runs at most once a day.
    static let billedResponsePruneInterval: TimeInterval = 86_400

    // MARK: - Recording

    /// The defaulted `LedgerStore` reads and writes here are `async`, so a call on the concrete ledger never
    /// resolves to the protocol's default.
    public func billedResponseOwners(
        _ ids: Set<BilledResponseID>
    ) async throws -> [BilledResponseID: BilledResponseOwner] {
        guard !ids.isEmpty else { return [:] }
        let connection = try requiredConnection()
        let statement = try prepare(
            "SELECT source_key, line_offset FROM billed_responses WHERE response_id = ?;",
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        var owners: [BilledResponseID: BilledResponseOwner] = [:]
        for id in ids {
            sqlite3_reset(statement)
            try bind(id.bytes, to: statement, at: 1, using: connection)
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let source = BilledResponseSource(bytes: try blob(statement, at: 0)) else {
                    throw LedgerError.corruptData("billed response source is invalid")
                }
                owners[id] = BilledResponseOwner(source: source, lineOffset: sqlite3_column_int64(statement, 1))
            case SQLITE_DONE:
                continue
            default:
                throw failure(sqlite3_errcode(connection.handle), using: connection)
            }
        }
        return owners
    }

    /// Records first-seen responses inside the caller's transaction. A response recorded since the scanner read
    /// its owner means the scanner decided on stale facts, so the whole commit is refused and retried later.
    func insertBilledResponseClaims(_ claims: [BilledResponseClaim], using connection: SQLiteConnection) throws {
        guard !claims.isEmpty else { return }
        let statement = try prepare(
            """
            INSERT INTO billed_responses(response_id, source_key, line_offset, responded_at)
            VALUES(?, ?, ?, ?) ON CONFLICT(response_id) DO NOTHING;
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        for claim in claims {
            sqlite3_reset(statement)
            try bind(claim.id.bytes, to: statement, at: 1, using: connection)
            try bind(claim.owner.source.bytes, to: statement, at: 2, using: connection)
            try bind(claim.owner.lineOffset, to: statement, at: 3, using: connection)
            try bind(epochSeconds(claim.respondedAt), to: statement, at: 4, using: connection)
            try stepDone(statement, using: connection)
            guard sqlite3_changes(connection.handle) == 1 else { throw LedgerError.staleBilledResponseClaim }
        }
    }

    /// Re-keys the responses a legacy source key counted, with its checkpoint.
    func moveBilledResponses(from legacyFingerprint: String, to fingerprint: String, using connection: SQLiteConnection) throws {
        guard let legacy = BilledResponseSource(fingerprint: legacyFingerprint),
              let source = BilledResponseSource(fingerprint: fingerprint) else {
            throw LedgerValidationError.invalidCheckpointFingerprint
        }
        let statement = try prepare("UPDATE billed_responses SET source_key = ? WHERE source_key = ?;", using: connection)
        defer { sqlite3_finalize(statement) }
        try bind(source.bytes, to: statement, at: 1, using: connection)
        try bind(legacy.bytes, to: statement, at: 2, using: connection)
        try stepDone(statement, using: connection)
    }

    /// Deletes Claude Code responses older than `BilledResponseRetention`. Other tools keep their logs for good, so
    /// a copy of an old response can still appear and theirs are kept, at about 60 bytes each. While history still awaits correction, which
    /// needs every response it can read, nothing is deleted, but only for one retention period after v13: by
    /// then every log the correction could read is gone, so a source that never corrects cannot keep the table
    /// growing. Returns the number deleted.
    @discardableResult
    public func pruneExpiredBilledResponses() throws -> Int {
        let connection = try requiredConnection()
        let statement = try prepare(
            """
            DELETE FROM billed_responses
            WHERE responded_at < ?1
              AND lower(hex(source_key)) NOT IN (
                SELECT substr(fingerprint, 1, 2 * \(BilledResponseSource.byteCount))
                FROM source_checkpoints WHERE provider <> ?2
              )
              AND (NOT EXISTS(SELECT 1 FROM source_checkpoints WHERE billed_responses_recorded_from_offset > 0)
                   OR COALESCE(CAST(strftime('%s', (SELECT applied_at FROM schema_migrations WHERE version = 13))
                                    AS INTEGER), ?1) < ?1);
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(epochSeconds(now().addingTimeInterval(-BilledResponseRetention.interval)), to: statement, at: 1, using: connection)
        try bind(Provider.claudeCode.rawValue, to: statement, at: 2, using: connection)
        try stepDone(statement, using: connection)
        lastBilledResponsePrune = now()
        return Int(sqlite3_changes(connection.handle))
    }

    /// Runs after a commit that recorded responses. The commit has succeeded by then, so a failed prune is
    /// logged and retried on a later commit rather than reported as a failed import.
    func pruneBilledResponsesIfDue() {
        if let lastBilledResponsePrune,
           now().timeIntervalSince(lastBilledResponsePrune) < Self.billedResponsePruneInterval {
            return
        }
        do {
            try pruneExpiredBilledResponses()
        } catch {
            Logger(subsystem: "com.tokenboard.Tokenboard", category: "billed-responses")
                .error("Pruning expired billed responses failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// The end of the prefix a source imported before billed responses were recorded, `0` once it is corrected,
    /// or `nil` when the source has no checkpoint.
    public func billedResponsesRecordedFrom(for fingerprint: String) async throws -> Int64? {
        let connection = try requiredConnection()
        let statement = try prepare(
            "SELECT billed_responses_recorded_from_offset FROM source_checkpoints WHERE fingerprint = ?;",
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(fingerprint, to: statement, at: 1, using: connection)
        switch sqlite3_step(statement) {
        case SQLITE_ROW:
            let offset = sqlite3_column_int64(statement, 0)
            guard offset >= 0 else { throw LedgerError.corruptData("billed response prefix is invalid") }
            return offset
        case SQLITE_DONE:
            return nil
        default:
            throw failure(sqlite3_errcode(connection.handle), using: connection)
        }
    }

    func blob(_ statement: OpaquePointer, at index: Int32) throws -> Data {
        guard sqlite3_column_type(statement, index) == SQLITE_BLOB, let bytes = sqlite3_column_blob(statement, index) else {
            throw LedgerError.corruptData("stored blob is missing")
        }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
    }
}
