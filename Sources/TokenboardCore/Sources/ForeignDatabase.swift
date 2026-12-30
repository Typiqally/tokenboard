import CSQLite
import Foundation

enum ForeignDatabaseError: Error, Equatable {
    /// Not a regular file reached without symbolic links.
    case unsafeSource
    /// Mid-write or just closing; the next scan reads it.
    case notReady
    case unreadable(code: Int32)
}

/// Reads another program's SQLite database, which may be open there, without changing any of its files.
///
/// An ordinary read-only connection creates and leaves `-wal` and `-shm` files next to a database whose owner has
/// closed it. So the open mode follows what is there: with both files present, the shared index is mapped read-only;
/// with no log to consider, the file is read as immutable and the read is discarded if the file changed meanwhile.
///
/// One moment is left: when the owner closes the database between the check and the first read, SQLite can leave an
/// empty log, which the owner uses again.
///
/// The content is untrusted: views and triggers are off, its schema can call no unsafe function, a query has a
/// deadline, and values have a size limit.
enum ForeignDatabase {
    static let queryTimeLimit: TimeInterval = 10
    /// The largest value or row SQLite loads. Message parts can hold images; nothing a tool writes is near this.
    fileprivate static let maximumValueBytes: Int32 = 128 * 1024 * 1024

    static func read<Value>(
        _ url: URL,
        timeLimit: TimeInterval = queryTimeLimit,
        body: (ForeignDatabaseReader) throws -> Value
    ) throws -> Value {
        let before = try Files(url)
        // SQLite deletes the log of an empty database.
        guard !before.isEmpty, !before.hasRollbackJournal else { throw ForeignDatabaseError.notReady }
        if before.hasLog, before.hasSharedIndex {
            return try withReader(url, query: "mode=ro&readonly_shm=1", timeLimit: timeLimit, body: body)
        }
        // A log without its index holds rows that cannot be read without creating the index.
        guard !before.hasLog else { throw ForeignDatabaseError.notReady }
        let result = Result { try withReader(url, query: "mode=ro&immutable=1", timeLimit: timeLimit, body: body) }
        guard try Files(url) == before else { throw ForeignDatabaseError.notReady }
        return try result.get()
    }

    private static func withReader<Value>(
        _ url: URL, query: String, timeLimit: TimeInterval, body: (ForeignDatabaseReader) throws -> Value
    ) throws -> Value {
        let reader = try ForeignDatabaseReader(url: url, query: query, timeLimit: timeLimit)
        defer { reader.close() }
        // One snapshot for every query of this read.
        try reader.execute("BEGIN")
        return try body(reader)
    }

    /// The database's files as the file system describes them, without opening any.
    private struct Files: Equatable {
        private struct Stamp: Equatable {
            let inode: FileNumber
            let size: Int64
            let seconds: Int64
            let nanoseconds: Int64
        }

        private let main: Stamp
        var isEmpty: Bool { main.size == 0 }
        /// Nonempty: an empty log holds no rows.
        let hasLog: Bool
        let hasSharedIndex: Bool
        let hasRollbackJournal: Bool

        init(_ url: URL) throws {
            #if os(Windows)
            // SQLite ignores `SQLITE_OPEN_NOFOLLOW` here, so links on the way are refused before it opens anything.
            let descriptor = SystemCall.openCanonicalDirectory(url.deletingLastPathComponent().path)
            guard descriptor >= 0 else { throw ForeignDatabaseError.unsafeSource }
            SystemCall.close(descriptor)
            #endif
            guard let main = try Self.stamp(url.path) else { throw ForeignDatabaseError.unsafeSource }
            self.main = main
            hasLog = try Self.stamp(url.path + "-wal").map { $0.size > 0 } ?? false
            hasSharedIndex = try Self.stamp(url.path + "-shm") != nil
            hasRollbackJournal = try Self.stamp(url.path + "-journal").map { $0.size > 0 } ?? false
        }

        private static func stamp(_ path: String) throws -> Stamp? {
            guard let information = SystemCall.information(atPath: path) else {
                if errno == ENOENT { return nil }
                throw ForeignDatabaseError.unsafeSource
            }
            guard information.isUnsharedRegularFile else {
                throw ForeignDatabaseError.unsafeSource
            }
            return Stamp(
                inode: information.inode, size: information.size,
                seconds: information.modificationSeconds, nanoseconds: information.modificationNanoseconds
            )
        }
    }
}

/// A connection for the length of one `ForeignDatabase.read`.
final class ForeignDatabaseReader {
    private var handle: OpaquePointer?
    private let deadline: Deadline

    private final class Deadline {
        let uptime: TimeInterval
        init(_ limit: TimeInterval) { uptime = ProcessInfo.processInfo.systemUptime + limit }
    }

    fileprivate init(url: URL, query: String, timeLimit: TimeInterval) throws {
        deadline = Deadline(timeLimit)
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#%;")
        guard let path = url.path.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw ForeignDatabaseError.unsafeSource
        }
        let result = sqlite3_open_v2(
            "\(LocalPath.sqliteFileURI(path))?\(query)", &handle,
            SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW, nil
        )
        guard result == SQLITE_OK else {
            close()
            throw Self.failure(result)
        }
        sqlite3_busy_timeout(handle, 250)
        sqlite3_progress_handler(handle, 10_000, { context in
            guard let context else { return 1 }
            let deadline = Unmanaged<Deadline>.fromOpaque(context).takeUnretainedValue()
            return ProcessInfo.processInfo.systemUptime > deadline.uptime ? 1 : 0
        }, Unmanaged.passUnretained(deadline).toOpaque())
        do {
            for (option, enabled) in [
                (SQLITE_DBCONFIG_DEFENSIVE, 1), (SQLITE_DBCONFIG_ENABLE_VIEW, 0), (SQLITE_DBCONFIG_ENABLE_TRIGGER, 0)
            ] as [(Int32, Int32)] {
                let result = tokenboard_sqlite3_db_config_flag(handle, option, enabled)
                guard result == SQLITE_OK else { throw Self.failure(result) }
            }
            sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, ForeignDatabase.maximumValueBytes)
            try execute("PRAGMA query_only = ON")
            // Message content that a query sorts stays out of temporary files.
            try execute("PRAGMA temp_store = MEMORY")
            try execute("PRAGMA trusted_schema = OFF")
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    fileprivate func close() {
        sqlite3_close_v2(handle)
        handle = nil
    }

    fileprivate func execute(_ sql: String) throws {
        let result = sqlite3_exec(handle, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw Self.failure(result) }
    }

    /// The columns of `table`, empty when there is no such table: what a reader checks before it queries.
    func columns(of table: String) throws -> Set<String> {
        try Set(rows(
            """
            SELECT info.name FROM sqlite_schema AS stored, pragma_table_info(stored.name) AS info
            WHERE stored.type = 'table' AND stored.name = ?
            """, [.text(table)]
        ) { $0.text(0) }.compactMap { $0 })
    }

    func rows<Row>(
        _ sql: String, _ bindings: [SQLiteValue] = [], map: (ForeignDatabaseRow) throws -> Row
    ) throws -> [Row] {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw Self.failure(prepared) }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let bound = switch value {
            case let .integer(number): sqlite3_bind_int64(statement, index, number)
            case let .real(number): sqlite3_bind_double(statement, index, number)
            case let .text(text): sqlite3_bind_text(statement, index, text, -1, sqliteTransient)
            case let .blob(data):
                data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), sqliteTransient) }
            case .null: sqlite3_bind_null(statement, index)
            }
            guard bound == SQLITE_OK else { throw Self.failure(bound) }
        }
        var rows: [Row] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return rows }
            guard step == SQLITE_ROW else { throw Self.failure(step) }
            rows.append(try map(ForeignDatabaseRow(statement: statement)))
        }
    }

    private static func failure(_ code: Int32) -> ForeignDatabaseError {
        switch code & 0xFF {
        case SQLITE_BUSY, SQLITE_LOCKED, SQLITE_CANTOPEN: .notReady
        default: .unreadable(code: code)
        }
    }
}

/// Column values of the current row; `nil` for NULL and for another type than asked, never converted.
struct ForeignDatabaseRow {
    /// Readers keep names, identifiers and paths only, one copy per row.
    static let maximumTextBytes = 4_096

    fileprivate let statement: OpaquePointer

    func text(_ column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
              let pointer = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count <= Self.maximumTextBytes else { return nil }
        return String(bytes: UnsafeBufferPointer(start: pointer, count: count), encoding: .utf8)
    }

    func integer(_ column: Int32) -> Int64? {
        sqlite3_column_type(statement, column) == SQLITE_INTEGER ? sqlite3_column_int64(statement, column) : nil
    }

    func number(_ column: Int32) -> Double? {
        [SQLITE_INTEGER, SQLITE_FLOAT].contains(sqlite3_column_type(statement, column))
            ? sqlite3_column_double(statement, column) : nil
    }
}
