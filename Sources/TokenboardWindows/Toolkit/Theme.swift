import CWindowsUI
import TokenboardAppLogic
import TokenboardCore

/// The app's colours, light or dark, or those of the user's high contrast theme. The one place they are written.
struct Palette: Equatable {
    let isDark: Bool
    private(set) var hasHighContrast = false

    private(set) var surface: Ink
    private(set) var card: Ink
    private(set) var foot: Ink
    private(set) var text: Ink
    private(set) var quietText: Ink
    private(set) var faintText: Ink
    /// Around cards and buttons, and between parts.
    private(set) var edge: Ink
    private(set) var line: Ink
    private(set) var hover: Ink
    private(set) var press: Ink
    /// Bars that are not the one in question.
    private(set) var dim: Ink
    private(set) var added: Ink
    private(set) var removed: Ink
    private(set) var warning: Ink
    /// The one button that leads on, and a switch that is on.
    private(set) var accent: Ink
    private(set) var onAccent: Ink
    private(set) var focus: Ink

    init(isDark: Bool) {
        self.isDark = isDark
        let ink = isDark ? Ink(0xFFFFFF) : Ink(0x000000)
        surface = isDark ? Ink(0x2C2C2C) : Ink(0xF7F7F7)
        card = isDark ? Ink(0x363636) : Ink(0xFDFDFD)
        foot = isDark ? Ink(0x242424) : Ink(0xEBEBEB)
        text = ink.opacity(isDark ? 1 : 0.9)
        quietText = ink.opacity(isDark ? 0.76 : 0.65)
        faintText = ink.opacity(isDark ? 0.6 : 0.62)
        edge = ink.opacity(0.13)
        line = ink.opacity(0.1)
        hover = ink.opacity(isDark ? 0.06 : 0.04)
        press = ink.opacity(isDark ? 0.1 : 0.07)
        dim = ink.opacity(isDark ? 0.24 : 0.2)
        added = isDark ? Ink(0x6CCB5F) : Ink(0x0C5C0C)
        removed = isDark ? Ink(0xFFA348) : Ink(0x8A3E00)
        warning = isDark ? Ink(0xFFA348) : Ink(0xB35300)
        accent = isDark ? Ink(0x60CDFF) : Ink(0x005FB8)
        onAccent = isDark ? Ink(0x000000) : Ink(0xFFFFFF)
        focus = ink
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
        hover = Ink(appearance.highlight).opacity(0.35)
        press = Ink(appearance.highlight).opacity(0.5)
        dim = Ink(appearance.disabled)
        added = text
        removed = text
        warning = text
        accent = Ink(appearance.highlight)
        onAccent = Ink(appearance.highlight_text)
        focus = Ink(appearance.highlight)
    }

    /// `nil`, ungraded time, stays neutral in every scheme.
    func density(_ tier: WorkDensityTier?, _ scheme: DensityColorScheme) -> Ink {
        guard let tier else { return quietText.opacity(0.75) }
        return Ink((isDark ? scheme.darkRamp : scheme.lightRamp)[tier.rawValue])
    }

    func gradient(_ runs: [WorkdayDensityRun], _ scheme: DensityColorScheme) -> [(fraction: Double, ink: Ink)] {
        WorkdayDensityRun.gradientStops(runs).map { ($0.fraction, density($0.tier, scheme)) }
    }

    /// One colour per slot of `WorkdayPopoverPresentation.projectColorSlotCount`.
    func project(_ index: Int?) -> Ink {
        let colors: [UInt32] = [0x3584E4, 0x2EC7B6, 0xFF7800, isDark ? 0xC061CB : 0x9141AC, 0xE01B24, 0x986A44]
        return index.map { Ink(colors[$0 % colors.count]) } ?? quietText.opacity(0.75)
    }

    func note(_ tone: WorkdayInsightNote.Tone, _ scheme: DensityColorScheme) -> Ink {
        switch tone {
        case .warning: warning
        case .positive: density(.dense, scheme)
        case .neutral: quietText
        }
    }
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
