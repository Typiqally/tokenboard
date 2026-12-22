import Foundation

/// Reads Qwen Code chats and their subagents (`~/.qwen/projects/<project>/{chats,subagents}`), from the recorder in
/// QwenLM/qwen-code. No real chats have been probed yet.
///
/// - Usage is the `usageMetadata` of `assistant` records, one per response. The prompt count includes cached
///   input. Whether thinking is inside the candidate count depends on the model's provider, so output is the total
///   less the prompt when both are stated.
/// - A record's `uuid` survives `/branch`, so it names a response across files.
/// - A task is a `user` record a person typed. Cron, notification and agent messages carry a subtype or
///   `provenance` that says so. Tool calls are the `functionCall` parts of assistant records.
/// - Subagent records name no model; their usage counts under an unidentified one.
public struct QwenAdapter: StatefulLogAdapter {
    public static let parserVersion = 1

    private static let typedSubtypes: Set<String> = ["mid_turn_user_message", "agent_mention"]
    private static let typedProvenance = "real_user"
    /// Sessions of the managed engine share this folder, and how they record usage is not established.
    private static let managedPrefix = "managed_session_"

    private let stableSourceID: String?
    private var pending: PendingActivity

    public init(stableSourceID: String?, checkpointState state: [String: String] = [:]) {
        self.stableSourceID = stableSourceID
        pending = PendingActivity(checkpointState: state)
    }

    public var checkpointState: [String: String] { pending.checkpointState }

    public mutating func consume(line: Data) -> AdapterResult {
        guard let record = try? JSONDecoder().decode(QwenRecord.self, from: line) else { return .malformed }
        guard record.subtype?.hasPrefix(Self.managedPrefix) != true else { return .ignored }
        switch record.type {
        case "user":
            let typed = record.subtype.map(Self.typedSubtypes.contains) ?? true
            if typed, record.isSidechain != true, record.provenance == nil || record.provenance == Self.typedProvenance {
                pending.notePrompt()
            }
            return .ignored
        case "assistant":
            return consumeResponse(record)
        default:
            return .ignored
        }
    }

    private mutating func consumeResponse(_ record: QwenRecord) -> AdapterResult {
        guard let usage = record.usage else {
            pending.noteToolCalls(record.toolCallCount)
            return .ignored
        }
        guard let id = record.uuid, !id.isEmpty, let stableSourceID else { return .missingIdentity }
        guard let timestamp = record.timestamp.flatMap(TimestampParser.parse) else { return .invalidTimestamp }
        guard let tokens = usage.disjoint else { return .invalidCounters }
        let response = LoggedResponse(
            provider: .qwenCode, model: record.model, timestamp: timestamp, sourceID: stableSourceID, id: id,
            tokens: tokens, statedTotal: usage.total
        )
        guard let unattributed = response.record(activity: .zero) else { return .invalidCounters }
        pending.noteToolCalls(record.toolCallCount)
        guard unattributed.usage.tokenTotal > 0 else { return .ignored }
        return response.record(activity: pending.take(includingPrompt: record.isSidechain != true))
            .map(AdapterResult.usage) ?? .invalidCounters
    }
}

private struct QwenRecord: Decodable {
    let uuid: String?
    let type: String?
    let subtype: String?
    let timestamp: String?
    let model: String?
    let isSidechain: Bool?
    /// `nil` when absent; a value of an unexpected shape reads as empty, which is not a typed prompt.
    let provenance: String?
    let usage: QwenUsage?
    let toolCallCount: Int64

    private enum CodingKeys: String, CodingKey {
        case uuid, type, subtype, timestamp, model, isSidechain, provenance, message
        case usage = "usageMetadata"
    }
    private struct Message: Decodable { let parts: [Lenient<Part>]? }
    private struct Part: Decodable {
        let isCall: Bool
        private enum CodingKeys: String, CodingKey { case functionCall }
        init(from decoder: Decoder) throws {
            isCall = try decoder.container(keyedBy: CodingKeys.self).contains(.functionCall)
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        uuid = values.lenient(String.self, forKey: .uuid)
        type = values.lenient(String.self, forKey: .type)
        subtype = values.lenient(String.self, forKey: .subtype)
        timestamp = values.lenient(String.self, forKey: .timestamp)
        model = values.lenient(String.self, forKey: .model)
        isSidechain = values.lenient(Bool.self, forKey: .isSidechain)
        let hasProvenance = values.contains(.provenance) && (try? values.decodeNil(forKey: .provenance)) == false
        provenance = hasProvenance ? values.lenient(String.self, forKey: .provenance) ?? "" : nil
        usage = try values.decodeIfPresent(QwenUsage.self, forKey: .usage)
        let parts = type == "assistant" ? values.lenient(Message.self, forKey: .message)?.parts : nil
        toolCallCount = Int64(parts?.count { $0.value?.isCall == true } ?? 0)
    }
}

private struct QwenUsage: Decodable {
    let promptTokenCount: Int64?
    let cachedContentTokenCount: Int64?
    let candidatesTokenCount: Int64?
    let thoughtsTokenCount: Int64?
    let totalTokenCount: Int64?

    /// The stated total, when there is a prompt count to split it with.
    var total: Int64? { promptTokenCount == nil ? nil : totalTokenCount }

    var disjoint: ResponseTokens? {
        let prompt = promptTokenCount ?? 0
        let cached = cachedContentTokenCount ?? 0
        let stated: [Int64] = [prompt, cached, candidatesTokenCount ?? 0, thoughtsTokenCount ?? 0, total ?? 0]
        guard stated.allSatisfy({ $0 >= 0 }), prompt >= cached, total ?? prompt >= prompt else { return nil }
        return ResponseTokens(
            inputUncached: prompt - cached, cacheRead: cached,
            output: total.map { $0 - prompt } ?? candidatesTokenCount ?? 0, reasoning: thoughtsTokenCount ?? 0
        )
    }
}
