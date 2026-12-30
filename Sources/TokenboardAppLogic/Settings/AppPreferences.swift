import Foundation
import TokenboardCore

@MainActor
package final class AppPreferences {
    private enum Key {
        static let selectedTokenScope = "selectedTokenScope"
        static let menuBarValue = "menuBarValue"
        /// Read once to carry an earlier Tokens / API Value choice into `menuBarValue`.
        static let legacyDisplayMetric = "selectedDisplayMetric"
        static let selectedDisplayCurrency = "selectedDisplayCurrency"
        static let historicalImportApproved = "historicalImportApproved"
        static let discordPresenceEnabled = "discordPresenceEnabled"
        static let discordPresenceConsentVersion = "discordPresenceConsentVersion"
        /// Opt-in per-project detail. The web start page build's `webDashboardEnabled` is deliberately not read.
        static let projectTrackingEnabled = "projectTrackingEnabled"
        /// Lines committed in the repositories agents worked in; on unless turned off.
        static let gitLineCountingEnabled = "gitLineCountingEnabled"
        /// The large number the front page leads with.
        static let headlineValue = "headlineValue"
        /// The colours work density is drawn in.
        static let densityColorScheme = "densityColorScheme"
        /// Removed features (companions, summary period); their stored choices are purged on launch.
        static let removedKeys = [
            "selectedPeriod",
            "selectedCompanionTheme",
            "showCompanionInMenuBar",
            "companionSeed",
            "companionAcknowledgedMilestone",
            "companionProgressInitialized",
            "companionEarnedTokens",
            "companionLastObservedLifetimeTotal",
            "companionLastAcknowledgedStage",
        ]
    }

    package let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for key in Key.removedKeys {
            defaults.removeObject(forKey: key)
        }
    }

    package var selectedTokenScope: UsageTokenScope {
        get {
            defaults.string(forKey: Key.selectedTokenScope)
                .flatMap(UsageTokenScope.init(rawValue:)) ?? .all
        }
        set { defaults.set(newValue.rawValue, forKey: Key.selectedTokenScope) }
    }

    package var menuBarValue: MenuBarValue {
        get {
            if let stored = defaults.string(forKey: Key.menuBarValue)
                .flatMap(MenuBarValue.init(rawValue:)) {
                return stored
            }
            switch defaults.string(forKey: Key.legacyDisplayMetric).flatMap(DisplayMetric.init(rawValue:)) {
            case .tokens: return .tokens
            case .apiValue: return .apiValue
            case nil: return .focusTime
            }
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.menuBarValue)
            defaults.removeObject(forKey: Key.legacyDisplayMetric)
        }
    }

    package var headlineValue: HeadlineValue {
        get { defaults.string(forKey: Key.headlineValue).flatMap(HeadlineValue.init(rawValue:)) ?? .focusTime }
        set { defaults.set(newValue.rawValue, forKey: Key.headlineValue) }
    }

    package var densityColorScheme: DensityColorScheme {
        get {
            defaults.string(forKey: Key.densityColorScheme).flatMap(DensityColorScheme.init(rawValue:)) ?? .default
        }
        set { defaults.set(newValue.rawValue, forKey: Key.densityColorScheme) }
    }

    package var selectedDisplayCurrency: DisplayCurrency {
        get {
            defaults.string(forKey: Key.selectedDisplayCurrency)
                .flatMap(DisplayCurrency.init(rawValue:)) ?? .usd
        }
        set { defaults.set(newValue.rawValue, forKey: Key.selectedDisplayCurrency) }
    }

    package var historicalImportApproved: Bool {
        get { defaults.bool(forKey: Key.historicalImportApproved) }
        set { defaults.set(newValue, forKey: Key.historicalImportApproved) }
    }

    package var discordPresenceEnabled: Bool {
        get { defaults.bool(forKey: Key.discordPresenceEnabled) }
        set { defaults.set(newValue, forKey: Key.discordPresenceEnabled) }
    }

    package var projectTrackingEnabled: Bool {
        get { defaults.bool(forKey: Key.projectTrackingEnabled) }
        set { defaults.set(newValue, forKey: Key.projectTrackingEnabled) }
    }

    package var gitLineCountingEnabled: Bool {
        get { defaults.object(forKey: Key.gitLineCountingEnabled) == nil || defaults.bool(forKey: Key.gitLineCountingEnabled) }
        set { defaults.set(newValue, forKey: Key.gitLineCountingEnabled) }
    }

    package var discordPresenceConsentVersion: Int {
        get { defaults.integer(forKey: Key.discordPresenceConsentVersion) }
        set { defaults.set(newValue, forKey: Key.discordPresenceConsentVersion) }
    }
}
