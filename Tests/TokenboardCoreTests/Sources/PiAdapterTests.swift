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

    func testAForkCountsNothingItCopiedFromItsParent() throws {
        var fork = PiAdapter(stableSourceID: "fork")
        _ = fork.consume(line: PiLines.header("fork", at: "2026-08-05T11:00:00.000Z", parent: "/p.jsonl"))
        XCTAssertEqual(fork.consume(line: PiLines.prompt("e1")), .ignored)
        XCTAssertEqual(fork.consume(line: PiLines.assistant("e2", model: "model-a")), .ignored)

        let state = fork.checkpointState
        XCTAssertTrue(state.allSatisfy { AdapterStateKey(rawValue: $0.key)?.accepts($0.value) == true })
        fork = PiAdapter(stableSourceID: "fork", checkpointState: state)
        XCTAssertEqual(fork.consume(line: PiLines.assistant("e3", model: "model-a")), .ignored)
        let parsed = try usage(fork.consume(line: PiLines.assistant("e4", model: "model-a", at: "2026-08-05T11:00:01.000Z")))
        XCTAssertEqual(parsed.activity.tasks, 0, "the copied prompt was the parent's task")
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
