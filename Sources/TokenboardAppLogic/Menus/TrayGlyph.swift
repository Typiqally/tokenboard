/// The names of the tray's icons, one for each step of the filling dial. `Scripts/generate-linux-icons.sh` draws them.
package enum TrayGlyph {
    package static let steps = 24
    package static let unavailable = "tokenboard-unavailable-symbolic"

    package static func name(_ symbol: StatusItemPresentation.Symbol) -> String {
        switch symbol {
        case let .dial(progress): dial(step(progress))
        // Loading: a dial without an arc.
        case .system("hourglass"): dial(0)
        case .system: unavailable
        }
    }

    package static func dial(_ step: Int) -> String {
        "tokenboard-dial-\(step < 10 ? "0" : "")\(step)-symbolic"
    }

    /// Empty only without any focus, and closed only once the limit is reached.
    static func step(_ progress: Double) -> Int {
        guard progress > 0 else { return 0 }
        guard progress < 1 else { return steps }
        return min(steps - 1, max(1, Int((progress * Double(steps)).rounded())))
    }
}
