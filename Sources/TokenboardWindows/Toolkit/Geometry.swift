import CWindowsUI

/// Points, unless said otherwise.
typealias Rect = tbw_rect

extension tbw_rect: @retroactive Equatable {
    public static func == (left: tbw_rect, right: tbw_rect) -> Bool {
        left.x == right.x && left.y == right.y && left.width == right.width && left.height == right.height
    }

    static let zero = tbw_rect(x: 0, y: 0, width: 0, height: 0)

    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }

    func contains(_ x: Double, _ y: Double) -> Bool { x >= self.x && y >= self.y && x < maxX && y < maxY }

    /// Smaller by this much on each side.
    func inset(_ edges: Edges) -> Rect {
        Rect(
            x: x + edges.left, y: y + edges.top, width: max(0, width - edges.left - edges.right),
            height: max(0, height - edges.top - edges.bottom)
        )
    }

    func inset(_ distance: Double) -> Rect { inset(Edges(distance)) }

    func intersection(_ other: Rect) -> Rect {
        let left = max(x, other.x), top = max(y, other.y)
        return Rect(x: left, y: top, width: max(0, min(maxX, other.maxX) - left), height: max(0, min(maxY, other.maxY) - top))
    }
}

struct Size: Equatable {
    var width: Double
    var height: Double
}

struct Edges: Equatable {
    var top = 0.0
    var left = 0.0
    var bottom = 0.0
    var right = 0.0

    init(_ all: Double) { self.init(top: all, left: all, bottom: all, right: all) }

    init(horizontal: Double = 0, vertical: Double = 0) {
        self.init(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    var horizontal: Double { left + right }
    var vertical: Double { top + bottom }
}

/// A colour with its strength.
struct Ink: Equatable {
    var red: Float
    var green: Float
    var blue: Float
    var alpha: Float = 1

    init(_ rgb: UInt32, _ alpha: Double = 1) {
        red = Float(rgb >> 16 & 0xFF) / 255
        green = Float(rgb >> 8 & 0xFF) / 255
        blue = Float(rgb & 0xFF) / 255
        self.alpha = Float(alpha)
    }

    init(_ color: tbw_color) {
        red = color.red
        green = color.green
        blue = color.blue
        alpha = color.alpha
    }

    func opacity(_ opacity: Double) -> Ink {
        var ink = self
        ink.alpha *= Float(opacity)
        return ink
    }

    /// This colour with some of another laid over it.
    func mixed(with other: Ink, _ share: Double) -> Ink {
        let share = Float(share) * other.alpha
        var ink = self
        ink.red += (other.red - red) * share
        ink.green += (other.green - green) * share
        ink.blue += (other.blue - blue) * share
        return ink
    }

    var color: tbw_color { tbw_color(red: red, green: green, blue: blue, alpha: alpha) }
}
