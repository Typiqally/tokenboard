import Foundation
import TokenboardCore

/// Today's usage as plain text.
enum TodayReport {
    static func text(_ usage: UsageBreakdown, day: Date, calendar: Calendar) -> String {
        var lines = [
            "Today, \(LocalDay(date: day, calendar: calendar).value)",
            "",
            "Tokens          \(ValueFormatter.exactTokens(usage.tokenTotal))",
            "API equivalent  \(cost(usage.knownAPIEquivalentUSD, tokens: usage.tokenTotal, unpriced: usage.unpricedTokens))"
        ]
        let models = usage.models.filter { $0.tokenTotal > 0 }
        guard !models.isEmpty else { return lines.joined(separator: "\n") }

        lines += ["", "Models"]
        let rows = models
            .sorted { ($1.tokenTotal, $0.observedModelID) < ($0.tokenTotal, $1.observedModelID) }
            .map { model in
                (
                    name: ModelIdentifierPolicy.isOpaqueUnknown(model.observedModelID)
                        ? "Unidentified model"
                        : model.observedModelID,
                    tokens: ValueFormatter.exactTokens(model.tokenTotal),
                    cost: cost(model.knownAPIEquivalentUSD, tokens: model.tokenTotal, unpriced: model.unpricedTokens)
                )
            }
        let nameWidth = rows.map(\.name.count).max() ?? 0
        let tokenWidth = rows.map(\.tokens.count).max() ?? 0
        for row in rows {
            let name = row.name + String(repeating: " ", count: nameWidth - row.name.count)
            let tokens = String(repeating: " ", count: tokenWidth - row.tokens.count) + row.tokens
            lines.append("  \(name)  \(tokens)  \(row.cost)")
        }
        return lines.joined(separator: "\n")
    }

    /// An estimate at API prices, never a bill, and never a zero that only means a price is missing.
    private static func cost(_ known: Decimal, tokens: Int64, unpriced: Int64) -> String {
        if tokens > 0, unpriced >= tokens { return "no price" }
        let estimate = "about \(ValueFormatter.usd(known))"
        return unpriced > 0 ? "\(estimate), \(ValueFormatter.exactTokens(unpriced)) tokens without a price" : estimate
    }
}
