import CGtk
import Foundation
import TokenboardAppLogic
import TokenboardCore

/// The shared colours, light or dark, as the style sheet and the drawings use them.
struct Palette: Equatable {
    let isDark: Bool
    private var look: LookPalette { .of(isDark: isDark) }

    var window: Ink { Ink(look.surface) }
    /// Behind the desktop's own menus.
    var popover: Ink { isDark ? Ink(0x2E2E32) : Ink(0xFFFFFF) }
    var text: Ink { Ink(look.text) }
    var quietText: Ink { Ink(look.quietText) }
    var line: Ink { Ink(look.line) }
    var hourLine: Ink { Ink(look.hourLine) }
    var hover: Ink { Ink(look.hover) }
    var press: Ink { Ink(look.press) }
    var pill: Ink { Ink(look.pill) }
    var pillHover: Ink { Ink(look.pillHover) }
    var track: Ink { Ink(look.track) }
    /// Bars that are not the one in question.
    var dim: Ink { Ink(look.dim) }
    var added: Ink { Ink(look.added) }
    var removed: Ink { Ink(look.removed) }
    var warning: Ink { Ink(look.warning) }
    var warningMark: Ink { Ink(look.warningMark) }
    var accent: Ink { Ink(look.accent) }
    var onAccent: Ink { Ink(look.onAccent) }
    var focus: Ink { Ink(look.focus) }

    /// `nil`, ungraded time, stays neutral in every scheme.
    func density(_ tier: WorkDensityTier?, _ scheme: DensityColorScheme) -> Ink {
        guard let tier else { return Ink(look.ungraded) }
        return Ink((isDark ? scheme.darkRamp : scheme.lightRamp)[tier.rawValue])
    }

    func gradient(_ runs: [WorkdayDensityRun], _ scheme: DensityColorScheme) -> [(fraction: Double, ink: Ink)] {
        WorkdayDensityRun.gradientStops(runs).map { ($0.fraction, density($0.tier, scheme)) }
    }

    func project(_ index: Int?) -> Ink { Ink(look.project(index)) }
}

extension Ink {
    init(_ color: LookPalette.Color) { self.init(color.hex, alpha: color.opacity) }
}

/// The fonts that come with the app. Only this program sees them; the desktop's own list stays as it is.
@MainActor
enum Fonts {
    private static var loaded: Set<String> = []

    /// Call before GTK draws any text. Without them, text takes the desktop's own font.
    static func load(from folder: URL) {
        for file in LookFonts.files {
            let path = folder.appending(path: file).path
            guard loaded.insert(path).inserted, FileManager.default.isReadableFile(atPath: path) else { continue }
            tb_add_font(path)
        }
    }
}

/// The style sheet and the colours in use, following the desktop's choices of light or dark and of larger text.
@MainActor
final class Theme {
    /// What desktops start with: 11 points.
    private static let usualFontPixels = 11.0 * 96 / 72

    private(set) var palette = Palette(isDark: false)
    var densityColors = DensityColorScheme.default
    /// How much larger the user wants text than usual. Never smaller: the design's smallest text is as small as it can be.
    private(set) var textScale = 1.0
    private let provider = gtk_css_provider_new()!

    init() {
        gtk_style_context_add_provider_for_display(
            gdk_display_get_default(), tb_style_provider(provider), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION)
        )
        if let settings = gtk_settings_get_default() {
            for property in ["gtk-font-name", "gtk-xft-dpi"] {
                connectNotify(UnsafeMutableRawPointer(settings), property) { [weak self] in
                    guard let self else { return }
                    apply(isDark: palette.isDark)
                }
            }
        }
        apply(isDark: false)
    }

    func apply(isDark: Bool) {
        palette = Palette(isDark: isDark)
        textScale = max(1, tb_font_pixels() / Self.usualFontPixels)
        // For what the toolkit draws itself, such as the folder picker.
        tb_prefer_dark(isDark ? 1 : 0)
        gtk_css_provider_load_from_string(provider, Self.styleSheet(palette, textScale: textScale))
    }

    /// Thousandths are enough, and keep a style sheet readable.
    private static func pixels(_ value: Double) -> String { "\((value * 1_000).rounded() / 1_000)px" }

    private static func font(_ text: LookText, _ scale: Double) -> String {
        let font = text.font
        let family = font.isDisplay ? LookFonts.displayFamily : LookFonts.textFamily
        return """
        font-family: "\(family)", sans-serif; font-size: \(pixels(font.size * scale)); \
        line-height: \(pixels(font.lineHeight * scale)); font-weight: \(font.weight); letter-spacing: \(font.tracking)em;
        """
    }

    static func styleSheet(_ palette: Palette, textScale scale: Double = 1) -> String {
        """
        window.tokenboard { background: \(palette.window.css); color: \(palette.text.css); \(font(.body, scale)) }
        window.tokenboard.csd { border-radius: 15px; }
        .tokenboard windowhandle.titlebar { background: none; border: none; box-shadow: none; padding: 0; min-height: 0; }
        .tokenboard .bar { min-height: \(pixels(Look.iconButtonSize)); padding: 12px 12px 8px; }
        .tokenboard .bar .quiet { margin-right: 8px; }
        .tokenboard .bar .title { padding: 0; }
        .tokenboard .screen { margin-left: 8px; }
        .tokenboard label { font-feature-settings: "tnum"; }
        .tokenboard .title { \(font(.title, scale)) }
        .tokenboard .small { \(font(.small, scale)) }
        .tokenboard .small.medium { \(font(.smallMedium, scale)) }
        .tokenboard .small.strong { \(font(.smallStrong, scale)) }
        .tokenboard .note { \(font(.note, scale)) }
        .tokenboard .stat { \(font(.stat, scale)) }
        .tokenboard .hero { \(font(.hero, scale)) margin: 1px 0 0 -2px; }
        .tokenboard .headline { \(font(.headline, scale)) margin-left: -1px; }
        .quiet { color: \(palette.quietText.css); }
        .added { color: \(palette.added.css); }
        .removed { color: \(palette.removed.css); }
        .warning { color: \(palette.warning.css); }
        .mark { color: \(palette.warningMark.css); }
        .changed { text-decoration: underline; }
        .faded { opacity: 0.4; }
        .inset { padding: 0 20px; }
        .nudge { margin-top: 4px; min-height: \(pixels(Look.pillHeight)); }
        .page { padding: 8px 20px 20px; }
        .topics { margin: 0 10px 10px; }
        .hairline { min-height: 1px; margin: 12px 10px 6px; background: \(palette.line.css); }
        .scale-name { margin-top: 5px; }
        .scale-value { margin-top: 1px; }
        .cell-value { margin-top: 4px; }
        .cell-detail { margin-top: 2px; }
        .cell-peak { margin: 4px 0 6px; }
        .tokenboard button { min-height: 0; min-width: 0; padding: 0; border: none; box-shadow: none; outline-offset: -2px;
            background: none; color: inherit; font-weight: inherit; text-shadow: none; -gtk-icon-shadow: none; }
        .tokenboard button:focus-visible { outline: 2px solid \(palette.focus.css); }
        .tokenboard button:disabled { opacity: 0.4; }
        .tokenboard button.icon, .tokenboard menubutton > button { min-width: \(pixels(Look.iconButtonSize));
            min-height: \(pixels(Look.iconButtonSize)); border-radius: \(pixels(Look.iconButtonRadius));
            color: \(palette.quietText.css); }
        .tokenboard button.line { padding: 0 10px; min-height: \(pixels(Look.topicRowHeight));
            border-radius: \(pixels(Look.rowRadius)); }
        .tokenboard button.day { margin: 10px 10px 0; padding: 8px 10px 12px; border-radius: \(pixels(Look.rowRadius)); }
        .tokenboard button.weekday { border-radius: \(pixels(Look.weekBarRadius)); }
        .tokenboard button.pill { padding: 0 11px; min-height: \(pixels(Look.pillHeight)); border-radius: 13px;
            background: \(palette.pill.css); outline-offset: 2px; \(font(.action, scale)) }
        .tokenboard button.pill:hover { background: \(palette.pillHover.css); }
        .tokenboard button.icon:hover, .tokenboard menubutton > button:hover, .tokenboard menubutton > button:checked,
        .tokenboard button.line:hover, .tokenboard button.day:hover { background: \(palette.hover.css); }
        .tokenboard button.line:active, .tokenboard button.day:active, .tokenboard button.icon:active
            { background: \(palette.press.css); }
        .tokenboard button.pill:active { background: \(palette.dim.css); }
        .tokenboard button.go { min-height: 44px; margin: 12px 20px 0; border-radius: 12px;
            background: \(palette.accent.css); color: \(palette.onAccent.css); outline-offset: 2px; \(font(.title, scale)) }
        .tokenboard button.go:hover { background: \(palette.accent.shaded(0.92).css); }
        .tokenboard button.go:active { background: \(palette.accent.shaded(0.84).css); }
        .tokenboard button.go:disabled { opacity: 1; background: \(palette.pill.css); color: \(palette.quietText.css); }
        .intro { padding: 8px 20px 14px; }
        .tools { padding: 0 10px; }
        .tools .hairline { margin: 8px 10px; }
        .tool { padding: 6px 10px; min-height: 40px; border-radius: \(pixels(Look.rowRadius)); }
        .tool:hover { background: \(palette.hover.css); }
        .tokenboard menubutton.choose > button { padding: 0 10px; min-height: 44px; border-radius: \(pixels(Look.rowRadius));
            color: inherit; }
        .tokenboard switch { min-width: 42px; min-height: 24px; padding: 0; border: none; border-radius: 12px; box-shadow: none;
            background: \(palette.dim.css); outline-offset: 2px; }
        .tokenboard switch:checked { background: \(palette.accent.css); }
        .tokenboard switch:focus-visible { outline: 2px solid \(palette.focus.css); }
        .tokenboard switch > image { color: transparent; }
        .tokenboard switch > slider { min-width: 18px; min-height: 18px; margin: 3px; border: none; border-radius: 9px;
            background: white; box-shadow: 0 1px 2px rgba(0,0,0,0.3); }
        .problem { padding: 10px 10px 0; }
        .foot { margin: 12px 20px 20px; }
        .recovery { padding: 8px 20px 20px; }
        .recovery .fact { margin-top: 14px; }
        .tokenboard .recovery button.go { margin: 14px 0 0; }
        .recovery .others { margin-top: 12px; }
        .tokenboard .recovery button.pill { min-height: 32px; border-radius: 16px; }
        .tokenboard windowcontrols > button { min-width: 26px; min-height: 26px; margin: 0 0 0 4px; padding: 0; }
        .tokenboard windowcontrols > button > image { min-width: 26px; min-height: 26px; padding: 0; border-radius: 13px;
            background: \(palette.pill.css); }
        .tokenboard windowcontrols > button:hover > image { background: \(palette.pillHover.css); }
        .tokenboard popover.menu { font-family: initial; font-size: initial; font-weight: initial; line-height: initial;
            letter-spacing: initial; }
        .tokenboard popover.menu > contents { border-radius: 14px; background: \(palette.popover.css);
            color: \(palette.text.css); }
        """
    }
}
