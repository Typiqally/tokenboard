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

    /// Every token of a Claude response run through another tool has a price in the bundled catalog, as long as its
    /// log says how long cache writes live.
    func testAnotherToolsClaudeResponseIsFullyPricedByTheBundledCatalog() throws {
        let catalog = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Resources/tokenboard-pricing.json").standardized
        let validated = try PricingCatalogValidator().validate(PricingCatalogLoader().load(Data(contentsOf: catalog)))
        let models = validated.models.filter { $0.canonicalModelID.hasPrefix("claude-sonnet-4-5") }
        XCTAssertEqual(models.map(\.provider), [.claudeCode])
        let priced = Set(models.flatMap(\.rates).flatMap { $0.prices.keys })
        var adapter = PiAdapter(stableSourceID: "s")
        let split = #""input":10,"output":20,"cacheRead":30,"cacheWrite":40,"cacheWrite1h":0,"totalTokens":100"#
        let line = PiLines.assistant("e1", model: "anthropic/claude-sonnet-4.5", usage: split)
        guard case let .usage(record) = adapter.consume(line: line) else { return XCTFail("expected usage") }
        XCTAssertTrue(Set(record.usage.metrics.keys).isSubset(of: priced))
        XCTAssertEqual(ModelPriceKey(tool: .pi, observedModelID: record.usage.observedModelID).modelID, "claude-sonnet-4-5")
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
