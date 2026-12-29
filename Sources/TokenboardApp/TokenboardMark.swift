import AppKit

/// The Tokenboard dial: a quiet ring with an arc on it. The only place its geometry lives; the menu bar glyph,
/// consent preview, Discord assets and app icon all draw from here. The brand mark's arc is three quarters; the menu
/// bar's follows the day.
enum TokenboardMark {
    static let tileColor = NSColor(srgbRed: 0xF4 / 255, green: 0xF3 / 255, blue: 0xEF / 255, alpha: 1)
    static let inkColor = NSColor(srgbRed: 0x1D / 255, green: 0x1F / 255, blue: 0x24 / 255, alpha: 1)

    /// The arc of the brand mark: the app icon, the consent preview and the still Discord image.
    static let brandProgress = 0.75

    /// An 18 × 18 pt template glyph for the menu bar, filled clockwise from twelve o'clock.
    static func menuBarImage(progress: Double) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            drawDial(in: rect, radius: 6.5, lineWidth: 2.2, ink: .black, trackAlpha: 0.35, progress: progress)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Tokenboard"
        return image
    }

    /// The macOS app icon grid places an 824 px body inside a 1024 px canvas.
    static let appIconInsetFraction: CGFloat = 100 / 1024

    /// The full-colour rounded tile used for the app icon, Discord asset and consent preview.
    /// `insetFraction` leaves a transparent margin, as the macOS app icon grid expects.
    static func tileImage(
        pixels: Int,
        insetFraction: CGFloat = 0,
        progress: Double = brandProgress
    ) -> NSImage {
        let side = CGFloat(pixels)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { canvas in
            let rect = canvas.insetBy(dx: canvas.width * insetFraction, dy: canvas.height * insetFraction)
            let scale = rect.width / 64
            let tile = NSBezierPath(
                roundedRect: rect,
                xRadius: 14 * scale,
                yRadius: 14 * scale
            )
            tileColor.setFill()
            tile.fill()
            drawDial(in: rect, radius: 17 * scale, lineWidth: 6 * scale, ink: inkColor, trackAlpha: 0.18, progress: progress)
            return true
        }
    }

    static func pngData(
        pixels: Int,
        insetFraction: CGFloat = 0,
        progress: Double = brandProgress
    ) -> Data? {
        let image = tileImage(pixels: pixels, insetFraction: insetFraction, progress: progress)
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        representation.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return representation.representation(using: .png, properties: [:])
    }

    private static func drawDial(
        in rect: NSRect,
        radius: CGFloat,
        lineWidth: CGFloat,
        ink: NSColor,
        trackAlpha: CGFloat,
        progress: Double
    ) {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = lineWidth
        ink.withAlphaComponent(trackAlpha).setStroke()
        track.stroke()

        let sweep = arcDegrees(progress: progress, radius: radius, lineWidth: lineWidth)
        guard sweep > 0 else { return }
        // From twelve o'clock, clockwise.
        let arc = NSBezierPath()
        if sweep >= 360 {
            arc.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        } else {
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - sweep, clockwise: true)
        }
        arc.lineWidth = lineWidth
        arc.lineCapStyle = .round
        ink.setStroke()
        arc.stroke()
    }

    /// The arc's length. The round caps reach past both ends, so a nearly full dial stops short of closing: only a
    /// full one is a closed ring.
    static func arcDegrees(progress: Double, radius: CGFloat, lineWidth: CGFloat) -> CGFloat {
        guard progress > 0 else { return 0 }
        guard progress < 1 else { return 360 }
        let capDegrees = lineWidth / 2 / radius * 180 / .pi
        return min(360 * progress, 360 - 3 * capDegrees)
    }
}
