import CSQLite
import Foundation

/// Where the repositories coding agents worked in are remembered, and which sources still need the one-time
/// pass that finds them in logs imported before.
public protocol RepositoryRootStore: Sendable {
    /// Records roots with when an agent last worked in each; a root keeps the later of its two times.
    func recordRepositoryRoots(_ roots: [String: Date]) async throws
    /// Roots an agent worked in at or after `seenSince`, in path order.
    func repositoryRoots(seenSince: Date) async throws -> [String]
    /// Deletes roots last seen before `seenBefore`. Returns how many it deleted.
    @discardableResult
    func pruneRepositoryRoots(seenBefore: Date) async throws -> Int
    /// Where the source's unsearched prefix ends, or `nil` when it has none.
    func repositoryDiscoveryEnd(for fingerprint: String) async throws -> Int64?
    /// Records the roots found in a source's prefix and marks the prefix searched, in one transaction.
    func completeRepositoryDiscovery(for fingerprint: String, roots: [String: Date]) async throws
}

extension SQLiteLedger: RepositoryRootStore {
    static let maximumRepositoryRoots = 10_000

    // Transactions that call back into this actor begin and commit explicitly, as `commitProjectDetail` does:
    // CI's compiler rejects a `transaction { }` closure that captures `self` and the connection.
    public func recordRepositoryRoots(_ roots: [String: Date]) throws {
        let connection = try requiredConnection()
        try validate(roots)
        try connection.beginTransaction()
        do {
            try upsert(roots, using: connection)
            try connection.commitTransaction()
        } catch {
            try? connection.rollbackTransaction()
            throw error
        }
    }

    public func repositoryRoots(seenSince: Date) async throws -> [String] {
        let connection = try requiredConnection()
        let statement = try prepare(
            """
            SELECT root FROM repository_roots WHERE last_seen >= ? ORDER BY root
            LIMIT \(Self.maximumRepositoryRoots);
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(epochSeconds(seenSince), to: statement, at: 1, using: connection)
        var roots: [String] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw failure(result, using: connection) }
            roots.append(try requiredText(statement, at: 0))
        }
        return roots
    }

    @discardableResult
    public func pruneRepositoryRoots(seenBefore: Date) async throws -> Int {
        let connection = try requiredConnection()
        // Pruned paths are zeroed like deleted ones, so a later secure delete has nothing left to miss.
        try connection.execute("PRAGMA secure_delete = ON;")
        defer { try? connection.execute("PRAGMA secure_delete = OFF;") }
        let statement = try prepare("DELETE FROM repository_roots WHERE last_seen < ?;", using: connection)
        defer { sqlite3_finalize(statement) }
        try bind(epochSeconds(seenBefore), to: statement, at: 1, using: connection)
        try stepDone(statement, using: connection)
        return Int(sqlite3_changes(connection.handle))
    }

    public func repositoryDiscoveryEnd(for fingerprint: String) async throws -> Int64? {
        let connection = try requiredConnection()
        let statement = try prepare(
            "SELECT end_offset FROM repository_discovery_pending WHERE fingerprint = ?;",
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(fingerprint, to: statement, at: 1, using: connection)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw failure(result, using: connection) }
        return sqlite3_column_int64(statement, 0)
    }

    public func completeRepositoryDiscovery(for fingerprint: String, roots: [String: Date]) throws {
        let connection = try requiredConnection()
        try validate(roots)
        try connection.beginTransaction()
        do {
            try upsert(roots, using: connection)
            let statement = try prepare(
                "DELETE FROM repository_discovery_pending WHERE fingerprint = ?;",
                using: connection
            )
            defer { sqlite3_finalize(statement) }
            try bind(fingerprint, to: statement, at: 1, using: connection)
            try stepDone(statement, using: connection)
            try connection.commitTransaction()
        } catch {
            try? connection.rollbackTransaction()
            throw error
        }
    }

    /// Marks every imported source's prefix as unsearched, so turning line counting back on finds the
    /// repositories of the history imported while it was off.
    public func markRepositoryDiscoveryPending() async throws {
        let connection = try requiredConnection()
        try connection.execute(
            """
            INSERT INTO repository_discovery_pending(fingerprint, end_offset)
              SELECT fingerprint, byte_offset FROM source_checkpoints WHERE byte_offset > 0
            ON CONFLICT(fingerprint) DO UPDATE SET end_offset = MAX(end_offset, excluded.end_offset);
            """
        )
    }

    public func repositoryDiscoveryPendingCountsByProvider() async throws -> [Provider: Int] {
        let connection = try requiredConnection()
        var counts: [Provider: Int] = [:]
        for provider in Provider.allCases {
            let statement = try prepare(
                """
                SELECT COUNT(*) FROM repository_discovery_pending AS pending
                JOIN source_checkpoints AS source USING(fingerprint) WHERE source.provider = ?;
                """,
                using: connection
            )
            defer { sqlite3_finalize(statement) }
            try bind(provider.rawValue, to: statement, at: 1, using: connection)
            guard sqlite3_step(statement) == SQLITE_ROW else { throw failure(SQLITE_ERROR, using: connection) }
            counts[provider] = Int(sqlite3_column_int64(statement, 0))
        }
        return counts
    }

    /// After a pass that visited every file of a provider, what is still pending belongs to logs that are gone.
    @discardableResult
    public func releaseRepositoryDiscovery(provider: Provider) async throws -> Int {
        let connection = try requiredConnection()
        let statement = try prepare(
            """
            DELETE FROM repository_discovery_pending WHERE fingerprint IN (
              SELECT fingerprint FROM source_checkpoints WHERE provider = ?
            );
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        try bind(provider.rawValue, to: statement, at: 1, using: connection)
        try stepDone(statement, using: connection)
        return Int(sqlite3_changes(connection.handle))
    }

    public func hasRepositoryRoots() async throws -> Bool {
        let connection = try requiredConnection()
        return try connection.queryStrings(
            """
            SELECT EXISTS(SELECT 1 FROM repository_roots)
                OR EXISTS(SELECT 1 FROM repository_discovery_pending);
            """
        ) == ["1"]
    }

    /// Deletes every stored root and pending marker so no path survives on disk, as `deleteProjectDetail` does:
    /// `secure_delete` zeroes the freed cells, and a truncating WAL checkpoint empties the `-wal` file.
    public func deleteRepositoryRoots() async throws {
        let connection = try requiredConnection()
        try connection.execute("PRAGMA secure_delete = ON;")
        defer { try? connection.execute("PRAGMA secure_delete = OFF;") }
        try connection.transaction {
            try connection.execute(
                """
                DELETE FROM repository_roots;
                DELETE FROM repository_discovery_pending;
                """
            )
        }
        try connection.checkpointWAL()
    }

    private func validate(_ roots: [String: Date]) throws {
        for root in roots.keys where !GitLineCounter.isSafeAbsolutePath(root) || root.utf8.count < 2 {
            throw LedgerError.corruptData("repository root is invalid")
        }
    }

    private func upsert(_ roots: [String: Date], using connection: SQLiteConnection) throws {
        let statement = try prepare(
            """
            INSERT INTO repository_roots(root, last_seen) VALUES(?, ?)
            ON CONFLICT(root) DO UPDATE SET last_seen = MAX(last_seen, excluded.last_seen);
            """,
            using: connection
        )
        defer { sqlite3_finalize(statement) }
        for (root, seen) in roots.sorted(by: { $0.key < $1.key }) {
            sqlite3_reset(statement)
            try bind(root, to: statement, at: 1, using: connection)
            try bind(epochSeconds(seen), to: statement, at: 2, using: connection)
            try stepDone(statement, using: connection)
        }
    }
}
