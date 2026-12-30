/// The large number the front page leads with.
package enum HeadlineValue: String, CaseIterable, Sendable {
    case focusTime = "focus_time"
    case tokens

    package var title: String {
        switch self {
        case .focusTime: "Focus Time"
        case .tokens: "Tokens"
        }
    }
}
