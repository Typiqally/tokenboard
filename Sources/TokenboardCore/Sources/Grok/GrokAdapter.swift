import Foundation

/// Reads the update logs of Grok Build (`~/.grok/sessions/<directory>/<session>/updates.jsonl`), from
/// xai-org/grok-build. No real logs have been probed yet.
///
/// - Usage is the ledger of each `turn_completed` update: one row per model, summed over the turn's calls. Input
///   includes cache reads and writes; reasoning is part of output. Turns killed midway leave none.
/// - The parent's turn already includes its subagents' usage, and each subagent logs the same again in a session of
///   its own, so sessions a subagent ran in count nothing.
/// - Forks copy lines under a new session but keep each update's `eventId`, which with the model names a row.
/// - A task is a prompt a person typed: `user_message_chunk` updates with a prompt index that Grok does not hide, unless
///   the turn turns out to be scheduled or sent by another agent. Tool calls are the `tool_call` updates.
/// - Only the session's folder name holds the working directory, so this usage has no project.
public struct GrokAdapter: StatefulLogAdapter {
    public static let parserVersion = 1

    private static let automatedTurns = ["scheduler-fired-", "plan-resume-", "parent-message-", "parent-agent-message-"]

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
        guard let record = try? JSONDecoder().decode(GrokRecord.self, from: line) else { return .malformed }
        guard !isSubagent, let params = record.params, let update = params.update else { return .ignored }
        switch update.kind {
        case "user_message_chunk":
            if update.meta?.isTypedPrompt == true { pending.notePrompt() }
            return .ignored
        case "tool_call":
            pending.noteToolCalls()
            return .ignored
        case "turn_completed":
            if let turn = update.promptID, Self.automatedTurns.contains(where: turn.hasPrefix) { pending.discardPrompt() }
            guard let usage = update.usage else { return .ignored }
            return consumeTurn(usage, meta: params.meta)
        default:
            return .ignored
        }
    }

    private mutating func consumeTurn(_ usage: GrokTurnUsage, meta: GrokRecord.Meta?) -> AdapterResult {
        guard let eventID = meta?.eventID, !eventID.isEmpty, let stableSourceID else { return .missingIdentity }
        guard let milliseconds = meta?.agentTimestampMs else { return .invalidTimestamp }
        var responses: [LoggedResponse] = []
        for (model, row) in usage.rows {
            guard let tokens = row.disjoint else { return .invalidCounters }
            let response = LoggedResponse(
                provider: .grokBuild, model: model,
                timestamp: Date(timeIntervalSince1970: Double(milliseconds) / 1_000), sourceID: stableSourceID,
                id: "\(eventID):\(model ?? "")", tokens: tokens, statedTotal: row.totalTokens,
                modelCalls: row.modelCalls ?? 1
            )
            guard let record = response.record(activity: .zero) else { return .invalidCounters }
            if record.usage.tokenTotal > 0 { responses.append(response) }
        }
        guard !responses.isEmpty else { return .ignored }
        // The turn's prompt and calls go to the model that did most of it.
        var activity = pending.take()
        return .usagePerModel(responses.compactMap { response in
            defer { activity = .zero }
            return response.record(activity: activity)
        })
    }
}

private struct GrokRecord: Decodable {
    let params: Params?

    struct Params: Decodable {
        let update: Update?
        let meta: Meta?
        private enum CodingKeys: String, CodingKey { case update, meta = "_meta" }
    }

    struct Meta: Decodable {
        let eventID: String?
        let agentTimestampMs: Int64?
        private enum CodingKeys: String, CodingKey { case eventID = "eventId", agentTimestampMs }
    }

    struct Update: Decodable {
        let kind: String?
        let promptID: String?
        let meta: PromptMeta?
        let usage: GrokTurnUsage?

        private enum CodingKeys: String, CodingKey { case kind = "sessionUpdate", promptID = "prompt_id", meta = "_meta", usage }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            kind = values.lenient(String.self, forKey: .kind)
            promptID = values.lenient(String.self, forKey: .promptID)
            meta = values.lenient(PromptMeta.self, forKey: .meta)
            usage = kind == "turn_completed" ? try values.decodeIfPresent(GrokTurnUsage.self, forKey: .usage) : nil
        }
    }

    struct PromptMeta: Decodable {
        let promptIndex: Int64?
        let hideFromScrollback: Bool?
        let hostTurn: Bool?
        let interjection: Bool?

        var isTypedPrompt: Bool {
            (promptIndex != nil || interjection == true) && hideFromScrollback != true && hostTurn != true
        }
    }
}

private struct GrokTurnUsage: Decodable {
    let total: Row
    let modelUsage: [String: Row]?

    struct Row: Decodable {
        let inputTokens: Int64
        let outputTokens: Int64
        let totalTokens: Int64?
        let cachedReadTokens: Int64?
        let cacheCreationTokens: Int64?
        let reasoningTokens: Int64?
        let modelCalls: Int64?

        var disjoint: ResponseTokens? {
            let read = cachedReadTokens ?? 0, written = cacheCreationTokens ?? 0
            let (cached, overflow) = read.addingReportingOverflow(written)
            guard !overflow, read >= 0, written >= 0, inputTokens >= cached else { return nil }
            return ResponseTokens(
                inputUncached: inputTokens - cached, cacheRead: read, cacheWrite: written, output: outputTokens,
                reasoning: reasoningTokens ?? 0
            )
        }
    }

    private enum CodingKeys: String, CodingKey { case modelUsage }

    init(from decoder: Decoder) throws {
        total = try Row(from: decoder)
        modelUsage = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([String: Row].self, forKey: .modelUsage)
    }

    /// The turn split by model, largest output first, or its total under no model when the log has no split.
    var rows: [(model: String?, row: Row)] {
        guard let modelUsage, !modelUsage.isEmpty else { return [(nil, total)] }
        return modelUsage.sorted { ($0.value.outputTokens, $1.key) > ($1.value.outputTokens, $0.key) }.map { ($0.key, $0.value) }
    }
}
