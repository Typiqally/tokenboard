import AppKit
import SwiftUI
import TokenboardAppLogic
import TokenboardCore

extension DensityColorScheme {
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

    /// A small trickle → peak swatch for the menu item, drawn in the menu's appearance.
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
