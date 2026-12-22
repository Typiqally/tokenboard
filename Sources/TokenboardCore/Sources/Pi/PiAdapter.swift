import Foundation

/// Reads Pi sessions (`~/.pi/agent/sessions/<project>/*.jsonl`), as documented in `session-format.md` in
/// earendil-works/pi. No real sessions have been probed yet.
///
/// - Usage comes from assistant messages, `usage` entries (side calls such as cache warming), and the `usage` of
///   `compaction` and `branch_summary` entries and tool results, which name no model and take the last one. All
///   of these are in Pi's own session totals. Token buckets are already disjoint and `reasoning` is part of
///   `output`.
/// - `/fork` and `/clone` copy the parent's entries, with their original timestamps, into a new file. In a session
///   with a `parentSession`, entries older than the session itself belong to the parent and count nothing here.
///   A copy keeps its entry ID and timestamp, so together they also name one response across files.
/// - A task is a `user` message, counted on the next assistant message with tokens. Messages an extension injects
///   have their own entry type. Tool calls are the `toolCall` blocks of assistant messages.
/// - The session header names the working directory.
public struct PiAdapter: StatefulLogAdapter {
    public static let parserVersion = 1

    private let stableSourceID: String?
    private var currentModel: String?
    private var pendingTask: Bool
    /// When a forked session began; earlier entries are copies.
    private var forkedAt: Date?

    public init(stableSourceID: String?, checkpointState state: [String: String] = [:]) {
        self.stableSourceID = stableSourceID
        currentModel = state[AdapterStateKey.currentModel.rawValue]
        pendingTask = state[AdapterStateKey.pendingTask.rawValue] == AdapterStateKey.flagValue
        forkedAt = state[AdapterStateKey.forkedAt.rawValue].flatMap(Int64.init)
            .map { Date(timeIntervalSince1970: Double($0) / 1_000) }
    }

    public var checkpointState: [String: String] {
        var state: [String: String] = [:]
        state[AdapterStateKey.currentModel.rawValue] = currentModel
        if pendingTask { state[AdapterStateKey.pendingTask.rawValue] = AdapterStateKey.flagValue }
        state[AdapterStateKey.forkedAt.rawValue] = forkedAt.map {
            String(Int64(($0.timeIntervalSince1970 * 1_000).rounded()))
        }
        return state
    }

    public mutating func consume(line: Data) -> AdapterResult {
        guard let entry = try? JSONDecoder().decode(PiEntry.self, from: line) else {
            return .skipped(.init(kind: .malformedRecord, message: "Pi record is malformed"))
        }
        let timestamp = entry.timestamp.flatMap(TimestampParser.parse)
        if entry.type == "session" {
            forkedAt = entry.parentSession == nil ? nil : timestamp
            return .ignored
        }
        if let model = entry.namedModel { currentModel = model }
        if let forkedAt, let timestamp, timestamp < forkedAt { return .ignored }
        if entry.type == "message", entry.message?.role == "user" {
            pendingTask = true
            return .ignored
        }
        guard let tokens = entry.usage ?? entry.message?.usage else { return .ignored }
        return consumeUsage(tokens, of: entry, at: timestamp)
    }

    private mutating func consumeUsage(_ tokens: PiUsage, of entry: PiEntry, at timestamp: Date?) -> AdapterResult {
        guard let entryID = entry.id, !entryID.isEmpty, let written = entry.timestamp, let stableSourceID else {
            return .skipped(.init(kind: .missingSourceIdentity, message: "Pi record is missing source identity"))
        }
        guard let timestamp else {
            return .skipped(.init(kind: .malformedRecord, message: "Pi record has an invalid timestamp"))
        }
        guard let model = currentModel, !model.isEmpty else {
            return .skipped(.init(kind: .missingModel, message: "Pi record is missing a model"))
        }
        guard let metrics = tokens.disjoint?.metrics,
              let usage = try? NormalizedUsage(
                  provider: .pi, observedModelID: model, timestamp: timestamp, metrics: metrics,
                  stableSourceID: stableSourceID, stableUsageID: entryID
              ) else {
            return .skipped(.init(kind: .malformedRecord, message: "Pi record has invalid counters"))
        }
        var activity = AgentActivityDelta()
        if entry.message?.role == "assistant" {
            activity.toolCalls = entry.message?.toolCallCount ?? 0
            if pendingTask, usage.tokenTotal > 0 {
                activity.tasks = 1
                pendingTask = false
            }
        }
        // A failed request is recorded with zero tokens; it was not billed.
        guard usage.tokenTotal > 0 || !activity.isZero else { return .ignored }
        return .usage(.init(
            usage: usage,
            cumulativeMetrics: [:],
            diagnostics: tokens.totalTokens.map { $0 == usage.tokenTotal } ?? true ? [] : [
                .init(kind: .inconsistentTotal, message: "Pi total differs from its parts"),
            ],
            activity: activity,
            billedResponseID: "\(entryID):\(written)"
        ))
    }
}

private struct PiEntry: Decodable {
    let type: String?
    let id: String?
    let timestamp: String?
    let parentSession: String?
    let model: String?
    let message: PiMessage?
    let usage: PiUsage?

    /// The model an assistant message or usage entry names. A `model_change` only selects one, possibly virtual.
    var namedModel: String? {
        guard let raw = message?.role == "assistant" ? message?.model : model else { return nil }
        let name = ModelIdentifierPolicy.withoutRoute(raw)
        return name.isEmpty ? nil : name
    }
}

private struct PiMessage: Decodable {
    let role: String?
    let model: String?
    let usage: PiUsage?
    let toolCallCount: Int64

    private enum CodingKeys: String, CodingKey { case role, model, usage, content }
    private struct Block: Decodable { let type: String? }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        role = values.lenient(String.self, forKey: .role)
        model = values.lenient(String.self, forKey: .model)
        usage = try values.decodeIfPresent(PiUsage.self, forKey: .usage)
        let blocks = role == "assistant" ? values.lenient([Lenient<Block>].self, forKey: .content) : nil
        toolCallCount = Int64(blocks?.count { $0.value?.type == "toolCall" } ?? 0)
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
