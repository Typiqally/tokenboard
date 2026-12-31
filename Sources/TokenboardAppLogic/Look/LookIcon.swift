/// The icons of the Linux and Windows apps: our own drawings with thin round lines, as Apple's symbols may not be used on
/// other systems. Every outline is SVG path data on a square of `side`, with the commands both apps can draw.
package enum LookIcon: CaseIterable, Sendable {
    case back, forward, refresh, settings
    case usage, projects, output, week
    case clock, cup, moon, flag, warning

    package static let side = 16.0

    package enum Shape: Equatable, Sendable {
        case line(String)
        /// Filled where an odd number of outlines overlap.
        case filled(String)
        /// Points as thick as this, on the same square.
        case dots(String, width: Double)
    }

    /// In points, whatever the icon's size, so small ones do not fade.
    package var lineWidth: Double {
        switch self {
        case .back, .forward: 1.3
        default: 1.05
        }
    }

    /// For what the shared code calls by Apple's names.
    package init(symbol: String) {
        self = switch symbol {
        case "cup.and.saucer": .cup
        case "moon": .moon
        case "flag": .flag
        default: .warning
        }
    }

    package var shapes: [Shape] {
        switch self {
        case .back: [.line("M10.6 1.8L4.4 8L10.6 14.2")]
        case .forward: [.line("M5.4 1.8L11.6 8L5.4 14.2")]
        case .refresh: [.line("M12.9 8.6A4.95 4.95 0 1 1 8 3.75H9.6M7.7 1.7L9.8 3.75L7.7 5.8")]
        case .settings: [.line(Self.gear), .line("M10.1 8A2.1 2.1 0 1 1 5.9 8A2.1 2.1 0 1 1 10.1 8Z")]
        case .usage: [.line("""
            M14.3 8A6.3 6.3 0 1 1 1.7 8A6.3 6.3 0 1 1 14.3 8Z\
            M9.9 6.3C9.6 5.6 8.9 5.2 8 5.2C6.9 5.2 6.1 5.75 6.1 6.6C6.1 8.55 10 7.55 10 9.55C10 10.35 9.15 10.9 8 10.9\
            C7 10.9 6.2 10.45 5.9 9.75M8 4.2V5.2M8 10.9V11.9
            """)]
        case .projects: [.line("""
            M1.3 11.9V4.1C1.3 3.35 1.8 2.9 2.5 2.9H5.4C5.8 2.9 6.05 3 6.35 3.25L6.95 3.75C7.2 3.95 7.45 4.05 7.8 4.05H13.5\
            C14.25 4.05 14.7 4.5 14.7 5.25V11.9C14.7 12.65 14.25 13.1 13.5 13.1H2.5C1.8 13.1 1.3 12.65 1.3 11.9Z\
            M1.4 6.5H14.6
            """)]
        case .output: [
            // The tick is a hole in the disc.
            .filled("""
            M5.45 4.7A2.35 2.35 0 1 1 .75 4.7A2.35 2.35 0 1 1 5.45 4.7Z\
            M1.79 5.09L2.54 5.89A.425 .425 0 0 0 3.19 5.86L4.49 4.16A.425 .425 0 0 0 3.81 3.64L2.82 4.94L2.41 4.51\
            A.425 .425 0 0 0 1.79 5.09Z
            """),
            .line("M4.95 11.3A1.85 1.85 0 1 1 1.25 11.3A1.85 1.85 0 1 1 4.95 11.3ZM8 4.7H14.7M8 11.3H14.7"),
        ]
        case .week: [
            .line("""
            M3.7 2.6H12.3A2 2 0 0 1 14.3 4.6V11.6A2 2 0 0 1 12.3 13.6H3.7A2 2 0 0 1 1.7 11.6V4.6A2 2 0 0 1 3.7 2.6Z\
            M1.8 5.6H14.2
            """),
            .dots("""
            M4.6 8.1H4.61M6.9 8.1H6.91M9.2 8.1H9.21M11.5 8.1H11.51M4.6 10.9H4.61M6.9 10.9H6.91M9.2 10.9H9.21M11.5 10.9H11.51
            """, width: 1.35),
        ]
        case .clock: [.line("M14.3 8A6.3 6.3 0 1 1 1.7 8A6.3 6.3 0 1 1 14.3 8ZM8 4.2V8H5.2")]
        case .cup: [.filled("""
            M2.2 4.4H11.8V5.1H12.9A2 2 0 0 1 12.9 9.1H11.4C10.9 10.5 9.6 11.3 8.1 11.3H5.9C3.7 11.3 2.2 9.7 2.2 7.4Z\
            M11.8 6.2V8H12.8A.9 .9 0 0 0 12.8 6.2Z\
            M1.5 12.2H12.5V12.5C12.5 13.1 12 13.5 11.4 13.5H2.6C2 13.5 1.5 13.1 1.5 12.5Z
            """)]
        case .moon: [.line("M13.6 9.9A6 6 0 1 1 6.1 2.4A4.9 4.9 0 0 0 13.6 9.9Z")]
        case .flag: [.line("""
            M3.4 14.4V2.3M3.4 3C5.2 2 6.8 2.1 8.3 2.8C9.8 3.5 11.2 3.6 13 2.8V9.2C11.2 10 9.8 9.9 8.3 9.2\
            C6.8 8.5 5.2 8.4 3.4 9.4
            """)]
        case .warning: [
            .line("""
            M7.05 2.55L1.55 12.1C1.1 12.9 1.6 13.8 2.5 13.8H13.5C14.4 13.8 14.9 12.9 14.45 12.1L8.95 2.55\
            C8.55 1.8 7.45 1.8 7.05 2.55ZM8 6.1V9.3
            """),
            .dots("M8 11.5H8.01", width: 1.5),
        ]
        }
    }

    /// Eight round teeth.
    private static let gear = """
    M6.74 3.06L6.95 1.48C7.65 1.26 8.35 1.26 9.05 1.48L9.26 3.06L10.6 3.61L11.86 2.65C12.52 2.99 13.01 3.48 13.35 4.14L12.39 5.4\
    L12.94 6.74L14.52 6.95C14.74 7.65 14.74 8.35 14.52 9.05L12.94 9.26L12.39 10.6L13.35 11.86C13.01 12.52 12.52 13.01 11.86 13.35L10.6 12.39\
    L9.26 12.94L9.05 14.52C8.35 14.74 7.65 14.74 6.95 14.52L6.74 12.94L5.4 12.39L4.14 13.35C3.48 13.01 2.99 12.52 2.65 11.86L3.61 10.6\
    L3.06 9.26L1.48 9.05C1.26 8.35 1.26 7.65 1.48 6.95L3.06 6.74L3.61 5.4L2.65 4.14C2.99 3.48 3.48 2.99 4.14 2.65L5.4 3.61Z
    """
}
