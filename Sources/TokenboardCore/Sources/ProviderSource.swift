import Foundation

/// What ingestion needs to know about a source beyond how to parse its lines.
public extension Provider {
    /// The version of the adapter that reads this source's logs.
    var parserVersion: Int {
        switch self {
        case .claudeCode: ClaudeCodeAdapter.parserVersion
        case .codex: CodexAdapter.parserVersion
        }
    }

    /// Whether a file below the granted folder is one of this source's session logs. Other files there are left
    /// unread instead of being reported as unknown formats.
    func isSessionLog(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "jsonl" else { return false }
        return switch self {
        case .claudeCode, .codex: true
        }
    }
}
