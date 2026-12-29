import Foundation

public enum PublishedCatalogError: Error, Equatable, Sendable {
    /// Valid, but not the project's own list.
    case unexpectedOrigin
    /// Dated ahead of the clock. Installing it would keep every later list out until that date.
    case datedInTheFuture
    /// Holds no model this version can price; installing it would take every price away.
    case empty
}

public enum PublishedCatalogResult: Equatable, Sendable {
    case installed(catalogID: String)
    case alreadyCurrent
}

/// The price list the project publishes on GitHub, and how it joins the one installed on this Mac.
///
/// Every released version reads the same file, so it must stay readable by old ones: models of a tool or vendor this
/// version does not know are left out instead of refusing the whole list.
public enum PublishedPricingCatalog {
    /// The list as it is on the project's main branch. The catalog names the same address as its origin.
    public static let url = URL(
        string: "https://raw.githubusercontent.com/Typiqally/tokenboard/main/Resources/tokenboard-pricing.json"
    )!
    static let clockTolerance: TimeInterval = 24 * 60 * 60
    static let mergedSuffix = "-merged"

    static func load(_ data: Data, now: Date) throws -> ValidatedPricingCatalog {
        let catalog = try PricingCatalogValidator().validate(
            PricingCatalogLoader().load(data, leavingOutUnknownProviders: true)
        )
        guard catalog.origin == CatalogOrigin(kind: .tokenboardRepository, url: url.absoluteString) else {
            throw PublishedCatalogError.unexpectedOrigin
        }
        guard !catalog.models.isEmpty else { throw PublishedCatalogError.empty }
        guard !isInTheFuture(catalog, now: now) else { throw PublishedCatalogError.datedInTheFuture }
        return catalog
    }

    private static func isInTheFuture(_ catalog: ValidatedPricingCatalog, now: Date) -> Bool {
        guard let generatedAt = PricingCatalogUpgradePolicy.timestamp(catalog.generatedAt) else { return true }
        return generatedAt > now.addingTimeInterval(clockTolerance)
    }

    /// The catalog to install, or `nil` when the installed one already has everything.
    ///
    /// A list that came from the project is replaced by a newer one. A list the user had researched is never thrown
    /// away: the newer of the two decides every price for the time it covers, and models, names and earlier periods only
    /// the other has are kept.
    static func combine(
        installed: ValidatedPricingCatalog,
        published: ValidatedPricingCatalog,
        now: Date
    ) throws -> ValidatedPricingCatalog? {
        guard installed.origin.kind != .tokenboardRepository else {
            return PricingCatalogUpgradePolicy.shouldReplaceRepositoryCatalog(installed, with: published)
                ? published
                : nil
        }
        // A list an agent dated in the future would otherwise keep every published price out until then.
        let publishedIsNewer = PricingCatalogUpgradePolicy.isNewer(published, than: installed)
            || isInTheFuture(installed, now: now)
        let (newer, older) = publishedIsNewer ? (published, installed) : (installed, published)
        let models = try adding(modelsOf: older, to: newer)
        let addsRates = newer.exchangeRates == nil && older.exchangeRates != nil
        guard models != nil || addsRates else { return publishedIsNewer ? published : nil }

        let base = try PricingCatalogLoader().load(newer.canonicalJSON)
        let exchangeRates = try base.exchangeRates ?? PricingCatalogLoader().load(older.canonicalJSON).exchangeRates
        return try PricingCatalogValidator().validate(PricingCatalog(
            schemaVersion: exchangeRates == nil ? 1 : 2,
            catalogID: mergedID(newer.catalogID),
            generatedAt: newer.generatedAt,
            // Still the user's list, so a list bundled with an update does not replace it.
            origin: installed.origin,
            models: models ?? base.models,
            exchangeRates: exchangeRates
        ))
    }

    /// `newer`'s models plus what only `older` can price, or `nil` when that is nothing: models and names `newer` does
    /// not have, and the time before `newer`'s first period for the ones it does.
    private static func adding(
        modelsOf older: ValidatedPricingCatalog,
        to newer: ValidatedPricingCatalog
    ) throws -> [CatalogModel]? {
        struct Key: Hashable {
            let provider: Provider
            let modelID: String
        }
        var models = try PricingCatalogLoader().load(newer.canonicalJSON).models
        let positions = Dictionary(uniqueKeysWithValues: models.enumerated().map {
            (Key(provider: $1.provider, modelID: $1.canonicalModelID), $0)
        })
        var firstUseOfName: [Key: String] = [:]
        for model in models {
            for alias in model.aliases {
                let key = Key(provider: model.provider, modelID: alias.observedModelID)
                firstUseOfName[key] = min(firstUseOfName[key] ?? alias.effectiveFrom, alias.effectiveFrom)
            }
        }
        var changed = false
        for model in try PricingCatalogLoader().load(older.canonicalJSON).models {
            let position = positions[Key(provider: model.provider, modelID: model.canonicalModelID)]
            let aliases = model.aliases.compactMap { alias -> CatalogAlias? in
                let first = firstUseOfName[Key(provider: model.provider, modelID: alias.observedModelID)]
                return period(from: alias.effectiveFrom, to: alias.effectiveTo, before: first).map {
                    CatalogAlias(observedModelID: alias.observedModelID, effectiveFrom: alias.effectiveFrom, effectiveTo: $0.end)
                }
            }
            let firstRate = position.flatMap { models[$0].rates.map(\.effectiveFrom).min() }
            // A model listed without any price was withdrawn: a wrong price must not come back from the older list.
            let isWithdrawn = position.map { models[$0].rates.isEmpty } ?? false
            let rates = (isWithdrawn ? [] : model.rates).compactMap { rate -> CatalogRate? in
                period(from: rate.effectiveFrom, to: rate.effectiveTo, before: firstRate).map {
                    CatalogRate(
                        effectiveFrom: rate.effectiveFrom, effectiveTo: $0.end, prices: rate.prices,
                        provenanceURL: rate.provenanceURL, verifiedAt: rate.verifiedAt
                    )
                }
            }
            if let position {
                guard !aliases.isEmpty || !rates.isEmpty else { continue }
                let current = models[position]
                models[position] = CatalogModel(
                    provider: current.provider, canonicalModelID: current.canonicalModelID,
                    aliases: current.aliases + aliases, rates: current.rates + rates
                )
            } else {
                // Without a name of its own left, nothing would ever look its prices up.
                guard !aliases.isEmpty else { continue }
                models.append(CatalogModel(
                    provider: model.provider, canonicalModelID: model.canonicalModelID, aliases: aliases, rates: rates
                ))
            }
            changed = true
        }
        return changed ? models : nil
    }

    private struct Trimmed {
        let end: String?
    }

    /// The part of a period before `limit` (exclusive, like every end date), or `nil` when none is.
    private static func period(from start: String, to end: String?, before limit: String?) -> Trimmed? {
        guard let limit else { return Trimmed(end: end) }
        guard start < limit else { return nil }
        return Trimmed(end: end.map { min($0, limit) } ?? limit)
    }

    private static func mergedID(_ id: String) -> String {
        id.hasSuffix(mergedSuffix) ? id : id.prefix(256 - mergedSuffix.count) + mergedSuffix
    }
}
