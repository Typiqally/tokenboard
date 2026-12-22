import Foundation

/// Reads Codex rollouts: billed usage from `token_count` events, plus the agent activity defined in
/// `AgentActivityCounter`, limited to the shapes `Scripts/probe-log-structure.sh` defines. No Codex logs have been
/// probed yet, so the rules are deliberately conservative:
/// - A task starts at a root `task_started` / `turn_started` event (no `root_turn_id`, or one equal to `turn_id`)
///   or a `user_message` event, outside sessions another agent or Codex itself started (`session_meta.source`
///   naming a subagent or internal source). It is counted on the next `token_count` with a positive token total
///   that does not repeat the previous cumulative snapshot, attributed to the current model. Starts without such
///   a response collapse into the next task.
/// - Tool calls are `function_call` and `custom_tool_call` response items, in every session.
/// - Changed lines are not counted: the probe lists candidate patch shapes but no rule to count them by, and a
///   guess could double count when several events describe one patch.
public struct CodexAdapter: StatefulLogAdapter {
    public static let parserVersion = 2

    /// `session_meta.source` object keys (lowercased) that mark a session another agent or Codex started.
    static let automatedSessionSources: Set<String> = ["subagent", "sub_agent", "internal"]

    private var stableSourceID: String?
    private var currentModel: String?
    private var pendingTask: Bool
    private var automatedSession: Bool
    /// The last cumulative snapshot seen, so an unchanged repeat (a rate-limit-only update) carries no task.
    private var lastCumulativeMetrics: [UsageMetric: Int64]

    public init(
        stableSourceID: String? = nil,
        currentModel: String? = nil,
        pendingTask: Bool = false,
        automatedSession: Bool = false,
        lastCumulativeMetrics: [UsageMetric: Int64] = [:]
    ) {
        self.stableSourceID = stableSourceID
        self.currentModel = currentModel?.isEmpty == false ? currentModel : nil
        self.pendingTask = pendingTask
        self.automatedSession = automatedSession
        self.lastCumulativeMetrics = lastCumulativeMetrics
    }

    /// Restores the state `checkpointState` saved, with the cumulative snapshot the checkpoint stores separately.
    public init(
        stableSourceID: String?,
        checkpointState state: [String: String],
        lastCumulativeMetrics: [UsageMetric: Int64]
    ) {
        self.init(
            stableSourceID: stableSourceID,
            currentModel: state[AdapterStateKey.currentModel.rawValue],
            pendingTask: state[AdapterStateKey.pendingTask.rawValue] == AdapterStateKey.flagValue,
            automatedSession: state[AdapterStateKey.automatedSession.rawValue] == AdapterStateKey.flagValue,
            lastCumulativeMetrics: lastCumulativeMetrics
        )
    }

    public var checkpointState: [String: String] {
        var state: [String: String] = [:]
        if let currentModel { state[AdapterStateKey.currentModel.rawValue] = currentModel }
        if pendingTask { state[AdapterStateKey.pendingTask.rawValue] = AdapterStateKey.flagValue }
        if automatedSession { state[AdapterStateKey.automatedSession.rawValue] = AdapterStateKey.flagValue }
        return state
    }

    public mutating func consume(line: Data) -> AdapterResult {
        let record: CodexRecord
        do {
            record = try JSONDecoder().decode(CodexRecord.self, from: line)
        } catch {
            return .skipped(.init(kind: .malformedRecord, message: "Codex record is malformed"))
        }

        switch record.type {
        case "session_meta":
            stableSourceID = record.payload?.id ?? record.payload?.sessionID
            automatedSession = record.payload?.source?.isAutomated(Self.automatedSessionSources) ?? false
            return .ignored
        case "turn_context":
            guard let model = record.payload?.model, !model.isEmpty else {
                return .ignored
            }
            currentModel = model
            return .ignored
        case "response_item":
            return toolCall(record)
        case "event_msg":
            break
        default:
            return .ignored
        }

        switch record.payload?.type {
        case "task_started", "turn_started":
            if record.payload?.startsRootTurn == true, !automatedSession {
                pendingTask = true
            }
            return .ignored
        case "user_message":
            if !automatedSession {
                pendingTask = true
            }
            return .ignored
        default:
            break
        }

        guard record.payload?.type == "token_count" else {
            return .ignored
        }
        // An update that carries only rate limits has no usage to count; that is not a format problem.
        if record.payload?.hasNullInfo == true {
            return .ignored
        }
        guard let info = record.payload?.info, let last = info.last else {
            return .skipped(.init(kind: .malformedRecord, message: "Codex token count is malformed"))
        }
        guard let timestampValue = record.timestamp, let timestamp = TimestampParser.parse(timestampValue) else {
            return .skipped(.init(kind: .malformedRecord, message: "Codex record has an invalid timestamp"))
        }
        guard let stableSourceID, !stableSourceID.isEmpty else {
            return .skipped(.init(kind: .missingSourceIdentity, message: "Codex record is missing source identity"))
        }
        guard let currentModel else {
            return .skipped(.init(kind: .missingModel, message: "Codex record is missing a model"))
        }
        guard last.isNonnegative, info.total?.isNonnegative ?? true else {
            return .skipped(.init(kind: .malformedRecord, message: "Codex record has invalid counters"))
        }

        let (subtotals, subtotalOverflow) = last.cachedInput.addingReportingOverflow(last.cacheWriteInput)
        var diagnostics: [AdapterDiagnostic] = []
        var metrics: [UsageMetric: Int64]
        if subtotalOverflow || subtotals > last.input {
            metrics = [.inputUnclassified: last.input]
            diagnostics.append(.init(kind: .inconsistentSubtotals, message: "Codex input subsets exceed input total"))
        } else {
            metrics = [
                .inputUncached: last.input - subtotals,
                .inputCacheRead: last.cachedInput,
                .inputCacheWrite: last.cacheWriteInput
            ]
        }
        metrics[.output] = last.output
        if last.reasoningOutput <= last.output {
            metrics[.detailReasoningOutput] = last.reasoningOutput
        } else {
            diagnostics.append(.init(kind: .inconsistentSubtotals, message: "Codex reasoning output exceeds output total"))
        }

        let (calculatedTotal, totalOverflow) = last.input.addingReportingOverflow(last.output)
        guard !totalOverflow else {
            return .skipped(.init(kind: .malformedRecord, message: "Codex token counters overflow"))
        }
        if last.total != calculatedTotal {
            diagnostics.append(.init(kind: .inconsistentTotal, message: "Codex total differs from input plus output"))
        }

        do {
            let normalized = try NormalizedUsage(
                provider: .codex,
                observedModelID: currentModel,
                timestamp: timestamp,
                metrics: metrics,
                stableSourceID: stableSourceID,
                stableUsageID: info.total.map { "\(timestampValue):\($0.total)" }
            )
            let cumulative = info.total.map(Self.cumulativeMetrics) ?? [:]
            let repeatsSnapshot = !cumulative.isEmpty && cumulative == lastCumulativeMetrics
            if !cumulative.isEmpty {
                lastCumulativeMetrics = cumulative
            }
            var activity = AgentActivityDelta.zero
            if pendingTask, !repeatsSnapshot, normalized.tokenTotal > 0 {
                activity.tasks = 1
                pendingTask = false
            }
            return .usage(.init(
                usage: normalized,
                cumulativeMetrics: cumulative,
                diagnostics: diagnostics,
                activity: activity
            ))
        } catch {
            return .skipped(.init(kind: .malformedRecord, message: "Codex record has invalid counters"))
        }
    }

    /// A tool the model asked to run. Without a model or a valid timestamp it cannot be attributed and is left out.
    private func toolCall(_ record: CodexRecord) -> AdapterResult {
        guard let type = record.payload?.type, type == "function_call" || type == "custom_tool_call",
              let currentModel,
              let timestampValue = record.timestamp,
              let timestamp = TimestampParser.parse(timestampValue) else {
            return .ignored
        }
        return .activity(AgentActivityObservation(
            provider: .codex,
            observedModelID: currentModel,
            timestamp: timestamp,
            delta: AgentActivityDelta(toolCalls: 1)
        ))
    }

    private static func cumulativeMetrics(for snapshot: TokenSnapshot) -> [UsageMetric: Int64] {
        [
            .inputUnclassified: snapshot.input,
            .inputCacheRead: snapshot.cachedInput,
            .inputCacheWrite: snapshot.cacheWriteInput,
            .output: snapshot.output,
            .detailReasoningOutput: snapshot.reasoningOutput
        ]
    }

}

private struct CodexRecord: Decodable {
    let timestamp: String?
    let type: String
    let payload: CodexPayload?
}

private struct CodexPayload: Decodable {
    let type: String?
    let id: String?
    let sessionID: String?
    let model: String?
    let info: TokenCountInfo?
    /// `info` is present and null, as opposed to missing.
    let hasNullInfo: Bool
    let source: CodexSessionSource?
    let turnID: String?
    let rootTurnID: String?

    enum CodingKeys: String, CodingKey {
        case type, id, model, info, source
        case sessionID = "session_id"
        case turnID = "turn_id"
        case rootTurnID = "root_turn_id"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = try values.decodeIfPresent(String.self, forKey: .type)
        id = try values.decodeIfPresent(String.self, forKey: .id)
        sessionID = try values.decodeIfPresent(String.self, forKey: .sessionID)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        info = try values.decodeIfPresent(TokenCountInfo.self, forKey: .info)
        hasNullInfo = values.contains(.info) && info == nil
        // Activity fields are read leniently: an unexpected shape yields no activity, never a skipped record.
        source = try? values.decodeIfPresent(CodexSessionSource.self, forKey: .source)
        turnID = try? values.decodeIfPresent(String.self, forKey: .turnID)
        rootTurnID = try? values.decodeIfPresent(String.self, forKey: .rootTurnID)
    }

    /// A turn a person started, rather than one nested under another turn.
    var startsRootTurn: Bool {
        rootTurnID == nil || rootTurnID == turnID
    }
}

/// `session_meta.payload.source`: a plain name such as `cli`, or an object naming a subagent or internal source.
private struct CodexSessionSource: Decodable {
    let objectKeys: Set<String>

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: AnyKey.self) {
            objectKeys = Set(container.allKeys.map { $0.stringValue.lowercased() })
        } else {
            objectKeys = []
        }
    }

    func isAutomated(_ automatedKeys: Set<String>) -> Bool {
        !objectKeys.isDisjoint(with: automatedKeys)
    }
}

private struct TokenCountInfo: Decodable {
    let last: TokenSnapshot?
    let total: TokenSnapshot?

    enum CodingKeys: String, CodingKey {
        case last = "last_token_usage"
        case total = "total_token_usage"
    }
}

private struct TokenSnapshot: Decodable {
    let input: Int64
    let cachedInput: Int64
    let cacheWriteInput: Int64
    let output: Int64
    let reasoningOutput: Int64
    let total: Int64

    enum CodingKeys: String, CodingKey {
        case input = "input_tokens"
        case cachedInput = "cached_input_tokens"
        case cacheWriteInput = "cache_write_input_tokens"
        case output = "output_tokens"
        case reasoningOutput = "reasoning_output_tokens"
        case total = "total_tokens"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        input = try values.decode(Int64.self, forKey: .input)
        cachedInput = try values.decode(Int64.self, forKey: .cachedInput)
        cacheWriteInput = try values.decodeIfPresent(Int64.self, forKey: .cacheWriteInput) ?? 0
        output = try values.decode(Int64.self, forKey: .output)
        reasoningOutput = try values.decodeIfPresent(Int64.self, forKey: .reasoningOutput) ?? 0
        total = try values.decode(Int64.self, forKey: .total)
    }

    var isNonnegative: Bool {
        input >= 0 && cachedInput >= 0 && cacheWriteInput >= 0
            && output >= 0 && reasoningOutput >= 0 && total >= 0
    }
}
