import Foundation
import Observation
import TokenboardCore

/// One tool on the first-run screen, with the folder its logs are read from once the user starts.
package struct FirstRunTool: Equatable, Sendable, Identifiable {
    package let provider: Provider
    package fileprivate(set) var root: URL
    /// `root` as people write it, from `~` on.
    package fileprivate(set) var folder: String
    package fileprivate(set) var isOn = true
    /// The user picked this folder, so it stays listed whatever is in the usual place.
    fileprivate var isChosen = false

    package var id: Provider { provider }
    package var title: String { provider.displayName }
    /// Whose mark stands beside it; `nil` gets a neutral dot.
    package var maker: ModelMaker? {
        switch provider {
        case .claudeCode: .claude
        case .codex: .openAI
        default: nil
        }
    }
}

/// The first-run screen: the tools found on this computer, switched on, and one button that allows reading them.
/// Until that button is pressed only the existence of each tool's usual folder is checked; no folder is opened.
@MainActor
@Observable
package final class FirstRun {
    package private(set) var tools: [FirstRunTool] = []
    package private(set) var isStarting = false
    /// Why the last start or pick did not go through.
    package private(set) var problem: String?

    /// For what is drawn without SwiftUI.
    @ObservationIgnored package var onChange: (@MainActor () -> Void)?

    private let model: AppModel
    private let home: URL
    private let isFolder: @MainActor (URL) -> Bool
    private var isPicking = false

    package init(
        model: AppModel,
        home: URL,
        isFolder: @escaping @MainActor (URL) -> Bool = FirstRun.isFolder
    ) {
        self.model = model
        self.home = home.standardizedFileURL
        self.isFolder = isFolder
    }

    package static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    // MARK: Tools

    /// Looks again, for a tool used since. What the user switched or picked stays as it is.
    package func look() {
        guard !isStarting else { return }
        tools = Provider.allCases.compactMap { provider in
            let known = tools.first { $0.provider == provider }
            if let known, known.isChosen { return known }
            if let grant = model.activeGrants[provider] {
                return tool(provider, at: grant.root, isOn: known?.isOn ?? true)
            }
            let usual = home.appending(path: provider.defaultLogDirectory, directoryHint: .isDirectory)
            return isFolder(usual) ? tool(provider, at: usual, isOn: known?.isOn ?? true) : nil
        }
        onChange?()
    }

    package func set(_ provider: Provider, isOn: Bool) {
        guard !isStarting, let index = tools.firstIndex(where: { $0.provider == provider }) else { return }
        tools[index].isOn = isOn
        problem = nil
        onChange?()
    }

    /// Every tool, for one whose logs are not in the usual place.
    package var choices: [Provider] { Provider.allCases }

    /// Asks for a folder and lists it. Nothing is read yet.
    package func chooseFolder(for provider: Provider) async {
        guard canChange else { return }
        isPicking = true
        defer { isPicking = false; onChange?() }
        do {
            guard let url = try await model.sourcePicker.select(provider: provider) else { return }
            var chosen = tool(provider, at: url, isOn: true)
            chosen.isChosen = true
            let others = tools.filter { $0.provider != provider }
            tools = Provider.allCases.compactMap { next in
                next == provider ? chosen : others.first { $0.provider == next }
            }
            problem = nil
        } catch {
            problem = "That folder could not be opened."
        }
    }

    private func tool(_ provider: Provider, at url: URL, isOn: Bool) -> FirstRunTool {
        let root = url.standardizedFileURL
        return FirstRunTool(provider: provider, root: root, folder: Self.display(root, home: home), isOn: isOn)
    }

    private static func display(_ url: URL, home: URL) -> String {
        guard url.pathComponents.starts(with: home.pathComponents) else { return url.path }
        return (["~"] + url.pathComponents.dropFirst(home.pathComponents.count)).joined(separator: "/")
    }

    // MARK: Going online

    package var offersOnlineChecks: Bool { model.online.isAvailable }
    package var checksOnline: Bool { !model.online.settings.isOffline }

    package func setChecksOnline(_ isOn: Bool) async {
        guard isOn != checksOnline else { return }
        await model.online.update(isOn ? .default : .offline)
        onChange?()
    }

    // MARK: Starting

    /// Whether the switches and the folder picker answer.
    package var canChange: Bool { !isStarting && !isPicking && model.state.lifecycle == .ready }
    package var canStart: Bool {
        canChange && !model.state.isImporting && !model.isSourceMutationInProgress && tools.contains(where: \.isOn)
    }

    /// Reads the tools that are on, from now on. A folder that cannot be read is switched off and named, and nothing
    /// starts until the user has seen that.
    package func start() async {
        guard canStart else { return }
        isStarting = true
        problem = nil
        onChange?()
        defer { isStarting = false; onChange?() }

        // First, because a folder allowed next may be read at once. Tools that are not listed count as off too.
        let on = Set(tools.filter(\.isOn).map(\.provider))
        for provider in Provider.allCases where !on.contains(provider) && model.hasGrant(for: provider) {
            await model.revokeSource(provider)
        }
        let kept = Provider.allCases.filter { !on.contains($0) && model.hasGrant(for: $0) }
        guard kept.isEmpty else {
            problem = FirstRunCopy.stillAllowed(kept)
            return
        }

        var unreadable: [FirstRunTool] = []
        for tool in tools where tool.isOn {
            if await !model.useSource(tool.provider, at: tool.root) { unreadable.append(tool) }
        }
        guard unreadable.isEmpty else {
            for tool in unreadable {
                if let index = tools.firstIndex(where: { $0.provider == tool.provider }) { tools[index].isOn = false }
            }
            problem = FirstRunCopy.unreadable(unreadable)
            return
        }
        await model.startHistoricalImport()
    }

    // MARK: Words

    package var headline: String {
        switch tools.count {
        case 0: "No logs found yet"
        case 1: "Found one tool"
        default: "Found \(tools.count) tools"
        }
    }

    package var explanation: String {
        switch tools.count {
        case 0:
            """
            Use Claude Code, Codex or another supported tool once and it shows up here, or choose the folder where it \
            keeps its logs.
            """
        case 1: "Tokenboard reads its logs for token counts, model names and times. It never keeps what you wrote."
        default: "Tokenboard reads their logs for token counts, model names and times. It never keeps what you wrote."
        }
    }

    package var addFolderTitle: String { tools.isEmpty ? "Choose a folder…" : "Add another folder…" }
}

package enum FirstRunCopy {
    package static let title = "Welcome"
    package static let online = "Look for new prices and versions"
    /// `OnlineCheckDisclosure.message` in short; both say what is requested and what GitHub sees.
    package static let onlineDetail =
        "Once a day from GitHub, which sees your IP address. Nothing about you or your usage is sent."
    package static let start = "Show My Day"
    package static let coverage =
        "Conversations deleted before today cannot be recovered. Change all of this later in the menu."

    static func stillAllowed(_ providers: [Provider]) -> String {
        let names = providers.map(\.displayName).formatted(.list(type: .and).locale(Locale(identifier: "en")))
        return "\(names) could not be switched off, so nothing was started. Try again."
    }

    static func unreadable(_ tools: [FirstRunTool]) -> String {
        guard tools.count > 1 else {
            return """
            \(tools.first?.folder ?? "A folder") could not be read, so \(tools.first?.title ?? "it") is off. \
            Choose another folder, or go on without it.
            """
        }
        return """
        \(tools.map(\.title).formatted(.list(type: .and).locale(Locale(identifier: "en")))) could not be read, so they \
        are off. Choose other folders, or go on without them.
        """
    }
}
