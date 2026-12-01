import Foundation

/// The only part of a working directory Tokenboard keeps: its last path component, as a display label.
///
/// The directory is normalised lexically (never visited) so `/a/b/../c` and `/a/c` are one project. The full
/// normalised path is used once, in memory, as the input of an opaque salted hash that identifies the project;
/// it is never stored.
public struct ProjectWorkingDirectory: Equatable, Sendable {
    public static let maximumLabelLength = 80
    static let maximumPathBytes = 4096

    /// The lexically normalised absolute path. Hash it; never persist it.
    public let normalizedPath: String
    public let label: String

    public init?(_ rawPath: String) {
        guard rawPath.hasPrefix("/"), rawPath.utf8.count <= Self.maximumPathBytes else { return nil }
        var parts: [Substring] = []
        for part in rawPath.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        guard let last = parts.last else { return nil }
        // Counted in Unicode scalars, as SQLite's `length` counts them. Line and paragraph separators (U+2028,
        // U+2029) are removed with the control and format characters, so a label is always one line.
        let removed = CharacterSet.controlCharacters.union(.newlines)
        let label = String(String.UnicodeScalarView(
            last.unicodeScalars
                .filter { !removed.contains($0) }
                .prefix(Self.maximumLabelLength)
        ))
        guard !label.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        normalizedPath = "/" + parts.joined(separator: "/")
        self.label = label
    }
}

/// A project as stored: an opaque id and its label.
public struct ProjectIdentity: Hashable, Codable, Sendable {
    public let id: String
    public let label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

/// How far project detail has been replayed in one source, and the parser state needed to resume there.
public struct ProjectDetailCheckpoint: Codable, Equatable, Sendable {
    public var offset: Int64 = 0
    public var lineHash: String?
    public var usageHash: String?
    public var cumulative: [UsageMetric: Int64] = [:]
    public var currentModel: String?
    /// The project in effect at `offset`; `nil` until the source names a working directory.
    public var project: ProjectIdentity?

    public init() {}
}

/// Tokens of one project, session (an opaque source fingerprint), model, and metric in one UTC quarter hour.
public struct ProjectUsageBucketRow: Equatable, Sendable {
    public let bucketStart: Int64
    public let provider: Provider
    public let projectID: String
    public let sessionID: String
    public let observedModelID: String
    public let metric: UsageMetric
    public let quantity: Int64

    public init(
        bucketStart: Int64,
        provider: Provider,
        projectID: String,
        sessionID: String,
        observedModelID: String,
        metric: UsageMetric,
        quantity: Int64
    ) {
        self.bucketStart = bucketStart
        self.provider = provider
        self.projectID = projectID
        self.sessionID = sessionID
        self.observedModelID = observedModelID
        self.metric = metric
        self.quantity = quantity
    }
}

/// Where opt-in project detail is kept. It is written only by the scanner's detail replay and never touches the
/// usage tables, so collecting, re-collecting, or deleting it cannot change a token total.
public protocol ProjectDetailStore: Sendable {
    func projectDetailCheckpoint(for fingerprint: String) async throws -> ProjectDetailCheckpoint
    /// Stores rows and labels and advances the checkpoint in one transaction, only if the stored checkpoint is
    /// still at `expectedOffset`. Returns whether it committed.
    func commitProjectDetail(
        _ rows: [ProjectUsageBucketRow],
        labels: [ProjectIdentity],
        fingerprint: String,
        expectedOffset: Int64,
        checkpoint: ProjectDetailCheckpoint
    ) async throws -> Bool
    /// Removes every project label, bucket, and checkpoint, including the detail of the web start page build.
    func deleteProjectDetail() async throws
}

/// Tokens per project and UTC quarter hour, read for a range of instants.
public struct ProjectTokenBucket: Equatable, Sendable {
    public let bucketStart: Int64
    public let projectID: String
    /// All additive tokens, whatever the token scope. Focus is attributed with these so a project's share of a
    /// block never changes with the Tokens menu.
    public let attributionTokens: Int64
    /// Tokens in the token scope the read asked for, for display.
    public let scopedTokens: Int64

    public init(bucketStart: Int64, projectID: String, attributionTokens: Int64, scopedTokens: Int64) {
        self.bucketStart = bucketStart
        self.projectID = projectID
        self.attributionTokens = attributionTokens
        self.scopedTokens = scopedTokens
    }
}

public struct ProjectUsageSnapshot: Equatable, Sendable {
    public let interval: DateInterval
    public let tokenScope: UsageTokenScope
    public let buckets: [ProjectTokenBucket]
    public let labels: [String: String]

    public init(
        interval: DateInterval,
        tokenScope: UsageTokenScope,
        buckets: [ProjectTokenBucket],
        labels: [String: String]
    ) {
        self.interval = interval
        self.tokenScope = tokenScope
        self.buckets = buckets
        self.labels = labels
    }
}
