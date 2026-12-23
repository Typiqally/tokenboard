import XCTest
@testable import TokenboardCore

final class ModelVendorTests: XCTestCase {
    func testAModelIsPricedByItsMakerWhicheverToolRanIt() {
        XCTAssertEqual(key(.pi, "claude-sonnet-4.5"), [Provider.claudeCode.rawValue, "claude-sonnet-4-5"])
        XCTAssertEqual(key(.pi, "gpt-5.1"), [Provider.codex.rawValue, "gpt-5.1"])
        XCTAssertEqual(key(.pi, "gemini-test-pro"), [Provider.geminiCLI.rawValue, "gemini-test-pro"])
        XCTAssertEqual(key(.claudeCode, "claude-sonnet-4.5"), [Provider.claudeCode.rawValue, "claude-sonnet-4.5"])
        XCTAssertEqual(key(.pi, "some-model"), [Provider.pi.rawValue, "some-model"], "an unknown family is not guessed at")
    }

    /// The bundled catalog prices a Claude model run through another tool. Copilot's log does not say how long cache
    /// writes live, so only those tokens stay unpriced, and the rows stay split by tool.
    func testAnotherToolsClaudeUsageIsPricedByTheBundledCatalogAndSplitByTool() throws {
        let data = try Data(contentsOf: TestRepository.root.appending(path: "Resources/tokenboard-pricing.json"))
        let catalog = try PricingCatalogValidator().validate(PricingCatalogLoader().load(data))
        let claude = try XCTUnwrap(catalog.models.first { $0.canonicalModelID == "claude-opus-5-5" })
        let rates = claude.rates.flatMap { rate in
            rate.prices.map { metric, price in
                StoredPriceRate(
                    provider: claude.provider, canonicalModelID: claude.canonicalModelID, metric: metric,
                    usdPerMillion: price, effectiveFrom: rate.effectiveFrom, effectiveTo: rate.effectiveTo,
                    provenanceURL: rate.provenanceURL, verifiedAt: rate.verifiedAt
                )
            }
        }
        let aliases = claude.aliases.map {
            StoredModelAlias(
                provider: claude.provider, observedModelID: $0.observedModelID,
                canonicalModelID: claude.canonicalModelID, effectiveFrom: $0.effectiveFrom, effectiveTo: $0.effectiveTo
            )
        }
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-01T12:00:00Z"))
        func row(_ tool: Provider, _ metric: UsageMetric) -> DailyUsageRow {
            DailyUsageRow(
                localDay: LocalDay(date: date, calendar: Calendar(identifier: .gregorian)), provider: tool,
                observedModelID: "claude-opus-5.5", metric: metric, aggregation: .additive, quantity: 1_000_000
            )
        }
        let resolver = try PriceResolver(pricing: PricingSnapshot(catalogIDs: [catalog.catalogID], rates: rates, aliases: aliases))
        let analysis = try resolver.analyze(rows: [
            row(.pi, .inputUncached), row(.pi, .inputCacheRead), row(.pi, .inputCacheWrite5m), row(.pi, .output),
            row(.copilotCLI, .inputUncached), row(.copilotCLI, .inputCacheWrite), row(.copilotCLI, .output)
        ])

        // $4 input, $0.20 cache read, $5 five-minute cache write, $20 output per million.
        let pi = try XCTUnwrap(analysis.models.first { $0.provider == .pi })
        XCTAssertEqual(pi.knownAPIEquivalentUSD, Decimal(string: "29.2"))
        XCTAssertEqual(pi.unpricedTokens, 0)
        let copilot = try XCTUnwrap(analysis.models.first { $0.provider == .copilotCLI })
        XCTAssertEqual(copilot.knownAPIEquivalentUSD, 24)
        XCTAssertEqual(copilot.unpricedTokens, 1_000_000)
        XCTAssertEqual(analysis.models.count, 2)
        XCTAssertEqual(analysis.resolution, PriceResolution(tokenTotal: 7_000_000, knownUSD: Decimal(string: "53.2")!, unpricedTokens: 1_000_000))
        XCTAssertEqual(analysis.unpricedUsage.map(\.reason), [.missingRate])
    }

    func testTheResearchPromptAsksOnlyForModelsWithAnOfficialVendor() {
        let paths = AgentPricingPaths(currentCatalog: URL(filePath: "/c.json"), temporaryCatalog: URL(filePath: "/t.json"))
        let prompt = AgentPromptBuilder().build(paths: paths, coverageTargets: [
            PricingResearchTarget(provider: .pi, observedModelID: "claude-new-9.9"),
            PricingResearchTarget(provider: .pi, observedModelID: "some-model"),
        ])
        XCTAssertTrue(prompt.contains("- claude_code / claude-new-9-9"))
        XCTAssertFalse(prompt.contains("some-model"))
        XCTAssertTrue(prompt.contains("For Google/Gemini model pricing, use exact hosts ai.google.dev,"))
    }

    private func key(_ tool: Provider, _ model: String) -> [String] {
        let key = ModelPriceKey(tool: tool, observedModelID: model)
        return [key.provider.rawValue, key.modelID]
    }
}
