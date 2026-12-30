/// One line of a menu, described without a toolkit: AppKit, GTK and the Linux tray each draw the same tree.
package indirect enum MenuEntry<Command: Equatable & Sendable>: Equatable, Sendable {
    case choice(MenuChoice<Command>)
    /// Text that cannot be chosen.
    case info(String)
    /// `detail` is the current choice, shown beside the title.
    case submenu(title: String, detail: String? = nil, entries: [MenuEntry])
    case separator

    package static func item(
        _ title: String,
        _ command: Command,
        checked: Bool? = nil,
        enabled: Bool = true,
        help: String? = nil
    ) -> MenuEntry {
        .choice(MenuChoice(title: title, command: command, isChecked: checked, isEnabled: enabled, help: help))
    }

    /// `nil` for a separator.
    package var title: String? {
        switch self {
        case let .choice(choice): choice.title
        case let .info(title), let .submenu(title, _, _): title
        case .separator: nil
        }
    }
}

package struct MenuChoice<Command: Equatable & Sendable>: Equatable, Sendable {
    package let title: String
    package let command: Command
    /// `nil` for an action; on or off for a choice that carries a checkmark.
    package let isChecked: Bool?
    package let isEnabled: Bool
    package let help: String?
}
