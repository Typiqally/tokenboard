import Foundation
import TokenboardAppLogic

/// The tray's dial as pixels: a ring that fills with the day, drawn for the size and the colour of the taskbar.
enum DialPicture {
    /// - Returns: rows of BGRA. As Windows wants its icons, the color is not faded by the alpha beside it.
    static func pixels(progress: Double, size: Int, isDark: Bool) -> [UInt32] {
        pixels(size: size, isDark: isDark) { x, y in
            let distance = (x * x + y * y).squareRoot()
            // As thick as the strokes of Windows' own icons.
            guard distance <= 0.94, distance >= 0.62 else { return 0 }
            var turn = atan2(x, -y) / (2 * .pi)
            if turn < 0 { turn += 1 }
            return turn < progress ? 1 : 0.38
        }
    }

    /// An exclamation mark in the ring, while usage cannot be read.
    static func unavailable(size: Int, isDark: Bool) -> [UInt32] {
        pixels(size: size, isDark: isDark) { x, y in
            let distance = (x * x + y * y).squareRoot()
            if distance <= 0.94, distance >= 0.74 { return 1 }
            return abs(x) <= 0.12 && (y >= -0.5 && y <= 0.12 || y >= 0.3 && y <= 0.52) ? 1 : 0
        }
    }

    static func pixels(for symbol: StatusItemPresentation.Symbol, size: Int, isDark: Bool) -> [UInt32] {
        switch symbol {
        case let .dial(progress): pixels(progress: progress, size: size, isDark: isDark)
        case .system("hourglass"): pixels(progress: 0, size: size, isDark: isDark)
        case .system: unavailable(size: size, isDark: isDark)
        }
    }

    /// - Parameter strength: 0 to 1 for a point between -1 and 1, down and to the right.
    private static func pixels(size: Int, isDark: Bool, _ strength: (Double, Double) -> Double) -> [UInt32] {
        let samples = 4, color: UInt32 = isDark ? 0xFFFFFF : 0
        return (0..<size * size).map { index in
            var sum = 0.0
            for sample in 0..<samples * samples {
                let x = Double(index % size) + (Double(sample % samples) + 0.5) / Double(samples)
                let y = Double(index / size) + (Double(sample / samples) + 0.5) / Double(samples)
                sum += strength(2 * x / Double(size) - 1, 2 * y / Double(size) - 1)
            }
            let alpha = UInt32((sum / Double(samples * samples) * 255).rounded())
            return alpha == 0 ? 0 : alpha << 24 | color
        }
    }
}
