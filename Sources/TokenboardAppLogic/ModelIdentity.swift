import Foundation
import TokenboardCore

/// Who makes a model, which decides its logo. Derived from the model identifier rather than from the provider that
/// logged it: a coding agent can run another vendor's model.
package enum ModelMaker: Hashable, Sendable {
    case claude
    case openAI
    case other
}

/// A readable name for a logged model identifier: `claude-haiku-4-5-20251001` reads `Haiku 4.5`, `gpt-6.3-astra`
/// reads `GPT-6.3 Astra`. Works from the vendors' naming patterns, so a new release needs no update here; an
/// identifier that fits none is shown as it is rather than guessed.
package struct ModelIdentity: Hashable, Sendable {
    package static let unidentifiedName = "Unidentified model"

    /// Beside its logo, a Claude model goes by its family: `Opus 5.5`.
    package let name: String
    /// The full name where no logo shows it: `Claude Opus 5.5`.
    package let spokenName: String
    package let maker: ModelMaker

    package init(observedModelID id: String) {
        if ModelIdentifierPolicy.isOpaqueUnknown(id) {
            self.init(name: Self.unidentifiedName, maker: .other)
            return
        }
        let parts = Self.withoutReleaseSuffix(id.split(separator: "-", omittingEmptySubsequences: false).map(String.init))
        switch parts.first {
        case "claude":
            let family = Self.claudeName(Array(parts.dropFirst()))
            self.init(name: family ?? id, spokenName: family.map { "Claude \($0)" }, maker: .claude)
        case "gpt" where parts.count > 1:
            let line = parts[1] == "oss" ? "OSS" : parts[1]
            self.init(name: Self.joined("GPT-\(line)", parts.dropFirst(2)), maker: .openAI)
        case "codex" where parts.count > 1:
            self.init(name: Self.joined("Codex", parts.dropFirst()), maker: .openAI)
        case let first? where first.wholeMatch(of: /o\d+/) != nil:
            self.init(name: id, maker: .openAI)
        default:
            self.init(name: id, maker: .other)
        }
    }

    private init(name: String, spokenName: String? = nil, maker: ModelMaker) {
        self.name = name
        self.spokenName = spokenName ?? name
        self.maker = maker
    }

    /// Drops what tells releases of one model apart: `20251001`, `2025-08-07` or `latest`.
    private static func withoutReleaseSuffix(_ parts: [String]) -> [String] {
        if parts.last == "latest" { return parts.dropLast() }
        if let last = parts.last, last.wholeMatch(of: /\d{8}/) != nil { return parts.dropLast() }
        if parts.count > 3, parts.suffix(3).joined(separator: "-").wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil {
            return parts.dropLast(3)
        }
        return parts
    }

    /// Both orders the vendor has used: `opus-5-5` and `3-5-sonnet`.
    private static func claudeName(_ parts: [String]) -> String? {
        let version = parts.filter { $0.wholeMatch(of: /\d+(\.\d+)?/) != nil }
        let words = parts.filter { !version.contains($0) }
        guard let family = words.first, !version.isEmpty else { return nil }
        return joined("\(capitalized(family)) \(version.joined(separator: "."))", words.dropFirst())
    }

    private static func joined(_ head: String, _ words: some Sequence<String>) -> String {
        ([head] + words.map(capitalized)).joined(separator: " ")
    }

    /// `astra` → `Astra`, and a parameter count such as `20b` → `20B`.
    private static func capitalized(_ word: String) -> String {
        word.first?.isNumber == true ? word.uppercased() : word.prefix(1).uppercased() + word.dropFirst()
    }
}
