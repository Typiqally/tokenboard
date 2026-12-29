import Foundation

public enum PricingCatalogUpgradePolicy {
    public static func shouldReplaceRepositoryCatalog(
        _ current: ValidatedPricingCatalog,
        with candidate: ValidatedPricingCatalog
    ) -> Bool {
        guard current.origin.kind == .tokenboardRepository,
              candidate.origin.kind == .tokenboardRepository else {
            return false
        }
        // The same list read by an older version, which had left out models of a tool it did not know.
        let completes = candidate.generatedAt == current.generatedAt && candidate.catalogID == current.catalogID
            && candidate.models.count > current.models.count
        return completes || isNewer(candidate, than: current)
    }

    static func isNewer(_ candidate: ValidatedPricingCatalog, than current: ValidatedPricingCatalog) -> Bool {
        guard let currentDate = timestamp(current.generatedAt),
              let candidateDate = timestamp(candidate.generatedAt) else {
            return false
        }
        return candidateDate > currentDate
    }

    static func timestamp(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: value) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)
    }
}
