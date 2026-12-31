import CWindowsUI
import TokenboardAppLogic
import TokenboardCore

/// The shared colours, light or dark, or those of the user's high contrast theme.
struct Palette: Equatable {
    let isDark: Bool
    private let look: LookPalette
    private(set) var hasHighContrast = false

    private(set) var surface: Ink
    /// A dialog's buttons, and the strip they stand on.
    private(set) var card: Ink
    private(set) var foot: Ink
    private(set) var text: Ink
    private(set) var quietText: Ink
    private(set) var faintText: Ink
    /// Around a dialog's buttons, and in high contrast around every button.
    private(set) var edge: Ink
    private(set) var line: Ink
    private(set) var hourLine: Ink
    private(set) var hover: Ink
    private(set) var press: Ink
    private(set) var pill: Ink
    private(set) var track: Ink
    /// Bars that are not the one in question.
    private(set) var dim: Ink
    private(set) var added: Ink
    private(set) var removed: Ink
    /// Words, and the marks and pictures beside them.
    private(set) var warning: Ink
    private(set) var warningMark: Ink
    /// The one button that leads on, and a switch that is on.
    private(set) var accent: Ink
    private(set) var onAccent: Ink
    private(set) var focus: Ink
    private var ungraded: Ink
    private var noProject: Ink

    init(isDark: Bool) {
        self.isDark = isDark
        look = .of(isDark: isDark)
        surface = Ink(look.surface)
        card = isDark ? Ink(0x2D2D2D) : Ink(0xFFFFFF)
        foot = isDark ? Ink(0x181818) : Ink(0xEDEDED)
        text = Ink(look.text)
        quietText = Ink(look.quietText)
        faintText = quietText.opacity(0.7)
        edge = text.opacity(0.18)
        line = Ink(look.line)
        hourLine = Ink(look.hourLine)
        hover = Ink(look.hover)
        press = Ink(look.press)
        pill = Ink(look.pill)
        track = Ink(look.track)
        dim = Ink(look.dim)
        added = Ink(look.added)
        removed = Ink(look.removed)
        warning = Ink(look.warning)
        warningMark = Ink(look.warningMark)
        accent = Ink(look.accent)
        onAccent = Ink(look.onAccent)
        focus = Ink(look.focus)
        ungraded = Ink(look.ungraded)
        noProject = Ink(look.noProject)
    }

    init(_ appearance: tbw_appearance) {
        guard appearance.has_high_contrast != 0 else {
            self.init(isDark: appearance.is_dark != 0)
            return
        }
        let window = Ink(appearance.window)
        // The theme's own background says whether it is a dark one.
        self.init(isDark: window.red + window.green + window.blue < 1.5)
        hasHighContrast = true
        surface = window
        card = window
        foot = window
        text = Ink(appearance.text)
        quietText = text
        faintText = Ink(appearance.disabled)
        edge = text
        line = text
        hourLine = text
        hover = Ink(appearance.highlight).opacity(0.35)
        press = Ink(appearance.highlight).opacity(0.5)
        pill = window
        track = Ink(appearance.disabled).opacity(0.4)
        dim = Ink(appearance.disabled)
        added = text
        removed = text
        warning = text
        warningMark = text
        accent = Ink(appearance.highlight)
        onAccent = Ink(appearance.highlight_text)
        focus = Ink(appearance.highlight)
        ungraded = text.opacity(0.75)
        noProject = text.opacity(0.75)
    }

    /// `nil`, ungraded time, stays neutral in every scheme.
    func density(_ tier: WorkDensityTier?, _ scheme: DensityColorScheme) -> Ink {
        guard let tier else { return ungraded }
        return Ink((isDark ? scheme.darkRamp : scheme.lightRamp)[tier.rawValue])
    }

    func gradient(_ runs: [WorkdayDensityRun], _ scheme: DensityColorScheme) -> [(fraction: Double, ink: Ink)] {
        WorkdayDensityRun.gradientStops(runs).map { ($0.fraction, density($0.tier, scheme)) }
    }

    func project(_ index: Int?) -> Ink { index == nil ? noProject : Ink(look.project(index)) }

    func note(_ tone: WorkdayInsightNote.Tone, _ scheme: DensityColorScheme) -> Ink {
        switch tone {
        case .warning: warningMark
        case .positive: density(.dense, scheme)
        case .neutral: quietText
        }
    }
}

extension Ink {
    init(_ color: LookPalette.Color) { self.init(color.hex, color.opacity) }
}

/// What the user chose in Windows' settings, read again when Windows says it changed.
@MainActor
final class Theme {
    private(set) var palette: Palette
    private(set) var isTaskbarDark: Bool
    private(set) var showsMotion: Bool
    var densityColors = DensityColorScheme.default

    init() {
        let appearance = Self.read()
        palette = Palette(appearance)
        isTaskbarDark = appearance.is_taskbar_dark != 0
        showsMotion = appearance.shows_motion != 0
    }

    /// Fixed colours without motion, for tests and pictures.
    func use(isDark: Bool) {
        palette = Palette(isDark: isDark)
        isTaskbarDark = isDark
        showsMotion = false
    }

    func reload() {
        let appearance = Self.read()
        palette = Palette(appearance)
        isTaskbarDark = appearance.is_taskbar_dark != 0
        showsMotion = appearance.shows_motion != 0
    }

    private static func read() -> tbw_appearance {
        var appearance = tbw_appearance()
        tbw_read_appearance(&appearance)
        return appearance
    }
}
