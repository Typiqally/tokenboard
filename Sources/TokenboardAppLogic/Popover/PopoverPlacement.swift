/// Where a popover stands beside the tray, for systems that leave it to the app. Everything counts from the top left of
/// all screens together, in the units the window is drawn in.
package struct PopoverPlacement: Equatable, Sendable {
    package struct Area: Equatable, Sendable {
        package let x: Int, y: Int, width: Int, height: Int
        package var maxX: Int { x + width }
        package var maxY: Int { y + height }

        package init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    package struct Point: Equatable, Sendable {
        package let x: Int, y: Int

        package init(x: Int, y: Int) {
            self.x = x
            self.y = y
        }
    }

    package enum Edge: CaseIterable, Sendable { case top, bottom, left, right }

    /// Between the popover and what it stands beside.
    package static let gap = 8

    /// The side of the screen the tray is on.
    package let edge: Edge
    /// The screen without its bars.
    private let free: Area
    /// The click on the tray; `nil` where it is not known, and then the bar's far end, where trays are.
    private let click: Point?

    /// - Parameters:
    ///   - pointer: counts only while it is on a bar. Elsewhere it is on a menu, or the keyboard was used.
    ///   - usualEdge: where the desktop has its tray, when the pointer does not tell.
    package init(screen: Area, free: Area, pointer: Point?, usualEdge: Edge) {
        self.free = free
        if let pointer, let edge = Self.bar(under: pointer, screen: screen, free: free) {
            self.edge = edge
            click = pointer
            return
        }
        click = nil
        let bars: [(edge: Edge, size: Int)] = [
            (.top, free.y - screen.y), (.bottom, screen.maxY - free.maxY),
            (.left, free.x - screen.x), (.right, screen.maxX - free.maxX),
        ]
        // Ubuntu's dock is wider than the bar that has the tray, so the usual side goes first. Bars that hide take no room.
        if bars.contains(where: { $0.edge == usualEdge && $0.size > 0 }) {
            edge = usualEdge
        } else {
            let widest = bars.max { $0.size < $1.size }
            edge = widest.flatMap { $0.size > 0 ? $0.edge : nil } ?? usualEdge
        }
    }

    /// The popover's top left corner. It is always whole on the screen when it fits, and else shows its top.
    package func origin(width: Int, height: Int) -> Point {
        let gap = Self.gap
        let left = free.x + gap, right = max(left, free.maxX - gap - width)
        let top = free.y + gap, bottom = max(top, free.maxY - gap - height)
        func beside(_ click: Int?, _ size: Int, _ range: ClosedRange<Int>) -> Int {
            guard let click else { return range.upperBound }
            return min(max(click - size / 2, range.lowerBound), range.upperBound)
        }
        return switch edge {
        case .top: Point(x: beside(click?.x, width, left...right), y: top)
        case .bottom: Point(x: beside(click?.x, width, left...right), y: bottom)
        case .left: Point(x: left, y: beside(click?.y, height, top...bottom))
        case .right: Point(x: right, y: beside(click?.y, height, top...bottom))
        }
    }

    /// The top left corner of an ordinary window on the same screen, which belongs to no icon.
    package func middle(width: Int, height: Int) -> Point {
        Point(x: free.x + max(0, free.width - width) / 2, y: free.y + max(0, free.height - height) / 2)
    }

    private static func bar(under point: Point, screen: Area, free: Area) -> Edge? {
        guard point.x >= screen.x, point.x < screen.maxX, point.y >= screen.y, point.y < screen.maxY else { return nil }
        if point.y < free.y { return .top }
        if point.y >= free.maxY { return .bottom }
        if point.x < free.x { return .left }
        return point.x >= free.maxX ? .right : nil
    }
}
