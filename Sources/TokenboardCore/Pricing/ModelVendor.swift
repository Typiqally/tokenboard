import Foundation

/// Which catalog section prices a model, and under which identifier to look it up.
///
/// The pricing catalog keys each vendor's models by the vendor's own tool: `claude_code` holds Anthropic's prices,
/// `codex` OpenAI's, `gemini_cli` Google's, and so on. A tool that runs other vendors' models is priced at the list
/// price of whoever makes the model, so a response costs the same whichever tool asked for it.
struct ModelPriceKey: Hashable, Sendable {
    let provider: Provider
    let modelID: String

    init(tool: Provider, observedModelID: String) {
        guard let maker = Self.maker(of: observedModelID), maker != tool else {
            provider = tool
            modelID = observedModelID
            return
        }
        provider = maker
        // Resellers write Claude versions with a dot (`claude-sonnet-4.5`); Anthropic's own identifiers never do.
        modelID = maker == .claudeCode
            ? observedModelID.replacingOccurrences(of: ".", with: "-")
            : observedModelID
    }

    /// The tool whose vendor makes the model, from the model family every vendor puts first. An unknown family
    /// stays with the tool that reported it, so it reads as unpriced rather than being guessed at.
    private static func maker(of modelID: String) -> Provider? {
        let id = modelID.lowercased()
        return families.first { id.hasPrefix($0.prefix) }?.maker
    }

    private static let families: [(prefix: String, maker: Provider)] = [
        ("claude-", .claudeCode),
        ("gpt-", .codex),
        ("o1", .codex),
        ("o3", .codex),
        ("o4", .codex),
        ("gemini-", .geminiCLI),
        ("qwen", .qwenCode),
        ("kimi-", .kimiCode),
        ("grok-", .grokBuild),
    ]
}

extension Provider {
    /// The vendor's name and the exact hosts whose pages may price its models, for tools whose vendor makes models.
    /// `nil` for tools that only run other vendors' models: the catalog holds no prices under their name.
    var pricingSource: (vendor: String, hosts: [String])? {
        switch self {
        case .claudeCode:
            ("Anthropic/Claude Code", [
                "anthropic.com", "www.anthropic.com", "platform.claude.com", "docs.anthropic.com",
                "www-cdn.anthropic.com",
            ])
        case .codex:
            ("OpenAI/Codex", [
                "openai.com", "www.openai.com", "platform.openai.com", "help.openai.com", "developers.openai.com",
            ])
        case .geminiCLI:
            ("Google/Gemini", ["ai.google.dev", "aistudio.google.com", "cloud.google.com"])
        case .qwenCode:
            ("Alibaba/Qwen", ["www.alibabacloud.com"])
        case .kimiCode:
            ("Moonshot/Kimi", ["platform.moonshot.ai", "platform.kimi.ai"])
        case .grokBuild:
            ("xAI/Grok", ["docs.x.ai", "docs.grok.com"])
        case .pi, .kimiCLI, .copilotCLI, .openClaw, .goose, .zcode, .openCode, .kilo, .cline:
            nil
        }
    }
}
