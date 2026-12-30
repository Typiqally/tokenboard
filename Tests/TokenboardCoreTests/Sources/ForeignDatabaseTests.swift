import CSQLite
import XCTest
@testable import TokenboardCore

final class ForeignDatabaseTests: XCTestCase {
    private var folder: URL!
    #if os(Windows)
    // Windows allows no question mark in a name.
    private let fileName = "a tool #1%3F.db"
    #else
    private let fileName = "a tool #1?.db"
    #endif
    private var database: URL { folder.appending(path: fileName) }

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.path
        let real = try XCTUnwrap(SystemCall.resolvedPath(base))
        folder = URL(filePath: real).appending(path: "foreign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testReadsRowsStillInTheLogOfAnOpenDatabaseAndChangesNothing() throws {
        let owner = try OtherProcess(database: database)
        defer { owner.quit() }
        try owner.run("PRAGMA journal_mode = WAL; CREATE TABLE message (id TEXT, tokens INTEGER);")
        try owner.run("INSERT INTO message VALUES ('a', 1); PRAGMA wal_checkpoint(TRUNCATE);")
        XCTAssertEqual(try ids(), ["a"], "an open database whose log is empty")
        try owner.run("INSERT INTO message VALUES ('b', 2);")
        let before = try contents()
        XCTAssertGreaterThan(before[fileName + "-wal"]?.count ?? 0, 0)

        XCTAssertEqual(try ids(), ["a", "b"])
        XCTAssertEqual(try contents(), before)

        try owner.run("INSERT INTO message VALUES ('c', 3); PRAGMA wal_checkpoint(TRUNCATE);")
        XCTAssertEqual(try ids(), ["a", "b", "c"], "the owner still writes and checkpoints")
    }

    func testReadsAClosedDatabaseWithoutLeavingFilesBehind() throws {
        try writer().close()
        // Apple's SQLite keeps empty side files, others remove them.
        for removesSideFiles in [false, true] {
            if removesSideFiles { try removeSideFiles() }
            let before = try contents()
            XCTAssertEqual(try ids(), ["a"])
            XCTAssertEqual(try contents(), before)
        }
    }

    func testReadsTheLogACrashedOwnerLeftBehind() throws {
        let writer = try writer()
        try writer.execute("PRAGMA wal_checkpoint(TRUNCATE); INSERT INTO message VALUES ('b', 2);")
        let crashed = folder.appending(path: "crashed.db")
        for suffix in ["", "-wal", "-shm"] {
            try FileManager.default.copyItem(atPath: database.path + suffix, toPath: crashed.path + suffix)
        }
        try writer.close()
        for damagesIndex in [false, true] {
            if damagesIndex { try Data(count: 32_768).write(to: URL(filePath: crashed.path + "-shm")) }
            let before = try contents()
            XCTAssertEqual(try ids(in: crashed), ["a", "b"], "index damaged: \(damagesIndex)")
            XCTAssertEqual(try contents(), before)
        }
    }

    func testWaitsWhenALogHasNoIndexOrARollbackJournalIsPresent() throws {
        try writer().close()
        try removeSideFiles()
        for suffix in ["-wal", "-journal"] {
            let sidecar = URL(filePath: database.path + suffix)
            try Data([1]).write(to: sidecar)
            XCTAssertThrowsError(try ids()) { XCTAssertEqual($0 as? ForeignDatabaseError, .notReady) }
            try FileManager.default.removeItem(at: sidecar)
        }
    }

    func testDiscardsAReadDuringWhichTheClosedDatabaseChanged() throws {
        try writer().close()
        XCTAssertThrowsError(try ForeignDatabase.read(database) { reader in
            let writer = try SQLiteConnection(url: self.database)
            try writer.execute("INSERT INTO message VALUES ('b', 2);")
            try writer.close()
            return try reader.rows("SELECT id FROM message") { $0.text(0) }
        }) { XCTAssertEqual($0 as? ForeignDatabaseError, .notReady) }
    }

    func testRefusesLinksAndFilesThatAreNoDatabase() throws {
        try writer().close()
        let link = folder.appending(path: "link.db")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: database)
        XCTAssertThrowsError(try ids(in: link)) { XCTAssertEqual($0 as? ForeignDatabaseError, .unsafeSource) }
        let other = folder.appending(path: "other.db")
        try Data(repeating: 7, count: 4096).write(to: other)
        XCTAssertThrowsError(try ids(in: other)) {
            XCTAssertEqual($0 as? ForeignDatabaseError, .unreadable(code: SQLITE_NOTADB))
        }
    }

    func testCannotWriteAndStopsAtTheDeadline() throws {
        let writer = try writer()
        XCTAssertThrowsError(try ForeignDatabase.read(database) { try $0.rows("DELETE FROM message") { _ in } })
        XCTAssertThrowsError(try ForeignDatabase.read(database, timeLimit: 0.05) {
            try $0.rows("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT max(i) FROM n") { _ in }
        }) { XCTAssertEqual($0 as? ForeignDatabaseError, .unreadable(code: SQLITE_INTERRUPT)) }
        XCTAssertEqual(try ids(), ["a"])
        try writer.close()
    }

    func testAViewPosingAsATableIsNotRead() throws {
        let writer = try writer()
        try writer.execute("CREATE VIEW posing AS SELECT id, tokens FROM message;")
        try writer.close()
        XCTAssertEqual(try ForeignDatabase.read(database) { try $0.columns(of: "posing") }, [])
        XCTAssertThrowsError(try ForeignDatabase.read(database) { try $0.rows("SELECT id FROM posing") { $0.text(0) } })
    }

    func testReportsColumnsAndDoesNotConvertTypes() throws {
        try writer().close()
        try ForeignDatabase.read(database) { reader in
            XCTAssertEqual(try reader.columns(of: "message"), ["id", "tokens"])
            XCTAssertEqual(try reader.columns(of: "missing"), [])
            let row = try reader.rows("SELECT id, tokens, '12', NULL, 1.5 FROM message WHERE id = ?", [.text("a")]) {
                ($0.text(0), $0.integer(1), $0.integer(2), $0.text(3), $0.number(4))
            }.first
            XCTAssertEqual(row?.0, "a")
            XCTAssertEqual(row?.1, 1)
            XCTAssertNil(row?.2)
            XCTAssertNil(row?.3)
            XCTAssertEqual(row?.4, 1.5)
        }
    }

    /// The owner as it is in use: another process with the database open.
    private final class OtherProcess {
        private let process = Process()
        private let input = Pipe()
        private let output = Pipe()

        init(database: URL) throws {
            #if os(Windows)
            // Windows has SQLite, but no program that runs statements with it.
            let script = """
            $sqlite = Add-Type -PassThru -Namespace Test -Name SQLite -MemberDefinition @'
            [DllImport("winsqlite3.dll")] public static extern int sqlite3_open(byte[] name, out IntPtr database);
            [DllImport("winsqlite3.dll")] public static extern int sqlite3_exec(
                IntPtr database, byte[] sql, IntPtr callback, IntPtr context, IntPtr message);
            [DllImport("winsqlite3.dll")] public static extern int sqlite3_close(IntPtr database);
            '@
            function Bytes($text) { [Text.Encoding]::UTF8.GetBytes($text + [char]0) }
            $none = [IntPtr]::Zero
            $database = $none
            if ($sqlite::sqlite3_open((Bytes '\(database.path)'), [ref]$database)) { exit 1 }
            while ($null -ne ($line = [Console]::In.ReadLine())) {
                if ($line -eq '.print done') { [Console]::Out.WriteLine('done'); continue }
                if ($sqlite::sqlite3_exec($database, (Bytes $line), $none, $none, $none)) { exit 1 }
            }
            [void]$sqlite::sqlite3_close($database)
            """
            process.executableURL = URL(
                filePath: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe"
            )
            process.arguments = [
                "-NoProfile", "-NonInteractive", "-EncodedCommand",
                (script.data(using: .utf16LittleEndian) ?? Data()).base64EncodedString(),
            ]
            #else
            process.executableURL = URL(filePath: "/usr/bin/sqlite3")
            process.arguments = ["-batch", database.path]
            #endif
            process.standardInput = input
            process.standardOutput = output
            try process.run()
        }

        /// Returns once the statements have run.
        func run(_ sql: String) throws {
            input.fileHandleForWriting.write(Data((sql + "\n.print done\n").utf8))
            var printed = ""
            while !printed.contains("done") {
                let data = output.fileHandleForReading.availableData
                guard !data.isEmpty else { throw CocoaError(.fileReadUnknown) }
                printed += String(decoding: data, as: UTF8.self)
            }
        }

        func quit() {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
    }

    private func removeSideFiles() throws {
        for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: database.path + suffix) {
            try FileManager.default.removeItem(atPath: database.path + suffix)
        }
    }

    private func writer() throws -> SQLiteConnection {
        let writer = try SQLiteConnection(url: database)
        try writer.execute("CREATE TABLE message (id TEXT, tokens INTEGER); INSERT INTO message VALUES ('a', 1);")
        return writer
    }

    private func ids(in url: URL? = nil) throws -> [String] {
        try ForeignDatabase.read(url ?? database) { try $0.rows("SELECT id FROM message ORDER BY id") { $0.text(0) ?? "" } }
    }

    private func contents() throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: folder.path).map {
            ($0, try Data(contentsOf: folder.appending(path: $0)))
        })
    }
}
