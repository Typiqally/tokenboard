import Foundation

public enum Provider: String, Codable, CaseIterable, Sendable {
    case claudeCode = "claude_code"
    case codex
    case geminiCLI = "gemini_cli"
    case pi
    case qwenCode = "qwen_code"
    case kimiCLI = "kimi_cli"
    case kimiCode = "kimi_code"
    case copilotCLI = "copilot_cli"
    case openClaw = "openclaw"
    case grokBuild = "grok_build"
    case goose
    case zcode
    case openCode = "opencode"
    case kilo
    case cline
}

public enum MetricAggregation: String, Codable, Sendable {
    case additive
    case informationalSubset = "informational_subset"
}

public enum UsageMetric: String, Codable, CaseIterable, Sendable {
    case inputUncached = "input_uncached"
    case inputCacheRead = "input_cache_read"
    case inputCacheWrite = "input_cache_write"
    case inputCacheWrite5m = "input_cache_write_5m"
    case inputCacheWrite1h = "input_cache_write_1h"
    case inputUnclassified = "input_unclassified"
    case output
    case detailReasoningOutput = "detail_reasoning_output"

    public var aggregation: MetricAggregation {
        self == .detailReasoningOutput ? .informationalSubset : .additive
    }

    public var countsTowardTokenTotal: Bool { aggregation == .additive }

    /// Whether the metric is part of the prompt the model read, which is what context size measures.
    public var countsTowardContext: Bool {
        switch self {
        case .inputUncached, .inputCacheRead, .inputCacheWrite, .inputCacheWrite5m, .inputCacheWrite1h,
             .inputUnclassified:
            true
        case .output, .detailReasoningOutput:
            false
        }
    }
}

public enum UsageModelError: Error, Equatable {
    case emptyModelID
    case negativeQuantity(metric: UsageMetric)
}

public struct NormalizedUsage: Equatable, Sendable {
    public let provider: Provider
    public let observedModelID: String
    public let timestamp: Date
    public let metrics: [UsageMetric: Int64]
    public let stableSourceID: String
    public let stableUsageID: String?
    /// How many model calls this usage sums: more than one when a log records only a whole turn.
    public let modelCalls: Int64

    public init(
        provider: Provider,
        observedModelID: String,
        timestamp: Date,
        metrics: [UsageMetric: Int64],
        stableSourceID: String,
        stableUsageID: String?,
        modelCalls: Int64 = 1
    ) throws {
        guard !observedModelID.isEmpty else { throw UsageModelError.emptyModelID }
        if let pair = metrics.first(where: { $0.value < 0 }) {
            throw UsageModelError.negativeQuantity(metric: pair.key)
        }
        self.provider = provider
        self.observedModelID = observedModelID
        self.timestamp = timestamp
        self.metrics = metrics.filter { $0.value > 0 }
        self.stableSourceID = stableSourceID
        self.stableUsageID = stableUsageID
        self.modelCalls = max(1, modelCalls)
    }

    public var tokenTotal: Int64 {
        metrics.reduce(0) { total, pair in
            pair.key.countsTowardTokenTotal ? total + pair.value : total
        }
    }

    /// Input-side tokens of this usage: for a single model call, the size of the context the model read.
    public var contextTokens: Int64 {
        metrics.reduce(0) { total, pair in
            pair.key.countsTowardContext ? total + pair.value : total
        }
    }
}

public struct SourceCheckpoint: Codable, Equatable, Sendable {
    public let fingerprint: String
    public let provider: Provider
    public var parserVersion: Int
    public var byteOffset: Int64
    public var fileSize: Int64
    public var modificationTime: Date?
    public var lastUsageIdentityHash: String?
    public var lastCommittedLineHash: String?
    public var cumulativeMetrics: [UsageMetric: Int64]
    public var adapterState: [String: String]

    public init(
        fingerprint: String,
        provider: Provider,
        parserVersion: Int,
        byteOffset: Int64,
        fileSize: Int64,
        modificationTime: Date?,
        lastUsageIdentityHash: String?,
        lastCommittedLineHash: String? = nil,
        cumulativeMetrics: [UsageMetric: Int64],
        adapterState: [String: String] = [:]
    ) {
        self.fingerprint = fingerprint
        self.provider = provider
        self.parserVersion = parserVersion
        self.byteOffset = byteOffset
        self.fileSize = fileSize
        self.modificationTime = modificationTime
        self.lastUsageIdentityHash = lastUsageIdentityHash
        self.lastCommittedLineHash = lastCommittedLineHash
        self.cumulativeMetrics = cumulativeMetrics
        self.adapterState = adapterState
    }
}
