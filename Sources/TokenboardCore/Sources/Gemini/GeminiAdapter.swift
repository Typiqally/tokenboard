import Foundation

/// Reads Gemini CLI chat recordings (`~/.gemini/tmp/<project>/chats/**/*.jsonl`), as `chatRecordingService.ts` in
/// google-gemini/gemini-cli writes them. No real recordings have been probed yet.
///
/// - The recorder appends a message again whenever it changes: once when its tokens arrive and once per tool call
///   result. Its tokens never change once set, so usage counts once per message ID and each repeat adds only the
///   tool calls it gained. `$set` and `$rewindTo` lines change what a session shows, not what was billed.
/// - `input` includes `cached`; `tool` (tool-use prompt) and `thoughts` are outside `input` and `output`.
/// - A task is a `user` message that is not a tool response, outside subagent recordings, counted on the next
///   message with tokens.
/// - Recordings name no working directory, so this usage has no project and finds no git repository.
public struct GeminiAdapter: StatefulLogAdapter {
    public static let parserVersion = 1
    /// The `kind` a subagent's recording carries on its first line.
    static let subagentKind = "subagent"

    private let stableSourceID: String?
    private var automatedSession: Bool
    private var pendingTask: Bool
    private var toolCalls: ToolCallTally

    public init(stableSourceID: String?, checkpointState state: [String: String] = [:]) {
        self.stableSourceID = stableSourceID
        automatedSession = state[AdapterStateKey.automatedSession.rawValue] == AdapterStateKey.flagValue
        pendingTask = state[AdapterStateKey.pendingTask.rawValue] == AdapterStateKey.flagValue
        toolCalls = ToolCallTally(encoded: state[AdapterStateKey.toolCallTally.rawValue])
    }

    public var checkpointState: [String: String] {
        var state: [String: String] = [:]
        if automatedSession { state[AdapterStateKey.automatedSession.rawValue] = AdapterStateKey.flagValue }
        if pendingTask { state[AdapterStateKey.pendingTask.rawValue] = AdapterStateKey.flagValue }
        state[AdapterStateKey.toolCallTally.rawValue] = toolCalls.encoded
        return state
    }

    public mutating func consume(line: Data) -> AdapterResult {
        guard let record = try? JSONDecoder().decode(GeminiRecord.self, from: line) else {
            return .skipped(.init(kind: .malformedRecord, message: "Gemini record is malformed"))
        }
        if record.type == nil, record.kind == Self.subagentKind { automatedSession = true }
        switch record.type {
        case "user":
            if !automatedSession, record.content?.isHumanPrompt == true { pendingTask = true }
            return .ignored
        case "gemini":
            return consumeResponse(record)
        default:
            return .ignored
        }
    }

    private mutating func consumeResponse(_ record: GeminiRecord) -> AdapterResult {
        guard record.tokens != nil || record.toolCallCount > 0 else { return .ignored }
        guard let messageID = record.id, !messageID.isEmpty, let stableSourceID else {
            return .skipped(.init(kind: .missingSourceIdentity, message: "Gemini record is missing source identity"))
        }
        guard let timestamp = record.timestamp.flatMap(TimestampParser.parse) else {
            return .skipped(.init(kind: .malformedRecord, message: "Gemini record has an invalid timestamp"))
        }
        guard let model = record.model, !model.isEmpty else {
            return .skipped(.init(kind: .missingModel, message: "Gemini record is missing a model"))
        }
        var activity = AgentActivityDelta(
            toolCalls: toolCalls.newCalls(message: messageID, total: record.toolCallCount)
        )
        guard let tokens = record.tokens else {
            return activity.isZero ? .ignored : .activity(AgentActivityObservation(
                provider: .geminiCLI, observedModelID: model, timestamp: timestamp, delta: activity
            ))
        }
        guard let counts = tokens.disjoint, let metrics = counts.metrics,
              let usage = try? NormalizedUsage(
                  provider: .geminiCLI, observedModelID: model, timestamp: timestamp, metrics: metrics,
                  stableSourceID: stableSourceID, stableUsageID: messageID
              ) else {
            return .skipped(.init(kind: .malformedRecord, message: "Gemini record has invalid counters"))
        }
        if pendingTask, usage.tokenTotal > 0 {
            activity.tasks = 1
            pendingTask = false
        }
        return .usage(.init(
            usage: usage,
            cumulativeMetrics: [:],
            diagnostics: tokens.total == usage.tokenTotal ? [] : [
                .init(kind: .inconsistentTotal, message: "Gemini total differs from its parts"),
            ],
            activity: activity,
            billedResponseID: messageID
        ))
    }
}

private struct GeminiRecord: Decodable {
    let id: String?
    let type: String?
    let kind: String?
    let timestamp: String?
    let model: String?
    let tokens: GeminiTokens?
    let content: GeminiContent?
    let toolCallCount: Int64

    private enum CodingKeys: String, CodingKey { case id, type, kind, timestamp, model, tokens, content, toolCalls }
    private struct Ignored: Decodable {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.lenient(String.self, forKey: .id)
        type = values.lenient(String.self, forKey: .type)
        kind = values.lenient(String.self, forKey: .kind)
        timestamp = values.lenient(String.self, forKey: .timestamp)
        model = values.lenient(String.self, forKey: .model)
        tokens = try values.decodeIfPresent(GeminiTokens.self, forKey: .tokens)
        content = type == "user" ? values.lenient(GeminiContent.self, forKey: .content) : nil
        toolCallCount = Int64(values.lenient([Lenient<Ignored>].self, forKey: .toolCalls)?.count ?? 0)
    }
}

/// The parts of a user message that tell a typed prompt from a tool response. Text is only compared, never kept.
private struct GeminiContent: Decodable {
    let isHumanPrompt: Bool

    private struct Part: Decodable {
        let isToolResponse: Bool
        let isInjected: Bool

        private enum CodingKeys: String, CodingKey { case text, functionResponse }

        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                isToolResponse = false
                isInjected = Self.isInjected(text)
                return
            }
            let values = try decoder.container(keyedBy: CodingKeys.self)
            isToolResponse = values.contains(.functionResponse)
            isInjected = values.lenient(String.self, forKey: .text).map(Self.isInjected) ?? false
        }

        /// The environment summary the CLI puts in front of a conversation.
        private static func isInjected(_ text: String) -> Bool { text.hasPrefix("<session_context>") }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let parts = try (try? container.decode([Part].self)) ?? [container.decode(Part.self)]
        isHumanPrompt = !parts.isEmpty && !parts.contains { $0.isToolResponse || $0.isInjected }
    }
}

private struct GeminiTokens: Decodable {
    let input: Int64
    let output: Int64
    let cached: Int64
    let thoughts: Int64?
    let tool: Int64?
    let total: Int64

    var disjoint: ResponseTokens? {
        guard input >= cached else { return nil }
        let (uncached, inputOverflow) = (input - cached).addingReportingOverflow(tool ?? 0)
        let (generated, outputOverflow) = output.addingReportingOverflow(thoughts ?? 0)
        guard cached >= 0, output >= 0, (tool ?? 0) >= 0, !inputOverflow, !outputOverflow else { return nil }
        return ResponseTokens(inputUncached: uncached, cacheRead: cached, output: generated, reasoning: thoughts ?? 0)
    }
}
