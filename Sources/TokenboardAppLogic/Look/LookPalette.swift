/// The colours of the Linux and Windows apps, light or dark. Text that has a colour is darker than on the Mac in light
/// mode, where Apple's own green and orange are hard to read at this size.
package struct LookPalette: Equatable, Sendable {
    package struct Color: Equatable, Sendable {
        package let hex: UInt32
        package let opacity: Double

        package init(_ hex: UInt32, opacity: Double = 1) {
            self.hex = hex
            self.opacity = opacity
        }
    }

    package let isDark: Bool
    package let surface: Color
    package let text: Color
    package let quietText: Color
    /// Between parts, and the hour line below the day's ridges.
    package let line: Color
    package let hourLine: Color
    /// Behind what the pointer is on.
    package let hover: Color
    package let press: Color
    /// Small buttons that have a surface of their own.
    package let pill: Color
    package let pillHover: Color
    package let track: Color
    /// Bars that are not the one in question.
    package let dim: Color
    package let added: Color
    package let removed: Color
    /// Words, and the marks and pictures beside them.
    package let warning: Color
    package let warningMark: Color
    /// The one button that leads on, and a switch that is on; `onAccent` stands on both.
    package let accent: Color
    package let onAccent: Color
    package let focus: Color
    /// Time that has no grade.
    package let ungraded: Color
    package let noProject: Color
    private let projects: [Color]

    /// One colour per slot of `WorkdayPopoverPresentation.projectColorSlotCount`, in the Mac's order.
    package func project(_ index: Int?) -> Color {
        index.map { projects[$0 % projects.count] } ?? noProject
    }

    package static let light = LookPalette(
        isDark: false,
        surface: Color(0xF7F7F7), text: Color(0x404040), quietText: Color(0x646464),
        line: Color(0, opacity: 0.1), hourLine: Color(0, opacity: 0.14),
        hover: Color(0, opacity: 0.07), press: Color(0, opacity: 0.14),
        pill: Color(0, opacity: 0.12), pillHover: Color(0, opacity: 0.18),
        track: Color(0, opacity: 0.1), dim: Color(0, opacity: 0.2),
        added: Color(0x18722F), removed: Color(0xA34C00), warning: Color(0xA34C00), warningMark: Color(0xD96A00),
        accent: Color(0x0A66D8), onAccent: Color(0xFFFFFF), focus: Color(0x0A66D8),
        ungraded: Color(0, opacity: 0.42), noProject: Color(0, opacity: 0.5),
        projects: [0x0A78E8, 0x0098AB, 0xD96A00, 0xA034C9, 0xE0245E, 0x8F6B45].map { Color($0) }
    )

    package static let dark = LookPalette(
        isDark: true,
        surface: Color(0x1E1E1E), text: Color(0xECECEC), quietText: Color(0xA0A0A0),
        line: Color(0xFFFFFF, opacity: 0.1), hourLine: Color(0xFFFFFF, opacity: 0.14),
        hover: Color(0xFFFFFF, opacity: 0.07), press: Color(0xFFFFFF, opacity: 0.14),
        pill: Color(0xFFFFFF, opacity: 0.12), pillHover: Color(0xFFFFFF, opacity: 0.18),
        track: Color(0xFFFFFF, opacity: 0.1), dim: Color(0xFFFFFF, opacity: 0.24),
        added: Color(0x30D158), removed: Color(0xFF9230), warning: Color(0xFF9230), warningMark: Color(0xFF9230),
        accent: Color(0x1C71D8), onAccent: Color(0xFFFFFF), focus: Color(0x4C9DFF),
        ungraded: Color(0xFFFFFF, opacity: 0.42), noProject: Color(0xFFFFFF, opacity: 0.5),
        projects: [0x4C9DFF, 0x40C8E0, 0xFF9230, 0xC86BF0, 0xFF5C8A, 0xB59469].map { Color($0) }
    )

    package static func of(isDark: Bool) -> LookPalette { isDark ? dark : light }
}
