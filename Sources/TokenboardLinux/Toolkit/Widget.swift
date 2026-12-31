import CGtk
import TokenboardAppLogic
import TokenboardLinuxSystem

typealias Widget = UnsafeMutablePointer<GtkWidget>

/// The few calls the window builds itself from. A widget belongs to the one it was added to, so nothing here frees one.
@MainActor
extension Widget {
    static func box(_ orientation: GtkOrientation, spacing: Int = 0, _ children: [Widget] = [], style: String? = nil) -> Widget {
        let box = gtk_box_new(orientation, gint(spacing))!.styled(style)
        children.forEach(box.append)
        return box
    }

    static func column(spacing: Int = 0, _ children: [Widget] = [], style: String? = nil) -> Widget {
        box(GTK_ORIENTATION_VERTICAL, spacing: spacing, children, style: style)
    }

    static func row(spacing: Int = 0, _ children: [Widget] = [], style: String? = nil) -> Widget {
        box(GTK_ORIENTATION_HORIZONTAL, spacing: spacing, children, style: style)
    }

    /// One line at its own width.
    static func label(_ text: String, style: String? = nil) -> Widget {
        let label = gtk_label_new(text)!.styled(style)
        gtk_label_set_xalign(tb_label(label), 0)
        return label
    }

    /// One line that takes the room that is left and gives up its middle when there is too little.
    static func flexibleLabel(_ text: String, style: String? = nil, xalign: Float = 0) -> Widget {
        let label = label(text, style: style).filling()
        gtk_label_set_ellipsize(tb_label(label), PANGO_ELLIPSIZE_MIDDLE)
        gtk_label_set_xalign(tb_label(label), xalign)
        return label
    }

    /// Text over as many lines as the window's width asks for.
    static func paragraph(_ text: String, style: String? = nil) -> Widget {
        let label = label(text, style: style).filling()
        gtk_label_set_wrap(tb_label(label), 1)
        gtk_label_set_wrap_mode(tb_label(label), PANGO_WRAP_WORD_CHAR)
        // Its natural width is one line, which would widen the window.
        gtk_label_set_max_width_chars(tb_label(label), 1)
        return label
    }

    /// A number in a column: against the column's end, whatever width the column gets.
    static func figure(_ text: String, style: String? = nil) -> Widget {
        let label = label(text, style: style)
        gtk_label_set_xalign(tb_label(label), 1)
        return label
    }

    /// In the colour of the text around it, or of its style.
    static func icon(_ icon: LookIcon, size: Int = Int(Look.iconSize), style: String? = nil) -> Widget {
        drawing(width: size, height: size) { $0.icon(icon) }.styled(style).aligned(GTK_ALIGN_CENTER, GTK_ALIGN_CENTER)
    }

    /// Empty room that pushes what follows to the other edge.
    static func spacer() -> Widget { row().filling() }

    static func button(_ child: Widget, style: String? = nil, _ action: @escaping @MainActor () -> Void) -> Widget {
        let button = gtk_button_new()!.styled(style)
        gtk_button_set_child(tb_button(button), child)
        button.on("clicked", action)
        return button
    }

    static func iconButton(_ icon: LookIcon, name: String, _ action: @escaping @MainActor () -> Void) -> Widget {
        button(.icon(icon, size: 12), style: "flat icon", action).named(name).tip(name)
    }

    // MARK: Changing

    func append(_ child: Widget) { gtk_box_append(tb_box(self), child) }

    var isShown: Bool {
        get { gtk_widget_get_visible(self) != 0 }
        nonmutating set { gtk_widget_set_visible(self, newValue ? 1 : 0) }
    }

    var isEnabled: Bool {
        get { gtk_widget_get_sensitive(self) != 0 }
        nonmutating set { gtk_widget_set_sensitive(self, newValue ? 1 : 0) }
    }

    /// Space-separated classes of `Theme`'s style sheet.
    @discardableResult
    func styled(_ classes: String?) -> Widget {
        classes?.split(separator: " ").forEach { gtk_widget_add_css_class(self, String($0)) }
        return self
    }

    func filling() -> Widget {
        gtk_widget_set_hexpand(self, 1)
        return self
    }

    func aligned(_ horizontal: GtkAlign? = nil, _ vertical: GtkAlign? = nil) -> Widget {
        if let horizontal { gtk_widget_set_halign(self, horizontal) }
        if let vertical { gtk_widget_set_valign(self, vertical) }
        return self
    }

    func sized(width: Int = -1, height: Int = -1) -> Widget {
        gtk_widget_set_size_request(self, gint(width), gint(height))
        return self
    }

    /// What a screen reader says.
    @discardableResult
    func named(_ name: String) -> Widget {
        tb_set_accessible_label(self, name)
        return self
    }

    /// What a screen reader adds after the name.
    @discardableResult
    func described(_ text: String) -> Widget {
        tb_set_accessible_description(self, text)
        return self
    }

    @discardableResult
    func tip(_ text: String?) -> Widget {
        gtk_widget_set_tooltip_text(self, text)
        return self
    }

    /// For a signal that carries nothing but its sender.
    func on(_ signal: String, _ action: @escaping @MainActor () -> Void) {
        connect(self, signal, action)
    }

    /// When one of the widget's properties becomes another value.
    func onNotify(_ property: String, _ action: @escaping @MainActor () -> Void) {
        connectNotify(self, property, action)
    }

    /// After the desktop gave a window its size and its contents were laid out in it. The window has to be realized.
    func onLayout(_ action: @escaping @MainActor () -> Void) {
        guard let surface = gtk_native_get_surface(OpaquePointer(self)) else { return }
        let handler: @convention(c) (gpointer?, gint, gint, gpointer?) -> Void = { _, _, _, data in Callback.run(data) }
        tb_connect(
            UnsafeMutableRawPointer(surface), "layout", unsafeBitCast(handler, to: GCallback.self),
            Callback(action).retained
        ) { data, _ in Callback.release(data) }
    }

    /// For something that is not a button. The keyboard needs its own way to the same action.
    func onClick(_ action: @escaping @MainActor () -> Void) {
        let click = gtk_gesture_click_new()!
        let handler: @convention(c) (gpointer?, gint, gdouble, gdouble, gpointer?) -> Void = { _, _, _, _, data in
            Callback.run(data)
        }
        tb_connect(
            UnsafeMutableRawPointer(click), "released", unsafeBitCast(handler, to: GCallback.self), Callback(action).retained
        ) { data, _ in Callback.release(data) }
        gtk_widget_add_controller(self, click)
    }

    /// Draws again everything below, for new colours.
    func redraw() {
        gtk_widget_queue_draw(self)
        var child = gtk_widget_get_first_child(self)
        while let current = child {
            current.redraw()
            child = gtk_widget_get_next_sibling(current)
        }
    }
}

/// Runs `action` on each `signal`, which carries nothing but its sender, for as long as `object` lives.
@MainActor
func connect(_ object: UnsafeMutableRawPointer, _ signal: String, _ action: @escaping @MainActor () -> Void) {
    let handler: @convention(c) (gpointer?, gpointer?) -> Void = { _, data in Callback.run(data) }
    tb_connect(object, signal, unsafeBitCast(handler, to: GCallback.self), Callback(action).retained) { data, _ in
        Callback.release(data)
    }
}

/// Runs `action` whenever `property` of `object` becomes another value.
@MainActor
func connectNotify(_ object: UnsafeMutableRawPointer, _ property: String, _ action: @escaping @MainActor () -> Void) {
    let handler: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, _, data in Callback.run(data) }
    tb_connect(object, "notify::\(property)", unsafeBitCast(handler, to: GCallback.self), Callback(action).retained) {
        data, _ in Callback.release(data)
    }
}

/// A part of the window that is built from one value, and built again only when that value is another one.
@MainActor
final class Section<Value: Equatable> {
    let widget: Widget
    private let build: @MainActor (Value) -> [Widget]
    private var value: Value?
    /// Stays while the rest is built again.
    private let wrapping: Widget?

    /// - Parameter hasParagraphs: whether text in it can wrap.
    init(_ widget: Widget = .column(), hasParagraphs: Bool = true, build: @escaping @MainActor (Value) -> [Widget]) {
        self.widget = widget
        self.build = build
        guard hasParagraphs else {
            wrapping = nil
            return
        }
        // GTK asks a hidden, still empty box once whether its height follows its width, and keeps the answer after the
        // box fills: wrapped text then gets the height it has at one character's width. A wrapping label, never shown
        // itself, makes the answer yes from the start.
        let wrapping = Widget.paragraph("")
        wrapping.isShown = false
        widget.append(wrapping)
        self.wrapping = wrapping
    }

    /// `nil` hides it.
    func show(_ next: Value?) {
        if let next, next != value {
            value = next
            while let last = gtk_widget_get_last_child(widget), last != wrapping {
                gtk_box_remove(tb_box(widget), last)
            }
            build(next).forEach(widget.append)
        }
        widget.isShown = next != nil
    }
}
