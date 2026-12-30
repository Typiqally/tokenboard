import Foundation
import XCTest
@testable import TokenboardAppLogic
import TokenboardCore

@MainActor
final class AppPreferencesTests: XCTestCase {
    func testTokenScopePersistsAndInvalidValueDefaultsToAll() {
        let suiteName = "TokenScopePreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.selectedTokenScope, .all)
        preferences.selectedTokenScope = .output
        XCTAssertEqual(AppPreferences(defaults: defaults).selectedTokenScope, .output)
        defaults.set("invalid", forKey: "selectedTokenScope")
        XCTAssertEqual(preferences.selectedTokenScope, .all)
    }

    func testGitLineCountingIsOnUntilTurnedOff() {
        let suiteName = "GitLinePreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AppPreferences(defaults: defaults)

        XCTAssertTrue(preferences.gitLineCountingEnabled)
        preferences.gitLineCountingEnabled = false
        XCTAssertFalse(AppPreferences(defaults: defaults).gitLineCountingEnabled)
        preferences.gitLineCountingEnabled = true
        XCTAssertTrue(AppPreferences(defaults: defaults).gitLineCountingEnabled)
    }

    func testDefaultsAndWritesOnlyApprovedKeys() {
        let suiteName = "AppPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AppPreferences(defaults: defaults)

        XCTAssertEqual(preferences.menuBarValue, .focusTime)
        XCTAssertEqual(preferences.selectedDisplayCurrency, .usd)
        XCTAssertFalse(preferences.historicalImportApproved)
        XCTAssertFalse(preferences.discordPresenceEnabled)
        XCTAssertEqual(preferences.discordPresenceConsentVersion, 0)

        preferences.menuBarValue = .apiValue
        preferences.selectedDisplayCurrency = .gbp
        preferences.historicalImportApproved = true
        preferences.discordPresenceEnabled = true
        preferences.discordPresenceConsentVersion = 4

        let persisted = defaults.persistentDomain(forName: suiteName) ?? [:]
        XCTAssertEqual(
            Set(persisted.keys),
            [
                "menuBarValue", "selectedDisplayCurrency", "historicalImportApproved",
                "discordPresenceEnabled", "discordPresenceConsentVersion"
            ]
        )
        XCTAssertEqual(persisted["menuBarValue"] as? String, "api_value")
        XCTAssertEqual(persisted["selectedDisplayCurrency"] as? String, "GBP")
        XCTAssertEqual(persisted["historicalImportApproved"] as? Bool, true)
        XCTAssertEqual(persisted["discordPresenceEnabled"] as? Bool, true)
        XCTAssertEqual(persisted["discordPresenceConsentVersion"] as? Int, 4)
        XCTAssertFalse(persisted.values.compactMap { $0 as? String }.contains { value in
            value.contains("/Users/") || value.contains("warning") || value.contains("project")
        })
    }

    func testDensityColourSchemeDefaultsToAuroraAndIgnoresUnknownValues() {
        let suiteName = "AppPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = AppPreferences(defaults: defaults)

        XCTAssertEqual(preferences.densityColorScheme, .aurora)
        preferences.densityColorScheme = .ember
        XCTAssertEqual(defaults.string(forKey: "densityColorScheme"), "ember")
        XCTAssertEqual(AppPreferences(defaults: defaults).densityColorScheme, .ember)
        defaults.set("neon", forKey: "densityColorScheme")
        XCTAssertEqual(preferences.densityColorScheme, .aurora)
    }

    func testTheHeadlineIsFocusUntilTokensAreChosen() {
        let suite = "AppPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.headlineValue, .focusTime)
        preferences.headlineValue = .tokens
        XCTAssertEqual(defaults.string(forKey: "headlineValue"), "tokens")
        XCTAssertEqual(AppPreferences(defaults: defaults).headlineValue, .tokens)
        defaults.set("bogus", forKey: "headlineValue")
        XCTAssertEqual(preferences.headlineValue, .focusTime)
    }

    func testMenuBarValueCarriesAnEarlierTokensOrAPIValueChoice() {
        for (legacy, expected) in [("tokens", MenuBarValue.tokens), ("api_value", .apiValue), ("bogus", .focusTime)] {
            let suiteName = "AppPreferencesTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }
            defaults.set(legacy, forKey: "selectedDisplayMetric")

            let preferences = AppPreferences(defaults: defaults)
            XCTAssertEqual(preferences.menuBarValue, expected, legacy)

            preferences.menuBarValue = .focusTime
            XCTAssertNil(defaults.object(forKey: "selectedDisplayMetric"))
            XCTAssertEqual(AppPreferences(defaults: defaults).menuBarValue, .focusTime)
        }
    }

    func testUnknownPersistedCurrencyFallsBackToUSD() {
        let suiteName = "AppPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("BTC", forKey: "selectedDisplayCurrency")

        XCTAssertEqual(AppPreferences(defaults: defaults).selectedDisplayCurrency, .usd)
    }

    func testRemovedFeaturePreferencesArePurgedOnLaunch() {
        let suiteName = "AppPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "companionProgressInitialized")
        defaults.set(1_422_581_001, forKey: "companionEarnedTokens")
        defaults.set(104_310_953_065, forKey: "companionLastObservedLifetimeTotal")
        defaults.set(11, forKey: "companionLastAcknowledgedStage")
        defaults.set("forest", forKey: "selectedCompanionTheme")
        defaults.set(true, forKey: "showCompanionInMenuBar")
        defaults.set("42", forKey: "companionSeed")
        defaults.set("2026-08-28:4", forKey: "companionAcknowledgedMilestone")
        defaults.set("this_year", forKey: "selectedPeriod")

        _ = AppPreferences(defaults: defaults)

        for key in ["selectedCompanionTheme", "showCompanionInMenuBar", "companionSeed",
                    "companionAcknowledgedMilestone", "selectedPeriod"] {
            XCTAssertNil(defaults.object(forKey: key), key)
        }

        XCTAssertNil(defaults.object(forKey: "companionProgressInitialized"))
        XCTAssertNil(defaults.object(forKey: "companionEarnedTokens"))
        XCTAssertNil(defaults.object(forKey: "companionLastObservedLifetimeTotal"))
        XCTAssertNil(defaults.object(forKey: "companionLastAcknowledgedStage"))
    }
}
