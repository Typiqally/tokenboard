import Foundation

public struct AdapterDiagnostic: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case malformedRecord = "malformed_record"
        case missingModel = "missing_model"
        case missingSourceIdentity = "missing_source_identity"
        case inconsistentSubtotals = "inconsistent_subtotals"
        case inconsistentTotal = "inconsistent_total"
        case timestampOutOfRange = "timestamp_out_of_range"
    }

    public let kind: Kind
    public let message: String

    public init(kind: Kind, message: String) {
        self.kind = kind
        self.message = message
    }
}

public struct ParsedUsageRecord: Equatable, Sendable {
    public let usage: NormalizedUsage
    public let cumulativeMetrics: [UsageMetric: Int64]
    public let diagnostics: [AdapterDiagnostic]
    /// Agent activity on the same line, attributed to this record's provider, model, and timestamp. It is
    /// counted even when the usage itself repeats the previous record.
    public let activity: AgentActivityDelta
    /// The identifier the provider issued for this billed response, when it issues one that survives being copied
    /// into another log file. Only such an identifier can tell a copy from a new response.
    public let billedResponseID: String?

    public init(
        usage: NormalizedUsage,
        cumulativeMetrics: [UsageMetric: Int64],
        diagnostics: [AdapterDiagnostic],
        activity: AgentActivityDelta = .zero,
        billedResponseID: String? = nil
    ) {
        self.usage = usage
        self.cumulativeMetrics = cumulativeMetrics
        self.diagnostics = diagnostics
        self.activity = activity
        self.billedResponseID = billedResponseID
    }
}

public enum AdapterResult: Equatable, Sendable {
    case usage(ParsedUsageRecord)
    /// Agent activity on a line that carries no billed usage, such as a tool result or an applied patch.
    case activity(AgentActivityObservation)
    case ignored
    case skipped(AdapterDiagnostic)
}

/// The only keys an adapter may persist in its checkpoint, and the values each accepts. State is stored next to
/// usage, so it must never carry log content.
public enum AdapterStateKey: String, CaseIterable, Sendable {
    /// The model later lines are attributed to; stored through the same content-safe alias as usage.
    case currentModel = "current_model"
    /// A human prompt that has not received a billed response yet.
    case pendingTask = "pending_task"
    /// A Codex session started by another agent or by Codex itself, whose prompts are not human tasks.
    case automatedSession = "automated_session"
    /// Tool calls already counted per recent message, for logs that write a message again when it gains calls.
    case toolCallTally = "tool_call_tally"
    /// When a forked session began, in epoch milliseconds; entries before it are copies of its parent's.
    case forkedAt = "forked_at"
    /// The scanner's, not an adapter's: the last response was a copy counted by another source, so the activity
    /// lines after it are copies too.
    case followsCopiedResponse = "follows_copied_response"

    public static let flagValue = "true"

    public func accepts(_ value: String) -> Bool {
        switch self {
        case .currentModel: ModelIdentifierPolicy.isContentSafe(value)
        case .toolCallTally: ToolCallTally.isValid(value)
        case .forkedAt: (1...15).contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) }
        case .pendingTask, .automatedSession, .followsCopiedResponse: value == Self.flagValue
        }
    }
}

public protocol StatefulLogAdapter: Sendable {
    static var parserVersion: Int { get }
    var checkpointState: [String: String] { get }
    mutating func consume(line: Data) -> AdapterResult
}
