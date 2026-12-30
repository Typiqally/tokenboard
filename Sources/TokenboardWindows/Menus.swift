import CWindowsUI
import TokenboardAppLogic

/// The shared menus as Windows' own.
@MainActor
enum Menus {
    /// Shows a menu and returns what was chosen. Only from the loop, never from a task: Windows runs a loop of its own
    /// until the menu closes.
    ///
    /// - Parameter beside: what stays uncovered, in the window's points; without a window, in pixels.
    static func choose<Command>(_ entries: [MenuEntry<Command>], in window: OpaquePointer?, beside: Rect) -> Command? {
        var commands: [Command] = []
        let menu = make(entries, &commands)
        let chosen = Int(tbw_menu_show(menu, window, beside))
        return commands.indices.contains(chosen - 1) ? commands[chosen - 1] : nil
    }

    private static func make<Command>(_ entries: [MenuEntry<Command>], _ commands: inout [Command]) -> OpaquePointer? {
        let menu = tbw_menu_create()
        for entry in entries {
            switch entry {
            case .separator:
                tbw_menu_add_separator(menu)
            case let .info(title):
                tbw_menu_add_item(menu, 0, title, nil, Int32(tbw_menu_disabled.rawValue))
            case let .submenu(title, detail, entries):
                tbw_menu_add_submenu(menu, title, detail, make(entries, &commands))
            case let .choice(choice):
                commands.append(choice.command)
                var flags: UInt32 = 0
                if choice.isChecked == true { flags |= UInt32(tbw_menu_checked.rawValue) }
                if !choice.isEnabled { flags |= UInt32(tbw_menu_disabled.rawValue) }
                tbw_menu_add_item(menu, Int32(commands.count), choice.title, nil, Int32(flags))
            }
        }
        return menu
    }
}

/// What the tray icon's menu sends: its own lines, then the settings.
enum TrayCommand: Equatable, Sendable {
    case tray(TrayMenuCommand)
    case settings(SettingsMenuCommand)

    /// The settings menu, with what a click on the icon would do on top.
    static func entries(_ settings: [SettingsMenu.Entry]) -> [MenuEntry<TrayCommand>] {
        [.item("Open Tokenboard", .tray(.open(nil))), .item("Refresh", .tray(.refresh)), .separator] + settings.map(wrapped)
    }

    private static func wrapped(_ entry: SettingsMenu.Entry) -> MenuEntry<TrayCommand> {
        switch entry {
        case .separator: .separator
        case let .info(title): .info(title)
        case let .submenu(title, detail, entries): .submenu(title: title, detail: detail, entries: entries.map(wrapped))
        case let .choice(choice): .item(
            choice.title, .settings(choice.command), checked: choice.isChecked, enabled: choice.isEnabled, help: choice.help
        )
        }
    }
}
