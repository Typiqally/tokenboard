import CWindowsUI
import TokenboardAppLogic
import TokenboardCore

/// Pieces that several pages are made of, in the colours of now.
@MainActor
struct Parts {
    let palette: Palette
    let scheme: DensityColorScheme

    init(_ theme: Theme) {
        palette = theme.palette
        scheme = theme.densityColors
    }

    // MARK: Text

    func label(_ text: String, _ style: LookText = .body) -> Label { Label(text, style, palette.text) }
    func quiet(_ text: String, _ style: LookText = .body) -> Label { Label(text, style, palette.quietText) }

    /// Goes on on the next line.
    func paragraph(_ text: String, _ style: LookText = .body, _ ink: Ink? = nil) -> Label {
        Label(text, style, ink ?? palette.text, wraps: true)
    }

    func message(_ text: String) -> Label { paragraph(text, .body, palette.quietText) }

    func heading(_ text: String, _ style: LookText = .title) -> Label {
        let label = paragraph(text, style)
        label.role = tbw_role_heading
        return label
    }

    /// A quiet name with its value at the other edge, read as one.
    func fact(_ title: String, _ value: View, spoken: String) -> View {
        Row(spacing: 8, [quiet(title), Spacer(), value]).named("\(title), \(spoken)")
    }

    func fact(_ title: String, _ value: String) -> View { fact(title, label(value), spoken: value) }

    /// `+1.36K −508` in green and orange; `nil` when the lines are unknown, `0 lines` when nothing changed.
    func lines(_ lines: WorkdayLinesPresentation) -> View? {
        guard let added = lines.addedTitle, let removed = lines.removedTitle else { return nil }
        guard lines.hasChanges else { return label("0 lines") }
        return Row(spacing: 5, [Label(added, .body, palette.added), Label(removed, .body, palette.removed)])
    }

    // MARK: Buttons

    func iconButton(
        _ key: String, _ icon: LookIcon, name: String, size: Double = 12, isEnabled: Bool = true, opensMenu: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> Button {
        var look = rowLook()
        look.radius = Look.iconButtonRadius
        return Button(
            key, name: name, look, width: Look.iconButtonSize, height: Look.iconButtonSize, isEnabled: isEnabled,
            opensMenu: opensMenu,
            Symbol(icon, isEnabled ? palette.quietText : palette.quietText.opacity(0.4), size: size), action: action
        ).helped(name)
    }

    /// Fills the width of its list; its mark stays inside, where the next row does not cover it.
    func rowLook() -> Button.Look {
        var look = Button.Look(hover: palette.hover, press: palette.press)
        look.radius = Look.rowRadius
        look.ringDistance = -2
        return look
    }

    /// A small action beside what it is about.
    func pill(
        _ key: String, _ title: String, isEnabled: Bool = true, height: Double = Look.pillHeight,
        action: @escaping @MainActor () -> Void
    ) -> Button {
        var look = Button.Look(fill: palette.pill, hover: palette.hover, press: palette.press)
        look.edge = palette.hasHighContrast ? palette.edge : nil
        look.radius = height / 2
        return Button(
            key, name: title, look, padding: Edges(horizontal: 11), height: height, isEnabled: isEnabled,
            Label(title, .action, isEnabled ? palette.text : palette.faintText).placed(.center), action: action
        )
    }

    /// The one step that leads on; Return takes it.
    func go(_ key: String, _ title: String, isEnabled: Bool = true, action: @escaping @MainActor () -> Void) -> Button {
        var look = Button.Look(
            fill: isEnabled ? palette.accent : palette.pill, hover: Ink(0).opacity(0.08), press: Ink(0).opacity(0.16)
        )
        look.radius = 12
        return Button(
            key, name: title, look, height: 44, isEnabled: isEnabled, isDefault: true,
            Label(title, .title, isEnabled ? palette.onAccent : palette.quietText).placed(.center), action: action
        )
    }

    /// Of a dialog, as Windows' own look.
    func button(
        _ key: String, _ title: String, isAccent: Bool = false, isDefault: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> Button {
        var look = Button.Look(fill: palette.card, hover: palette.press, press: palette.dim, edge: palette.edge)
        var ink = palette.text
        if isAccent {
            look = Button.Look(fill: palette.accent, hover: palette.surface.opacity(0.1), press: palette.surface.opacity(0.2))
            ink = palette.onAccent
        }
        let label = Label(title, .body, ink).placed(.center)
        return Button(
            key, name: title, look, padding: Edges(horizontal: 12), height: 32, isDefault: isDefault, label, action: action
        )
    }

    // MARK: Pictures

    func line(inset: Edges = Edges()) -> View {
        let ink = palette.line
        return Column(padding: inset, [Drawing(height: 1) { $0.bar(x: 0, y: 0, width: $0.width, height: 1, radius: 0, ink) }])
    }

    func dot(_ size: Double = 8, _ ink: Ink) -> View {
        Drawing(width: size, height: size) { $0.bar(x: 0, y: 0, width: size, height: size, radius: size / 2, ink) }
    }

    func spinner(_ size: Double) -> View { Spinner(size, track: palette.dim, palette.accent) }

    func warningMark() -> View { Symbol(.warning, palette.quietText, size: 12) }

    func logo(_ maker: ModelMaker?) -> View {
        let palette = palette
        let mark = maker.flatMap(ModelMark.init)
        return Drawing(width: Look.logoSize, height: Look.logoSize) { canvas in
            if let mark {
                canvas.moved(x: 0, y: 0, scale: canvas.width / ModelMark.side) {
                    canvas.fill(Outlines.path(mark.path), evenOdd: true, mark.color.map { Ink($0) } ?? palette.text)
                }
            } else if maker != nil {
                canvas.border(Rect(x: 2, y: 2, width: canvas.width - 4, height: canvas.height - 4), radius: 3, width: 1.3, palette.quietText)
            }
        }
    }
}
