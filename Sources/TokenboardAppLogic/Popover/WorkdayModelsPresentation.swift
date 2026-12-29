import Foundation
import TokenboardCore

/// One row of the Models list.
package struct WorkdayModelRow: Equatable, Sendable, Identifiable {
    package static let otherModelsID = "other-models"

    package let id: String
    package let name: String
    /// Decides the logo; `nil` for the row that folds the smaller models.
    package let maker: ModelMaker?
    package let shareTitle: String
    package let tokenTitle: String
    /// `≈ $61.40`, `no price`, or `—` when the display currency has no approved rate.
    package let costTitle: String
    /// Why the cost is missing or incomplete; `nil` when every token is priced.
    package let warning: String?
    /// The exact logged identifiers and tokens, for the row's tooltip.
    package let help: String
    package let accessibilityTitle: String
}

/// The Models list: which models did the day's work, in the selected token scope, adding up to the hero.
package struct WorkdayModelsPresentation: Equatable, Sendable {
    /// Models listed by name; when more than one is left, the rest share a row.
    package static let visibleModelCount = 4

    package let caption: String
    package let rows: [WorkdayModelRow]

    /// `nil` when no model has tokens in the scope.
    package static func make(
        models: [ModelUsageBreakdown],
        scopeLabel: String,
        currency: DisplayCurrency,
        rates: [DisplayCurrency: Decimal]?
    ) -> WorkdayModelsPresentation? {
        let entries = entries(models)
        guard !entries.isEmpty else { return nil }
        let isFolded = entries.count > visibleModelCount + 1
        let shown = isFolded ? Array(entries.prefix(visibleModelCount)) : entries
        let folded = isFolded ? Array(entries.dropFirst(visibleModelCount)) : []
        let foldedUsage = folded.reduce(into: Usage()) { $0.add($1.usage) }
        let shares = shares(of: shown.map(\.usage.tokens) + (folded.isEmpty ? [] : [foldedUsage.tokens]))
        let format = Format(scopeLabel: scopeLabel, currency: currency, rates: rates)

        var rows = zip(shown, shares).map { entry, share in
            format.row(
                id: entry.identity.spokenName,
                name: entry.identity.name,
                spokenName: entry.identity.spokenName,
                maker: entry.identity.maker,
                share: share,
                usage: entry.usage,
                help: format.help(entry)
            )
        }
        if !folded.isEmpty {
            let name = "\(folded.count) other models"
            rows.append(format.row(
                id: WorkdayModelRow.otherModelsID,
                name: name,
                spokenName: name,
                maker: nil,
                share: shares[shown.count],
                usage: foldedUsage,
                help: folded.map(format.help).joined(separator: "\n")
            ))
        }
        return WorkdayModelsPresentation(caption: "\(scopeLabel), estimate", rows: rows)
    }

    // MARK: - Grouping

    private struct Usage {
        var tokens: Int64 = 0
        var knownUSD = Decimal.zero
        var unpricedTokens: Int64 = 0

        /// The day's checked token total bounds every sum, so these cannot overflow.
        mutating func add(_ other: Usage) {
            tokens += other.tokens
            knownUSD += other.knownUSD
            unpricedTokens += other.unpricedTokens
        }
    }

    private struct Entry {
        let identity: ModelIdentity
        var usage = Usage()
        var observedModelIDs: [String] = []
    }

    /// Dated snapshots of one model read the same, so they share a row instead of repeating its name.
    private static func entries(_ models: [ModelUsageBreakdown]) -> [Entry] {
        var byIdentity: [ModelIdentity: Entry] = [:]
        for model in models where model.tokenTotal > 0 {
            let identity = ModelIdentity(observedModelID: model.observedModelID)
            var entry = byIdentity[identity] ?? Entry(identity: identity)
            entry.usage.add(Usage(
                tokens: model.tokenTotal,
                knownUSD: model.knownAPIEquivalentUSD,
                unpricedTokens: model.unpricedTokens
            ))
            if !ModelIdentifierPolicy.isOpaqueUnknown(model.observedModelID),
               !entry.observedModelIDs.contains(model.observedModelID) {
                entry.observedModelIDs.append(model.observedModelID)
            }
            byIdentity[identity] = entry
        }
        return byIdentity.values.sorted {
            if $0.usage.tokens != $1.usage.tokens { return $0.usage.tokens > $1.usage.tokens }
            return $0.identity.spokenName < $1.identity.spokenName
        }
    }

    /// Whole percentages that add up to 100, by largest remainder.
    private static func shares(of tokens: [Int64]) -> [Int] {
        let total = tokens.reduce(0.0) { $0 + Double($1) }
        let exact = tokens.map { Double($0) / total * 100 }
        var shares = exact.map { Int($0) }
        let byRemainder = exact.indices.sorted {
            let (lhs, rhs) = (exact[$0] - Double(shares[$0]), exact[$1] - Double(shares[$1]))
            return lhs == rhs ? $0 < $1 : lhs > rhs
        }
        for index in byRemainder.prefix(max(0, 100 - shares.reduce(0, +))) { shares[index] += 1 }
        return shares
    }

    // MARK: - Formatting

    private struct Format {
        let scopeLabel: String
        let currency: DisplayCurrency
        let rates: [DisplayCurrency: Decimal]?

        func help(_ entry: Entry) -> String {
            let ids = entry.observedModelIDs.isEmpty
                ? entry.identity.name : entry.observedModelIDs.sorted().joined(separator: ", ")
            return "\(ids): \(ValueFormatter.exactTokens(entry.usage.tokens)) \(scopeLabel), \(cost(entry.usage).title)"
        }

        func row(
            id: String, name: String, spokenName: String, maker: ModelMaker?, share: Int, usage: Usage, help: String
        ) -> WorkdayModelRow {
            let cost = cost(usage)
            let spokenShare = share == 0 ? "less than 1 percent" : "\(share) percent"
            return WorkdayModelRow(
                id: id,
                name: name,
                maker: maker,
                shareTitle: share == 0 ? "<1%" : "\(share)%",
                tokenTitle: ValueFormatter.compactTokens(usage.tokens),
                costTitle: cost.title,
                warning: cost.warning,
                help: [help, cost.warning].compactMap { $0 }.joined(separator: "\n\n"),
                accessibilityTitle: "\(spokenName), \(spokenShare), "
                    + "\(ValueFormatter.exactTokens(usage.tokens)) \(scopeLabel), \(cost.spoken)"
            )
        }

        private func cost(_ usage: Usage) -> (title: String, spoken: String, warning: String?) {
            // Only a missing rate is unpriced; a model whose rate is zero is free and shows its zero.
            if usage.unpricedTokens == usage.tokens {
                return (
                    "no price", "no price",
                    "No price in the local catalog: counted in tokens, left out of the estimate. "
                        + "Update pricing from ⚙︎ → Pricing."
                )
            }
            let warning = usage.unpricedTokens > 0
                ? "Leaves out \(ValueFormatter.compactTokens(usage.unpricedTokens)) tokens without a price. "
                    + "Update pricing from ⚙︎ → Pricing."
                : nil
            guard let converted = CurrencyConverter.convert(usd: usage.knownUSD, to: currency, rates: rates) else {
                return ("—", "\(currency.rawValue) estimate unavailable", warning)
            }
            let value = ValueFormatter.currency(converted, currency: currency)
            let spokenGap = usage.unpricedTokens > 0
                ? ", \(ValueFormatter.exactTokens(usage.unpricedTokens)) tokens without a price" : ""
            return ("≈ \(value)", "about \(value) API equivalent\(spokenGap)", warning)
        }
    }
}

/// What the day's split section shows.
package enum DaySplitTab: Hashable, Sendable {
    case projects
    case models

    /// The user's choice; until they make one, projects when they are tracked and models otherwise.
    package static func shown(choice: DaySplitTab?, projects: WorkdayProjectsPresentation) -> DaySplitTab {
        if let choice { return choice }
        if case .offer = projects { return .models }
        return .projects
    }
}
