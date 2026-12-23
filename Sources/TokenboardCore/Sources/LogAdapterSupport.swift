import CryptoKit
import Foundation

/// Decodes a value when it has the expected shape and yields `nil` otherwise, instead of failing the record.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

extension KeyedDecodingContainer {
    func lenient<Value: Decodable>(_ type: Value.Type, forKey key: Key) -> Value? {
        (try? decodeIfPresent(Lenient<Value>.self, forKey: key))?.value
    }
}

/// The token counts of one response with every bucket disjoint, ready to become usage metrics.
struct ResponseTokens: Equatable {
    var inputUncached: Int64 = 0
    var cacheRead: Int64 = 0
    var cacheWrite: Int64 = 0
    /// The part of the cache writes known to have the five-minute or one-hour lifetime; `cacheWrite` is the rest.
    var cacheWrite5m: Int64 = 0
    var cacheWrite1h: Int64 = 0
    /// Everything the model generated, reasoning included.
    var output: Int64 = 0
    /// The part of `output` that was reasoning, when the log says.
    var reasoning: Int64 = 0

    /// The uncached part of an input count that includes both cache counts; negative, so rejected, when they exceed it.
    static func uncached(input: Int64, cacheRead: Int64, cacheWrite: Int64) -> Int64 {
        let (cached, overflow) = cacheRead.addingReportingOverflow(cacheWrite)
        guard !overflow, cacheRead >= 0, cacheWrite >= 0, input >= cached else { return -1 }
        return input - cached
    }

    /// The metrics, or `nil` when a count is negative or the total overflows. Such a record is never guessed at.
    var metrics: [UsageMetric: Int64]? {
        let additive = [inputUncached, cacheRead, cacheWrite, cacheWrite5m, cacheWrite1h, output]
        guard reasoning >= 0, additive.allSatisfy({ $0 >= 0 }) else { return nil }
        var total: Int64 = 0
        for count in additive {
            let (sum, overflow) = total.addingReportingOverflow(count)
            guard !overflow else { return nil }
            total = sum
        }
        return [
            .inputUncached: inputUncached, .inputCacheRead: cacheRead, .inputCacheWrite: cacheWrite,
            .inputCacheWrite5m: cacheWrite5m, .inputCacheWrite1h: cacheWrite1h, .output: output,
            .detailReasoningOutput: min(reasoning, output),
        ]
    }
}

/// A prompt and tool calls waiting for the response they belong to, for logs that write them on lines of their own.
///
/// They count with the next billed response, so a response copied into a forked session takes its prompt and calls
/// with it when it is dropped.
struct PendingActivity: Equatable {
    private(set) var hasPrompt: Bool
    private(set) var toolCalls: Int64
    private static let maximumToolCalls: Int64 = 999_999_999

    init(checkpointState state: [String: String]) {
        hasPrompt = state[AdapterStateKey.pendingTask.rawValue] == AdapterStateKey.flagValue
        toolCalls = state[AdapterStateKey.pendingToolCalls.rawValue].flatMap(Int64.init) ?? 0
    }

    var checkpointState: [String: String] {
        var state: [String: String] = [:]
        if hasPrompt { state[AdapterStateKey.pendingTask.rawValue] = AdapterStateKey.flagValue }
        if toolCalls > 0 { state[AdapterStateKey.pendingToolCalls.rawValue] = String(toolCalls) }
        return state
    }

    mutating func notePrompt() { hasPrompt = true }
    mutating func discardPrompt() { hasPrompt = false }
    mutating func noteToolCalls(_ count: Int64 = 1) {
        toolCalls = min(Self.maximumToolCalls, toolCalls + max(0, count))
    }

    /// Hands over everything waiting. Subagent responses leave the user's prompt for the main agent's.
    mutating func take(includingPrompt: Bool = true) -> AgentActivityDelta {
        defer {
            toolCalls = 0
            if includingPrompt { hasPrompt = false }
        }
        return AgentActivityDelta(tasks: includingPrompt && hasPrompt ? 1 : 0, toolCalls: toolCalls)
    }
}

/// One response as a log describes it, before it becomes a usage record.
struct LoggedResponse: Equatable {
    let provider: Provider
    var model: String?
    let timestamp: Date
    let sourceID: String
    /// Names the response in every log that holds a copy of it.
    let id: String
    let tokens: ResponseTokens
    /// The total the log states, checked against the parts.
    var statedTotal: Int64?
    var modelCalls: Int64 = 1

    /// The usage record, or `nil` when a counter is negative or the total overflows.
    func record(activity: AgentActivityDelta) -> ParsedUsageRecord? {
        let name = model.map(ModelIdentifierPolicy.withoutRoute) ?? ""
        guard let metrics = tokens.metrics, let usage = try? NormalizedUsage(
            provider: provider,
            observedModelID: name.isEmpty ? ModelIdentifierPolicy.unspecified : name,
            timestamp: timestamp,
            metrics: metrics,
            stableSourceID: sourceID,
            stableUsageID: id,
            modelCalls: modelCalls
        ) else { return nil }
        let agrees = statedTotal.map { $0 == usage.tokenTotal } ?? true
        return ParsedUsageRecord(
            usage: usage,
            cumulativeMetrics: [:],
            diagnostics: agrees ? [] : [
                .init(kind: .inconsistentTotal, message: "stated total differs from its parts"),
            ],
            activity: activity,
            billedResponseID: id,
            repeatsAddActivity: false
        )
    }
}

extension AdapterResult {
    static let malformed = AdapterResult.skipped(.init(kind: .malformedRecord, message: "record is malformed"))
    static let invalidCounters = AdapterResult.skipped(
        .init(kind: .malformedRecord, message: "record has invalid counters")
    )
    static let invalidTimestamp = AdapterResult.skipped(
        .init(kind: .malformedRecord, message: "record has an invalid timestamp")
    )
    static let missingIdentity = AdapterResult.skipped(
        .init(kind: .missingSourceIdentity, message: "record is missing source identity")
    )
}

extension ModelIdentifierPolicy {
    /// Stands for the model of a log that names none. It is not content-safe, so the ledger stores it as an
    /// unidentified model, which is counted and never priced.
    static let unspecified = "unspecified model"

    /// The model's own identifier without the route a gateway puts around it: `anthropic/claude-sonnet-4.5:beta`
    /// is `claude-sonnet-4.5`.
    static func withoutRoute(_ modelID: String) -> String {
        let name = modelID.split(separator: "/").last ?? ""
        return String(name.split(separator: ":").first ?? "")
    }
}

/// How many tool calls were already counted for the most recent messages of a log that writes a message again each
/// time it gains one. Only the calls a repeat adds are new.
///
/// It is saved with the checkpoint, so messages are kept as short digests of their identifiers.
struct ToolCallTally: Equatable {
    private static let capacity = 8
    private static let digestLength = 16
    private var entries: [(message: String, calls: Int64)] = []

    init() {}

    init(encoded: String?) {
        guard let encoded, Self.isValid(encoded) else { return }
        entries = encoded.split(separator: ",").compactMap { entry in
            let parts = entry.split(separator: ":")
            guard parts.count == 2, let calls = Int64(parts[1]) else { return nil }
            return (String(parts[0]), calls)
        }
    }

    var encoded: String? {
        entries.isEmpty ? nil : entries.map { "\($0.message):\($0.calls)" }.joined(separator: ",")
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.encoded == rhs.encoded }

    /// Returns the calls not counted yet for this message, and remembers them.
    mutating func newCalls(message id: String, total: Int64) -> Int64 {
        let digest = Self.digest(id)
        let index = entries.firstIndex { $0.message == digest }
        let counted = index.map { entries[$0].calls } ?? 0
        guard total > counted else { return 0 }
        if let index { entries.remove(at: index) }
        entries.append((digest, total))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
        return total - counted
    }

    static func isValid(_ encoded: String) -> Bool {
        let entries = encoded.split(separator: ",", omittingEmptySubsequences: false)
        return (1...capacity).contains(entries.count) && entries.allSatisfy { entry in
            let parts = entry.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].utf8.count == digestLength, (1...9).contains(parts[1].utf8.count) else {
                return false
            }
            return parts[0].utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                && parts[1].utf8.allSatisfy { (48...57).contains($0) }
        }
    }

    private static func digest(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(digestLength / 2).map { String(format: "%02x", $0) }.joined()
    }
}
