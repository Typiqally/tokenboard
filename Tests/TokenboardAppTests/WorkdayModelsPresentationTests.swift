import AppKit
import TokenboardCore
import XCTest
@testable import TokenboardApp
@testable import TokenboardAppLogic

@MainActor
final class WorkdayModelsPresentationTests: XCTestCase {
    // MARK: Names and logos

    func testReadableNamesFollowTheVendorsOwnSpelling() {
        let names: [(id: String, name: String, spoken: String, maker: ModelMaker)] = [
            ("claude-opus-5-5", "Opus 5.5", "Claude Opus 5.5", .claude),
            ("claude-opus-5", "Opus 5", "Claude Opus 5", .claude),
            ("claude-haiku-4-5-20251001", "Haiku 4.5", "Claude Haiku 4.5", .claude),
            ("claude-3-5-sonnet-20241022", "Sonnet 3.5", "Claude Sonnet 3.5", .claude),
            ("claude-opus-4-20250514", "Opus 4", "Claude Opus 4", .claude),
            ("claude-opus-5-5-fast", "Opus 5.5 Fast", "Claude Opus 5.5 Fast", .claude),
            ("gpt-5", "GPT-5", "GPT-5", .openAI),
            ("gpt-6.3-astra", "GPT-6.3 Astra", "GPT-6.3 Astra", .openAI),
            ("gpt-5.1-codex-max", "GPT-5.1 Codex Max", "GPT-5.1 Codex Max", .openAI),
            ("gpt-5-2025-08-07", "GPT-5", "GPT-5", .openAI),
            ("gpt-4o", "GPT-4o", "GPT-4o", .openAI),
            ("gpt-oss-20b", "GPT-OSS 20B", "GPT-OSS 20B", .openAI),
            ("codex-mini-latest", "Codex Mini", "Codex Mini", .openAI),
            ("o4-mini", "o4-mini", "o4-mini", .openAI),
        ]
        for expected in names {
            let identity = ModelIdentity(observedModelID: expected.id)
            XCTAssertEqual(identity.name, expected.name, expected.id)
            XCTAssertEqual(identity.spokenName, expected.spoken, expected.id)
            XCTAssertEqual(identity.maker, expected.maker, expected.id)
        }
    }

    func testAnUnfamiliarIdentifierIsShownAsItIsRatherThanGuessed() {
        for id in ["mystery_model.v2", "claude", "claude-5", "gpt", "<synthetic>", "octopus-1"] {
            XCTAssertEqual(ModelIdentity(observedModelID: id).name, id)
        }
        XCTAssertEqual(ModelIdentity(observedModelID: "mystery_model.v2").maker, .other)
        let opaque = ModelIdentity(observedModelID: Self.opaqueID)
        XCTAssertEqual(opaque.name, "Unidentified model")
        XCTAssertEqual(opaque.maker, .other)
    }

    func testEveryCatalogModelHasAReadableNameThatNoOtherModelOfItsGenerationShares() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Resources/tokenboard-pricing.json")
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let ids = try XCTUnwrap(catalog["models"] as? [[String: Any]]).compactMap { $0["canonicalModelID"] as? String }
        XCTAssertFalse(ids.isEmpty)
        for id in ids {
            let identity = ModelIdentity(observedModelID: id)
            XCTAssertNotEqual(identity.name, id, "\(id) has no readable name")
            XCTAssertNotEqual(identity.maker, .other, id)
        }
        // Dated snapshots of one model share its name; nothing else may.
        let undated = Set(ids.map { $0.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression) })
        XCTAssertEqual(Set(ids.map { ModelIdentity(observedModelID: $0).name }).count, undated.count)
    }

    func testLogosLoadAsVectorImages() {
        XCTAssertNotNil(ModelLogoView.image(for: .claude))
        XCTAssertEqual(ModelLogoView.image(for: .openAI)?.isTemplate, true, "follows the label colour")
        XCTAssertEqual(ModelLogoView.image(for: .claude)?.isTemplate, false, "keeps its brand colour")
        XCTAssertNil(ModelLogoView.image(for: .other))
    }

    // MARK: Rows

    func testRowsShowShareTokensAndCostAndAddUpToTheDay() throws {
        let models = try XCTUnwrap(make([
            model("claude-opus-5-5", 214_306_118, usd: "61.40"),
            model("gpt-6.3-astra", 71_920_455, usd: "12.90", provider: .codex),
            model("claude-opus-5-6", 18_404_212, usd: "0", unpriced: 18_404_212),
            model("claude-haiku-5-5", 7_817_118, usd: "2.50"),
        ]))

        XCTAssertEqual(models.caption, "tokens, estimate")
        XCTAssertEqual(models.rows.map(\.name), ["Opus 5.5", "GPT-6.3 Astra", "Opus 5.6", "Haiku 5.5"])
        XCTAssertEqual(models.rows.map(\.shareTitle), ["69%", "23%", "6%", "2%"])
        XCTAssertEqual(models.rows.map(\.tokenTitle), ["214M", "71.9M", "18.4M", "7.82M"])
        XCTAssertEqual(models.rows.map(\.costTitle), ["≈ $61.40", "≈ $12.90", "no price", "≈ $2.50"])
        XCTAssertEqual(models.rows.map { $0.warning != nil }, [false, false, true, false])
        XCTAssertEqual(
            models.rows[0].accessibilityTitle,
            "Claude Opus 5.5, 69 percent, 214,306,118 tokens, about $61.40 API equivalent"
        )
        XCTAssertEqual(
            models.rows[2].accessibilityTitle,
            "Claude Opus 5.6, 6 percent, 18,404,212 tokens, no price"
        )
        XCTAssertTrue(models.rows[2].help.contains("claude-opus-5-6"), "the exact id stays reachable")
    }

    func testAPartlyPricedModelKeepsItsKnownCostAndSaysWhatIsLeftOut() throws {
        let row = try XCTUnwrap(make([model("gpt-5.1-codex-max", 21_770_900, usd: "1.95", unpriced: 6_300_000)])?.rows.first)

        XCTAssertEqual(row.costTitle, "≈ $1.95")
        XCTAssertTrue(try XCTUnwrap(row.warning).contains("6.30M"))
        XCTAssertTrue(row.accessibilityTitle.hasSuffix("about $1.95 API equivalent, 6,300,000 tokens without a price"))
    }

    func testAKnownFreeModelIsNotUnpriced() throws {
        let row = try XCTUnwrap(make([model("gpt-oss-20b", 4_120_000, usd: "0")])?.rows.first)

        XCTAssertEqual(row.costTitle, "≈ $0.00")
        XCTAssertNil(row.warning)
    }

    func testSmallModelsShareOneRowThatStillShowsMissingPrices() throws {
        let rows = try XCTUnwrap(make([
            model("claude-opus-5-5", 168_220_400, usd: "48.20"),
            model("gpt-6.3-astra", 61_904_118, usd: "11.10"),
            model("claude-haiku-4-5-20251001", 34_118_052, usd: "4.30"),
            model("gpt-5.1-codex-max", 21_770_900, usd: "1.95", unpriced: 6_300_000),
            model("claude-sonnet-5-5", 12_210_000, usd: "3.05"),
            model(Self.opaqueID, 8_400_000, usd: "0", unpriced: 8_400_000),
            model("gpt-oss-20b", 4_120_000, usd: "0"),
            model("claude-opus-5-6", 1_704_433, usd: "0", unpriced: 1_704_433),
        ])).rows

        XCTAssertEqual(rows.map(\.name), ["Opus 5.5", "GPT-6.3 Astra", "Haiku 4.5", "GPT-5.1 Codex Max", "4 other models"])
        XCTAssertEqual(rows.map(\.shareTitle), ["54%", "20%", "11%", "7%", "8%"], "shares add up to 100")
        XCTAssertEqual(rows[4].tokenTitle, "26.4M")
        XCTAssertEqual(rows[4].costTitle, "≈ $3.05")
        XCTAssertNotNil(rows[4].warning)
        XCTAssertNil(rows[4].maker)
        XCTAssertTrue(rows[4].help.contains("Unidentified model"))
        XCTAssertTrue(rows[4].help.contains("claude-opus-5-6"))
    }

    func testAFifthModelGetsItsOwnRowInsteadOfAnOtherRowOfOne() throws {
        let ids = ["claude-opus-5-5", "gpt-5", "gpt-5.1", "gpt-5.2", "gpt-5.4"]
        let rows = try XCTUnwrap(make(ids.enumerated().map { model($1, Int64(500 - $0), usd: "1") })).rows
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(rows.last?.name, "GPT-5.4")
    }

    func testDatedSnapshotsOfOneModelShareARow() throws {
        let rows = try XCTUnwrap(make([
            model("gpt-5", 600, usd: "1"),
            model("claude-haiku-4-5", 500, usd: "1.50"),
            model("claude-haiku-4-5-20251001", 400, usd: "0.50", unpriced: 100),
        ])).rows

        XCTAssertEqual(rows.map(\.name), ["Haiku 4.5", "GPT-5"], "ranked by their joint tokens")
        XCTAssertEqual(rows[0].tokenTitle, "900")
        XCTAssertEqual(rows[0].costTitle, "≈ $2.00")
        XCTAssertNotNil(rows[0].warning)
        XCTAssertTrue(rows[0].help.contains("claude-haiku-4-5, claude-haiku-4-5-20251001"))
    }

    func testATinyShareIsNotShownAsZeroPercent() throws {
        let rows = try XCTUnwrap(make([model("gpt-5", 1_000_000, usd: "1"), model("gpt-5.1", 10, usd: "0")])).rows
        XCTAssertEqual(rows.map(\.shareTitle), ["100%", "<1%"])
        XCTAssertTrue(rows[1].accessibilityTitle.contains("less than 1 percent"))
    }

    func testCostFollowsTheDisplayCurrencyAndNeverSubstitutesAnotherOne() throws {
        let euro = try XCTUnwrap(make([model("gpt-5", 100, usd: "10")], currency: .eur, rates: [.eur: Decimal(string: "0.5")!]))
        XCTAssertEqual(euro.rows[0].costTitle, "≈ €5.00")

        let missing = try XCTUnwrap(make(
            [model("gpt-5", 100, usd: "10"), model("gpt-9", 50, usd: "0", unpriced: 50)], currency: .eur, rates: [:]
        ))
        XCTAssertEqual(missing.rows.map(\.costTitle), ["—", "no price"])
        XCTAssertTrue(missing.rows[0].accessibilityTitle.hasSuffix("EUR estimate unavailable"))
    }

    func testCaptionAndSpeechNameTheTokenScope() throws {
        let models = try XCTUnwrap(make([model("gpt-5", 100, usd: "1")], scopeLabel: "output tokens"))
        XCTAssertEqual(models.caption, "output tokens, estimate")
        XCTAssertTrue(models.rows[0].accessibilityTitle.contains("100 output tokens"))
    }

    func testADayWithoutTokensHasNoModels() {
        XCTAssertNil(make([]))
        XCTAssertNil(make([model("gpt-5", 0, usd: "0")]))
    }

    // MARK: Popover

    func testTheSelectedDayCarriesItsOwnModels() throws {
        let state = try WorkdayPopoverPresentationTests.readyState(todayModels: [
            model("claude-opus-5-5", 412_640_118, usd: "98.40"),
        ])
        func day(_ offset: Int) throws -> WorkdayDayPresentation {
            let presentation = WorkdayPopoverPresentation.make(
                state: state, dayOffset: offset,
                now: WorkdayPopoverPresentationTests.now, calendar: WorkdayPopoverPresentationTests.calendar
            )
            guard case let .ready(day) = presentation.content else { throw XCTSkip("not ready") }
            return day
        }
        XCTAssertEqual(try day(0).models?.rows.map(\.name), ["Opus 5.5"])
        XCTAssertNil(try day(1).models, "yesterday has no model detail in the fixture")
    }

    func testModelsLeadUntilProjectsAreTrackedAndAChoiceIsKept() {
        XCTAssertEqual(DaySplitTab.shown(choice: nil, projects: .offer(title: "")), .models)
        XCTAssertEqual(DaySplitTab.shown(choice: nil, projects: .rows(trailingTitle: "", rows: [])), .projects)
        XCTAssertEqual(DaySplitTab.shown(choice: .projects, projects: .offer(title: "")), .projects)
        XCTAssertEqual(DaySplitTab.shown(choice: .models, projects: .rows(trailingTitle: "", rows: [])), .models)
    }

    // MARK: Fixtures

    static let opaqueID = "unknown-" + String(repeating: "a", count: 64)

    private func make(
        _ models: [ModelUsageBreakdown],
        scopeLabel: String = "tokens",
        currency: DisplayCurrency = .usd,
        rates: [DisplayCurrency: Decimal]? = nil
    ) -> WorkdayModelsPresentation? {
        WorkdayModelsPresentation.make(models: models, scopeLabel: scopeLabel, currency: currency, rates: rates)
    }

    private func model(
        _ id: String, _ tokens: Int64, usd: String, unpriced: Int64 = 0, provider: Provider = .claudeCode
    ) -> ModelUsageBreakdown {
        ModelUsageBreakdown(
            provider: provider, observedModelID: id, tokenTotal: tokens,
            knownAPIEquivalentUSD: Decimal(string: usd)!, unpricedTokens: unpriced
        )
    }
}
