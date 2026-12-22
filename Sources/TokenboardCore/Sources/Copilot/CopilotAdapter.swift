import Foundation

/// Reads the event logs of GitHub Copilot CLI (`~/.copilot/session-state/<session>/events.jsonl`), as typed in
/// github/copilot-sdk. No real logs have been probed yet.
///
/// - Usage is `session.usage_record`, one per model call, which the CLI writes since about version 1.0.93 (October
///   2026). Older versions left only running totals at exit, which restart or carry over depending on the version, so
///   they cannot be dated or summed exactly and are not counted.
/// - `inputTokens` includes cache reads and writes; `reasoningTokens` is part of `outputTokens`.
/// - A record is named by the session that paid for it and its sequence number there, which copies keep.
/// - A task is a `user.message` a person typed to the main agent; subagent events carry an `agentId` and injected
///   messages a `source`. Tool calls are `tool.execution_start` events, subagents' included.
/// - Events marked `checkpoint` replay earlier ones.
public struct CopilotAdapter: StatefulLogAdapter {
    public static let parserVersion = 1

    private let stableSourceID: String?
    private var pending: PendingActivity

    public init(stableSourceID: String?, checkpointState state: [String: String] = [:]) {
        self.stableSourceID = stableSourceID
        pending = PendingActivity(checkpointState: state)
    }

    public var checkpointState: [String: String] { pending.checkpointState }

    public mutating func consume(line: Data) -> AdapterResult {
        guard let event = try? JSONDecoder().decode(CopilotEvent.self, from: line) else { return .malformed }
        guard event.checkpoint != true else { return .ignored }
        switch event.type {
        case "user.message":
            if event.agentID == nil, event.data?.isTyped == true { pending.notePrompt() }
            return .ignored
        case "tool.execution_start":
            pending.noteToolCalls()
            return .ignored
        case "session.usage_record":
            return consumeUsage(event)
        default:
            return .ignored
        }
    }

    private mutating func consumeUsage(_ event: CopilotEvent) -> AdapterResult {
        guard let usage = event.data?.usage else { return .malformed }
        guard let id = usage.accounting?.identity ?? event.id, !id.isEmpty, let stableSourceID else {
            return .missingIdentity
        }
        guard let timestamp = event.timestamp.flatMap(TimestampParser.parse) else { return .invalidTimestamp }
        guard let tokens = usage.disjoint else { return .invalidCounters }
        let response = LoggedResponse(
            provider: .copilotCLI, model: usage.model, timestamp: timestamp, sourceID: stableSourceID, id: id, tokens: tokens
        )
        guard let unattributed = response.record(activity: .zero) else { return .invalidCounters }
        guard unattributed.usage.tokenTotal > 0 else { return .ignored }
        return response.record(activity: pending.take(includingPrompt: event.agentID == nil))
            .map(AdapterResult.usage) ?? .invalidCounters
    }
}

private struct CopilotEvent: Decodable {
    let type: String?
    let id: String?
    let timestamp: String?
    let agentID: String?
    let checkpoint: Bool?
    let data: Payload?

    struct Payload: Decodable {
        let isTyped: Bool
        let usage: CopilotUsage?

        private enum CodingKeys: String, CodingKey { case source, isAutopilotContinuation, agentAuthored, usage }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let hasSource = values.contains(.source) && (try? values.decodeNil(forKey: .source)) == false
            isTyped = !hasSource && values.lenient(Bool.self, forKey: .isAutopilotContinuation) != true
                && values.lenient(Bool.self, forKey: .agentAuthored) != true
            usage = values.lenient(CopilotUsage.self, forKey: .usage)
        }
    }

    private enum CodingKeys: String, CodingKey { case type, id, timestamp, agentID = "agentId", checkpoint, data }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = values.lenient(String.self, forKey: .type)
        id = values.lenient(String.self, forKey: .id)
        timestamp = values.lenient(String.self, forKey: .timestamp)
        agentID = values.lenient(String.self, forKey: .agentID)
        checkpoint = values.lenient(Bool.self, forKey: .checkpoint)
        data = values.lenient(Payload.self, forKey: .data)
    }
}

private struct CopilotUsage: Decodable {
    let model: String?
    let inputTokens: Int64?
    let outputTokens: Int64?
    let cacheReadTokens: Int64?
    let cacheWriteTokens: Int64?
    let reasoningTokens: Int64?
    let accounting: Accounting?

    struct Accounting: Decodable {
        let sourceSessionId: String?
        let sequence: Int64?

        var identity: String? {
            guard let sourceSessionId, !sourceSessionId.isEmpty, let sequence else { return nil }
            return "\(sourceSessionId):\(sequence)"
        }
    }

    var disjoint: ResponseTokens? {
        let read = cacheReadTokens ?? 0, written = cacheWriteTokens ?? 0
        let (cached, overflow) = read.addingReportingOverflow(written)
        guard !overflow, read >= 0, written >= 0, let input = inputTokens ?? (cached == 0 ? 0 : nil), input >= cached else {
            return nil
        }
        return ResponseTokens(
            inputUncached: input - cached, cacheRead: read, cacheWrite: written, output: outputTokens ?? 0,
            reasoning: reasoningTokens ?? 0
        )
    }
}
