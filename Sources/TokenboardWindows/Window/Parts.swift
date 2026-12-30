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

    func label(_ text: String, _ style: TextStyle = .body) -> Label { Label(text, style, palette.text) }
    func quiet(_ text: String, _ style: TextStyle = .body) -> Label { Label(text, style, palette.quietText) }

    /// Goes on on the next line.
    func paragraph(_ text: String, _ style: TextStyle = .body, _ ink: Ink? = nil) -> Label {
        Label(text, style, ink ?? palette.text, wraps: true)
    }

    func message(_ text: String) -> Label { paragraph(text, .body, palette.quietText) }

    func heading(_ text: String, _ style: TextStyle = .title) -> Label {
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

    private var flat: Button.Look { Button.Look(hover: palette.press, press: palette.dim) }

    func iconButton(
        _ key: String, _ symbol: Symbol.Name, name: String, size: Double = 12, isEnabled: Bool = true, opensMenu: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> Button {
        let icon = Symbol(symbol, size, isEnabled ? palette.text : palette.text.opacity(0.36))
        return Button(
            key, name: name, flat, width: 32, height: 32, isEnabled: isEnabled, opensMenu: opensMenu, icon, action: action
        ).helped(name)
    }

    /// Fills the width of its list; its mark stays inside, where the next row does not cover it.
    func rowLook() -> Button.Look {
        var look = Button.Look(hover: palette.hover, press: palette.press)
        look.ringDistance = -4
        return look
    }

    func button(
        _ key: String, _ title: String, isAccent: Bool = false, isDefault: Bool = false, isEnabled: Bool = true,
        height: Double = 32, action: @escaping @MainActor () -> Void
    ) -> Button {
        var look = Button.Look(fill: palette.card, hover: palette.press, press: palette.dim, edge: palette.edge)
        var ink = palette.text
        if isAccent {
            look = Button.Look(fill: palette.accent, hover: palette.surface.opacity(0.1), press: palette.surface.opacity(0.2))
            ink = palette.onAccent
        }
        if !isEnabled {
            look.fill = palette.press
            look.edge = nil
            ink = palette.faintText
        }
        let label = Label(title, .body, ink).placed(.center)
        return Button(
            key, name: title, look, padding: Edges(horizontal: 12), height: height, isEnabled: isEnabled, isDefault: isDefault,
            label, action: action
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

    func warningMark() -> View { Symbol(.warning, 12, palette.quietText) }

    func logo(_ maker: ModelMaker?) -> View {
        let palette = palette
        let mark = maker.flatMap(ModelMark.init)
        return Drawing(width: 16, height: 16) { canvas in
            if let mark {
                canvas.moved(x: 0, y: 0, scale: canvas.width / ModelMark.side) {
                    canvas.fill(Self.path(mark.path), evenOdd: true, mark.color.map { Ink($0) } ?? palette.text)
                }
            } else if maker != nil {
                canvas.border(Rect(x: 2, y: 2, width: 12, height: 12), radius: 3, width: 1.3, palette.quietText)
            }
        }
    }

    /// Read once; the marks are the same all day.
    private static var paths: [String: [tbw_segment]] = [:]
    private static func path(_ data: String) -> [tbw_segment] {
        if let path = paths[data] { return path }
        let path = PathData(data).segments
        paths[data] = path
        return path
    }

    /// A coin, which Windows' icons lack.
    func coin() -> View {
        let ink = palette.quietText
        return Drawing(width: 16, height: 16) { canvas in
            canvas.stroke(Self.path("""
            M8 1.8A6.2 6.2 0 1 0 8 14.2A6.2 6.2 0 1 0 8 1.8Z M9.8 6C9.5 5.3 8.8 5 8 5C7 5 6.2 5.5 6.2 6.4C6.2 8.3 9.9 7.4 9.9 9.5 \
            C9.9 10.4 9.1 11 8 11C7.1 11 6.3 10.6 6 9.8 M8 4V5 M8 11V12
            """), width: 1.2, ink)
        }
    }
}

extension Symbol.Name {
    /// For what the shared code calls by Apple's names.
    init(shared name: String) {
        self = switch name {
        case "cup.and.saucer": .cup
        case "moon": .moon
        case "flag": .flag
        default: .warning
        }
    }
}
