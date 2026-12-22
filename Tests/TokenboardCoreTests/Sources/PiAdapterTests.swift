import Foundation
import XCTest
@testable import TokenboardCore

final class PiAdapterTests: XCTestCase {
    func testAssistantUsageKeepsDisjointBucketsAndStripsTheGatewayRoute() throws {
        var adapter = PiAdapter(stableSourceID: "s")
        _ = adapter.consume(line: PiLines.prompt("e1"))
        let line = PiLines.assistant("e2", model: "anthropic/claude-sonnet-4.5:beta", usage: #""input":10,"output":20,"cacheRead":30,"cacheWrite":40,"cacheWrite1h":15,"reasoning":5,"totalTokens":100"#, calls: 2)
        let parsed = try usage(adapter.consume(line: line))

        XCTAssertEqual(parsed.usage.observedModelID, "claude-sonnet-4.5")
        XCTAssertEqual(parsed.usage.metrics[.inputUncached], 10)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheRead], 30)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheWrite5m], 25)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheWrite1h], 15)
        XCTAssertEqual(parsed.usage.metrics[.output], 20)
        XCTAssertEqual(parsed.usage.tokenTotal, 100)
        XCTAssertEqual(parsed.activity, AgentActivityDelta(tasks: 1, toolCalls: 2))
        XCTAssertEqual(parsed.diagnostics, [])
    }

    func testSideCallsCountUnderTheirOwnOrTheLastModel() throws {
        var adapter = PiAdapter(stableSourceID: "s")
        _ = adapter.consume(line: PiLines.assistant("e1", model: "model-a"))
        let compaction = Data(#"{"type":"compaction","id":"e2","timestamp":"2026-08-05T10:00:02.000Z","usage":{"input":3,"output":4,"cacheRead":0,"cacheWrite":0,"totalTokens":7}}"#.utf8)
        XCTAssertEqual(try usage(adapter.consume(line: compaction)).usage.observedModelID, "model-a")
        let side = Data(#"{"type":"usage","id":"e3","timestamp":"2026-08-05T10:00:03.000Z","model":"model-b","usage":{"input":1,"output":1,"cacheRead":0,"cacheWrite":0,"totalTokens":2}}"#.utf8)
        XCTAssertEqual(try usage(adapter.consume(line: side)).usage.observedModelID, "model-b")
    }

    func testACopyKeepsItsNameAndTakesItsPromptAndCallsWithIt() throws {
        var parent = PiAdapter(stableSourceID: "parent"), fork = PiAdapter(stableSourceID: "fork")
        _ = parent.consume(line: PiLines.header("parent"))
        _ = fork.consume(line: PiLines.header("fork", at: "2026-08-05T11:00:00.000Z", parent: "/p.jsonl"))
        _ = parent.consume(line: PiLines.prompt("e1"))
        _ = fork.consume(line: PiLines.prompt("e1"))
        let line = PiLines.assistant("e2", model: "model-a", calls: 1)
        let original = try usage(parent.consume(line: line)), copy = try usage(fork.consume(line: line))
        XCTAssertEqual(original.billedResponseID, copy.billedResponseID)
        XCTAssertEqual(copy.activity, AgentActivityDelta(tasks: 1, toolCalls: 1), "dropped with the copied response")
        XCTAssertFalse(copy.repeatsAddActivity)
    }

    func testOpenClawNamesARewrittenMessageByItsContentAndSkipsItsOwnMessages() throws {
        var adapter = PiAdapter(provider: .openClaw, stableSourceID: "s")
        func line(_ id: String, provider: String = "openai", output: Int = 5) -> Data {
            Data(#"{"type":"message","id":"\#(id)","timestamp":"2026-08-05T10:00:0\#(id).000Z","message":{"role":"assistant","provider":"\#(provider)","model":"model-a","timestamp":1785924000000,"usage":{"input":10,"output":\#(output),"cacheRead":0,"cacheWrite":0,"totalTokens":\#(10 + output)}}}"#.utf8)
        }
        let injected = Data(#"{"type":"message","id":"0","timestamp":"2026-08-05T10:00:00.000Z","message":{"role":"user","provenance":{"kind":"inter_session"}}}"#.utf8)
        _ = adapter.consume(line: injected)
        let first = try usage(adapter.consume(line: line("1")))
        XCTAssertEqual(first.activity.tasks, 0)
        XCTAssertEqual(try usage(adapter.consume(line: line("2"))).billedResponseID, first.billedResponseID)
        XCTAssertNotEqual(try usage(adapter.consume(line: line("3", output: 6))).billedResponseID, first.billedResponseID)
        XCTAssertEqual(adapter.consume(line: line("4", provider: "openclaw")), .ignored)
    }

    func testAFailedRequestWithoutTokensCountsNothingAndKeepsThePrompt() throws {
        var adapter = PiAdapter(stableSourceID: "s")
        _ = adapter.consume(line: PiLines.prompt("e1"))
        let empty = #""input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0"#
        XCTAssertEqual(adapter.consume(line: PiLines.assistant("e2", model: "model-a", usage: empty)), .ignored)
        XCTAssertEqual(try usage(adapter.consume(line: PiLines.assistant("e3", model: "model-a"))).activity.tasks, 1)
    }

    private func usage(_ result: AdapterResult) throws -> ParsedUsageRecord {
        guard case let .usage(parsed) = result else { throw UnexpectedAdapterResult(result: result) }
        return parsed
    }
}

enum PiLines {
    static let defaultUsage = #""input":10,"output":5,"cacheRead":0,"cacheWrite":0,"totalTokens":15"#

    static func header(_ id: String, at time: String = "2026-08-05T09:59:00.000Z", parent: String? = nil) -> Data {
        let parentField = parent.map { #","parentSession":"\#($0)""# } ?? ""
        return Data(#"{"type":"session","version":3,"id":"\#(id)","timestamp":"\#(time)","cwd":"/synthetic/app"\#(parentField)}"#.utf8)
    }
    static func prompt(_ id: String) -> Data {
        Data(#"{"type":"message","id":"\#(id)","timestamp":"2026-08-05T10:00:00.000Z","message":{"role":"user","content":"x"}}"#.utf8)
    }
    static func assistant(
        _ id: String, model: String, at time: String = "2026-08-05T10:00:01.000Z", usage: String = defaultUsage, calls: Int = 0
    ) -> Data {
        let blocks = (0..<calls).map { #"{"type":"toolCall","id":"c\#($0)","name":"t"}"# }.joined(separator: ",")
        return Data(#"{"type":"message","id":"\#(id)","timestamp":"\#(time)","message":{"role":"assistant","model":"\#(model)","content":[\#(blocks)],"usage":{\#(usage)}}}"#.utf8)
    }
}
