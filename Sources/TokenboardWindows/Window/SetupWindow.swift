import CWindowsUI
import Foundation
import TokenboardAppLogic
import TokenboardCore

/// An ordinary window for what comes before the day: the first start, and a damaged ledger.
@MainActor
final class SetupWindow {
    static let width = 400.0
    /// More tools than this scroll.
    private static let visibleTools = 5
    /// Cuts the last one in sight in half, which shows that there are more, and fits a small laptop's screen.
    private static let listHeight = 260.0

    private let model: AppModel
    private let firstRun: FirstRun
    private let theme: Theme
    private let recover: @MainActor (DatabaseRecoveryPresentation.Action) -> Void
    private(set) var surface: Surface?
    private var shown: Shown?

    private enum Screen: Equatable {
        case firstRun
        case recovery(DatabaseRecoveryPresentation)
    }

    private struct Shown: Equatable {
        let screen: Screen
        let tools: [FirstRunTool]
        let problem: String?
        let canChange: Bool
        let canStart: Bool
        let offersOnlineChecks: Bool
        let checksOnline: Bool
        let palette: Palette
    }

    init(
        model: AppModel, firstRun: FirstRun, theme: Theme,
        recover: @escaping @MainActor (DatabaseRecoveryPresentation.Action) -> Void
    ) {
        self.model = model
        self.firstRun = firstRun
        self.theme = theme
        self.recover = recover
        firstRun.onChange = { [weak self] in self?.update() }
        model.observeSettings { [weak self] in self?.update() }
    }

    /// There is no day to show yet.
    var isNeeded: Bool { screen != nil }

    private var screen: Screen? {
        if let recovery = DatabaseRecoveryPresentation.make(model: model) { return .recovery(recovery) }
        return model.onboardingRequired ? .firstRun : nil
    }

    // MARK: Showing

    func show() {
        guard let screen else { return }
        if surface == nil {
            guard let surface = Surface(.framed, title: Self.title(screen), width: Self.width, theme: theme) else { return }
            surface.onClose = { [weak self] in self?.close() }
            surface.onKey = { [weak self] key, modifiers in
                guard key == Keys.escape || key == Keys.w && modifiers == Int32(tbw_modifier_control.rawValue) else {
                    return false
                }
                self?.close()
                return true
            }
            // Someone who went away to use a tool finds it listed.
            surface.onActivation = { [weak self] isActive in if isActive { self?.look() } }
            self.surface = surface
        }
        look()
        update()
        surface?.show()
    }

    func close() {
        surface?.retire()
        surface = nil
        shown = nil
    }

    func useTheme() {
        surface?.useTheme()
        update()
        surface?.layout()
    }

    private func look() {
        if screen == .firstRun { firstRun.look() }
    }

    func update() {
        guard let surface, let screen else { return }
        let next = Shown(
            screen: screen, tools: firstRun.tools, problem: firstRun.problem, canChange: firstRun.canChange,
            canStart: firstRun.canStart, offersOnlineChecks: firstRun.offersOnlineChecks, checksOnline: firstRun.checksOnline,
            palette: theme.palette
        )
        guard next != shown else { return }
        shown = next
        surface.setTitle(Self.title(screen))
        let content = switch screen {
        case .firstRun: firstRunView()
        case let .recovery(recovery): recoveryView(recovery)
        }
        surface.show(Scroller("setup", thumb: theme.palette.faintText, content))
    }

    private static func title(_ screen: Screen) -> String {
        screen == .firstRun ? FirstRunCopy.title : DatabaseRecoveryPresentation.windowTitle
    }

    // MARK: The first start

    private func firstRunView() -> View {
        let parts = Parts(theme)
        var choices: [View] = []
        if !firstRun.tools.isEmpty {
            let list = Column(firstRun.tools.map { tool(parts, $0) })
            choices.append(
                firstRun.tools.count > Self.visibleTools
                    ? Scroller("tools", tallest: Self.listHeight, thumb: parts.palette.faintText, list) : list
            )
        }
        choices.append(addFolder(parts))
        if firstRun.offersOnlineChecks {
            choices.append(parts.line(inset: Edges(horizontal: 12, vertical: 8)))
            choices.append(toggle(
                parts, "online", Symbol(.refresh, 16, parts.palette.quietText), FirstRunCopy.online,
                parts.paragraph(FirstRunCopy.onlineDetail, .caption, parts.palette.quietText), isOn: firstRun.checksOnline,
                isEnabled: true
            ) { [firstRun] isOn in Task { await firstRun.setChecksOnline(isOn) } })
        }
        var views: [View] = [
            parts.heading(firstRun.headline, .headline), parts.message(firstRun.explanation),
            // Its rows have room of their own around what they say.
            Column(padding: Edges(top: 8, left: -12, bottom: 4, right: -12), choices),
        ]
        if let problem = firstRun.problem {
            views.append(Row(spacing: 8, [
                Symbol(.warning, 16, parts.palette.warning).placed(.start), parts.paragraph(problem).growing(),
            ]))
        }
        views.append(parts.button(
            "start", FirstRunCopy.start, isAccent: true, isDefault: true, isEnabled: firstRun.canStart
        ) { [firstRun] in Task { await firstRun.start() } })
        views.append(Column(padding: Edges(top: 4), [
            parts.paragraph(FirstRunCopy.coverage, .caption, parts.palette.quietText),
        ]))
        return Column(spacing: 8, padding: Self.padding, views)
    }

    private static let padding = Edges(top: 12, left: 24, bottom: 20, right: 24)

    private func tool(_ parts: Parts, _ tool: FirstRunTool) -> View {
        toggle(
            parts, "tool.\(tool.provider.rawValue)", tool.maker.map { parts.logo($0) } ?? parts.dot(8, parts.palette.dim),
            tool.title, parts.quiet(tool.folder, .caption), isOn: tool.isOn, isEnabled: firstRun.canChange
        ) { [firstRun] in firstRun.set(tool.provider, isOn: $0) }.helped(tool.folder)
    }

    /// A mark, a name over a detail, and a switch; the whole row turns it.
    private func toggle(
        _ parts: Parts, _ key: String, _ mark: View, _ title: String, _ detail: Label, isOn: Bool, isEnabled: Bool,
        set: @escaping @MainActor (Bool) -> Void
    ) -> Button {
        Button(
            key, name: "\(title), \(detail.text)", parts.rowLook(), padding: Edges(horizontal: 12, vertical: 6), height: 44,
            isEnabled: isEnabled, isOn: isOn,
            Row(spacing: 12, [Self.centred(mark), Column([parts.label(title), detail]).growing(), Self.knob(parts.palette, isOn)])
        ) { set(!isOn) }
    }

    /// Marks of every width share one column.
    private static func centred(_ mark: View) -> View {
        Row(padding: Edges(horizontal: (18 - mark.measure(width: nil).width) / 2), [mark])
    }

    private static func knob(_ palette: Palette, _ isOn: Bool) -> View {
        Drawing(width: 40, height: 20) { canvas in
            let whole = Rect(x: 0, y: 0, width: 40, height: 20)
            if isOn { canvas.fill(whole, radius: 10, palette.accent) } else { canvas.border(whole, radius: 10, palette.faintText) }
            canvas.bar(x: isOn ? 24 : 4, y: 4, width: 12, height: 12, radius: 6, isOn ? palette.onAccent : palette.quietText)
        }
    }

    private func addFolder(_ parts: Parts) -> View {
        let ink = firstRun.canChange ? parts.palette.text : parts.palette.faintText
        return Button(
            "add", name: firstRun.addFolderTitle, parts.rowLook(), padding: Edges(horizontal: 12), height: 44,
            isEnabled: firstRun.canChange, opensMenu: true,
            Row(spacing: 12, [
                Self.centred(Symbol(.folder, 16, parts.palette.quietText)), Label(firstRun.addFolderTitle, .body, ink).growing(),
                Symbol(.forward, 12, parts.palette.quietText),
            ])
        ) { [weak self] in self?.chooseTool() }
    }

    private func chooseTool() {
        guard let surface, let row = surface.frame(of: "add") else { return }
        let entries = firstRun.choices.map { MenuEntry.item("\($0.displayName)…", $0) }
        guard let provider = Menus.choose(entries, in: surface.window, beside: row) else { return }
        Task { await firstRun.chooseFolder(for: provider) }
    }

    // MARK: A damaged ledger

    /// What happened, and the one step that leads on.
    private func recoveryView(_ screen: DatabaseRecoveryPresentation) -> View {
        let parts = Parts(theme)
        var views: [View] = [parts.heading(screen.headline, .headline), parts.message(screen.explanation)]
        func add(_ view: View, above: Double = 8) { views.append(Column(padding: Edges(top: above, bottom: 4), [view])) }
        if let backup = screen.backup { add(parts.fact("Latest backup", backup)) }
        if let note = screen.note { add(parts.paragraph(note)) }
        if screen.isWorking { add(parts.spinner(20).placed(.start)) }
        if let next = screen.next {
            views.append(parts.button("next", next.title, isAccent: true, isDefault: true) { [recover] in recover(next) })
        }
        var others = [parts.button("files", DatabaseRecoveryPresentation.showFiles, isEnabled: screen.canShowFiles) { [model] in
            model.revealLocalData()
        }]
        if screen.offersQuit {
            others.append(parts.button(
                "quit", DatabaseRecoveryPresentation.Action.quit.title, isEnabled: screen.canQuit
            ) { [recover] in recover(.quit) })
        }
        views.append(Row(spacing: 8, isEqual: true, others))
        return Column(spacing: 8, padding: Self.padding, views)
    }
}
