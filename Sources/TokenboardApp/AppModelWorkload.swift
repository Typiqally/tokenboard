import Foundation
import OSLog
import TokenboardAppLogic
import TokenboardCore

extension AppModel {
    private nonisolated static let workloadLogger = Logger(subsystem: "com.tokenboard.Tokenboard", category: "workload")

    /// The workload guard's 35-day read, run inside the popover's snapshot refresh. A failure leaves the
    /// popover's own snapshots untouched and keeps the guard's previous history.
    nonisolated static func queryWorkloadHistory(
        _ queryService: any AppUsageQuerying,
        now: Date,
        calendar: Calendar
    ) async -> WorkloadHistory? {
        do {
            return try await queryService.workloadHistory(now: now, calendar: calendar)
        } catch {
            workloadLogger.error("Workload history unavailable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
