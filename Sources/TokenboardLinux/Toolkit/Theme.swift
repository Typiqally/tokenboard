import CGtk
import TokenboardAppLogic
import TokenboardCore

/// The window's colours, light or dark. The one place they are written; the style sheet and the drawings read them.
struct Palette: Equatable {
    let isDark: Bool

    private var ink: Ink { isDark ? Ink(0xFFFFFF) : Ink(0x000006) }

    var window: Ink { isDark ? Ink(0x222226) : Ink(0xFAFAFB) }
    var popover: Ink { isDark ? Ink(0x36363A) : Ink(0xFFFFFF) }
    var text: Ink { ink.opacity(isDark ? 0.92 : 0.86) }
    var quietText: Ink { ink.opacity(isDark ? 0.68 : 0.66) }
    var line: Ink { ink.opacity(isDark ? 0.11 : 0.12) }
    var hover: Ink { ink.opacity(isDark ? 0.07 : 0.05) }
    var press: Ink { ink.opacity(isDark ? 0.12 : 0.09) }
    /// Bars that are not the one in question.
    var dim: Ink { ink.opacity(isDark ? 0.22 : 0.2) }
    var added: Ink { isDark ? Ink(0x57E389) : Ink(0x136029) }
    var removed: Ink { isDark ? Ink(0xFFA348) : Ink(0x8A3E00) }
    var warning: Ink { isDark ? Ink(0xFFA348) : Ink(0xB35300) }
    /// The one button that leads on, and a switch that is on; white stands on both.
    var accent: Ink { Ink(0x1C71D8) }
    var focus: Ink { isDark ? Ink(0x78AEED) : Ink(0x1C71D8) }

    /// `nil`, ungraded time, stays neutral in every scheme.
    func density(_ tier: WorkDensityTier?, _ scheme: DensityColorScheme) -> Ink {
        guard let tier else { return ink.opacity(0.55) }
        return Ink((isDark ? scheme.darkRamp : scheme.lightRamp)[tier.rawValue])
    }

    func gradient(_ runs: [WorkdayDensityRun], _ scheme: DensityColorScheme) -> [(fraction: Double, ink: Ink)] {
        WorkdayDensityRun.gradientStops(runs).map { ($0.fraction, density($0.tier, scheme)) }
    }

    /// One colour per slot of `WorkdayPopoverPresentation.projectColorSlotCount`.
    func project(_ index: Int?) -> Ink {
        let colors: [UInt32] = [0x3584E4, 0x2EC7B6, 0xFF7800, isDark ? 0xC061CB : 0x9141AC, 0xE01B24, 0x986A44]
        return index.map { Ink(colors[$0 % colors.count]) } ?? ink.opacity(0.55)
    }
}

/// The style sheet and the colours in use, following the desktop's choice of light or dark.
@MainActor
final class Theme {
    private(set) var palette = Palette(isDark: false)
    var densityColors = DensityColorScheme.default
    private let provider = gtk_css_provider_new()!

    init() {
        gtk_style_context_add_provider_for_display(
            gdk_display_get_default(), tb_style_provider(provider), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION)
        )
        apply(isDark: false)
    }

    func apply(isDark: Bool) {
        palette = Palette(isDark: isDark)
        // For what the toolkit draws itself, such as the folder picker.
        tb_prefer_dark(isDark ? 1 : 0)
        gtk_css_provider_load_from_string(provider, Self.styleSheet(palette))
    }

    /// Sizes follow the desktop's font: 14 px on most, larger where the user asked for larger text.
    static func styleSheet(_ palette: Palette) -> String {
        """
        window.tokenboard { background: \(palette.window.css); color: \(palette.text.css); }
        window.tokenboard.csd { border-radius: 15px; }
        .tokenboard windowhandle.titlebar { background: none; border: none; box-shadow: none; padding: 0; min-height: 0; }
        .tokenboard .bar { min-height: 47px; padding: 0 7px; }
        .tokenboard label { font-feature-settings: "tnum"; }
        .title { font-weight: 700; }
        .quiet { color: \(palette.quietText.css); }
        .caption { font-size: 0.86em; }
        .added { color: \(palette.added.css); }
        .removed { color: \(palette.removed.css); }
        .warning { color: \(palette.warning.css); }
        .hero { font-size: 3.7em; font-weight: 700; letter-spacing: -0.035em; margin: -6px 0 -2px -2px; }
        .headline { font-size: 1.8em; font-weight: 700; letter-spacing: -0.02em; }
        .stat { font-size: 1.2em; font-weight: 700; }
        .strong { font-weight: 600; }
        .changed { text-decoration: underline; }
        .faded { opacity: 0.45; }
        .inset { padding: 0 20px; }
        .page { padding: 6px 20px 12px; }
        .topics { margin: 10px 8px 12px; }
        .hairline { min-height: 1px; margin: 0 12px 8px; background: \(palette.line.css); }
        .tokenboard button { min-height: 0; min-width: 0; padding: 0; border: none; box-shadow: none; outline-offset: -2px;
            background: none; color: inherit; font-weight: inherit; text-shadow: none; -gtk-icon-shadow: none; }
        .tokenboard button:focus-visible { outline: 2px solid \(palette.focus.css); }
        .tokenboard button:disabled { opacity: 0.35; }
        .tokenboard button.icon, .tokenboard menubutton > button { min-width: 34px; min-height: 34px; border-radius: 9px; }
        .tokenboard button.line { padding: 0 12px; min-height: 42px; border-radius: 9px; }
        .tokenboard button.day { margin: 8px 8px 0; padding: 14px 12px 10px; border-radius: 12px; }
        .tokenboard button.weekday { border-radius: 6px; }
        .tokenboard button.pill { padding: 0 14px; min-height: 28px; border-radius: 14px; font-weight: 600;
            background: \(palette.press.css); }
        .tokenboard button.icon:hover, .tokenboard menubutton > button:hover, .tokenboard menubutton > button:checked,
        .tokenboard button.pill:hover { background: \(palette.press.css); }
        .tokenboard button.line:hover, .tokenboard button.day:hover { background: \(palette.hover.css); }
        .tokenboard button.line:active, .tokenboard button.day:active, .tokenboard button.icon:active,
        .tokenboard button.pill:active { background: \(palette.dim.css); }
        .tokenboard button.go { min-height: 44px; margin: 12px 20px 0; border-radius: 12px; font-weight: 700;
            background: \(palette.accent.css); color: white; outline-offset: 2px; }
        .tokenboard button.go:hover { background: #1a65c1; }
        .tokenboard button.go:active { background: #1758a8; }
        .tokenboard button.go:disabled { opacity: 1; background: \(palette.press.css); color: \(palette.quietText.css); }
        .intro { padding: 6px 20px 14px; }
        .tools { padding: 0 8px; }
        .tools .hairline { margin: 8px 12px; }
        .tool { padding: 6px 12px; min-height: 40px; border-radius: 9px; }
        .tool:hover { background: \(palette.hover.css); }
        .tokenboard menubutton.choose > button { padding: 0 12px; min-height: 44px; border-radius: 9px; }
        .tokenboard menubutton.choose > button:hover { background: \(palette.hover.css); }
        .tokenboard switch { min-width: 42px; min-height: 24px; padding: 0; border: none; border-radius: 12px; box-shadow: none;
            background: \(palette.dim.css); outline-offset: 2px; }
        .tokenboard switch:checked { background: \(palette.accent.css); }
        .tokenboard switch:focus-visible { outline: 2px solid \(palette.focus.css); }
        .tokenboard switch > image { color: transparent; }
        .tokenboard switch > slider { min-width: 18px; min-height: 18px; margin: 3px; border: none; border-radius: 9px;
            background: white; box-shadow: 0 1px 2px rgba(0,0,0,0.3); }
        .problem { padding: 10px 12px 0; }
        .foot { margin: 12px 20px 20px; }
        .recovery { padding: 6px 20px 20px; }
        .recovery .fact { margin-top: 14px; }
        .tokenboard .recovery button.go { margin: 14px 0 0; }
        .recovery .others { margin-top: 12px; }
        .tokenboard .recovery button.pill { min-height: 32px; border-radius: 16px; }
        .tokenboard windowcontrols > button { min-width: 26px; min-height: 26px; margin: 0 4px 0 3px; padding: 0; }
        .tokenboard windowcontrols > button > image { min-width: 26px; min-height: 26px; padding: 0; border-radius: 13px;
            background: \(palette.press.css); }
        .tokenboard windowcontrols > button:hover > image { background: \(palette.dim.css); }
        .tokenboard popover.menu > contents { border-radius: 14px; background: \(palette.popover.css);
            color: \(palette.text.css); }
        """
    }
}
