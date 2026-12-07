import Foundation

/// Reads Claude Code transcripts: billed usage from assistant lines, plus the agent activity defined in
/// `AgentActivityCounter`.
///
/// Activity rules, matched to the record shapes `Scripts/probe-log-structure.sh` reports:
/// - A task is a human prompt on the main chain: a user line whose content is a string or content blocks without
///   a `tool_result`, excluding meta lines, compact summaries and lines Claude Code tags with a non-human
///   `origin` (background-task notifications and messages from other sessions). Lines without an `origin`, as
///   older versions wrote them, still count. It is counted on the first following main-chain
///   assistant line from a real model (not `<synthetic>`) with a positive token total, attributed to that model.
///   Prompts that get no such response collapse into the next task. Subagent (sidechain) prompts are not tasks.
/// - Tool calls are the `tool_use` and `server_tool_use` blocks of every assistant line, main chain and
///   sidechain. Server tools (web search, web fetch) are invocations the model requested, so they count. A
///   message split over several lines repeats its usage on each, so blocks are counted per line even when the
///   usage is a duplicate.
/// - Lines come from successful edit results (`toolUseResult` objects whose `tool_result` is not an error): the
///   `+` and `-` lines of `structuredPatch` hunks, or every line of a created file's content. Hunk lines never
///   carry file headers, so a `---` line is a removed line. They are attributed to the model of the last
///   assistant line, since result lines carry none.
public struct ClaudeCodeAdapter: StatefulLogAdapter {
    public static let parserVersion = 2

    private static let syntheticModel = "<synthetic>"

    private var currentModel: String?
    private var pendingTask: Bool

    public init(currentModel: String? = nil, pendingTask: Bool = false) {
        self.currentModel = currentModel?.isEmpty == false ? currentModel : nil
        self.pendingTask = pendingTask
    }

    /// Restores the state `checkpointState` saved.
    public init(checkpointState state: [String: String]) {
        self.init(
            currentModel: state[AdapterStateKey.currentModel.rawValue],
            pendingTask: state[AdapterStateKey.pendingTask.rawValue] == AdapterStateKey.flagValue
        )
    }

    public var checkpointState: [String: String] {
        var state: [String: String] = [:]
        if let currentModel { state[AdapterStateKey.currentModel.rawValue] = currentModel }
        if pendingTask { state[AdapterStateKey.pendingTask.rawValue] = AdapterStateKey.flagValue }
        return state
    }

    public mutating func consume(line: Data) -> AdapterResult {
        let record: ClaudeRecord
        do {
            record = try JSONDecoder().decode(ClaudeRecord.self, from: line)
        } catch {
            return .skipped(.init(kind: .malformedRecord, message: "Claude record is malformed"))
        }

        switch record.type {
        case "assistant":
            return consumeAssistant(record)
        case "user":
            return consumeUser(record)
        default:
            return .ignored
        }
    }

    private mutating func consumeUser(_ record: ClaudeRecord) -> AdapterResult {
        if record.isHumanPrompt {
            pendingTask = true
            return .ignored
        }
        guard let delta = record.successfulEditDelta, !delta.isZero,
              let currentModel,
              let timestampValue = record.timestamp,
              let timestamp = TimestampParser.parse(timestampValue) else {
            return .ignored
        }
        return .activity(AgentActivityObservation(
            provider: .claudeCode,
            observedModelID: currentModel,
            timestamp: timestamp,
            delta: delta
        ))
    }

    private mutating func consumeAssistant(_ record: ClaudeRecord) -> AdapterResult {
        guard let message = record.message else {
            return .ignored
        }
        guard let usage = message.usage else {
            return .skipped(.init(kind: .malformedRecord, message: "Claude record is malformed"))
        }
        guard let timestampValue = record.timestamp, let timestamp = TimestampParser.parse(timestampValue) else {
            return .skipped(.init(kind: .malformedRecord, message: "Claude record has an invalid timestamp"))
        }
        guard let sessionID = record.sessionID, !sessionID.isEmpty,
              let messageID = message.id, !messageID.isEmpty else {
            return .skipped(.init(kind: .missingSourceIdentity, message: "Claude record is missing source identity"))
        }
        guard let model = message.model, !model.isEmpty else {
            return .skipped(.init(kind: .missingModel, message: "Claude record is missing a model"))
        }
        guard usage.inputTokens >= 0,
              usage.cacheCreationInputTokens >= 0,
              usage.cacheReadInputTokens >= 0,
              usage.outputTokens >= 0 else {
            return .skipped(.init(kind: .malformedRecord, message: "Claude record has invalid counters"))
        }

        guard (usage.cacheCreation?.fiveMinute ?? 0) >= 0,
              (usage.cacheCreation?.oneHour ?? 0) >= 0 else {
            return .skipped(.init(kind: .malformedRecord, message: "Claude record has invalid counters"))
        }

        var metrics: [UsageMetric: Int64] = [
            .inputUncached: usage.inputTokens,
            .inputCacheRead: usage.cacheReadInputTokens,
            .output: usage.outputTokens
        ]
        let fiveMinute = usage.cacheCreation?.fiveMinute ?? 0
        let oneHour = usage.cacheCreation?.oneHour ?? 0
        let (detailedCacheWrite, cacheOverflow) = fiveMinute.addingReportingOverflow(oneHour)
        guard !cacheOverflow else {
            return .skipped(.init(kind: .malformedRecord, message: "Claude cache-write counters overflow"))
        }
        let aggregateCacheWrite = usage.cacheCreationInputTokens
        let detailsMatchAggregate = aggregateCacheWrite == 0
            || detailedCacheWrite == aggregateCacheWrite
        if detailedCacheWrite > 0, detailsMatchAggregate {
            metrics[.inputCacheWrite5m] = fiveMinute
            metrics[.inputCacheWrite1h] = oneHour
        } else {
            metrics[.inputCacheWrite] = aggregateCacheWrite
        }
        guard !metrics.values.reduce((total: Int64(0), overflow: false), { partial, value in
            let (total, overflow) = partial.total.addingReportingOverflow(value)
            return (total, partial.overflow || overflow)
        }).overflow else {
            return .skipped(.init(kind: .malformedRecord, message: "Claude token counters overflow"))
        }

        do {
            // `requestId` plus `message.id` is one billed response, as Claude Code's own usage tools count it.
            let responseID = record.requestID.map { "\($0):\(messageID)" } ?? messageID
            let normalized = try NormalizedUsage(
                provider: .claudeCode,
                observedModelID: model,
                timestamp: timestamp,
                metrics: metrics,
                stableSourceID: sessionID,
                stableUsageID: responseID
            )
            let isRealModel = model != Self.syntheticModel
            if isRealModel {
                currentModel = model
            }
            var activity = AgentActivityDelta(toolCalls: message.toolCallCount)
            if pendingTask, !record.isSidechain, isRealModel, normalized.tokenTotal > 0 {
                activity.tasks = 1
                pendingTask = false
            }
            return .usage(.init(
                usage: normalized,
                cumulativeMetrics: [:],
                diagnostics: [],
                activity: activity,
                billedResponseID: responseID
            ))
        } catch {
            return .skipped(.init(kind: .malformedRecord, message: "Claude record has invalid counters"))
        }
    }
}

private struct ClaudeRecord: Decodable {
    let type: String
    let timestamp: String?
    let sessionID: String?
    let requestID: String?
    let message: ClaudeMessage?
    let isSidechain: Bool
    let isMeta: Bool
    let isCompactSummary: Bool
    /// `origin.kind`: `human` for a prompt someone typed; other kinds are injected by Claude Code itself.
    let originKind: String?
    let toolUseResult: ClaudeToolUseResult?

    enum CodingKeys: String, CodingKey {
        case type, timestamp, message, isSidechain, isMeta, isCompactSummary, toolUseResult, origin
        case sessionID = "sessionId"
        case sessionIDSnake = "session_id"
        case requestID = "requestId"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = try values.decode(String.self, forKey: .type)
        timestamp = try values.decodeIfPresent(String.self, forKey: .timestamp)
        sessionID = try values.decodeIfPresent(String.self, forKey: .sessionID)
            ?? values.decodeIfPresent(String.self, forKey: .sessionIDSnake)
        requestID = try values.decodeIfPresent(String.self, forKey: .requestID)
        message = try values.decodeIfPresent(ClaudeMessage.self, forKey: .message)
        // Activity fields are read leniently: an unexpected shape yields no activity, never a skipped record.
        isSidechain = values.lenient(Bool.self, forKey: .isSidechain) ?? false
        isMeta = values.lenient(Bool.self, forKey: .isMeta) ?? false
        isCompactSummary = values.lenient(Bool.self, forKey: .isCompactSummary) ?? false
        originKind = values.lenient(ClaudeOrigin.self, forKey: .origin)?.kind
        toolUseResult = values.lenient(ClaudeToolUseResult.self, forKey: .toolUseResult)
    }

    /// A prompt a person typed or pasted on the main chain, as opposed to tool results, meta lines (command
    /// caveats, hook output), compact summaries, subagent prompts and messages Claude Code injected.
    var isHumanPrompt: Bool {
        guard !isSidechain, !isMeta, !isCompactSummary, originKind.map({ $0 == "human" }) ?? true,
              let content = message?.content else { return false }
        switch content {
        case .text:
            return true
        case let .blocks(types, _):
            return !types.isEmpty && !types.contains(ClaudeContent.toolResultType)
        }
    }

    /// Lines changed by an edit tool, when this line reports one that succeeded.
    var successfulEditDelta: AgentActivityDelta? {
        guard let toolUseResult, message?.content?.reportsToolError != true else { return nil }
        return toolUseResult.changedLines
    }
}

private struct ClaudeOrigin: Decodable {
    let kind: String?
}

private struct ClaudeMessage: Decodable {
    let id: String?
    let model: String?
    let usage: ClaudeUsage?
    let content: ClaudeContent?

    enum CodingKeys: String, CodingKey {
        case id, model, usage, content
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(String.self, forKey: .id)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        usage = try values.decodeIfPresent(ClaudeUsage.self, forKey: .usage)
        content = values.lenient(ClaudeContent.self, forKey: .content)
    }

    var toolCallCount: Int64 {
        guard case let .blocks(types, _) = content else { return 0 }
        return Int64(types.filter(ClaudeContent.toolCallTypes.contains).count)
    }
}

/// Message content: a plain string, or the types of its content blocks.
private enum ClaudeContent: Decodable {
    case text
    case blocks([String?], toolError: Bool)

    static let toolResultType = "tool_result"
    static let toolCallTypes: Set<String?> = ["tool_use", "server_tool_use"]

    init(from decoder: Decoder) throws {
        if (try? decoder.singleValueContainer().decode(String.self)) != nil {
            self = .text
            return
        }
        var blocks = try decoder.unkeyedContainer()
        var types: [String?] = []
        var toolError = false
        while !blocks.isAtEnd {
            let block = try blocks.decode(Lenient<ClaudeContentBlock>.self).value
            types.append(block?.type)
            toolError = toolError || (block?.type == Self.toolResultType && block?.isError == true)
        }
        self = .blocks(types, toolError: toolError)
    }

    var reportsToolError: Bool {
        guard case let .blocks(_, toolError) = self else { return false }
        return toolError
    }
}

private struct ClaudeContentBlock: Decodable {
    let type: String?
    let isError: Bool?

    enum CodingKeys: String, CodingKey {
        case type
        case isError = "is_error"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = values.lenient(String.self, forKey: .type)
        isError = values.lenient(Bool.self, forKey: .isError)
    }
}

/// The structured result Claude Code stores next to a tool result. Only edit results carry a patch or a created
/// file's content; every other tool's result yields no changed lines.
private struct ClaudeToolUseResult: Decodable {
    let structuredPatch: [Lenient<ClaudePatchHunk>]?
    let type: String?
    let content: String?

    enum CodingKeys: String, CodingKey {
        case structuredPatch, type, content
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        structuredPatch = values.lenient([Lenient<ClaudePatchHunk>].self, forKey: .structuredPatch)
        type = values.lenient(String.self, forKey: .type)
        content = values.lenient(String.self, forKey: .content)
    }

    var changedLines: AgentActivityDelta {
        if let structuredPatch, !structuredPatch.isEmpty {
            return structuredPatch.reduce(into: AgentActivityDelta()) { delta, hunk in
                for line in hunk.value?.lines ?? [] {
                    if line.hasPrefix("+") {
                        delta.linesAdded += 1
                    } else if line.hasPrefix("-") {
                        delta.linesRemoved += 1
                    }
                }
            }
        }
        guard type == "create", let content else { return .zero }
        return AgentActivityDelta(linesAdded: Self.lineCount(content))
    }

    /// Lines in a file's content; a final newline ends the last line rather than starting another.
    static func lineCount(_ content: String) -> Int64 {
        guard !content.isEmpty else { return 0 }
        var count: Int64 = 0
        for byte in content.utf8 where byte == 0x0A {
            count += 1
        }
        return content.utf8.last == 0x0A ? count : count + 1
    }
}

private struct ClaudePatchHunk: Decodable {
    let lines: [String]
}

/// Decodes a value when it has the expected shape and yields `nil` otherwise, instead of failing the record.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

private extension KeyedDecodingContainer {
    func lenient<Value: Decodable>(_ type: Value.Type, forKey key: Key) -> Value? {
        (try? decodeIfPresent(Lenient<Value>.self, forKey: key))?.value
    }
}

private struct ClaudeUsage: Decodable {
    let inputTokens: Int64
    let cacheCreationInputTokens: Int64
    let cacheReadInputTokens: Int64
    let outputTokens: Int64
    let cacheCreation: ClaudeCacheCreation?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreation = "cache_creation"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = try values.decodeIfPresent(Int64.self, forKey: .inputTokens) ?? 0
        cacheCreationInputTokens = try values.decodeIfPresent(Int64.self, forKey: .cacheCreationInputTokens) ?? 0
        cacheReadInputTokens = try values.decodeIfPresent(Int64.self, forKey: .cacheReadInputTokens) ?? 0
        outputTokens = try values.decodeIfPresent(Int64.self, forKey: .outputTokens) ?? 0
        cacheCreation = try values.decodeIfPresent(ClaudeCacheCreation.self, forKey: .cacheCreation)
    }
}

private struct ClaudeCacheCreation: Decodable {
    let fiveMinute: Int64
    let oneHour: Int64

    enum CodingKeys: String, CodingKey {
        case fiveMinute = "ephemeral_5m_input_tokens"
        case oneHour = "ephemeral_1h_input_tokens"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        fiveMinute = try values.decodeIfPresent(Int64.self, forKey: .fiveMinute) ?? 0
        oneHour = try values.decodeIfPresent(Int64.self, forKey: .oneHour) ?? 0
    }
}
