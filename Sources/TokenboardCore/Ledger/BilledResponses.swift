import Foundation

/// The opaque identity of one billed model response: the first 16 bytes of the ledger's salted hash of the
/// provider and the identifiers the provider issued for it (Claude Code: `requestId` and `message.id`).
///
/// Claude Code copies earlier lines into resumed and forked sessions, so one response can appear in several log
/// files. The ledger remembers each identity it counted, for `BilledResponseRetention.days`, so a copy counts
/// nothing. Sixteen bytes keep accidental collisions negligible (about 1 in 10^26 at a million responses).
public struct BilledResponseID: Hashable, Sendable {
    public static let byteCount = 16
    public let bytes: Data

    public init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = Data(bytes)
    }

    /// The leading bytes of a 64-character lowercase hex digest from `LedgerStore.recordIdentityHash`.
    init?(digest: String) {
        guard let bytes = HexDigest.prefix(of: digest, byteCount: Self.byteCount) else { return nil }
        self.bytes = bytes
    }

    /// The hash input: a fixed domain, the provider and the provider-issued identifier, so it can never equal
    /// another record hash the ledger stores.
    static func hashInput(provider: Provider, responseID: String) -> String {
        "billed-response\u{0}\(provider.rawValue)\u{0}\(responseID)"
    }
}

/// The source that counted a response, as the leading 8 bytes of its opaque fingerprint.
public struct BilledResponseSource: Hashable, Sendable {
    public static let byteCount = 8
    public let bytes: Data

    public init?(bytes: Data) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = Data(bytes)
    }

    public init?(fingerprint: String) {
        guard let bytes = HexDigest.prefix(of: fingerprint, byteCount: Self.byteCount) else { return nil }
        self.bytes = bytes
    }
}

/// Where a response was counted: the source and the byte offset of the line that counted it.
public struct BilledResponseOwner: Hashable, Sendable {
    public let source: BilledResponseSource
    public let lineOffset: Int64

    public init(source: BilledResponseSource, lineOffset: Int64) {
        self.source = source
        self.lineOffset = lineOffset
    }
}

/// A response counted for the first time, stored in the same transaction as the usage it adds.
public struct BilledResponseClaim: Equatable, Sendable {
    public let id: BilledResponseID
    public let owner: BilledResponseOwner
    public let respondedAt: Date

    public init(id: BilledResponseID, owner: BilledResponseOwner, respondedAt: Date) {
        self.id = id
        self.owner = owner
        self.respondedAt = respondedAt
    }
}

public enum BilledResponseRetention {
    /// Claude Code deletes transcripts after about 30 days, so no copy of an older response can still appear.
    public static let days = 60
    public static let interval: TimeInterval = TimeInterval(days) * 86_400
}

/// Decides, line by line, what a source contributes once responses already counted elsewhere are known.
///
/// - A response nobody counted yet is claimed by the line whose usage is admitted, and counts.
/// - A response this source already counted on another line (a message split over several lines, or repeated
///   later in the file) adds no usage, but the line's own tool calls still count.
/// - A response another source counted is a copy: it adds nothing, and neither does the activity on the lines
///   after it (copied tool results) until the next response that is not a copy.
struct BilledResponseFilter {
    enum Classification: Equatable {
        case first
        case ownLine
        case ownRepeat
        case copy
    }

    let source: BilledResponseSource
    private(set) var followsCopy: Bool
    private var owners: [BilledResponseID: BilledResponseOwner]

    init(source: BilledResponseSource, followsCopy: Bool, owners: [BilledResponseID: BilledResponseOwner]) {
        self.source = source
        self.followsCopy = followsCopy
        self.owners = owners
    }

    /// Classifies a response line and, when it is the first with admitted usage, claims it for this line.
    mutating func classify(_ id: BilledResponseID, lineOffset: Int64, usageAdmitted: Bool) -> Classification {
        guard let owner = owners[id] else {
            followsCopy = false
            if usageAdmitted {
                owners[id] = BilledResponseOwner(source: source, lineOffset: lineOffset)
            }
            return .first
        }
        guard owner.source == source else {
            followsCopy = true
            return .copy
        }
        followsCopy = false
        return owner.lineOffset == lineOffset ? .ownLine : .ownRepeat
    }
}

enum HexDigest {
    /// Decodes the first `byteCount` bytes of a lowercase hex digest of at least that length.
    static func prefix(of digest: String, byteCount: Int) -> Data? {
        let utf8 = Array(digest.utf8)
        guard utf8.count >= byteCount * 2 else { return nil }
        var bytes = Data(capacity: byteCount)
        for index in 0..<byteCount {
            guard let high = nibble(utf8[index * 2]), let low = nibble(utf8[index * 2 + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        return bytes
    }

    private static func nibble(_ character: UInt8) -> UInt8? {
        switch character {
        case 48...57: character - 48
        case 97...102: character - 87
        default: nil
        }
    }
}
