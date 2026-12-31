/// The look the Linux and Windows apps share: the sizes, texts and colours of the Mac app, whose own come from AppKit.
/// Each app draws them with what its system has, and keeps the system's menus, dialogs, window corners and choices for
/// larger text and high contrast. Lengths are points at the user's text size.
package enum Look {
    package static let width = 350.0
    /// Of everything that is not in a row, from the window's edges.
    package static let inset = 20.0
    /// Between a row's edge and its content, so a hovered row reaches past the text column.
    package static let rowInset = 10.0
    package static let rowRadius = 10.0
    package static let topicRowHeight = 40.0
    package static let headerHeight = 46.0
    package static let iconButtonSize = 26.0
    package static let iconButtonRadius = 7.0
    package static let pillHeight = 26.0

    /// Between the groups of a page, the facts in one, and the rows of a list.
    package static let groupSpacing = 20.0
    package static let factSpacing = 10.0
    package static let rowSpacing = 8.0

    package static let timelineHeight = 56.0
    /// The now marker reaches this far above the highest ridge.
    package static let markerRise = 4.0
    package static let densityBarHeight = 4.0
    package static let weekBarHeight = 64.0
    package static let weekBarRadius = 6.0
    package static let meterHeight = 12.0
    package static let iconSize = 16.0
    package static let logoSize = 15.0
}

/// Every text has one of these.
package enum LookText: CaseIterable, Sendable {
    /// The front page's number, and that of the other pages.
    case hero, headline
    /// A number among others.
    case stat
    case title, body
    /// A line of explanation, and the words on a small button.
    case note, action
    case small, smallMedium, smallStrong

    package struct Font: Equatable, Sendable {
        package let size: Double
        package let lineHeight: Double
        package let weight: Int
        /// Between letters, as a part of the size.
        package let tracking: Double
        /// Drawn for large numbers.
        package let isDisplay: Bool

        /// From the top of a line to what its letters stand on: they are in the middle of it.
        package var baseline: Double { (lineHeight + size * LookFonts.letterHeight) / 2 }
    }

    package var font: Font {
        switch self {
        case .hero: Font(size: 54.3, lineHeight: 67, weight: 600, tracking: -0.03, isDisplay: true)
        case .headline: Font(size: 25.2, lineHeight: 30, weight: 600, tracking: -0.03, isDisplay: true)
        case .stat: Font(size: 16, lineHeight: 20, weight: 600, tracking: -0.005, isDisplay: false)
        case .title: Self.text(13, 16, 600)
        case .body: Self.text(13, 16, 400)
        case .note: Self.text(12, 16, 400)
        case .action: Self.text(12, 16, 500)
        case .small: Self.text(11, 14, 400)
        case .smallMedium: Self.text(11, 14, 500)
        case .smallStrong: Self.text(11, 14, 600)
        }
    }

    private static func text(_ size: Double, _ lineHeight: Double, _ weight: Int) -> Font {
        Font(size: size, lineHeight: lineHeight, weight: weight, tracking: -0.005, isDisplay: false)
    }
}

/// The files in Resources/Fonts, cut out of Inter by Scripts/generate-fonts.py.
package enum LookFonts {
    package static let files = [
        "TokenboardSans-Regular.ttf", "TokenboardSans-Medium.ttf", "TokenboardSans-SemiBold.ttf",
        "TokenboardDisplay-SemiBold.ttf",
    ]
    package static let textFamily = "Tokenboard Sans"
    package static let displayFamily = "Tokenboard Display"
    /// What its letters reach above the line and below it, less what they leave below, as a part of the size.
    static let letterHeight = 0.7275
}
