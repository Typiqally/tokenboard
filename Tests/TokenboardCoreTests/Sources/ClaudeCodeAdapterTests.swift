import Foundation
import XCTest
@testable import TokenboardCore

final class ClaudeCodeAdapterTests: XCTestCase {
    private let line = #"{"type":"assistant","timestamp":"2026-08-05T10:00:00.000Z","sessionId":"session-a","requestId":"request-a","message":{"id":"message-a","model":"claude-opus-test","usage":{"input_tokens":100,"cache_creation_input_tokens":30,"cache_read_input_tokens":40,"output_tokens":20,"cache_creation":{"ephemeral_5m_input_tokens":10,"ephemeral_1h_input_tokens":20}}}}"#

    func testNormalizesMutuallyExclusiveClaudeCategories() throws {
        var adapter = ClaudeCodeAdapter()
        guard case let .usage(parsed) = adapter.consume(line: Data(line.utf8)) else {
            return XCTFail("expected usage")
        }
        XCTAssertEqual(parsed.usage.metrics[.inputUncached], 100)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheRead], 40)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheWrite5m], 10)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheWrite1h], 20)
        XCTAssertNil(parsed.usage.metrics[.inputCacheWrite])
        XCTAssertEqual(parsed.usage.metrics[.output], 20)
        XCTAssertEqual(parsed.usage.tokenTotal, 190)
    }

    func testRepeatedStreamRecordsExposeTheSameStableIdentity() throws {
        var adapter = ClaudeCodeAdapter()
        guard case let .usage(first) = adapter.consume(line: Data(line.utf8)),
              case let .usage(second) = adapter.consume(line: Data(line.utf8)) else {
            return XCTFail("expected usage")
        }
        XCTAssertEqual(first.usage.stableUsageID, second.usage.stableUsageID)
        XCTAssertEqual(first.usage.stableUsageID, "request-a:message-a")
    }

    func testFallsBackToGenericCacheWriteWithoutDurationDetails() throws {
        let value = #"{"type":"assistant","timestamp":"2026-08-05T10:00:00Z","sessionId":"session-a","message":{"id":"message-b","model":"claude-test","usage":{"input_tokens":1,"cache_creation_input_tokens":12,"cache_read_input_tokens":0,"output_tokens":2}}}"#
        var adapter = ClaudeCodeAdapter()
        guard case let .usage(parsed) = adapter.consume(line: Data(value.utf8)) else {
            return XCTFail("expected usage")
        }
        XCTAssertEqual(parsed.usage.metrics[.inputCacheWrite], 12)
    }

    func testFallsBackToAggregateCacheWriteWhenDurationDetailsDisagree() throws {
        let value = #"{"type":"assistant","timestamp":"2026-08-05T10:00:00Z","sessionId":"session-a","message":{"id":"message-b","model":"claude-test","usage":{"input_tokens":1,"cache_creation_input_tokens":30,"cache_read_input_tokens":0,"output_tokens":2,"cache_creation":{"ephemeral_5m_input_tokens":7,"ephemeral_1h_input_tokens":11}}}}"#
        var adapter = ClaudeCodeAdapter()

        guard case let .usage(parsed) = adapter.consume(line: Data(value.utf8)) else {
            return XCTFail("expected usage")
        }

        XCTAssertEqual(parsed.usage.metrics[.inputCacheWrite], 30)
        XCTAssertNil(parsed.usage.metrics[.inputCacheWrite5m])
        XCTAssertNil(parsed.usage.metrics[.inputCacheWrite1h])
        XCTAssertEqual(parsed.usage.tokenTotal, 33)
    }

    func testUnknownRecordIsIgnoredAndMalformedUsageIsSkipped() {
        var adapter = ClaudeCodeAdapter()
        XCTAssertEqual(adapter.consume(line: Data(#"{"type":"user"}"#.utf8)), .ignored)
        guard case .skipped = adapter.consume(line: Data(#"{"type":"assistant","message":{}}"#.utf8)) else {
            return XCTFail("expected skipped record")
        }
    }
}

/// Activity rules from `AgentActivityCounter`, on record shapes the structure probe reported for Claude Code 2.1.
final class ClaudeCodeAdapterActivityTests: XCTestCase {
    func testPromptBecomesOneTaskOnItsFirstBilledResponse() {
        var adapter = ClaudeCodeAdapter()
        XCTAssertEqual(adapter.consume(line: user(#""Fix the bug""#)), .ignored)

        let first = activity(adapter.consume(line: assistant(message: "m-1", blocks: ["thinking", "tool_use"])))
        let repeated = activity(adapter.consume(line: assistant(message: "m-1", blocks: ["tool_use"])))
        let next = activity(adapter.consume(line: assistant(message: "m-2", blocks: ["text"])))

        XCTAssertEqual(first, AgentActivityDelta(tasks: 1, toolCalls: 1))
        XCTAssertEqual(repeated, AgentActivityDelta(toolCalls: 1), "tool calls count on duplicate usage lines")
        XCTAssertEqual(next, .zero)
    }

    func testPromptsWithoutAResponseCollapseIntoTheNextTask() {
        var adapter = ClaudeCodeAdapter()
        _ = adapter.consume(line: user(#""/model""#))
        _ = adapter.consume(line: user(#"[{"type":"text","text":"[Request interrupted by user]"}]"#))
        _ = adapter.consume(line: user(#"[{"type":"image","source":{}},{"type":"text","text":"this one"}]"#))

        XCTAssertEqual(activity(adapter.consume(line: assistant(message: "m-1"))).tasks, 1)
        XCTAssertEqual(activity(adapter.consume(line: assistant(message: "m-2"))).tasks, 0)
    }

    func testOnlyHumanPromptsOnTheMainChainStartTasks() {
        let notPrompts = [
            user(#""<local-command-caveat>""#, extra: #""isMeta":true,"#),
            user(#""This session is being continued""#, extra: #""isCompactSummary":true,"#),
            user(#"[{"type":"tool_result","tool_use_id":"t","content":"ok"}]"#),
            user(#""Investigate""#, extra: #""isSidechain":true,"agentId":"a-1","#),
            user(#"[]"#),
            user(#""<task-notification>done</task-notification>""#, extra: #""origin":{"kind":"task-notification"},"#),
            user(#""Message from another session""#, extra: #""origin":{"kind":"peer"},"#),
            Data(#"{"type":"user","timestamp":"2026-08-05T09:59:00Z","sessionId":"s","message":{"role":"user"}}"#.utf8)
        ]
        for line in notPrompts {
            var adapter = ClaudeCodeAdapter()
            XCTAssertEqual(adapter.consume(line: line), .ignored)
            XCTAssertEqual(activity(adapter.consume(line: assistant(message: "m-1"))).tasks, 0)
        }
    }

    func testPromptsTaggedHumanOrUntaggedStartTasks() {
        for line in [
            user(#""Fix the bug""#, extra: #""origin":{"kind":"human"},"#),
            user(#""Fix the bug""#),
            user(#""Fix the bug""#, extra: #""origin":"unexpected","#)
        ] {
            var adapter = ClaudeCodeAdapter()
            XCTAssertEqual(adapter.consume(line: line), .ignored)
            XCTAssertEqual(activity(adapter.consume(line: assistant(message: "m-1"))).tasks, 1)
        }
    }

    func testOnlyABilledMainChainResponseFromARealModelCarriesTheTask() {
        var adapter = ClaudeCodeAdapter()
        _ = adapter.consume(line: user(#""Go""#))

        let synthetic = activity(adapter.consume(line: assistant(message: "m-0", model: "<synthetic>")))
        let unbilled = activity(adapter.consume(line: assistant(message: "m-1", tokens: 0)))
        let sidechain = activity(adapter.consume(line: assistant(message: "m-2", sidechain: true)))
        let billed = activity(adapter.consume(line: assistant(message: "m-3")))

        XCTAssertEqual([synthetic.tasks, unbilled.tasks, sidechain.tasks, billed.tasks], [0, 0, 0, 1])
    }

    func testServerToolUseCountsAsAToolCall() {
        var adapter = ClaudeCodeAdapter()
        let delta = activity(adapter.consume(line: assistant(
            message: "m-1",
            blocks: ["server_tool_use", "web_search_tool_result", "tool_use", "tool_use", "text"]
        )))
        XCTAssertEqual(delta.toolCalls, 3)
    }

    func testSuccessfulEditsCountPatchLinesAndCreatedFilesForTheLastModel() {
        var adapter = ClaudeCodeAdapter()
        _ = adapter.consume(line: assistant(message: "m-1", model: "claude-edit-test", blocks: ["tool_use"]))

        let edit = adapter.consume(line: toolResult(#"{"filePath":"x","structuredPatch":[{"oldStart":1,"oldLines":3,"newStart":1,"newLines":3,"lines":[" a","-b","+c","+d","--- not a header"]},{"lines":["+e","\\ No newline at end of file"]}]}"#))
        let created = adapter.consume(line: toolResult(#"{"type":"create","filePath":"y","content":"one\ntwo\nthree\n","structuredPatch":[]}"#))
        let createdWithoutFinalNewline = adapter.consume(line: toolResult(#"{"type":"create","content":"one\ntwo"}"#))

        XCTAssertEqual(edit, .activity(AgentActivityObservation(
            provider: .claudeCode,
            observedModelID: "claude-edit-test",
            timestamp: ISO8601DateFormatter().date(from: "2026-08-05T10:01:00Z")!,
            delta: AgentActivityDelta(linesAdded: 3, linesRemoved: 2)
        )))
        XCTAssertEqual(observation(created)?.delta, AgentActivityDelta(linesAdded: 3))
        XCTAssertEqual(observation(createdWithoutFinalNewline)?.delta, AgentActivityDelta(linesAdded: 2))
    }

    func testFailedOrUnattributableEditsCountNothing() {
        var adapter = ClaudeCodeAdapter()
        let patch = #"{"structuredPatch":[{"lines":["+a"]}]}"#
        XCTAssertEqual(adapter.consume(line: toolResult(patch)), .ignored, "no model to attribute to yet")

        _ = adapter.consume(line: assistant(message: "m-1"))
        XCTAssertEqual(adapter.consume(line: toolResult(patch, isError: true)), .ignored)
        XCTAssertEqual(adapter.consume(line: toolResult(#""Error: String to replace not found""#)), .ignored)
        XCTAssertEqual(adapter.consume(line: toolResult(#"{"type":"text","file":{"content":"a\nb"}}"#)), .ignored)
        XCTAssertEqual(adapter.consume(line: toolResult(#"{"type":"update","structuredPatch":[]}"#)), .ignored)
    }

    func testUnexpectedActivityShapesNeverSkipUsage() {
        var adapter = ClaudeCodeAdapter()
        for line in [
            #"{"type":"assistant","timestamp":"2026-08-05T10:00:00Z","sessionId":"s","isSidechain":"no","message":{"id":"m-1","model":"claude-test","content":42,"usage":{"input_tokens":1,"output_tokens":1}}}"#,
            #"{"type":"assistant","timestamp":"2026-08-05T10:00:00Z","sessionId":"s","message":{"id":"m-2","model":"claude-test","content":[7,{"type":3},{"type":"tool_use"}],"usage":{"input_tokens":1,"output_tokens":1}}}"#
        ] {
            guard case .usage = adapter.consume(line: Data(line.utf8)) else {
                return XCTFail("expected usage for \(line)")
            }
        }
        for result in [#"[1,2]"#, #"{"structuredPatch":"oops","type":5}"#, #"{"structuredPatch":[{"lines":"x"},{"lines":["+a"]}]}"#] {
            guard case .activity = adapter.consume(line: toolResult(result)) else {
                if result.contains("+a") { XCTFail("expected the well-formed hunk to count") }
                continue
            }
        }
        XCTAssertEqual(adapter.consume(line: user(#"{"weird":true}"#)), .ignored)
    }

    func testCheckpointStateCarriesThePendingPromptAndModelAcrossScans() {
        var first = ClaudeCodeAdapter()
        _ = first.consume(line: assistant(message: "m-0", model: "claude-a"))
        _ = first.consume(line: user(#""Next""#))
        XCTAssertEqual(first.checkpointState, ["current_model": "claude-a", "pending_task": "true"])

        var resumed = ClaudeCodeAdapter(checkpointState: first.checkpointState)
        XCTAssertEqual(activity(resumed.consume(line: assistant(message: "m-1"))).tasks, 1)
        XCTAssertEqual(resumed.checkpointState, ["current_model": "claude-opus-test"])
    }

    // MARK: - Fixtures

    private func user(_ content: String, extra: String = "") -> Data {
        Data(#"{"type":"user",\#(extra)"timestamp":"2026-08-05T09:59:00Z","sessionId":"s","message":{"role":"user","content":\#(content)}}"#.utf8)
    }

    private func toolResult(_ result: String, isError: Bool = false) -> Data {
        Data(#"{"type":"user","timestamp":"2026-08-05T10:01:00Z","sessionId":"s","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"done","is_error":\#(isError)}]},"toolUseResult":\#(result)}"#.utf8)
    }

    private func assistant(
        message: String,
        model: String = "claude-opus-test",
        tokens: Int = 10,
        sidechain: Bool = false,
        blocks: [String] = ["text"]
    ) -> Data {
        let content = blocks.map { #"{"type":"\#($0)"}"# }.joined(separator: ",")
        return Data(#"{"type":"assistant","isSidechain":\#(sidechain),"timestamp":"2026-08-05T10:00:00Z","sessionId":"s","requestId":"r-\#(message)","message":{"id":"\#(message)","model":"\#(model)","content":[\#(content)],"usage":{"input_tokens":\#(tokens),"output_tokens":0}}}"#.utf8)
    }

    private func activity(_ result: AdapterResult) -> AgentActivityDelta {
        guard case let .usage(parsed) = result else {
            XCTFail("expected usage, got \(result)")
            return .zero
        }
        return parsed.activity
    }

    private func observation(_ result: AdapterResult) -> AgentActivityObservation? {
        guard case let .activity(observation) = result else { return nil }
        return observation
    }
}
