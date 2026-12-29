import TokenboardCore

extension Provider {
    package var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .geminiCLI: "Gemini CLI"
        case .pi: "Pi"
        case .qwenCode: "Qwen Code"
        case .kimiCLI: "Kimi CLI"
        case .kimiCode: "Kimi Code"
        case .copilotCLI: "Copilot CLI"
        case .openClaw: "OpenClaw"
        case .grokBuild: "Grok Build"
        case .goose: "Goose"
        case .zcode: "ZCode"
        case .openCode: "OpenCode"
        case .kilo: "Kilo"
        case .cline: "Cline"
        }
    }
}
