import Foundation

/// Reads Pi sessions (`~/.pi/agent/sessions/<project>/*.jsonl`), as documented in `session-format.md` in
/// earendil-works/pi, and OpenClaw sessions, which use the same entries. No real sessions have been probed yet.
///
/// - Usage comes from assistant messages, `usage` entries (side calls such as cache warming), and the `usage` of
///   `compaction` and `branch_summary` entries and tool results, which name no model and take the last one. All
///   of these are in Pi's own session totals. Token buckets are already disjoint and `reasoning` is part of
///   `output`.
/// - Forks copy the parent's entries into a new file. A copy keeps its entry ID and timestamp, which together name
///   one response across files. OpenClaw also rewrites messages under new entry IDs, so there the message's own
///   time, model and counters name it.
/// - A task is a `user` message, counted on the next assistant message with tokens. Messages an extension injects
///   have their own entry type; OpenClaw marks messages from other sessions and the system with a `provenance`.
///   Tool calls are the `toolCall` blocks of assistant messages.
/// - The session header names the working directory.
public struct PiAdapter: StatefulLogAdapter {
    public static let parserVersion = 1

    private static let openClawInjectedPrompts: Set<String> = ["inter_session", "internal_system"]
    /// The provider OpenClaw names on messages it writes itself, which no model produced.
    private static let openClawBookkeeping = "openclaw"

    private let provider: Provider
    private let stableSourceID: String?
    private var currentModel: String?
    private var pending: PendingActivity

    public init(provider: Provider = .pi, stableSourceID: String?, checkpointState state: [String: String] = [:]) {
        self.provider = provider
        self.stableSourceID = stableSourceID
        currentModel = state[AdapterStateKey.currentModel.rawValue]
        pending = PendingActivity(checkpointState: state)
    }

    public var checkpointState: [String: String] {
        var state = pending.checkpointState
        state[AdapterStateKey.currentModel.rawValue] = currentModel
        return state
    }

    public mutating func consume(line: Data) -> AdapterResult {
        guard let entry = try? JSONDecoder().decode(PiEntry.self, from: line) else { return .malformed }
        if entry.type == "message", entry.message?.role == "user" {
            if entry.message?.isInjected(Self.openClawInjectedPrompts) != true { pending.notePrompt() }
            return .ignored
        }
        if provider == .openClaw, entry.message?.provider == Self.openClawBookkeeping { return .ignored }
        if let model = entry.namedModel { currentModel = model }
        guard let tokens = entry.usage ?? entry.message?.usage else { return .ignored }
        guard let entryID = entry.id, !entryID.isEmpty, let written = entry.timestamp, let stableSourceID else {
            return .missingIdentity
        }
        guard let timestamp = TimestampParser.parse(written) else { return .invalidTimestamp }
        guard let currentModel else {
            return .skipped(.init(kind: .missingModel, message: "Pi record is missing a model"))
        }
        guard let counts = tokens.disjoint else { return .invalidCounters }
        let response = LoggedResponse(
            provider: provider,
            model: currentModel,
            timestamp: timestamp,
            sourceID: stableSourceID,
            id: provider == .openClaw
                ? entry.message?.contentIdentity(model: currentModel, tokens: tokens) ?? "\(entryID):\(written)"
                : "\(entryID):\(written)",
            tokens: counts,
            statedTotal: tokens.totalTokens
        )
        guard let record = response.record(activity: .zero) else { return .invalidCounters }
        // A failed request is recorded with zero tokens; it was not billed.
        guard record.usage.tokenTotal > 0 else { return .ignored }
        guard entry.message?.role == "assistant" else { return .usage(record) }
        pending.noteToolCalls(entry.message?.toolCallCount ?? 0)
        return response.record(activity: pending.take()).map(AdapterResult.usage) ?? .invalidCounters
    }
}

private struct PiEntry: Decodable {
    let type: String?
    let id: String?
    let timestamp: String?
    let model: String?
    let message: PiMessage?
    let usage: PiUsage?

    /// The model an assistant message or usage entry names. A `model_change` only selects one, possibly virtual.
    var namedModel: String? {
        let raw = message?.role == "assistant" ? message?.responseModel ?? message?.model : model
        let name = raw.map(ModelIdentifierPolicy.withoutRoute) ?? ""
        return name.isEmpty ? nil : name
    }
}

private struct PiMessage: Decodable {
    let role: String?
    let provider: String?
    let model: String?
    let responseModel: String?
    let responseID: String?
    let timestamp: Int64?
    let usage: PiUsage?
    let toolCallCount: Int64
    private let provenance: Provenance?

    private enum CodingKeys: String, CodingKey {
        case role, provider, model, responseModel, timestamp, usage, content, provenance
        case responseID = "responseId"
    }
    private struct Block: Decodable { let type: String? }
    private struct Provenance: Decodable { let kind: String? }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        role = values.lenient(String.self, forKey: .role)
        provider = values.lenient(String.self, forKey: .provider)
        model = values.lenient(String.self, forKey: .model)
        responseModel = values.lenient(String.self, forKey: .responseModel)
        responseID = values.lenient(String.self, forKey: .responseID)
        timestamp = values.lenient(Int64.self, forKey: .timestamp)
        usage = try values.decodeIfPresent(PiUsage.self, forKey: .usage)
        provenance = values.lenient(Provenance.self, forKey: .provenance)
        let blocks = role == "assistant" ? values.lenient([Lenient<Block>].self, forKey: .content) : nil
        toolCallCount = Int64(blocks?.count { $0.value?.type == "toolCall" } ?? 0)
    }

    func isInjected(_ kinds: Set<String>) -> Bool { provenance?.kind.map(kinds.contains) ?? false }

    /// What names this message when its entry ID can change: when it was made, by which model, and its counters.
    func contentIdentity(model: String, tokens: PiUsage) -> String? {
        timestamp.map { "\($0):\(responseID ?? ""):\(model):\(tokens.identity)" }
    }
}

private struct PiUsage: Decodable {
    let input: Int64
    let output: Int64
    let cacheRead: Int64?
    let cacheWrite: Int64?
    let cacheWrite1h: Int64?
    let reasoning: Int64?
    let totalTokens: Int64?

    var identity: String { "\(input):\(output):\(cacheRead ?? 0):\(cacheWrite ?? 0)" }

    var disjoint: ResponseTokens? {
        let written = cacheWrite ?? 0
        guard let oneHour = cacheWrite1h else {
            return ResponseTokens(
                inputUncached: input, cacheRead: cacheRead ?? 0, cacheWrite: written, output: output,
                reasoning: reasoning ?? 0
            )
        }
        // Only Anthropic reports the split, and its other lifetime is five minutes.
        guard oneHour >= 0, written >= oneHour else { return nil }
        return ResponseTokens(
            inputUncached: input, cacheRead: cacheRead ?? 0, cacheWrite5m: written - oneHour, cacheWrite1h: oneHour,
            output: output, reasoning: reasoning ?? 0
        )
    }
}
