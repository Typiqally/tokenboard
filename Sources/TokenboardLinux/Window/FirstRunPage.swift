import CGtk
import TokenboardAppLogic
import TokenboardCore

/// The first start: the tools found, switched on, and one button that starts reading them.
@MainActor
final class FirstRunPage {
    /// What a row is made of. Whether it is on is not part of it, so a switch in use is never built again.
    private struct Tool: Equatable {
        let provider: Provider
        let title: String
        let folder: String
        let maker: ModelMaker?
    }

    private struct Intro: Equatable {
        let headline: String
        let explanation: String
    }

    /// More tools than this scroll.
    private static let visibleTools = 5
    /// Cuts the last one in sight in half, which shows that there are more, and fits a small laptop's screen.
    private static let listHeight = 232

    let widget = Widget.column()
    let start: Widget
    private let firstRun: FirstRun
    private let intro: Section<Intro>
    private let list: Section<[Tool]>
    private let scroller = gtk_scrolled_window_new()!
    private let switches: Switches
    private let addFolder = gtk_menu_button_new()!.styled("choose")
    private let addFolderTitle = Widget.label("").filling()
    private let online: ToggleRow
    private let onlineGroup: Widget
    private let problem: Section<String>
    private var menu: SettingsPopover?

    private final class Switches {
        var rows: [Provider: ToggleRow] = [:]
    }

    init(theme: Theme, firstRun: FirstRun) {
        self.firstRun = firstRun
        let charts = Charts(theme: theme), switches = Switches()
        self.switches = switches
        intro = Section(.column(spacing: 4, style: "intro")) { [
            .paragraph($0.headline, style: "headline"), .paragraph($0.explanation, style: "quiet"),
        ] }
        list = Section { tools in
            switches.rows = [:]
            return tools.map { tool in
                let row = ToggleRow(
                    mark: tool.maker.map { charts.logo($0) } ?? charts.dot { $0.dim },
                    title: tool.title, detail: .flexibleLabel(tool.folder, style: "quiet caption").tip(tool.folder),
                    spoken: "\(tool.title), \(tool.folder)"
                ) { firstRun.set(tool.provider, isOn: $0) }
                switches.rows[tool.provider] = row
                return row.widget
            }
        }
        online = ToggleRow(
            mark: .icon("view-refresh-symbolic", style: "quiet"), title: FirstRunCopy.online,
            detail: .paragraph(FirstRunCopy.onlineDetail, style: "quiet caption"),
            spoken: "\(FirstRunCopy.online). \(FirstRunCopy.onlineDetail)"
        ) { isOn in Task { await firstRun.setChecksOnline(isOn) } }
        onlineGroup = .column([.row(style: "hairline"), online.widget])
        problem = Section(.row(spacing: 8, style: "problem")) { [
            .icon("dialog-warning-symbolic", style: "warning").aligned(nil, GTK_ALIGN_START), .paragraph($0),
        ] }
        start = .button(.label(FirstRunCopy.start).aligned(GTK_ALIGN_CENTER), style: "go") {
            Task { await firstRun.start() }
        }
        build()
    }

    private func build() {
        gtk_scrolled_window_set_policy(tb_scrolled(scroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_propagate_natural_height(tb_scrolled(scroller), 1)
        gtk_scrolled_window_set_child(tb_scrolled(scroller), list.widget)
        gtk_menu_button_set_child(tb_menu_button(addFolder), Widget.row(spacing: 11, [
            Widget.icon("folder-symbolic", style: "quiet"), addFolderTitle, .icon("go-next-symbolic", size: 12, style: "quiet"),
        ]))
        let menu = SettingsPopover(firstRun.choices.map { .item("\($0.displayName)…", .changeSource($0)) }) { [firstRun] in
            guard case let .changeSource(provider) = $0 else { return }
            Task { await firstRun.chooseFolder(for: provider) }
        }
        menu.attach(to: addFolder)
        self.menu = menu
        widget.append(intro.widget)
        widget.append(Widget.column([scroller, addFolder, onlineGroup, problem.widget], style: "tools"))
        widget.append(start)
        widget.append(.paragraph(FirstRunCopy.coverage, style: "quiet caption foot"))
    }

    func show() {
        intro.show(Intro(headline: firstRun.headline, explanation: firstRun.explanation))
        // The window opens on this button, so a screen reader would skip what pressing it allows.
        start.described("\(firstRun.headline). \(firstRun.explanation)")
        let tools = firstRun.tools
        gtk_scrolled_window_set_max_content_height(
            tb_scrolled(scroller), tools.count > Self.visibleTools ? gint(Self.listHeight) : -1
        )
        list.show(tools.map { Tool(provider: $0.provider, title: $0.title, folder: $0.folder, maker: $0.maker) })
        scroller.isShown = !tools.isEmpty
        for tool in tools {
            switches.rows[tool.provider]?.isOn = tool.isOn
            switches.rows[tool.provider]?.widget.isEnabled = firstRun.canChange
        }
        gtk_label_set_text(tb_label(addFolderTitle), firstRun.addFolderTitle)
        addFolder.named(firstRun.addFolderTitle).isEnabled = firstRun.canChange
        onlineGroup.isShown = firstRun.offersOnlineChecks
        online.isOn = firstRun.checksOnline
        problem.show(firstRun.problem)
        start.isEnabled = firstRun.canStart
    }
}

/// A mark, a name over a detail, and a switch; a click anywhere on it turns the switch.
@MainActor
private final class ToggleRow {
    let widget: Widget
    private let toggle = gtk_switch_new()!.aligned(nil, GTK_ALIGN_CENTER)

    init(mark: Widget, title: String, detail: Widget, spoken: String, set: @escaping @MainActor (Bool) -> Void) {
        let text = Widget.row(spacing: 11, [
            Self.centred(mark),
            .column([.label(title), detail]).filling().aligned(nil, GTK_ALIGN_CENTER),
        ]).filling()
        widget = .row(spacing: 11, [text, toggle], style: "tool")
        toggle.named(spoken)
        toggle.onNotify("active") { [toggle] in set(gtk_switch_get_active(tb_switch(toggle)) != 0) }
        text.onClick { [toggle] in gtk_widget_activate(toggle) }
    }

    /// Marks of every width share one column.
    private static func centred(_ mark: Widget) -> Widget {
        let column = Widget.row([mark.filling().aligned(GTK_ALIGN_CENTER, GTK_ALIGN_CENTER)]).sized(width: 16)
        // Its child's wish for more room would become its own.
        gtk_widget_set_hexpand(column, 0)
        return column
    }

    var isOn: Bool {
        get { gtk_switch_get_active(tb_switch(toggle)) != 0 }
        set { if newValue != isOn { gtk_switch_set_active(tb_switch(toggle), newValue ? 1 : 0) } }
    }
}
