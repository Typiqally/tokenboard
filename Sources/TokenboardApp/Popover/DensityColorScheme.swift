import AppKit
import SwiftUI
import TokenboardCore

/// The colours the popover draws work density in, chosen in ⚙︎ → Density Colors.
///
/// Every scheme keeps lightness monotone with density (rising on dark backgrounds, falling on light ones), so the
/// tiers read in order without hue, and each appearance is validated for step separation (OKLCH ΔL ≥ 0.06) and a
/// light end of at least 2:1 against the popover. Aurora and Ember span hues on purpose; Ocean and Graphite are
/// one-hue ramps.
enum DensityColorScheme: String, CaseIterable, Sendable {
    case aurora
    case ember
    case ocean
    case graphite

    static let `default` = DensityColorScheme.aurora

    var title: String {
        switch self {
        case .aurora: "Aurora"
        case .ember: "Ember"
        case .ocean: "Ocean"
        case .graphite: "Graphite"
        }
    }

    /// sRGB hex per tier, light → steady → dense.
    private var darkRamp: [UInt32] {
        switch self {
        case .aurora: [0x4A5AA8, 0x1F9E96, 0xA6E05A]
        case .ember: [0x7A3F9C, 0xD0507F, 0xF5B04E]
        case .ocean: [0x36589A, 0x4A8FE0, 0xA6D1FF]
        case .graphite: [0x5E5E63, 0x98989E, 0xECECF0]
        }
    }

    private var lightRamp: [UInt32] {
        switch self {
        case .aurora: [0x9AA5DF, 0x2AA79F, 0x3B7410]
        case .ember: [0xBF7FCC, 0xC0406F, 0x8A4500]
        case .ocean: [0x85A9DE, 0x3F75C4, 0x173F7A]
        case .graphite: [0xA6A6AB, 0x6E6E73, 0x2C2C2E]
        }
    }

    /// The tier's colour for the current appearance; `nil` (ungraded time) stays neutral in every scheme.
    func nsColor(_ tier: WorkDensityTier?) -> NSColor {
        guard let tier else { return NSColor.labelColor.withAlphaComponent(0.55) }
        let dark = darkRamp[tier.rawValue]
        let light = lightRamp[tier.rawValue]
        return NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
    }

    func color(_ tier: WorkDensityTier?) -> Color { Color(nsColor: nsColor(tier)) }

    /// The runs as gradient stops, each tier blending into the next over a short stretch instead of a hard edge.
    func gradient(_ runs: [WorkdayDensityRun]) -> Gradient {
        guard !runs.isEmpty else { return Gradient(colors: [color(nil)]) }
        var stops: [Gradient.Stop] = []
        for (index, run) in runs.enumerated() {
            let width = run.endFraction - run.startFraction
            let leading = index == 0
                ? 0
                : min(0.04, width / 3, (runs[index - 1].endFraction - runs[index - 1].startFraction) / 3)
            let trailing = index == runs.count - 1
                ? 0
                : min(0.04, width / 3, (runs[index + 1].endFraction - runs[index + 1].startFraction) / 3)
            stops.append(Gradient.Stop(color: color(run.tier), location: run.startFraction + leading))
            stops.append(Gradient.Stop(color: color(run.tier), location: run.endFraction - trailing))
        }
        return Gradient(stops: stops)
    }

    /// A small light → dense swatch for the menu item, drawn in the menu's appearance.
    var swatch: NSImage {
        let tiers = WorkDensityTier.allCases
        let size = NSSize(width: 30, height: 10)
        let image = NSImage(size: size, flipped: false) { rect in
            let width = rect.width / CGFloat(tiers.count)
            for (index, tier) in tiers.enumerated() {
                nsColor(tier).setFill()
                NSRect(x: CGFloat(index) * width, y: 0, width: width, height: rect.height).fill()
            }
            return true
        }
        image.accessibilityDescription = "\(title) colours"
        return image
    }
}

private struct DensityColorSchemeKey: EnvironmentKey {
    static let defaultValue = DensityColorScheme.default
}

extension EnvironmentValues {
    var densityColorScheme: DensityColorScheme {
        get { self[DensityColorSchemeKey.self] }
        set { self[DensityColorSchemeKey.self] = newValue }
    }
}
