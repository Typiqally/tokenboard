import Foundation
import XCTest
@testable import TokenboardCore

/// Qwen Code, Kimi, Copilot CLI and Grok Build: what each line of their logs counts, on synthetic lines shaped like
/// the ones their open-source recorders write.
final class TurnLogAdapterTests: XCTestCase {
    // MARK: Qwen Code

    func testQwenOutputIsTheTotalLessThePromptWhereverThinkingIsCounted() throws {
        for (candidates, thoughts) in [(20, 5), (15, 5)] {
            var adapter = QwenAdapter(stableSourceID: "s")
            _ = adapter.consume(line: json(#"{"uuid":"u1","type":"user","provenance":"real_user","timestamp":"2026-08-05T10:00:00.000Z"}"#))
            let parsed = try usage(adapter.consume(line: qwen("a1", candidates: candidates, thoughts: thoughts)))
            XCTAssertEqual(parsed.usage.observedModelID, "qwen3-coder-plus")
            XCTAssertEqual(parsed.usage.metrics[.inputUncached], 60)
            XCTAssertEqual(parsed.usage.metrics[.inputCacheRead], 40)
            XCTAssertEqual(parsed.usage.metrics[.output], 20)
            XCTAssertEqual(parsed.usage.tokenTotal, 120)
            XCTAssertEqual(parsed.activity, AgentActivityDelta(tasks: 1, toolCalls: 1))
            XCTAssertEqual(parsed.billedResponseID, "a1")
        }
    }

    func testQwenCountsNoTaskForPromptsNobodyTyped() throws {
        for fields in [#""subtype":"cron""#, #""provenance":"mod_prompt""#, #""provenance":{"k":1}"#, #""isSidechain":true"#] {
            var adapter = QwenAdapter(stableSourceID: "s")
            _ = adapter.consume(line: json(#"{"uuid":"u1","type":"user",\#(fields),"timestamp":"2026-08-05T10:00:00.000Z"}"#))
            XCTAssertEqual(try usage(adapter.consume(line: qwen("a1"))).activity.tasks, 0, fields)
        }
    }

    // MARK: Kimi

    func testKimiCLICountsStepsUnderAnUnidentifiedModelAndIgnoresMirroredSubagents() throws {
        var adapter = KimiCLIAdapter(stableSourceID: "s")
        _ = adapter.consume(line: json(#"{"type":"metadata","protocol_version":"1.10"}"#))
        _ = adapter.consume(line: json(#"{"timestamp":1785924000.4,"message":{"type":"TurnBegin","payload":{"user_input":"x"}}}"#))
        _ = adapter.consume(line: json(#"{"timestamp":1785924000.5,"message":{"type":"ToolResult","payload":{"tool_call_id":"c1"}}}"#))
        let status = #"{"type":"StatusUpdate","payload":{"token_usage":{"input_other":100,"output":50,"input_cache_read":10,"input_cache_creation":5},"message_id":"m1"}}"#
        let parsed = try usage(adapter.consume(line: json(#"{"timestamp":1785924001.5,"message":\#(status)}"#)))
        XCTAssertFalse(ModelIdentifierPolicy.isContentSafe(parsed.usage.observedModelID), "stored as unidentified")
        XCTAssertEqual(parsed.usage.tokenTotal, 165)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheWrite], 5)
        XCTAssertEqual(parsed.activity, AgentActivityDelta(tasks: 1, toolCalls: 1))

        let mirrored = #"{"timestamp":1785924002,"message":{"type":"SubagentEvent","payload":{"agent_id":"a","event":\#(status)}}}"#
        XCTAssertEqual(adapter.consume(line: json(mirrored)), .ignored)
        let unnamed = #"{"timestamp":1785924002,"message":{"type":"SubagentEvent","payload":{"event":\#(status)}}}"#
        XCTAssertEqual(try usage(adapter.consume(line: json(unnamed))).billedResponseID, parsed.billedResponseID)
    }

    func testKimiCodeCountsEveryScopeButNotEstimates() throws {
        var adapter = KimiCodeAdapter(stableSourceID: "s")
        func record(_ scope: String, source: String = "") -> Data {
            json(#"{"type":"usage.record","agentId":"main","model":"kimi-code/kimi-for-coding","usage":{"inputOther":30,"output":7,"inputCacheRead":14,"inputCacheCreation":0\#(source)},"usageScope":"\#(scope)","time":1785924000943}"#)
        }
        _ = adapter.consume(line: json(#"{"type":"turn.prompt","agentId":"main","origin":{"kind":"user"},"time":1785924000000}"#))
        _ = adapter.consume(line: json(#"{"type":"context.append_loop_event","agentId":"main","event":{"type":"tool.call","uuid":"e1"},"time":1785924000001}"#))
        let parsed = try usage(adapter.consume(line: record("turn")))
        XCTAssertEqual(parsed.usage.observedModelID, "kimi-for-coding")
        XCTAssertEqual(parsed.usage.tokenTotal, 51)
        XCTAssertEqual(parsed.activity, AgentActivityDelta(tasks: 1, toolCalls: 1))
        XCTAssertEqual(try usage(adapter.consume(line: record("session"))).usage.tokenTotal, 51)
        XCTAssertEqual(adapter.consume(line: record("turn", source: #","source":"estimated""#)), .ignored)
    }

    // MARK: Copilot CLI

    func testCopilotCountsReceiptsOnlyAndNamesThemByAccount() throws {
        var adapter = CopilotAdapter(stableSourceID: "s")
        _ = adapter.consume(line: json(#"{"type":"user.message","id":"e2","timestamp":"2026-08-05T10:00:01Z","data":{"content":"x"}}"#))
        _ = adapter.consume(line: json(#"{"type":"tool.execution_start","id":"e4","timestamp":"2026-08-05T10:00:02Z","data":{}}"#))
        _ = adapter.consume(line: json(#"{"type":"tool.execution_start","id":"e4","timestamp":"2026-08-05T10:00:02Z","checkpoint":true,"data":{}}"#))
        let parsed = try usage(adapter.consume(line: Self.copilotReceipt))
        XCTAssertEqual(parsed.usage.metrics[.inputUncached], 30)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheRead], 60)
        XCTAssertEqual(parsed.usage.metrics[.inputCacheWrite], 10)
        XCTAssertEqual(parsed.usage.metrics[.output], 20)
        XCTAssertEqual(parsed.usage.tokenTotal, 120)
        XCTAssertEqual(parsed.billedResponseID, "s1:1")
        XCTAssertEqual(parsed.activity, AgentActivityDelta(tasks: 1, toolCalls: 1))

        let shutdown = #"{"type":"session.shutdown","id":"e7","timestamp":"2026-08-05T10:00:09Z","data":{"modelMetrics":{"m":{"usage":{"inputTokens":100,"outputTokens":20}}}}}"#
        XCTAssertEqual(adapter.consume(line: json(shutdown)), .ignored)
        _ = adapter.consume(line: json(#"{"type":"user.message","id":"e5","agentId":"a1","timestamp":"2026-08-05T10:00:07Z","data":{"content":"x"}}"#))
        _ = adapter.consume(line: json(#"{"type":"user.message","id":"e6","timestamp":"2026-08-05T10:00:07Z","data":{"content":"x","source":"skill-a"}}"#))
        XCTAssertEqual(try usage(adapter.consume(line: Self.copilotReceipt)).activity.tasks, 0)
    }

    static let copilotReceipt = json(#"{"type":"session.usage_record","id":"e3","timestamp":"2026-08-05T10:00:05Z","data":{"usage":{"model":"gpt-5.4","inputTokens":100,"outputTokens":20,"cacheReadTokens":60,"cacheWriteTokens":10,"reasoningTokens":5,"accounting":{"sourceSessionId":"s1","sequence":1}}}}"#)

    // MARK: Grok Build

    func testGrokTurnSplitsByModelAndDoesNotReportATurnAsOneLargeContext() throws {
        var adapter = GrokAdapter(stableSourceID: "s")
        for line in [GrokLines.prompt, GrokLines.prompt, GrokLines.toolCall] { _ = adapter.consume(line: line) }
        guard case let .usagePerModel(records) = adapter.consume(line: GrokLines.turn("e1", models: ["m-small": 5, "m-big": 20])) else {
            return XCTFail("expected usage per model")
        }
        XCTAssertEqual(records.map(\.usage.observedModelID), ["m-big", "m-small"])
        XCTAssertEqual(records.map(\.usage.tokenTotal), [120, 105])
        XCTAssertEqual(records.map(\.activity), [AgentActivityDelta(tasks: 1, toolCalls: 1), .zero])
        XCTAssertEqual(Set(records.map(\.billedResponseID)).count, 2)

        var aggregator = AgentActivityAggregator()
        try aggregator.add(records[0].usage)
        let counters = Dictionary(uniqueKeysWithValues: aggregator.rows.map { ($0.counter, $0.quantity) })
        XCTAssertEqual(counters[.requests], 4)
        XCTAssertEqual(counters[.contextTokens], 100)
        XCTAssertNil(counters[.contextPeak], "the largest call of a turn is not in the log")
    }

    func testGrokIgnoresSubagentSessionsAndScheduledPrompts() {
        let state = [AdapterStateKey.automatedSession.rawValue: AdapterStateKey.flagValue]
        var subagent = GrokAdapter(stableSourceID: "s", checkpointState: state)
        XCTAssertEqual(subagent.consume(line: GrokLines.turn("e1", models: ["m": 5])), .ignored)

        var adapter = GrokAdapter(stableSourceID: "s")
        _ = adapter.consume(line: GrokLines.prompt)
        let scheduled = adapter.consume(line: GrokLines.turn("e1", models: ["m": 5], prompt: "scheduler-fired-1"))
        XCTAssertEqual(scheduled.usageRecords.map(\.activity.tasks), [0])
    }

    func testPendingActivitySurvivesACheckpoint() {
        var pending = PendingActivity(checkpointState: [:])
        pending.notePrompt()
        pending.noteToolCalls(3)
        let state = pending.checkpointState
        XCTAssertTrue(state.allSatisfy { AdapterStateKey(rawValue: $0.key)?.accepts($0.value) == true })
        XCTAssertEqual(PendingActivity(checkpointState: state), pending)
    }

    private func qwen(_ id: String, candidates: Int = 20, thoughts: Int = 5) -> Data {
        json(#"{"uuid":"\#(id)","type":"assistant","timestamp":"2026-08-05T10:00:01.000Z","model":"qwen3-coder-plus","message":{"parts":[{"functionCall":{"id":"c1"}},{"text":"x"}]},"usageMetadata":{"promptTokenCount":100,"cachedContentTokenCount":40,"candidatesTokenCount":\#(candidates),"thoughtsTokenCount":\#(thoughts),"totalTokenCount":120}}"#)
    }

    private func usage(_ result: AdapterResult) throws -> ParsedUsageRecord {
        guard case let .usage(parsed) = result else { throw UnexpectedAdapterResult(result: result) }
        return parsed
    }
}

private func json(_ text: String) -> Data { Data(text.utf8) }

enum GrokLines {
    static let prompt = json(#"{"params":{"sessionId":"s","update":{"sessionUpdate":"user_message_chunk","_meta":{"promptIndex":0}},"_meta":{"eventId":"p","agentTimestampMs":1785924000000}}}"#)
    static let toolCall = json(#"{"params":{"sessionId":"s","update":{"sessionUpdate":"tool_call","toolCallId":"c1"},"_meta":{"eventId":"t","agentTimestampMs":1785924000001}}}"#)

    static func turn(_ event: String, models: [String: Int], prompt: String = "p1", session: String = "s") -> Data {
        let rows = models.map { #""\#($0.key)":\#(row(output: $0.value))"# }.joined(separator: ",")
        let total = row(output: models.values.reduce(0, +)).dropLast()
        return json(#"{"params":{"sessionId":"\#(session)","update":{"sessionUpdate":"turn_completed","prompt_id":"\#(prompt)","usage":\#(total),"modelUsage":{\#(rows)}}},"_meta":{"eventId":"\#(event)","agentTimestampMs":1785924009000}}}"#)
    }

    private static func row(output: Int) -> String {
        #"{"inputTokens":100,"outputTokens":\#(output),"totalTokens":\#(100 + output),"cachedReadTokens":80,"cacheCreationTokens":0,"reasoningTokens":2,"modelCalls":4}"#
    }
}
