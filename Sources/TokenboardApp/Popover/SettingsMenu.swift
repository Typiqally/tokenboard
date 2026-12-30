import AppKit
import TokenboardAppLogic
import TokenboardCore

/// Draws the shared settings menu as the native ⚙︎ menu. Each item carries its command; one target receives them all.
@MainActor
final class SettingsMenuBuilder: NSObject {
    private let perform: (SettingsMenuCommand) -> Void

    init(perform: @escaping (SettingsMenuCommand) -> Void) {
        self.perform = perform
    }

    func makeMenu(_ state: SettingsMenuState) -> NSMenu {
        menu(titled: "Tokenboard", SettingsMenu.entries(state, wording: .macOS, statusValue: SystemWording.macOS.statusValue))
    }

    func makeItem(_ entry: SettingsMenu.Entry) -> NSMenuItem {
        switch entry {
        case .separator:
            return .separator()
        case let .info(title):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        case let .submenu(title, detail, entries):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.badge = detail.map { NSMenuItemBadge(string: $0) }
            item.submenu = menu(titled: title, entries)
            return item
        case let .choice(choice):
            let item = NSMenuItem(title: choice.title, action: #selector(select(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = CommandBox(choice.command)
            item.state = choice.isChecked == true ? .on : .off
            item.isEnabled = choice.isEnabled
            item.toolTip = choice.help
            switch choice.command {
            case let .densityColors(scheme):
                item.image = scheme.swatch
            case .quit:
                item.keyEquivalent = "q"
                item.keyEquivalentModifierMask = .command
            default: break
            }
            return item
        }
    }

    private func menu(titled title: String, _ entries: [SettingsMenu.Entry]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        entries.map(makeItem).forEach(menu.addItem)
        return menu
    }

    @objc private func select(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? CommandBox else { return }
        perform(box.command)
    }
}

private final class CommandBox: NSObject {
    let command: SettingsMenuCommand

    init(_ command: SettingsMenuCommand) {
        self.command = command
    }
}
