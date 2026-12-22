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
