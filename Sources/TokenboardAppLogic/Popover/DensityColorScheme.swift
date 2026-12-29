import TokenboardCore

/// The colours the popover draws work density in, chosen in ⚙︎ → Density Colors.
///
/// Every scheme keeps lightness monotone with density (rising on dark backgrounds, falling on light ones), so the
/// five tiers read in order without hue. Each appearance's ramp is spread from the scheme's hues over evenly spaced
/// OKLCH lightness steps (dark 0.475 → 0.885, light 0.69 → 0.32) and validated for step separation (ΔL ≥ 0.085)
/// and a light end of at least 2:1 against the popover (dark `#2B2B2D`, light `#E8E8E8` or lighter). Aurora and
/// Ember span hues on purpose; Ocean and Graphite are one-hue ramps.
package enum DensityColorScheme: String, CaseIterable, Sendable {
    case aurora
    case ember
    case ocean
    case graphite

    package static let `default` = DensityColorScheme.aurora

    package var title: String {
        switch self {
        case .aurora: "Aurora"
        case .ember: "Ember"
        case .ocean: "Ocean"
        case .graphite: "Graphite"
        }
    }

    /// sRGB hex per tier, trickle → light → steady → dense → peak.
    package var darkRamp: [UInt32] {
        switch self {
        case .aurora: [0x4A5891, 0x1F7FAD, 0x2DA69E, 0x5ACD8A, 0xB2F062]
        case .ember: [0x71478B, 0xA84F9B, 0xE05F8D, 0xFF9067, 0xFED096]
        case .ocean: [0x415B8D, 0x4876BB, 0x4F94E6, 0x80B7F5, 0xBEDDFE]
        case .graphite: [0x5C5C5F, 0x75757A, 0x919197, 0xB2B2B7, 0xD9D9DD]
        }
    }

    package var lightRamp: [UInt32] {
        switch self {
        case .aurora: [0x9199C1, 0x4D89AE, 0x027871, 0x005C39, 0x1A3D01]
        case .ember: [0xB589BE, 0xB3609C, 0xAF2F61, 0x892415, 0x502601]
        case .ocean: [0x849DC2, 0x5C83BC, 0x3166B4, 0x1D4B8E, 0x073069]
        case .graphite: [0x9B9B9E, 0x818186, 0x67676C, 0x4D4D50, 0x333335]
        }
    }
}
