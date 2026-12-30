import TokenboardAppLogic

/// The tray icon's menu over `com.canonical.dbusmenu`. The desktop draws it from text, checkmarks, submenus and lines.
///
/// The lines are worked out when the desktop is about to show them, not while the menu is closed, so changing numbers
/// wake nobody.
@MainActor
final class TrayMenuObject: DBusConnection.Object {
    private struct Node {
        let id: Int32
        let properties: [String: Variant]
        let command: TrayMenuCommand?
        let children: [Node]
    }

    private let makeEntries: @MainActor () -> [TrayMenu.Entry]
    private let perform: @MainActor (TrayMenuCommand) -> Void
    private var entries: [TrayMenu.Entry] = []
    private var root = Node(id: 0, properties: ["children-display": .string("submenu")], command: nil, children: [])
    private var commands: [Int32: TrayMenuCommand] = [:]
    private var revision: UInt32 = 0
    /// Never used twice, so a click on a line that has just been replaced does nothing instead of something else.
    private var lastID: Int32 = 0

    init(
        entries: @escaping @MainActor () -> [TrayMenu.Entry],
        perform: @escaping @MainActor (TrayMenuCommand) -> Void
    ) {
        makeEntries = entries
        self.perform = perform
    }

    func call(_ method: String, _ arguments: Variant) -> Variant? {
        switch method {
        case "GetLayout":
            if revision == 0 { rebuild() }
            guard let node = node(arguments[0]?.int32 ?? 0) else { return .tuple([.uint32(revision), layout(root, depth: 0)]) }
            return .tuple([.uint32(revision), layout(node, depth: arguments[1]?.int32 ?? -1)])
        case "GetGroupProperties":
            let requested = arguments[0]?.children.compactMap(\.int32) ?? []
            let nodes = requested.isEmpty ? all(root) : requested.compactMap(node)
            return .tuple([.array(of: "(ia{sv})", nodes.map { .tuple([.int32($0.id), .properties($0.properties)]) })])
        case "GetProperty":
            let value = arguments[0]?.int32.flatMap(node)?.properties[arguments[1]?.string ?? ""]
            return .tuple([.boxed(value ?? .string(""))])
        case "Event":
            event(arguments)
            return .tuple([])
        case "EventGroup":
            arguments[0]?.children.forEach(event)
            return .tuple([.array(of: "i", [])])
        case "AboutToShow":
            return .tuple([.bool(arguments[0]?.int32 == 0 && rebuild())])
        case "AboutToShowGroup":
            let isRoot = arguments[0]?.children.contains { $0.int32 == 0 } == true
            return .tuple([.array(of: "i", isRoot && rebuild() ? [.int32(0)] : []), .array(of: "i", [])])
        default:
            return nil
        }
    }

    func property(_ name: String) -> Variant? {
        switch name {
        case "Version": .uint32(3)
        case "TextDirection": .string("ltr")
        case "Status": .string("normal")
        case "IconThemePath": .strings([])
        default: nil
        }
    }

    private func event(_ arguments: Variant) {
        guard arguments[1]?.string == "clicked", let id = arguments[0]?.int32, let command = commands[id] else { return }
        perform(command)
    }

    /// Whether the menu is different from the one the desktop knows.
    @discardableResult
    private func rebuild() -> Bool {
        let next = makeEntries()
        guard next != entries || revision == 0 else { return false }
        entries = next
        commands = [:]
        root = Node(id: 0, properties: root.properties, command: nil, children: next.map(makeNode))
        revision &+= 1
        return true
    }

    private func makeNode(_ entry: TrayMenu.Entry) -> Node {
        lastID &+= 1
        let id = lastID
        switch entry {
        case .separator:
            return Node(id: id, properties: ["type": .string("separator")], command: nil, children: [])
        case let .info(title):
            return Node(id: id, properties: ["label": label(title), "enabled": .bool(false)], command: nil, children: [])
        case let .submenu(title, detail, entries):
            let title = detail.map { "\(title): \($0)" } ?? title
            return Node(
                id: id,
                properties: ["label": label(title), "children-display": .string("submenu")],
                command: nil,
                children: entries.map(makeNode)
            )
        case let .choice(choice):
            var properties = ["label": label(choice.title)]
            if !choice.isEnabled { properties["enabled"] = .bool(false) }
            if let isChecked = choice.isChecked {
                properties["toggle-type"] = .string("checkmark")
                properties["toggle-state"] = .int32(isChecked ? 1 : 0)
            }
            commands[id] = choice.command
            return Node(id: id, properties: properties, command: choice.command, children: [])
        }
    }

    /// One underscore marks a keyboard shortcut; a project may have one in its name.
    private func label(_ title: String) -> Variant {
        .string(title.replacing("_", with: "__"))
    }

    /// - Parameter depth: how many levels below the line to include; every one when negative. It comes from outside.
    private func layout(_ node: Node, depth: Int32) -> Variant {
        let next = depth < 0 ? -1 : depth - 1
        let children = depth == 0 ? [] : node.children.map { Variant.boxed(layout($0, depth: next)) }
        return .tuple([.int32(node.id), .properties(node.properties), .array(of: "v", children)])
    }

    private func node(_ id: Int32) -> Node? { all(root).first { $0.id == id } }
    private func all(_ node: Node) -> [Node] { [node] + node.children.flatMap(all) }

    static let interface = """
    <node><interface name="com.canonical.dbusmenu">
      <property name="Version" type="u" access="read"/>
      <property name="TextDirection" type="s" access="read"/>
      <property name="Status" type="s" access="read"/>
      <property name="IconThemePath" type="as" access="read"/>
      <method name="GetLayout">
        <arg type="i" name="parentId" direction="in"/><arg type="i" name="recursionDepth" direction="in"/>
        <arg type="as" name="propertyNames" direction="in"/>
        <arg type="u" name="revision" direction="out"/><arg type="(ia{sv}av)" name="layout" direction="out"/>
      </method>
      <method name="GetGroupProperties">
        <arg type="ai" name="ids" direction="in"/><arg type="as" name="propertyNames" direction="in"/>
        <arg type="a(ia{sv})" name="properties" direction="out"/>
      </method>
      <method name="GetProperty">
        <arg type="i" name="id" direction="in"/><arg type="s" name="name" direction="in"/>
        <arg type="v" name="value" direction="out"/>
      </method>
      <method name="Event">
        <arg type="i" name="id" direction="in"/><arg type="s" name="eventId" direction="in"/>
        <arg type="v" name="data" direction="in"/><arg type="u" name="timestamp" direction="in"/>
      </method>
      <method name="EventGroup">
        <arg type="a(isvu)" name="events" direction="in"/><arg type="ai" name="idErrors" direction="out"/>
      </method>
      <method name="AboutToShow">
        <arg type="i" name="id" direction="in"/><arg type="b" name="needUpdate" direction="out"/>
      </method>
      <method name="AboutToShowGroup">
        <arg type="ai" name="ids" direction="in"/>
        <arg type="ai" name="updatesNeeded" direction="out"/><arg type="ai" name="idErrors" direction="out"/>
      </method>
      <signal name="ItemsPropertiesUpdated">
        <arg type="a(ia{sv})" name="updatedProps"/><arg type="a(ias)" name="removedProps"/>
      </signal>
      <signal name="LayoutUpdated"><arg type="u" name="revision"/><arg type="i" name="parent"/></signal>
      <signal name="ItemActivationRequested"><arg type="i" name="id"/><arg type="u" name="timestamp"/></signal>
    </interface></node>
    """
}
