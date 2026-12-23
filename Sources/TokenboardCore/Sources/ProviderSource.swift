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
        case .qwenCode: QwenAdapter.parserVersion
        case .kimiCLI: KimiCLIAdapter.parserVersion
        case .kimiCode: KimiCodeAdapter.parserVersion
        case .copilotCLI: CopilotAdapter.parserVersion
        case .openClaw: PiAdapter.parserVersion
        case .grokBuild: GrokAdapter.parserVersion
        case .goose: GooseStore.parserVersion
        case .zcode: ZCodeStore.parserVersion
        case .openCode, .kilo: OpenCodeStore.parserVersion
        case .cline: ClineStore.parserVersion
        }
    }

    /// Where the tool keeps its session logs, relative to the home folder.
    var defaultLogDirectory: String {
        switch self {
        case .claudeCode: ".claude/projects"
        case .codex: ".codex/sessions"
        case .geminiCLI: ".gemini/tmp"
        case .pi: ".pi/agent/sessions"
        case .qwenCode: ".qwen/projects"
        case .kimiCLI: ".kimi/sessions"
        case .kimiCode: ".kimi-code/sessions"
        case .copilotCLI: ".copilot/session-state"
        case .openClaw: ".openclaw/agents"
        case .grokBuild: ".grok/sessions"
        case .goose: ".local/share/goose/sessions"
        case .zcode: ".zcode/cli/db"
        case .openCode: ".local/share/opencode"
        case .kilo: ".local/share/kilo"
        case .cline: ".cline/data/sessions"
        }
    }

    /// Whether a file is one of this source's session logs in the granted folder `root`. A database counts only
    /// directly in it: folders below can be working copies, whose files anyone may have written.
    func isSessionLog(_ url: URL, in root: URL) -> Bool {
        isSessionLog(url) && (!keepsDatabase || url.deletingLastPathComponent().standardizedFileURL.pathComponents
            == root.standardizedFileURL.pathComponents)
    }

    /// Whether a file has the name of one of this source's session logs. Others are left unread instead of being
    /// reported as unknown formats.
    func isSessionLog(_ url: URL) -> Bool {
        guard SessionFiles.isCandidate(url) else { return false }
        let name = url.lastPathComponent
        guard keepsDatabase == SessionFiles.isDatabase(url), (responseStore != nil) == SessionFiles.isStore(url) else { return false }
        let folders = url.pathComponents.dropLast()
        return switch self {
        case .claudeCode, .codex, .pi: true
        // The same folder holds shell history and saved tool output.
        case .geminiCLI: folders.contains("chats")
        // `<id>.ledger.jsonl` next to a chat repeats its usage.
        case .qwenCode:
            folders.suffix(2).contains("chats") && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil
                || folders.contains("subagents") && name.hasPrefix("agent-")
        case .kimiCLI, .kimiCode: name == "wire.jsonl"
        case .copilotCLI: name == "events.jsonl"
        // Trajectories, checkpoints and corrupt backups repeat a transcript.
        case .openClaw:
            ![".trajectory.jsonl", ".checkpoint.", ".jsonl.corrupt-"].contains(where: name.contains)
        case .grokBuild: name == "updates.jsonl"
        case .goose: name == "sessions.db"
        case .zcode: name == "db.sqlite"
        // A release channel other than the main one has a database of its own.
        case .openCode: name == "opencode.db" || name.hasPrefix("opencode-")
        case .kilo: name == "kilo.db" || name.hasPrefix("kilo-")
        case .cline: name.hasSuffix(ClineStore.sessionSuffix) || name == ClineStore.taskFileName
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
            PiAdapter(provider: .pi, stableSourceID: stableSourceID, checkpointState: state)
        case .qwenCode:
            QwenAdapter(stableSourceID: stableSourceID, checkpointState: state)
        case .kimiCLI:
            KimiCLIAdapter(stableSourceID: stableSourceID, checkpointState: state)
        case .kimiCode:
            KimiCodeAdapter(stableSourceID: stableSourceID, checkpointState: state)
        case .copilotCLI:
            CopilotAdapter(stableSourceID: stableSourceID, checkpointState: state)
        case .openClaw:
            PiAdapter(provider: .openClaw, stableSourceID: stableSourceID, checkpointState: state)
        case .grokBuild:
            GrokAdapter(stableSourceID: stableSourceID, checkpointState: state)
        case .goose, .zcode, .openCode, .kilo, .cline:
            preconditionFailure("\(rawValue) is read through its response store")
        }
    }
}
