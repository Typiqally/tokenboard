import Foundation
import XCTest
@testable import TokenboardCore

/// Cline's session files, and the task files of its older editor extension.
final class ClineStoreTests: XCTestCase {
    private typealias Setup = NewSourceScanTests.Setup
    private static let start: Int64 = 1_785_990_000_000

    func testARewrittenSessionCountsEachResponseOnceWithItsPromptAndToolCalls() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let first = [prompt("u1", at: 0), response("a1", at: 5, tools: ["t1", "t2"]), toolResult("u2", at: 6)]
        let file = try write("s1/s1.messages.json", session(first), in: setup)
        try Data(#"{"cwd":"/synthetic/one","metadata":{"usage":{"inputTokens":9999}}}"#.utf8)
            .write(to: file.deletingLastPathComponent().appending(path: "s1.json"))
        for _ in 0..<2 { _ = try await setup.scanner.scan(file: file, provider: .cline) }
        var totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.cline: 1_350])
        XCTAssertEqual(totals.activity[.toolCalls], 2)
        XCTAssertEqual(totals.activity[.tasks], 1)

        _ = try write("s1/s1.messages.json", session(first + [response("a2", at: 9), prompt("u3", at: 10), response("a3", at: 11)]), in: setup)
        _ = try await setup.scanner.scan(file: file, provider: .cline)
        totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.cline: 1_350 * 3])
        XCTAssertEqual(totals.activity[.tasks], 2)

        let page = try ClineStore().responses(in: file, .newest(1))
        XCTAssertEqual(page.responses.first?.response.tokens, ResponseTokens(inputUncached: 100, cacheRead: 1_000, cacheWrite: 200, output: 50))
        XCTAssertEqual(page.responses.map(\.directory), Array(repeating: "/synthetic/one", count: 3))
    }

    func testForksImportsAndSubagents() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let shared = [prompt("u1", at: 0), response("a1", at: 5, tools: ["t1"])]
        let files = [
            try write("s1/s1.messages.json", session(shared), in: setup),
            try write("s2/s2.messages.json", session(shared + [prompt("u2", at: 20), response("b1", at: 25)]), in: setup),
            try write("s1/agent.messages.json", session([prompt("x", at: 1), response("c1", at: 3)], agent: "subagent"), in: setup),
            try write("s2/agent.messages.json", session([prompt("y", at: 1), response("c2", at: 3)], agent: "subagent"), in: setup),
            try write("s3/s3.messages.json", session([prompt("z", at: 1), response("d1", at: 3)], mode: "import"), in: setup),
        ]
        for file in files { _ = try await setup.scanner.scan(file: file, provider: .cline) }
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.cline: 1_350 * 4], "one copied response and one imported session are left out")
        XCTAssertEqual(totals.activity[.tasks], 2, "a subagent's instructions are not prompts")
        XCTAssertEqual(totals.activity[.toolCalls], 1)
    }

    func testClinesOwnMessagesAreNotPromptsAndAnOddMessageHidesNothing() throws {
        let folder = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "s.messages.json")
        let messages = [
            #"{"id":"m1","role":"user","ts":1,"content":"x","metadata":{"userRunSpan":0}}"#,
            #"{"id":"m2","role":"user","ts":1,"content":"x","metadata":{"displayRole":"status"}}"#,
            #"{"id":"m3","role":"user","ts":1,"content":"x","metadata":{"kind":"completion_reminder"}}"#,
            #"{"id":"m4","role":"user","ts":1,"content":"[TASK RESUMPTION] x"}"#,
            #"{"id":5,"role":"user"}"#,
            #"{"id":"m6","role":"user","ts":1,"content":"x"}"#,
            #"{"id":"a1","role":"assistant","ts":2,"metadata":7,"content":{"odd":1},"metrics":{"inputTokens":3,"outputTokens":4}}"#,
            #"{"id":"a2","role":"assistant","ts":3,"content":[]}"#,
        ]
        try session(messages).write(to: file)
        let page = try ClineStore().responses(in: file, .newest(1))
        XCTAssertEqual(page.responses.map(\.response.tokens), [ResponseTokens(inputUncached: 3, output: 4)])
        XCTAssertEqual(page.responses.map(\.activity), [AgentActivityDelta(tasks: 1, toolCalls: 0)])
    }

    func testAHalfWrittenFileIsReadAgainWhenItIsWhole() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let whole = session([prompt("u1", at: 0), response("a1", at: 5)])
        let file = try write("s1/s1.messages.json", whole.prefix(whole.count / 2), in: setup)
        let outcome = try await setup.scanner.scan(file: file, provider: .cline)
        XCTAssertNil(outcome.attention)
        XCTAssertEqual(outcome.committedUsageRecords, 0)
        _ = try write("s1/s1.messages.json", whole, in: setup)
        _ = try await setup.scanner.scan(file: file, provider: .cline)
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.cline: 1_350])
    }

    func testAnUnchangedFileIsNotReadAgain() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        let content = session([prompt("u1", at: 0), response("a1", at: 5)])
        let file = try write("s1/s1.messages.json", content, in: setup)
        let time = Date(timeIntervalSince1970: 1_785_990_100.25)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
        _ = try await setup.scanner.scan(file: file, provider: .cline)
        // Same size and time, so only a read could tell the difference.
        try Data(String(decoding: content, as: UTF8.self).replacingOccurrences(of: "\"a1\"", with: "\"b1\"").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
        _ = try await setup.scanner.scan(file: file, provider: .cline)
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.cline: 1_350])
    }

    func testTheLastRequestOfAnOlderTaskWaitsUntilItsCountsCannotGrow() async throws {
        let setup = try await Setup()
        defer { setup.remove() }
        func entries(_ last: Int) -> Data {
            Data("""
                [{"ts":1,"type":"say","say":"task","text":"x"},\(request(at: 2, out: 50)),
                 {"ts":3,"type":"ask","ask":"tool","text":"{}"},{"ts":4,"type":"say","say":"tool","partial":true},
                 {"ts":5,"type":"say","say":"deleted_api_reqs","text":"{\\"tokensIn\\":9999}"},
                 {"ts":6,"type":"say","say":"user_feedback","text":"x"},\(request(at: 7, out: last)),
                 {"ts":8,"type":"say","say":"text","text":"x"}]
                """.utf8)
        }
        let file = try write("1785990000000/ui_messages.json", entries(1), in: setup)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        var page = try ClineStore().responses(in: file, .newest(1))
        XCTAssertEqual(page.responses.map(\.response.tokens), [ResponseTokens(inputUncached: 100, cacheRead: 1_000, cacheWrite: 200, output: 50)])
        XCTAssertEqual(page.responses.map(\.activity), [AgentActivityDelta(tasks: 1, toolCalls: 1)])
        XCTAssertTrue(page.isUnfinished)
        _ = try await setup.scanner.scan(file: file, provider: .cline)

        _ = try write("1785990000000/ui_messages.json", entries(70), in: setup)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3_600)], ofItemAtPath: file.path)
        page = try ClineStore().responses(in: file, .newest(1))
        XCTAssertFalse(page.isUnfinished)
        _ = try await setup.scanner.scan(file: file, provider: .cline)
        let totals = try await setup.totals()
        XCTAssertEqual(totals.tokens, [.cline: 1_350 + 1_370])
        XCTAssertEqual(totals.activity[.tasks], 2)
    }

    func testARequestWithoutAModelIsAnotherExtensionsAndIsNotCounted() throws {
        let folder = canonicalTestTemporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "ui_messages.json")
        try Data(#"[{"ts":1,"type":"say","say":"api_req_started","text":"{\"tokensIn\":5,\"tokensOut\":5,\"cancelReason\":\"user_cancelled\"}"}]"#.utf8)
            .write(to: file)
        XCTAssertEqual(try ClineStore().responses(in: file, .newest(1)).responses, [])
    }

    func testOnlySessionAndTaskFilesAreRead() {
        let folder = URL(filePath: "/synthetic/s1")
        for name in ["s1.messages.json", "ui_messages.json"] {
            XCTAssertEqual(Provider.allCases.filter { $0.isSessionLog(folder.appending(path: name)) }, [.cline], name)
        }
        for name in ["s1.json", "s1.compaction.json", "api_conversation_history.json", "secrets.json", "sessions.db"] {
            XCTAssertFalse(Provider.cline.isSessionLog(folder.appending(path: name)), name)
        }
    }

    // MARK: Files

    private func write(_ path: String, _ data: Data, in setup: Setup) throws -> URL {
        let file = setup.directory.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        return file
    }

    private func session(_ messages: [String], agent: String = "lead", mode: String = "user") -> Data {
        Data(#"{"version":1,"agent":"\#(agent)","sessionId":"s","origin":{"source":"cli","mode":"\#(mode)"},"messages":[\#(messages.joined(separator: ","))]}"#.utf8)
    }

    private func prompt(_ id: String, at time: Int64) -> String {
        #"{"id":"\#(id)","role":"user","ts":\#(Self.start + time),"content":[{"type":"text","text":"x"}],"metadata":{"userRunSpan":1}}"#
    }

    private func toolResult(_ id: String, at time: Int64) -> String {
        #"{"id":"\#(id)","role":"user","ts":\#(Self.start + time),"content":[{"type":"tool_result","tool_use_id":"t1"}]}"#
    }

    private func response(_ id: String, at time: Int64, tools: [String] = []) -> String {
        let blocks = tools.map { #"{"type":"tool_use","id":"\#($0)","name":"x","input":{}}"# }.joined(separator: ",")
        return #"{"id":"\#(id)","role":"assistant","ts":\#(Self.start + time),"modelInfo":{"id":"model-a"},"content":[\#(blocks)],"#
            + #""metrics":{"inputTokens":1300,"outputTokens":50,"cacheReadTokens":1000,"cacheWriteTokens":200}}"#
    }

    private func request(at time: Int64, out: Int) -> String {
        #"{"ts":\#(Self.start + time),"type":"say","say":"api_req_started","modelInfo":{"modelId":"model-a"},"#
            + #""text":"{\"tokensIn\":100,\"tokensOut\":\#(out),\"cacheReads\":1000,\"cacheWrites\":200,\"cost\":0.1}"}"#
    }
}
