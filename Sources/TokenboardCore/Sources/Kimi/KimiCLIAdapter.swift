import Foundation

/// Reads the wire logs of Kimi CLI (`~/.kimi/sessions/<project hash>/<session>/**/wire.jsonl`), from
/// MoonshotAI/kimi-cli. Kimi Code, its successor, has its own folder and format. No real logs have been probed yet.
///
/// - Usage is the `token_usage` of `StatusUpdate` messages, one per model call, with disjoint buckets.
/// - The log names no model, so usage counts under an unidentified one and stays unpriced.
/// - Subagents write their own log. Their events also appear in the parent's as `SubagentEvent`, ignored when it
///   names the agent; versions that named none kept no other record of them.
/// - `/fork` and `/undo` copy lines into a new session, so a response is named by its message ID and counters.
/// - A task is a `TurnBegin` or `SteerInput` of the main agent. Turns Kimi starts itself look the same and count
///   too. Tool calls are counted by their results, since a retried step requests them again.
/// - The project appears only as a hash of its path.
public struct KimiCLIAdapter: StatefulLogAdapter {
    public static let parserVersion = 1

    private let stableSourceID: String?
    private let isSubagent: Bool
    private var pending: PendingActivity

    public init(stableSourceID: String?, checkpointState state: [String: String] = [:]) {
        self.stableSourceID = stableSourceID
        isSubagent = state[AdapterStateKey.automatedSession.rawValue] == AdapterStateKey.flagValue
        pending = PendingActivity(checkpointState: state)
    }

    public var checkpointState: [String: String] {
        var state = pending.checkpointState
        if isSubagent { state[AdapterStateKey.automatedSession.rawValue] = AdapterStateKey.flagValue }
        return state
    }

    public mutating func consume(line: Data) -> AdapterResult {
        guard let record = try? JSONDecoder().decode(KimiCLIRecord.self, from: line) else { return .malformed }
        guard let message = record.message else { return .ignored }
        switch message.type {
        case "TurnBegin", "SteerInput":
            if !isSubagent { pending.notePrompt() }
            return .ignored
        case "SubagentEvent":
            guard let payload = message.payload, payload.agentID == nil, let event = payload.event else { return .ignored }
            return consumeStep(type: event.type, event.step, at: record.timestamp, isSubagent: true)
        default:
            return consumeStep(type: message.type, message.step, at: record.timestamp, isSubagent: isSubagent)
        }
    }

    private mutating func consumeStep(
        type: String?, _ step: KimiCLIStep?, at seconds: Double?, isSubagent: Bool
    ) -> AdapterResult {
        if type == "ToolResult" {
            pending.noteToolCalls()
            return .ignored
        }
        guard type == "StatusUpdate", let usage = step?.usage else { return .ignored }
        guard let stableSourceID else { return .missingIdentity }
        guard let seconds, seconds.isFinite else { return .invalidTimestamp }
        let name = step?.messageID.flatMap { $0.isEmpty ? nil : $0 } ?? String(seconds)
        let response = LoggedResponse(
            provider: .kimiCLI, model: nil, timestamp: Date(timeIntervalSince1970: seconds),
            sourceID: stableSourceID, id: "\(name):\(usage.identity)", tokens: usage.disjoint
        )
        guard let unattributed = response.record(activity: .zero) else { return .invalidCounters }
        guard unattributed.usage.tokenTotal > 0 else { return .ignored }
        return response.record(activity: pending.take(includingPrompt: !isSubagent))
            .map(AdapterResult.usage) ?? .invalidCounters
    }
}

private struct KimiCLIRecord: Decodable {
    let timestamp: Double?
    let message: Message?

    struct Message: Decodable {
        let type: String?
        let payload: Payload?
        /// The part of the payload a step's own messages use.
        let step: KimiCLIStep?

        private enum CodingKeys: String, CodingKey { case type, payload }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            type = values.lenient(String.self, forKey: .type)
            payload = type == "SubagentEvent" ? values.lenient(Payload.self, forKey: .payload) : nil
            step = type == "StatusUpdate" ? try values.decodeIfPresent(KimiCLIStep.self, forKey: .payload) : nil
        }
    }

    struct Payload: Decodable {
        let agentID: String?
        let event: Event?
        private enum CodingKeys: String, CodingKey { case agentID = "agent_id", event }
    }

    struct Event: Decodable {
        let type: String?
        let step: KimiCLIStep?

        private enum CodingKeys: String, CodingKey { case type, payload }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            type = values.lenient(String.self, forKey: .type)
            step = type == "StatusUpdate" ? try values.decodeIfPresent(KimiCLIStep.self, forKey: .payload) : nil
        }
    }
}

private struct KimiCLIStep: Decodable {
    let usage: KimiCLIUsage?
    let messageID: String?
    private enum CodingKeys: String, CodingKey { case usage = "token_usage", messageID = "message_id" }
}

private struct KimiCLIUsage: Decodable {
    let inputOther: Int64
    let output: Int64
    let cacheRead: Int64?
    let cacheCreation: Int64?

    private enum CodingKeys: String, CodingKey {
        case inputOther = "input_other", output, cacheRead = "input_cache_read", cacheCreation = "input_cache_creation"
    }

    var identity: String { "\(inputOther):\(output):\(cacheRead ?? 0):\(cacheCreation ?? 0)" }
    var disjoint: ResponseTokens {
        ResponseTokens(inputUncached: inputOther, cacheRead: cacheRead ?? 0, cacheWrite: cacheCreation ?? 0, output: output)
    }
}
