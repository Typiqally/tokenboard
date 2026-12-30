import Foundation
import TokenboardCore

package struct SourceSettingsState: Equatable, Sendable {
    package let provider: Provider
    package let resolvedPath: String?
    package let accessStatus: String
    package let fileCount: Int
    package let lastScan: Date?
    package let health: SourceHealth
}

package struct ActiveModelPricingSummary: Equatable, Identifiable, Sendable {
    package let provider: Provider
    package let canonicalModelID: String
    package let rates: [UsageMetric: Decimal]

    package var id: String { "\(provider.rawValue)/\(canonicalModelID)" }
}

package struct PricingSettingsState: Equatable, Sendable {
    package var activeModels: [ActiveModelPricingSummary]
    package var unpricedUsage: [UnpricedUsageGroup]
    package var exchangeRates: ExchangeRateSnapshot?
    package var activeCatalogID: String?
    package var catalogStatus: PricingCatalogStatus?
    package var coveragePeriod: CalendarPeriod?

    package static let empty = PricingSettingsState(
        activeModels: [],
        unpricedUsage: [],
        exchangeRates: nil,
        activeCatalogID: nil,
        catalogStatus: nil,
        coveragePeriod: nil
    )
}

package struct SettingsDiagnosticsState: Equatable, Sendable {
    package var health: TokenboardHealth
    package var parserVersions: [Provider: Int]

    package var skippedRecordCount: Int { health.skippedRecordCount }

    package static let empty = SettingsDiagnosticsState(
        health: TokenboardHealth(
            database: .healthy,
            lastSuccessfulScan: nil,
            skippedRecordCount: 0,
            unpricedTokens: 0
        ),
        parserVersions: currentParserVersions
    )

    private static let currentParserVersions = Dictionary(
        uniqueKeysWithValues: Provider.allCases.map { ($0, $0.parserVersion) }
    )

    package static func current(health: TokenboardHealth) -> SettingsDiagnosticsState {
        SettingsDiagnosticsState(
            health: health,
            parserVersions: currentParserVersions
        )
    }
}

package enum DatabaseRecoveryDisposition: Equatable, Sendable {
    case none
    case requiresRelaunch
    case preservationRetryRequired
    case preservationFailed
}

package struct AppSettingsState: Equatable, Sendable {
    package var sources: [Provider: SourceSettingsState]
    package var pricing: PricingSettingsState
    package var diagnostics: SettingsDiagnosticsState
    package var statusMessage: String?
    package var isLoading: Bool
    package var isSourceMutationInProgress: Bool
    package var recoveryBackups: [DatabaseBackup]
    /// Tells an empty list from one not read yet.
    package var hasLoadedRecoveryBackups = false
    package var isRestoringDatabase: Bool
    package var databaseRecoveryDisposition: DatabaseRecoveryDisposition

    package static let initial = AppSettingsState(
        sources: [:],
        pricing: .empty,
        diagnostics: .empty,
        statusMessage: nil,
        isLoading: false,
        isSourceMutationInProgress: false,
        recoveryBackups: [],
        isRestoringDatabase: false,
        databaseRecoveryDisposition: .none
    )
}
