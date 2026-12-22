import Foundation
import XCTest
@testable import TokenboardCore

final class GeminiAdapterTests: XCTestCase {
    func testCachedInputIsSplitOffAndThoughtsAndToolPromptAreCounted() throws {
        var adapter = GeminiAdapter(stableSourceID: "session-a")
        let parsed = try usage(adapter.consume(line: GeminiLines.response("m1", input: 100, cached: 60, output: 20, thoughts: 5, tool: 7)))

        XCTAssertEqual(parsed.usage.observedModelID, "gemini-test-pro")
        XCTAssertEqual(parsed.usage.metrics[.inputUncached], 47)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheRead], 60)
        XCTAssertEqual(parsed.usage.metrics[.output], 25)
        XCTAssertEqual(parsed.usage.metrics[.detailReasoningOutput], 5)
        XCTAssertEqual(parsed.usage.tokenTotal, 132)
        XCTAssertEqual(parsed.billedResponseID, "m1")
        XCTAssertEqual(parsed.diagnostics, [])
    }

    func testARepeatedMessageAddsOnlyTheToolCallsItGained() throws {
        var adapter = GeminiAdapter(stableSourceID: "session-a")
        XCTAssertEqual(try usage(adapter.consume(line: GeminiLines.response("m1", calls: 0))).activity.toolCalls, 0)
        XCTAssertEqual(try usage(adapter.consume(line: GeminiLines.response("m1", calls: 2))).activity.toolCalls, 2)
        XCTAssertEqual(try usage(adapter.consume(line: GeminiLines.response("m2", calls: 1))).activity.toolCalls, 1)

        // The tally survives a checkpoint between scans.
        let state = adapter.checkpointState
        XCTAssertTrue(state.allSatisfy { AdapterStateKey(rawValue: $0.key)?.accepts($0.value) == true })
        XCTAssertFalse(state.values.contains { $0.contains("m1") }, "message IDs are not stored")
        adapter = GeminiAdapter(stableSourceID: "session-a", checkpointState: state)
        XCTAssertEqual(try usage(adapter.consume(line: GeminiLines.response("m1", calls: 3))).activity.toolCalls, 1)
        XCTAssertEqual(try usage(adapter.consume(line: GeminiLines.response("m1", calls: 3))).activity.toolCalls, 0)
    }

    func testOnlyTypedPromptsAreTasksAndSubagentsHaveNone() throws {
        var adapter = GeminiAdapter(stableSourceID: "session-a")
        _ = adapter.consume(line: GeminiLines.toolResponse)
        _ = adapter.consume(line: GeminiLines.sessionContext)
        XCTAssertEqual(try usage(adapter.consume(line: GeminiLines.response("m1"))).activity.tasks, 0)
        _ = adapter.consume(line: GeminiLines.prompt)
        XCTAssertEqual(try usage(adapter.consume(line: GeminiLines.response("m2"))).activity.tasks, 1)
        XCTAssertEqual(try usage(adapter.consume(line: GeminiLines.response("m3"))).activity.tasks, 0)

        var subagent = GeminiAdapter(stableSourceID: "session-b")
        _ = subagent.consume(line: GeminiLines.header("session-b", kind: "subagent"))
        _ = subagent.consume(line: GeminiLines.prompt)
        XCTAssertEqual(try usage(subagent.consume(line: GeminiLines.response("m4"))).activity.tasks, 0)
    }

    func testBookkeepingLinesAreIgnoredAndBadCountersSkipped() {
        var adapter = GeminiAdapter(stableSourceID: "session-a")
        for line in [#"{"$set":{"lastUpdated":"2026-08-05T10:00:00.000Z"}}"#, #"{"$rewindTo":"m1"}"#, #"{"id":"i","type":"info","timestamp":"2026-08-05T10:00:00.000Z"}"#] {
            XCTAssertEqual(adapter.consume(line: Data(line.utf8)), .ignored)
        }
        guard case let .skipped(diagnostic) = adapter.consume(line: GeminiLines.response("m1", input: 5, cached: 9)) else {
            return XCTFail("cached input above the input must not be guessed at")
        }
        XCTAssertEqual(diagnostic.kind, .malformedRecord)
    }

    private func usage(_ result: AdapterResult) throws -> ParsedUsageRecord {
        guard case let .usage(parsed) = result else { throw UnexpectedAdapterResult(result: result) }
        return parsed
    }
}

enum GeminiLines {
    static func header(_ id: String, kind: String = "main") -> Data {
        Data(#"{"sessionId":"\#(id)","projectHash":"p","startTime":"2026-08-05T09:59:00.000Z","kind":"\#(kind)"}"#.utf8)
    }
    static let prompt = Data(#"{"id":"u1","timestamp":"2026-08-05T10:00:00.000Z","type":"user","content":[{"text":"x"}]}"#.utf8)
    static let toolResponse = Data(#"{"id":"u2","timestamp":"2026-08-05T10:00:00.000Z","type":"user","content":[{"functionResponse":{"id":"c"}}]}"#.utf8)
    static let sessionContext = Data(#"{"id":"u3","timestamp":"2026-08-05T10:00:00.000Z","type":"user","content":[{"text":"<session_context>x"}]}"#.utf8)

    static func response(
        _ id: String, input: Int = 100, cached: Int = 0, output: Int = 10, thoughts: Int = 0, tool: Int = 0, calls: Int = 0
    ) -> Data {
        let toolCalls = (0..<calls).map { #"{"id":"c\#($0)","name":"t"}"# }.joined(separator: ",")
        return Data((#"{"id":"\#(id)","timestamp":"2026-08-05T10:00:01.000Z","type":"gemini","content":"","model":"gemini-test-pro","toolCalls":[\#(toolCalls)],"#
            + #""tokens":{"input":\#(input),"output":\#(output),"cached":\#(cached),"thoughts":\#(thoughts),"tool":\#(tool),"total":\#(input + output + thoughts + tool)}}"#).utf8)
    }
}
