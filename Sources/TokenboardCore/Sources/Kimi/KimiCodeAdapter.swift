import Foundation

/// Reads the wire logs of Kimi Code (`~/.kimi-code/sessions/<workspace>/<session>/agents/<agent>/wire.jsonl`), from
/// MoonshotAI/kimi-code. No real logs have been probed yet.
///
/// - Usage is every `usage.record`, one per model call whatever its `usageScope`, with disjoint buckets. Other events
///   repeat it and are ignored. Calls whose usage Kimi estimated rather than received are not exact, so not counted.
/// - A forked session copies its parent's records, which have no ID, so a response is named by its agent, time,
///   model and counters.
/// - A task is a `turn.prompt` or `turn.steer` a person typed to the main agent, slash commands included. Tool calls
///   are the `tool.call` loop events.
/// - The working directory appears when a profile is bound or the configuration changes.
public struct KimiCodeAdapter: StatefulLogAdapter {
    public static let parserVersion = 1

    static let mainAgent = "main"
    private static let typedCommands: Set<String> = ["skill_activation", "plugin_command"]

    private let stableSourceID: String?
    private var pending: PendingActivity

    public init(stableSourceID: String?, checkpointState state: [String: String] = [:]) {
        self.stableSourceID = stableSourceID
        pending = PendingActivity(checkpointState: state)
    }

    public var checkpointState: [String: String] { pending.checkpointState }

    public mutating func consume(line: Data) -> AdapterResult {
        guard let record = try? JSONDecoder().decode(KimiCodeRecord.self, from: line) else { return .malformed }
        let isMainAgent = (record.agentID ?? Self.mainAgent) == Self.mainAgent
        switch record.type {
        case "turn.prompt", "turn.steer":
            let isTyped = record.origin?.kind == "user"
                || (record.origin?.kind.map(Self.typedCommands.contains) == true && record.origin?.trigger == "user-slash")
            if isMainAgent, isTyped { pending.notePrompt() }
            return .ignored
        case "context.append_loop_event":
            if record.event?.type == "tool.call" { pending.noteToolCalls() }
            return .ignored
        case "usage.record":
            return consumeUsage(record, isMainAgent: isMainAgent)
        default:
            return .ignored
        }
    }

    private mutating func consumeUsage(_ record: KimiCodeRecord, isMainAgent: Bool) -> AdapterResult {
        guard let usage = record.usage, usage.isExact else { return .ignored }
        guard let stableSourceID else { return .missingIdentity }
        guard let milliseconds = record.time else { return .invalidTimestamp }
        let response = LoggedResponse(
            provider: .kimiCode, model: record.model,
            timestamp: Date(timeIntervalSince1970: Double(milliseconds) / 1_000), sourceID: stableSourceID,
            id: "\(record.agentID ?? Self.mainAgent):\(milliseconds):\(record.model ?? ""):\(usage.identity)",
            tokens: usage.disjoint
        )
        guard let unattributed = response.record(activity: .zero) else { return .invalidCounters }
        guard unattributed.usage.tokenTotal > 0 else { return .ignored }
        return response.record(activity: pending.take(includingPrompt: isMainAgent))
            .map(AdapterResult.usage) ?? .invalidCounters
    }
}

private struct KimiCodeRecord: Decodable {
    let type: String?
    let agentID: String?
    let time: Int64?
    let model: String?
    let usage: KimiCodeUsage?
    let origin: Origin?
    let event: Event?

    struct Origin: Decodable {
        let kind: String?
        let trigger: String?
    }
    struct Event: Decodable { let type: String? }

    private enum CodingKeys: String, CodingKey { case type, agentID = "agentId", time, model, usage, origin, event }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = values.lenient(String.self, forKey: .type)
        agentID = values.lenient(String.self, forKey: .agentID)
        time = values.lenient(Int64.self, forKey: .time)
        model = values.lenient(String.self, forKey: .model)
        usage = type == "usage.record" ? try values.decodeIfPresent(KimiCodeUsage.self, forKey: .usage) : nil
        origin = values.lenient(Origin.self, forKey: .origin)
        event = values.lenient(Event.self, forKey: .event)
    }
}

private struct KimiCodeUsage: Decodable {
    let inputOther: Int64
    let output: Int64
    let inputCacheRead: Int64?
    let inputCacheCreation: Int64?
    let source: String?

    /// `source` marks counts Kimi estimated or received only in part.
    var isExact: Bool { source != "estimated" && source != "partial" }
    var identity: String { "\(inputOther):\(output):\(inputCacheRead ?? 0):\(inputCacheCreation ?? 0)" }
    var disjoint: ResponseTokens {
        ResponseTokens(
            inputUncached: inputOther, cacheRead: inputCacheRead ?? 0, cacheWrite: inputCacheCreation ?? 0, output: output
        )
    }
}
