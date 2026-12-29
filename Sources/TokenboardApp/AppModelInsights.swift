import Foundation
import OSLog
import TokenboardAppLogic
import TokenboardCore

extension AppModel {
    private nonisolated static let insightLogger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "insights")

    /// The Insights tab's 41-day read, run inside the popover's snapshot refresh. A failure leaves the popover's
    /// own snapshots untouched and keeps the previous insight history.
    nonisolated static func queryInsightHistory(
        _ queryService: any AppUsageQuerying,
        now: Date,
        calendar: Calendar
    ) async -> WorkInsightHistory? {
        do {
            return try await queryService.insightHistory(now: now, calendar: calendar)
        } catch {
            insightLogger.error("Insight history unavailable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
