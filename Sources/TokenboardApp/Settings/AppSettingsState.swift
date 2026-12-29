import Foundation
import TokenboardAppLogic
import TokenboardCore

struct SourceSettingsState: Equatable, Sendable {
    let provider: Provider
    let resolvedPath: String?
    let accessStatus: String
    let fileCount: Int
    let lastScan: Date?
    let health: SourceHealth
}

struct ActiveModelPricingSummary: Equatable, Identifiable, Sendable {
    let provider: Provider
    let canonicalModelID: String
    let rates: [UsageMetric: Decimal]

    var id: String { "\(provider.rawValue)/\(canonicalModelID)" }
}

struct PricingSettingsState: Equatable, Sendable {
    var activeModels: [ActiveModelPricingSummary]
    var unpricedUsage: [UnpricedUsageGroup]
    var exchangeRates: ExchangeRateSnapshot?
    var activeCatalogID: String?
    var catalogStatus: PricingCatalogStatus?
    var coveragePeriod: CalendarPeriod?

    static let empty = PricingSettingsState(
        activeModels: [],
        unpricedUsage: [],
        exchangeRates: nil,
        activeCatalogID: nil,
        catalogStatus: nil,
        coveragePeriod: nil
    )
}

struct SettingsDiagnosticsState: Equatable, Sendable {
    var health: TokenboardHealth
    var parserVersions: [Provider: Int]

    var skippedRecordCount: Int { health.skippedRecordCount }

    static let empty = SettingsDiagnosticsState(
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

    static func current(health: TokenboardHealth) -> SettingsDiagnosticsState {
        SettingsDiagnosticsState(
            health: health,
            parserVersions: currentParserVersions
        )
    }
}

enum DatabaseRecoveryDisposition: Equatable, Sendable {
    case none
    case requiresRelaunch
    case preservationRetryRequired
    case preservationFailed
}

struct AppSettingsState: Equatable, Sendable {
    var sources: [Provider: SourceSettingsState]
    var pricing: PricingSettingsState
    var diagnostics: SettingsDiagnosticsState
    var statusMessage: String?
    var isLoading: Bool
    var isSourceMutationInProgress: Bool
    var recoveryBackups: [DatabaseBackup]
    var isRestoringDatabase: Bool
    var databaseRecoveryDisposition: DatabaseRecoveryDisposition

    static let initial = AppSettingsState(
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
