import Foundation
import TokenboardCore

extension AlertKind {
    /// The one button a delivered alert offers, if any. The others open the popover when clicked.
    package var notificationActionTitle: String? {
        switch self {
        case .unpricedModel: "Copy Pricing Prompt"
        case .newVersion: "Show Release"
        case .trackingStopped, .weeklyInsight, .spendThreshold: nil
        }
    }

    /// ⚙︎ → Notifications item title.
    package var menuTitle: String {
        switch self {
        case .trackingStopped: "Tracking Problems"
        case .unpricedModel: "New Unpriced Models"
        case .weeklyInsight: "Weekly Insight"
        case .spendThreshold: "API Equivalent Above"
        case .newVersion: "New Versions"
        }
    }
}

/// Notification copy. Direct and plain, like the popover: API equivalents are estimates, never a bill.
package enum AlertPresentation {
    package static func content(_ alert: DueAlert) -> NotificationContent {
        let (identifier, title, body) = text(alert)
        return NotificationContent(identifier: identifier, kind: .alert(alert.kind), title: title, body: body)
    }

    package static func text(_ alert: DueAlert) -> (identifier: String, title: String, body: String) {
        switch alert {
        case let .trackingStopped(.provider(provider), issue):
            let fix = switch issue {
            case .staleBookmark, .missingRoot: "Choose the folder again in \(SystemWording.current.settingsMenu) → Log Folders."
            default: "Open Tokenboard for details."
            }
            return (
                "alert.tracking.\(provider.rawValue)",
                "\(provider.displayName) usage is no longer tracked",
                "\(issue.message). \(fix)"
            )
        case .trackingStopped(.database, _):
            return (
                "alert.tracking.database",
                "Tokenboard needs database recovery",
                "Usage is not recorded until the database is recovered. Open \(SystemWording.current.settingsMenu) → Database Recovery…"
            )
        case let .unpricedModels(models):
            let names = models.map(modelName)
            return (
                "alert.unpriced",
                models.count == 1 ? "New model without a price" : "\(models.count) new models without a price",
                "\(list(names)) \(models.count == 1 ? "has" : "have") no price yet, so API-equivalent estimates "
                    + "leave \(models.count == 1 ? "it" : "them") out."
            )
        case let .weeklyInsight(note):
            return ("alert.insight", "Last week's work", WorkdayInsightsPresentation.note(note).text)
        case let .spendThreshold(threshold, amount, isPartial):
            let value = ValueFormatter.currency(amount, currency: threshold.currency)
            return (
                "alert.spend",
                "API equivalent passed \(thresholdTitle(threshold)) today",
                "Today's usage is \(isPartial ? "at least " : "")≈ \(value) at API prices. "
                    + "An estimate, not a bill\(isPartial ? "; some usage has no price" : "")."
            )
        case let .newVersion(version):
            return (
                "alert.version",
                "Tokenboard \(version) is available",
                "Download it from its release page, or run brew upgrade --cask tokenboard."
            )
        }
    }

    /// A threshold without fraction digits: `€50`, `¥5,000`.
    package static func thresholdTitle(_ threshold: SpendThreshold) -> String {
        let formatted = ValueFormatter.currency(threshold.amount, currency: threshold.currency)
        guard threshold.currency.fractionDigits > 0, formatted.hasSuffix(".00") else { return formatted }
        return String(formatted.dropLast(3))
    }

    private static func modelName(_ model: UnpricedModelKey) -> String {
        "\(model.provider.displayName) \(model.modelID ?? "unidentified model")"
    }

    private static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        case 3: "\(names[0]), \(names[1]) and \(names[2])"
        default: "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }
}
