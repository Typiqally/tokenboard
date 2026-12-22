import Foundation

/// One finished response in a file its tool rewrites or updates in place, such as a database.
struct StoredResponse: Equatable {
    let response: LoggedResponse
    /// The prompt and tool calls that belong to it.
    let activity: AgentActivityDelta
    /// The folder its session worked in.
    let directory: String?
}

/// Which part of a store to read.
enum StoreSelection: Equatable {
    /// The latest rows, for a file that just changed.
    case newest(Int)
    /// The rows after a position in ascending order; the first page starts after 0.
    case page(after: Int64, limit: Int)
}

struct StorePage: Equatable {
    var responses: [StoredResponse] = []
    /// Where the next page starts; `nil` when no rows were left.
    var lastPosition: Int64?
    /// Whether a response was left out that may be final without the file changing again.
    var isUnfinished = false
}

/// Reads the finished responses of a tool that keeps them as records instead of appended lines.
///
/// A record can appear, change or be copied anywhere in the file, so there is no offset to resume from. The ledger's
/// billed responses are the checkpoint: a response counts the first time its `id` is seen finished, and a reader
/// never returns one whose counts can still change, because what was counted cannot be corrected.
protocol ResponseStore: Sendable {
    /// Names the store in the user's folder. Two files of the same name in one folder tree are one source.
    func sourceID(of file: URL) -> String
    func responses(in file: URL, _ selection: StoreSelection) throws -> StorePage
    /// Whether a file is one session, read whole whatever the selection, instead of a database read in parts.
    var isReadWhole: Bool { get }
}

extension ResponseStore {
    func sourceID(of file: URL) -> String { file.lastPathComponent }
    var isReadWhole: Bool { false }
}

/// A store that lacks the tables its tool writes today: too old, too new, or another program's.
struct UnknownStoreFormat: Error {}

extension ForeignDatabaseReader {
    func require(_ columns: Set<String>, of table: String) throws {
        guard try self.columns(of: table).isSuperset(of: columns) else { throw UnknownStoreFormat() }
    }

    /// The last row selected from `table`, whether or not it holds a response; `nil` when none is left.
    func lastPosition(of table: String, _ selection: StoreSelection) throws -> Int64? {
        try rows("SELECT max(rowid) FROM \(table) WHERE \(selection.condition(on: "rowid", newestFrom: table))") {
            $0.integer(0)
        }.first ?? nil
    }
}

extension StoreSelection {
    /// Restricts `position`, an integer key of `table`, to the selected rows. All values are integers of ours.
    func condition(on position: String, newestFrom table: String) -> String {
        switch self {
        case let .newest(count):
            "\(position) IN (SELECT rowid FROM \(table) ORDER BY rowid DESC LIMIT \(count))"
        case let .page(after, limit):
            "\(position) IN (SELECT rowid FROM \(table) WHERE rowid > \(after) ORDER BY rowid LIMIT \(limit))"
        }
    }
}

extension StoredResponse {
    /// No response comes near these. Without a bound, one damaged row could overflow a total and block the rest.
    private static let maximumTokens: Int64 = 1 << 40
    private static let maximumActivity: Int64 = 999_999_999

    /// The usage record, or `nil` when its counts cannot be right.
    var record: ParsedUsageRecord? {
        let counts = AgentActivityDelta(
            tasks: min(max(activity.tasks, 0), Self.maximumActivity),
            toolCalls: min(max(activity.toolCalls, 0), Self.maximumActivity)
        )
        guard let record = response.record(activity: counts), record.usage.tokenTotal <= Self.maximumTokens else { return nil }
        return record
    }
}

extension Provider {
    /// Whether this tool keeps its sessions in a database, directly in the folder the user granted.
    var keepsDatabase: Bool { responseStore.map { !$0.isReadWhole } ?? false }

    /// How to read this tool's records, or `nil` for a tool that appends lines to a log.
    var responseStore: (any ResponseStore)? {
        switch self {
        case .goose: GooseStore()
        case .zcode: ZCodeStore()
        case .openCode, .kilo: OpenCodeStore(provider: self)
        case .cline: ClineStore()
        case .claudeCode, .codex, .geminiCLI, .pi, .qwenCode, .kimiCLI, .kimiCode, .copilotCLI, .openClaw, .grokBuild: nil
        }
    }
}
