import Foundation

/// What ingestion needs to know about a source beyond how to parse its lines.
public extension Provider {
    /// The version of the adapter that reads this source's logs.
    var parserVersion: Int {
        switch self {
        case .claudeCode: ClaudeCodeAdapter.parserVersion
        case .codex: CodexAdapter.parserVersion
        case .geminiCLI: GeminiAdapter.parserVersion
        case .pi: PiAdapter.parserVersion
        }
    }

    /// Where the tool keeps its session logs, relative to the home folder.
    var defaultLogDirectory: String {
        switch self {
        case .claudeCode: ".claude/projects"
        case .codex: ".codex/sessions"
        case .geminiCLI: ".gemini/tmp"
        case .pi: ".pi/agent/sessions"
        }
    }

    /// Whether a file below the granted folder is one of this source's session logs. Other files there are left
    /// unread instead of being reported as unknown formats.
    func isSessionLog(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "jsonl" else { return false }
        return switch self {
        case .claudeCode, .codex, .pi: true
        // The same folder holds shell history and saved tool output.
        case .geminiCLI: url.pathComponents.contains("chats")
        }
    }
}

extension Provider {
    /// The adapter for one of this source's logs, resuming from a checkpoint's state.
    ///
    /// `startedByAgent` comes from the source's identifying line, so a checkpoint written before the adapter tracked
    /// it still resumes knowing the session is automated.
    func makeAdapter(
        stableSourceID: String,
        state: [String: String],
        cumulativeMetrics: [UsageMetric: Int64] = [:],
        startedByAgent: Bool = false
    ) -> any StatefulLogAdapter {
        var state = state
        if startedByAgent { state[AdapterStateKey.automatedSession.rawValue] = AdapterStateKey.flagValue }
        return switch self {
        case .claudeCode:
            ClaudeCodeAdapter(checkpointState: state)
        case .codex:
            CodexAdapter(stableSourceID: stableSourceID, checkpointState: state, lastCumulativeMetrics: cumulativeMetrics)
        case .geminiCLI:
            GeminiAdapter(stableSourceID: stableSourceID, checkpointState: state)
        case .pi:
            PiAdapter(stableSourceID: stableSourceID, checkpointState: state)
        }
    }
}
