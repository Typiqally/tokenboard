import Foundation
import TokenboardAppLogic
import XCTest

final class LookTests: XCTestCase {
    /// WCAG's 4.5 for text and 3 for marks, also on a row the pointer is on.
    func testEveryColourCanBeReadOnWhatItStandsOn() {
        for palette in [LookPalette.light, .dark] {
            let surface = Solid(palette.surface), name = palette.isDark ? "dark" : "light"
            for (background, state) in [(surface, "still"), (surface.under(palette.hover), "hovered")] {
                for (color, use) in [
                    (palette.text, "text"), (palette.quietText, "quiet"), (palette.added, "added"),
                    (palette.removed, "removed"), (palette.warning, "warning"),
                ] {
                    XCTAssertGreaterThanOrEqual(background.under(color).contrast(background), 4.5, "\(name) \(use) \(state)")
                }
            }
            for (color, use) in [(palette.warningMark, "mark"), (palette.accent, "accent"), (palette.focus, "focus")] {
                XCTAssertGreaterThanOrEqual(Solid(color).contrast(surface), 3, "\(name) \(use)")
            }
            for index in 0..<6 {
                XCTAssertGreaterThanOrEqual(Solid(palette.project(index)).contrast(surface), 3, "\(name) project \(index)")
            }
            XCTAssertGreaterThanOrEqual(Solid(palette.onAccent).contrast(Solid(palette.accent)), 4.5, name)
        }
    }

    func testEveryProjectSlotHasItsOwnColour() {
        let slots = WorkdayPopoverPresentation.projectColorSlotCount
        for palette in [LookPalette.light, .dark] {
            XCTAssertEqual(Set((0..<slots).map { palette.project($0).hex }).count, slots)
            XCTAssertEqual(palette.project(slots), palette.project(0))
            XCTAssertEqual(palette.project(nil), palette.noProject)
        }
    }

    /// The Windows app reads path data itself and knows these commands, absolute only here.
    func testIconsUseOnlyWhatBothAppsCanDraw() {
        for icon in LookIcon.allCases {
            XCTAssertFalse(icon.shapes.isEmpty, "\(icon)")
            for shape in icon.shapes {
                let path = switch shape {
                case let .line(path), let .filled(path), let .dots(path, _): path
                }
                XCTAssertNotNil(path.wholeMatch(of: /M[MLHVCAZ0-9 .\-]+/), "\(icon): \(path)")
            }
        }
    }

    func testTheBundledFontsAreThoseTheTextsAskFor() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Fonts")
        let found = try FileManager.default.contentsOfDirectory(atPath: folder.standardizedFileURL.path)
        XCTAssertEqual(Set(found), Set(LookFonts.files + ["LICENSE.txt"]))
        let weights = Set(LookText.allCases.map(\.font).filter { !$0.isDisplay }.map(\.weight))
        XCTAssertEqual(weights, [400, 500, 600])
        XCTAssertEqual(Set(LookText.allCases.map(\.font).filter(\.isDisplay).map(\.weight)), [600])
    }
}

/// A colour as the screen shows it.
private struct Solid {
    let channels: [Double]

    init(_ color: LookPalette.Color) {
        channels = [16, 8, 0].map { (shift: UInt32) -> Double in Double((color.hex >> shift) & 0xFF) / 255 }
    }

    private init(channels: [Double]) { self.channels = channels }

    func under(_ color: LookPalette.Color) -> Solid {
        let above = Solid(color).channels
        return Solid(channels: channels.indices.map { index -> Double in
            channels[index] * (1 - color.opacity) + above[index] * color.opacity
        })
    }

    private var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(channels[0]) + 0.7152 * linear(channels[1]) + 0.0722 * linear(channels[2])
    }

    func contrast(_ other: Solid) -> Double {
        (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
    }
}
