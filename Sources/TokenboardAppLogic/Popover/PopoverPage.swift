/// What the popover, or the window on Linux, shows instead of its front page.
package enum PopoverPage: String, CaseIterable, Hashable, Sendable {
    case pace
    case usage
    case projects
    case output
    case week

    package var title: String {
        switch self {
        case .pace: "Pace"
        case .usage: "Usage"
        case .projects: "Projects"
        case .output: "Output"
        case .week: "This week"
        }
    }
}
