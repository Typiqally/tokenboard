import Foundation
import TokenboardCore

/// The outline of one focus block on the timeline: it climbs from the hour line, and the denser the work, the higher.
package struct WorkdayRidge: Equatable, Sendable {
    package struct Point: Equatable, Sendable {
        package let x: Double
        /// 0 on the hour line, 1 at the top.
        package let height: Double
    }

    /// Narrower blocks are widened to this, or a few minutes of work would be hard to see.
    package static let minimumWidth = 5.0
    /// How far a block takes to climb from the line and to come back down.
    private static let slope = 7.0
    /// The levels melt into each other over a few points, as their colours do.
    private static let softness = 3.0

    /// Left to right, about one per point of width; the first and the last lie on the line.
    package let points: [Point]
    package var start: Double { points[0].x }
    package var end: Double { points[points.count - 1].x }

    /// A block without grades has no known pace, so it takes the middle level throughout.
    package static func height(_ tier: WorkDensityTier?) -> Double {
        switch tier {
        case .trickle: 0.21
        case .light: 0.39
        case .steady, nil: 0.59
        case .dense: 0.79
        case .peak: 1
        }
    }

    /// - Parameter width: the whole timeline's width in points.
    package init(block: WorkdayTimelineBlock, width: Double) {
        let blockWidth = max(Self.minimumWidth, width * (block.endFraction - block.startFraction))
        let start = max(0, min(width * block.startFraction, width - blockWidth))
        let count = max(10, Int(blockWidth.rounded()))
        let levels = (0...count).map { Self.level(block.density, at: Double($0) / Double(count)) }
        let slope = min(Self.slope, blockWidth / 2)
        let reach = Int(Self.softness * 3)
        let weights = (-reach...reach).map { exp(-Double($0 * $0) / (2 * Self.softness * Self.softness)) }
        let total = weights.reduce(0, +)

        points = (0...count).map { index in
            let blended = weights.enumerated().reduce(0.0) { sum, weight in
                sum + levels[min(count, max(0, index + weight.offset - reach))] * weight.element
            } / total
            // A quarter circle at both ends: steep off the line, level at the top.
            let fromEnd = Double(min(index, count - index)) / Double(count) * blockWidth
            let climb = min(1, fromEnd / slope)
            return Point(
                x: start + blockWidth * Double(index) / Double(count),
                height: blended * (1 - (1 - climb) * (1 - climb)).squareRoot()
            )
        }
    }

    private static func level(_ density: [WorkdayDensityRun], at fraction: Double) -> Double {
        height((density.first { fraction < $0.endFraction } ?? density.last)?.tier)
    }
}
