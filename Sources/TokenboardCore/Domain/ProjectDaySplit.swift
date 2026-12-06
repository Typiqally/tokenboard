import Foundation

/// One local day's estimated focus and tokens split by project.
///
/// Focus is attributed per five-minute step of each focus block:
/// - a step with recorded activity goes to the project with the most tokens in that step's UTC quarter hour
///   (all additive tokens, whatever the token scope, so the split never moves with the Tokens menu);
/// - a bridged step goes to the block's majority project, the one most of its activity steps went to;
/// - a step whose quarter hour has no project tokens, or a bridged step in a block without a majority, is
///   unattributed, so projects plus unattributed always add up to the day's focus.
///
/// Each step counts for its block's density weight (`WorkDensityPolicy`), so the rows add up to the day's graded
/// focus. Minutes are rounded once, by largest remainder, so rounding never makes the rows disagree with it.
///
/// Ties go to more tokens, then to the smaller project id, so the result never depends on input order.
public struct ProjectDaySplit: Equatable, Sendable {
    public struct Project: Equatable, Sendable {
        public let id: String
        public let label: String
        public let focusMinutes: Int
        /// Tokens in the token scope of the snapshot, inside the day.
        public let tokens: Int64

        public init(id: String, label: String, focusMinutes: Int, tokens: Int64) {
            self.id = id
            self.label = label
            self.focusMinutes = focusMinutes
            self.tokens = tokens
        }
    }

    public static let unknownLabel = "Unknown project"

    /// By focus, then tokens, then label and id.
    public let projects: [Project]
    public let unattributedFocusMinutes: Int
    /// The majority project of each block, in the order the blocks were given; `nil` when none of a block's
    /// activity could be attributed.
    public let blockProjectIDs: [String?]

    public var isEmpty: Bool { projects.isEmpty }

    /// - Parameters:
    ///   - blocks: the day's focus blocks, already clipped to `day`.
    ///   - usage: project tokens per UTC quarter hour covering at least `day`.
    ///   - day: the local day of the viewing calendar, as instants.
    public static func make(
        blocks: [WorkPatternFocusBlock],
        usage: ProjectUsageSnapshot,
        day: DateInterval
    ) -> ProjectDaySplit {
        let dayStart = Int64(day.start.timeIntervalSince1970.rounded(.down))
        let dayEnd = Int64(day.end.timeIntervalSince1970.rounded(.down))
        var quarters: [Int64: [String: Int64]] = [:]
        var dayTokens: [String: Int64] = [:]
        for bucket in usage.buckets where bucket.bucketStart >= dayStart && bucket.bucketStart < dayEnd {
            quarters[bucket.bucketStart, default: [:]][bucket.projectID, default: 0]
                .saturatingAdd(bucket.attributionTokens)
            dayTokens[bucket.projectID, default: 0].saturatingAdd(bucket.scopedTokens)
        }

        let step = Int64(WorkPatternCalculator.activitySliceMinutes * 60)
        let policy = WorkDensityPolicy.standard
        // Hundredths of a minute: step minutes times its density percent, exact until the final rounding.
        var hundredths: [String: Int] = [:]
        var unattributedHundredths = 0
        var blockProjects: [String?] = []
        for block in blocks {
            let backed = Set(block.activitySliceStarts.map { Int64($0.timeIntervalSince1970.rounded(.down)) })
            let start = Int64(block.start.timeIntervalSince1970.rounded(.down))
            let end = Int64(block.end.timeIntervalSince1970.rounded(.down))
            var steps: [String?] = []
            var votes: [String: Int] = [:]
            var voteTokens: [String: Int64] = [:]
            var position = start
            while position < end {
                if backed.contains(position) {
                    let quarter = quarters[UsageBucket.start(of: Date(timeIntervalSince1970: TimeInterval(position)))]
                    let winner = quarter.flatMap(leader)
                    if let winner {
                        votes[winner, default: 0] += 1
                        voteTokens[winner, default: 0].saturatingAdd(quarter?[winner] ?? 0)
                    }
                    steps.append(winner)
                } else {
                    steps.append(nil)
                }
                position += step
            }
            let majority = votes.max { lhs, rhs in
                (lhs.value, voteTokens[lhs.key] ?? 0, rhs.key) < (rhs.value, voteTokens[rhs.key] ?? 0, lhs.key)
            }?.key
            var index = 0
            position = start
            while position < end {
                let owner = backed.contains(position) ? steps[index] : majority
                let weight = WorkPatternCalculator.activitySliceMinutes * policy.percent(
                    for: block.densityTier(at: Date(timeIntervalSince1970: TimeInterval(position)))
                )
                if let owner {
                    hundredths[owner, default: 0] += weight
                } else {
                    unattributedHundredths += weight
                }
                index += 1
                position += step
            }
            blockProjects.append(majority)
        }

        let rounded = roundedMinutes(hundredths, unattributed: unattributedHundredths)
        let minutes = rounded.projects
        let unattributed = rounded.unattributed
        let ids = Set(minutes.keys).union(dayTokens.filter { $0.value > 0 }.keys)
        let projects = ids.map { id in
            Project(
                id: id,
                label: usage.labels[id] ?? unknownLabel,
                focusMinutes: minutes[id] ?? 0,
                tokens: dayTokens[id] ?? 0
            )
        }
        .sorted { lhs, rhs in
            if lhs.focusMinutes != rhs.focusMinutes { return lhs.focusMinutes > rhs.focusMinutes }
            if lhs.tokens != rhs.tokens { return lhs.tokens > rhs.tokens }
            if lhs.label != rhs.label { return lhs.label < rhs.label }
            return lhs.id < rhs.id
        }
        return ProjectDaySplit(projects: projects, unattributedFocusMinutes: unattributed, blockProjectIDs: blockProjects)
    }

    /// Rounds hundredths of minutes to whole minutes whose sum is the total rounded half up, the way a day's
    /// graded focus is rounded. Remainders go to the largest fractions first, ties to the smaller key, with
    /// unattributed time last.
    private static func roundedMinutes(
        _ hundredths: [String: Int],
        unattributed: Int
    ) -> (projects: [String: Int], unattributed: Int) {
        let keyed = hundredths.map { (key: Optional($0.key), value: $0.value) } + [(key: nil, value: unattributed)]
        let total = keyed.reduce(0) { $0 + $1.value }
        var result: [String?: Int] = [:]
        for entry in keyed { result[entry.key] = entry.value / 100 }
        var missing = (total + 50) / 100 - keyed.reduce(0) { $0 + $1.value / 100 }
        let order = keyed.sorted { lhs, rhs in
            if lhs.value % 100 != rhs.value % 100 { return lhs.value % 100 > rhs.value % 100 }
            switch (lhs.key, rhs.key) {
            case let (left?, right?): return left < right
            case (_?, nil): return true
            default: return false
            }
        }
        for entry in order where missing > 0 && entry.value % 100 > 0 {
            result[entry.key, default: 0] += 1
            missing -= 1
        }
        var projects: [String: Int] = [:]
        for case let (key?, value) in result { projects[key] = value }
        return (projects, result[nil] ?? 0)
    }

    /// The project with the most tokens in one quarter hour, or `nil` when no project has any.
    private static func leader(_ tokens: [String: Int64]) -> String? {
        tokens.filter { $0.value > 0 }.max { lhs, rhs in
            (lhs.value, rhs.key) < (rhs.value, lhs.key)
        }?.key
    }
}

private extension Int64 {
    /// Display arithmetic must not trap; a sum past `Int64.max` is shown as the maximum.
    mutating func saturatingAdd(_ other: Int64) {
        let (sum, overflow) = addingReportingOverflow(other)
        self = overflow ? .max : sum
    }
}
