import Foundation
import TokenboardCore
import XCTest
@testable import TokenboardCLI

/// Runs the whole command over synthetic logs in a temporary folder.
final class TodayCommandTests: XCTestCase {
    private var directory: URL!
    private let now = ISO8601DateFormatter().date(from: "2026-12-22T18:00:00Z")!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appending(path: "tokenboard-cli-\(UUID().uuidString)")
        for folder in ["claude/project", "codex/2026"] {
            try FileManager.default.createDirectory(
                at: directory.appending(path: folder),
                withIntermediateDirectories: true
            )
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testImportsBothSourcesAndPrintsTodayOnly() async throws {
        try write([
            claude(request: "today", input: 1_000_000, output: 100_000, at: "2026-12-22T10:00:00.000Z"),
            claude(request: "yesterday", input: 7_000_000, output: 0, at: "2026-12-21T10:00:00.000Z")
        ], to: "claude/project/session.jsonl")
        try write([
            #"{"type":"session_meta","payload":{"id":"codex-source"}}"#,
            #"{"type":"turn_context","payload":{"model":"gpt-synthetic"}}"#,
            #"{"timestamp":"2026-12-22T11:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":50,"cached_input_tokens":0,"output_tokens":20,"total_tokens":70}}}}"#
        ], to: "codex/2026/session.jsonl")

        let output = try await command(claude: true, codex: true).run()

        XCTAssertEqual(output.warnings, [])
        XCTAssertEqual(output.report, """
        Today, 2026-12-22

        Tokens          1,100,070
        API equivalent  about $7.50, 70 tokens without a price

        Models
          claude-opus-4-5  1,100,000  about $7.50
          gpt-synthetic           70  no price
        """)
    }

    func testReadsTheLedgerAgainWithoutLogsAndNeverCountsTwice() async throws {
        try write(
            [claude(request: "one", input: 1_000, output: 10, at: "2026-12-22T10:00:00.000Z")],
            to: "claude/project/session.jsonl"
        )
        let first = try await command(claude: true).run()
        let importedAgain = try await command(claude: true).run()
        try FileManager.default.removeItem(at: directory.appending(path: "claude"))
        let fromLedger = try await command().run()

        XCTAssertTrue(first.report.contains("Tokens          1,010"))
        XCTAssertEqual(importedAgain, first)
        XCTAssertEqual(fromLedger, first)
    }

    func testNeverChangesTheLogs() async throws {
        let log = directory.appending(path: "claude/project/session.jsonl")
        try write(
            [claude(request: "one", input: 1_000, output: 10, at: "2026-12-22T10:00:00.000Z")],
            to: "claude/project/session.jsonl"
        )
        let before = try Data(contentsOf: log)
        _ = try await command(claude: true).run()
        XCTAssertEqual(try Data(contentsOf: log), before)
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: log.deletingLastPathComponent().path), [
            "session.jsonl"
        ])
    }

    func testSaysWhatIsMissing() async throws {
        await assertFailure(command(), contains: "no ledger in")
        await assertFailure(
            command(claude: true) { $0.logFolders[.claudeCode] = $0.dataDirectory.appending(path: "absent") },
            contains: "is not a folder"
        )
        await assertFailure(command(claude: true) { $0.catalog = nil }, contains: "cannot read the price catalog")
        await assertFailure(
            command(claude: true) { $0.logFolders[.codex] = $0.logFolders[.claudeCode]?.appending(path: "project") },
            contains: "must not contain one another"
        )
    }

    func testKeepsItsLedgerBehindALinkedFolder() async throws {
        let real = directory.appending(path: "real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = directory.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        _ = try await command(claude: true) { $0.dataDirectory = link }.run()
        _ = try await command { $0.dataDirectory = link }.run()

        XCTAssertTrue(FileManager.default.fileExists(atPath: real.appending(path: "ledger.sqlite").path))
    }

    func testAnEmptyDayPrintsZeroAndNoModels() async throws {
        let output = try await command(claude: true).run()
        XCTAssertEqual(output.report, """
        Today, 2026-12-22

        Tokens          0
        API equivalent  about $0.00
        """)
    }

    // MARK: - Options

    func testParsesOptions() throws {
        func parse(_ arguments: [String], _ environment: [String: String] = [:]) throws -> Options.Request {
            try Options.parse(
                arguments, environment: environment.merging(["HOME": "/home/synthetic"]) { given, _ in given }
            )
        }
        func dataPath(_ environment: [String: String]) throws -> String? {
            guard case let .today(options) = try parse(["today"], environment) else { return nil }
            return options.dataDirectory.path
        }
        #if os(Windows)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(try dataPath([:]), "\(home)/AppData/Local/Tokenboard")
        XCTAssertEqual(try dataPath(["LOCALAPPDATA": "D:\\data"]), "D:/data/Tokenboard")
        #else
        XCTAssertEqual(try dataPath([:]), "/home/synthetic/.local/share/tokenboard")
        XCTAssertEqual(try dataPath(["HOME": "/elsewhere"]), "/elsewhere/.local/share/tokenboard")
        XCTAssertEqual(try dataPath(["XDG_DATA_HOME": "/data"]), "/data/tokenboard")
        XCTAssertEqual(try dataPath(["XDG_DATA_HOME": "relative"]), "/home/synthetic/.local/share/tokenboard")
        #endif
        XCTAssertEqual(try parse(["--help"]), .help)
        guard case let .today(named) = try parse(["--data", "/shared"]) else { return XCTFail("expected today") }
        XCTAssertTrue(named.choseDataDirectory, "its permissions stay as they are")
        guard case let .today(options) = try parse(["--claude", "/c", "--codex", "/x"]) else {
            return XCTFail("expected today")
        }
        XCTAssertFalse(options.choseDataDirectory)
        XCTAssertEqual(options.logFolders.mapValues(\.path), [.claudeCode: "/c", .codex: "/x"])

        XCTAssertThrowsError(try parse(["--claude"]))
        XCTAssertThrowsError(try parse(["--claude", "--codex", "/x"]))
        XCTAssertThrowsError(try parse(["yesterday"]))
    }

    // MARK: - Helpers

    private func command(
        claude: Bool = false,
        codex: Bool = false,
        adjust: (inout Options) -> Void = { _ in }
    ) -> TodayCommand {
        var folders: [Provider: URL] = [:]
        if claude { folders[.claudeCode] = directory.appending(path: "claude") }
        if codex { folders[.codex] = directory.appending(path: "codex") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var options = Options(
            dataDirectory: directory.appending(path: "data"),
            catalog: repository.appending(path: "Resources/tokenboard-pricing.json"),
            logFolders: folders
        )
        adjust(&options)
        return TodayCommand(
            options: options,
            installedCatalog: directory.appending(path: "absent.json"),
            now: now,
            calendar: calendar
        )
    }

    private func claude(request: String, input: Int, output: Int, at timestamp: String) -> String {
        #"{"type":"assistant","timestamp":"\#(timestamp)","sessionId":"synthetic","requestId":"\#(request)","message":{"id":"\#(request)","model":"claude-opus-4-5","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"#
    }

    private func write(_ lines: [String], to path: String) throws {
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: directory.appending(path: path))
    }

    private func assertFailure(_ command: TodayCommand, contains text: String, line: UInt = #line) async {
        do {
            _ = try await command.run()
            XCTFail("expected a failure", line: line)
        } catch let failure as TodayCommand.Failure {
            XCTAssertTrue(failure.description.contains(text), failure.description, line: line)
        } catch {
            XCTFail("\(error)", line: line)
        }
    }
}
