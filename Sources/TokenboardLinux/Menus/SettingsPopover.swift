import CGtk
import TokenboardAppLogic
import TokenboardLinuxSystem

/// The settings menu's shared lines as one of GTK's own menus. Made when it opens, so it always shows what is true now.
@MainActor
final class SettingsPopover {
    private static let group = "settings"

    private let menu: OpaquePointer
    private let actions = g_simple_action_group_new()!
    private let perform: @MainActor (SettingsMenuCommand) -> Void
    private var actionCount = 0

    init(_ entries: [SettingsMenu.Entry], perform: @escaping @MainActor (SettingsMenuCommand) -> Void) {
        self.perform = perform
        menu = g_menu_new()
        fill(menu, entries, isNested: false)
    }

    /// Submenus open in place, inside the one popover. Call once: the popover then owns the menu.
    func attach(to button: Widget) {
        let popover = gtk_popover_menu_new_from_model(tb_menu_model(menu))!
        gtk_widget_insert_action_group(popover, Self.group, tb_action_group(actions))
        gtk_popover_set_has_arrow(tb_popover(popover), 0)
        gtk_menu_button_set_popover(tb_menu_button(button), popover)
        g_object_unref(gpointer(menu))
        g_object_unref(gpointer(actions))
    }

    /// GTK draws the line between sections, not as an entry of its own.
    private func fill(_ menu: OpaquePointer, _ entries: [SettingsMenu.Entry], isNested: Bool) {
        for part in entries.split(separator: .separator) {
            let section = g_menu_new()!
            defer { g_object_unref(gpointer(section)) }
            part.forEach { add($0, to: section, isNested: isNested) }
            g_menu_append_section(menu, nil, tb_menu_model(section))
        }
    }

    private func add(_ entry: SettingsMenu.Entry, to menu: OpaquePointer, isNested: Bool) {
        switch entry {
        case .separator:
            break
        case let .info(title):
            g_menu_append(menu, Self.label(title), action(isEnabled: false, isChecked: nil) {})
        case let .submenu(title, detail, entries):
            let submenu = g_menu_new()!
            defer { g_object_unref(gpointer(submenu)) }
            fill(submenu, entries, isNested: true)
            let title = isNested ? detail.map { "\(title): \($0)" } ?? title : title
            g_menu_append_submenu(menu, Self.label(title), tb_menu_model(submenu))
        case let .choice(choice):
            let name = action(isEnabled: choice.isEnabled, isChecked: choice.isChecked) { [perform] in
                perform(choice.command)
            }
            g_menu_append(menu, Self.label(choice.title), name)
        }
    }

    /// One underscore marks a keyboard shortcut; a model or a folder may have one in its name.
    private static func label(_ title: String) -> String { title.replacing("_", with: "__") }

    /// - Parameter isChecked: gives the line a checkmark; `nil` has none.
    private func action(isEnabled: Bool, isChecked: Bool?, _ body: @escaping @MainActor () -> Void) -> String {
        actionCount += 1
        let name = "line\(actionCount)"
        let action = isChecked.map { g_simple_action_new_stateful(name, nil, g_variant_new_boolean($0 ? 1 : 0)) }
            ?? g_simple_action_new(name, nil)
        guard let action else { return "" }
        defer { g_object_unref(gpointer(action)) }
        g_simple_action_set_enabled(action, isEnabled ? 1 : 0)
        let handler: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, _, data in Callback.run(data) }
        tb_connect(
            UnsafeMutableRawPointer(action), "activate", unsafeBitCast(handler, to: GCallback.self), Callback(body).retained
        ) { data, _ in Callback.release(data) }
        g_action_map_add_action(tb_action_map(UnsafeMutableRawPointer(actions)), tb_action(action))
        return "\(Self.group).\(name)"
    }
}
