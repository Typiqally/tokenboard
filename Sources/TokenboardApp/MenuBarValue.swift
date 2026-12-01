import TokenboardCore

/// What the menu bar item shows next to the dial.
enum MenuBarValue: String, CaseIterable, Sendable {
    case focusTime = "focus_time"
    case tokens
    case apiValue = "api_value"

    var title: String {
        switch self {
        case .focusTime: "Focus Time"
        case .tokens: "Tokens"
        case .apiValue: "API Equivalent"
        }
    }

    /// The token-summary metric behind the value; focus time is not a token metric.
    var displayMetric: DisplayMetric {
        self == .apiValue ? .apiValue : .tokens
    }
}
