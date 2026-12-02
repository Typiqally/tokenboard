import CSQLite
import Foundation

/// Opt-in project detail. It lives in its own tables, is written only by the scanner's detail replay, and is read
/// as UTC quarter hours so the caller cuts days in the viewing zone like every other number.
extension SQLiteLedger: ProjectDetailStore {
    /// A read covers at most the popover's week; this bounds memory if a caller passes something larger.
    static let maximumProjectBucketRows = 100_000

    public func projectDetailCheckpoint(for fingerprint: String) throws -> ProjectDetailCheckpoint {
        let connection = try requiredConnection()
        return try storedProjectDetailCheckpoint(for: fingerprint, using: connection) ?? ProjectDetailCheckpoint()
    }

    public func commitProjectDetail(
        _ rows: [ProjectUsageBucketRow],
        labels: [ProjectIdentity],
        fingerprint: String,
        expectedOffset: Int64,
        checkpoint: ProjectDetailCheckpoint
    ) throws -> Bool {
        let connection = try requiredConnection()
        guard isOpaqueDigest(fingerprint) else { throw LedgerValidationError.invalidCheckpointFingerprint }
        guard checkpoint.offset >= expectedOffset else { throw LedgerError.corruptData("project detail moved back") }
        for label in labels {
            guard isOpaqueDigest(label.id),
                  (1...ProjectWorkingDirectory.maximumLabelLength).contains(label.label.unicodeScalars.count) else {
                throw LedgerError.corruptData("project label is invalid")
            }
        }
        for row in rows {
            guard row.bucketStart % UsageBucket.seconds == 0, row.quantity >= 0,
                  isOpaqueDigest(row.projectID), isOpaqueDigest(row.sessionID) else {
                throw LedgerError.corruptData("project usage bucket is invalid")
            }
            guard ModelIdentifierPolicy.isContentSafe(row.observedModelID) else {
                throw LedgerValidationError.invalidObservedModelID
            }
        }
        let state = String(decoding: try JSONEncoder().encode(checkpoint), as: UTF8.self)

        try connection.beginTransaction()
        do {
            let storedOffset = try storedProjectDetailCheckpoint(for: fingerprint, using: connection)?.offset ?? 0
            guard storedOffset == expectedOffset else {
                try connection.rollbackTransaction()
                return false
            }
            let labelStatement = try prepare(
                """
                INSERT INTO project_labels(project_id, label) VALUES(?, ?)
                ON CONFLICT(project_id) DO UPDATE SET label = excluded.label;
                """,
                using: connection
            )
            defer { sqlite3_finalize(labelStatement) }
            for label in labels {
                sqlite3_reset(labelStatement)
                try bind(label.id, to: labelStatement, at: 1, using: connection)
                try bind(label.label, to: labelStatement, at: 2, using: connection)
                try stepDone(labelStatement, using: connection)
            }
            let rowStatement = try prepare(
                """
                INSERT INTO project_usage_buckets(
                  bucket_start, provider, project_id, session_id, observed_model_id, metric, quantity
                ) VALUES(?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(bucket_start, provider, project_id, session_id, observed_model_id, metric)
                DO UPDATE SET quantity = quantity + excluded.quantity;
                """,
                using: connection
            )
            defer { sqlite3_finalize(rowStatement) }
            for row in rows {
                sqlite3_reset(rowStatement)
                try bind(row.bucketStart, to: rowStatement, at: 1, using: connection)
                try bind(row.provider.rawValue, to: rowStatement, at: 2, using: connection)
                try bind(row.projectID, to: rowStatement, at: 3, using: connection)
                try bind(row.sessionID, to: rowStatement, at: 4, using: connection)
                try bind(row.observedModelID, to: rowStatement, at: 5, using: connection)
                try bind(row.metric.rawValue, to: rowStatement, at: 6, using: connection)
                try bind(row.quantity, to: rowStatement, at: 7, using: connection)
                try stepDone(rowStatement, using: connection)
            }
            let checkpointStatement = try prepare(
                """
                INSERT INTO project_detail_checkpoints(fingerprint, state_json) VALUES(?, ?)
                ON CONFLICT(fingerprint) DO UPDATE SET state_json = excluded.state_json;
                """,
                using: connection
            )
            defer { sqlite3_finalize(checkpointStatement) }
            try bind(fingerprint, to: checkpointStatement, at: 1, using: connection)
            try bind(state, to: checkpointStatement, at: 2, using: connection)
            try stepDone(checkpointStatement, using: connection)
            try connection.commitTransaction()
            return true
        } catch {
            try? connection.rollbackTransaction()
            throw error
        }
    }

    /// Deletes every project label, bucket and replay checkpoint, including the web start page build's detail,
    /// so that no label survives on disk: `secure_delete` zeroes the freed cells and pages, and a truncating WAL
    /// checkpoint writes them into the main file and empties the `-wal` file that still held the old pages.
    public func deleteProjectDetail() throws {
        let connection = try requiredConnection()
        try connection.execute("PRAGMA secure_delete = ON;")
        defer { try? connection.execute("PRAGMA secure_delete = OFF;") }
        try connection.transaction {
            try connection.execute(
                """
                DELETE FROM project_usage_buckets;
                DELETE FROM project_labels;
                DELETE FROM project_detail_checkpoints;
                DELETE FROM web_usage;
                DELETE FROM web_detail_checkpoints;
                """
            )
        }
        try connection.checkpointWAL()
    }

    /// Detail attributed under older project rules is deleted (securely, as by `deleteProjectDetail`) so the next
    /// replay rebuilds it from surviving logs; the rules' version is then recorded. Returns whether it deleted.
    @discardableResult
    public func resetProjectDetailIfAttributionChanged(
        to version: Int = ProjectWorkingDirectory.attributionVersion
    ) throws -> Bool {
        let connection = try requiredConnection()
        let stored = try connection.queryStrings(
            "SELECT CAST(value AS TEXT) FROM app_metadata WHERE key = 'project_attribution_version';"
        ).first.flatMap { Int($0) }
        guard stored != version else { return false }
        let reset = try hasProjectDetail()
        if reset { try deleteProjectDetail() }
        try connection.execute(
            """
            INSERT INTO app_metadata(key, value) VALUES('project_attribution_version', CAST('\(version)' AS BLOB))
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """
        )
        return reset
    }

    /// Whether any project detail is stored, from this build or the web start page build.
    public func hasProjectDetail() throws -> Bool {
        let connection = try requiredConnection()
        return try connection.queryStrings(
            """
            SELECT EXISTS(SELECT 1 FROM project_labels) OR EXISTS(SELECT 1 FROM project_usage_buckets)
                OR EXISTS(SELECT 1 FROM project_detail_checkpoints) OR EXISTS(SELECT 1 FROM web_usage)
                OR EXISTS(SELECT 1 FROM web_detail_checkpoints);
            """
        ) == ["1"]
    }

    /// Tokens per project and UTC quarter hour inside `interval`, with the labels of the projects that appear.
    public func projectUsage(in interval: DateInterval, tokenScope: UsageTokenScope) throws -> ProjectUsageSnapshot {
        let connection = try requiredConnection()
        let statement = try prepare(
            """
            SELECT bucket_start, project_id,
                   SUM(CASE WHEN \(metricPredicate(.all)) THEN quantity ELSE 0 END),
                   SUM(CASE WHEN \(metricPredicate(tokenScope)) THEN quantity ELSE 0 END)
            FROM project_usage_buckets
            WHERE bucket_start >= ? AND bucket_start < ?
            GROUP BY bucket_start, project_id
            ORDER BY bucket_start, project_id
            LIMIT \(Self.maximumProjectBucketRows + 1);
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(epochSeconds(interval.start), to: statement, at: 1, using: connection)
        try bind(epochSeconds(interval.end), to: statement, at: 2, using: connection)
        var buckets: [ProjectTokenBucket] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            guard buckets.count < Self.maximumProjectBucketRows else {
                throw LedgerError.corruptData("project detail read is too large")
            }
            let attribution = sqlite3_column_int64(statement, 2)
            let scoped = sqlite3_column_int64(statement, 3)
            guard attribution >= 0, scoped >= 0 else { throw LedgerError.corruptData("project usage is invalid") }
            buckets.append(ProjectTokenBucket(
                bucketStart: sqlite3_column_int64(statement, 0),
                projectID: try requiredText(statement, at: 1),
                attributionTokens: attribution,
                scopedTokens: scoped
            ))
        }

        let labelStatement = try prepare(
            """
            SELECT project_id, label FROM project_labels
            WHERE project_id IN (
              SELECT DISTINCT project_id FROM project_usage_buckets WHERE bucket_start >= ? AND bucket_start < ?
            );
            """,
            using: connection
        )
        defer { sqlite3_finalize(labelStatement) }
        try bind(epochSeconds(interval.start), to: labelStatement, at: 1, using: connection)
        try bind(epochSeconds(interval.end), to: labelStatement, at: 2, using: connection)
        var labels: [String: String] = [:]
        while true {
            let result = sqlite3_step(labelStatement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            labels[try requiredText(labelStatement, at: 0)] = try requiredText(labelStatement, at: 1)
        }
        return ProjectUsageSnapshot(interval: interval, tokenScope: tokenScope, buckets: buckets, labels: labels)
    }

    private func storedProjectDetailCheckpoint(
        for fingerprint: String,
        using connection: SQLiteConnection
    ) throws -> ProjectDetailCheckpoint? {
        let statement = try prepare(
            "SELECT state_json FROM project_detail_checkpoints WHERE fingerprint = ?;",
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(fingerprint, to: statement, at: 1, using: connection)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw failure(result, using: connection) }
        do {
            return try JSONDecoder().decode(
                ProjectDetailCheckpoint.self,
                from: Data(try requiredText(statement, at: 0).utf8)
            )
        } catch is DecodingError {
            throw LedgerError.corruptData("project detail checkpoint is invalid")
        }
    }

    /// Only enum-derived constants enter the SQL; every external value is bound.
    private func metricPredicate(_ scope: UsageTokenScope) -> String {
        let metrics = UsageMetric.allCases.filter(scope.includes).map { "'\($0.rawValue)'" }
        return metrics.isEmpty ? "0" : "metric IN (" + metrics.joined(separator: ",") + ")"
    }
}
