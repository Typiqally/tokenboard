import Foundation
import XCTest
@testable import TokenboardCore

/// The price list fetched from GitHub: what is accepted, and how it joins the list installed on this Mac.
final class PublishedPricingCatalogTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-29T12:00:00Z")!

    // MARK: Accepting

    func testTheListInTheRepositoryIsAccepted() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../Resources/tokenboard-pricing.json").standardized
        let catalog = try PublishedPricingCatalog.load(Data(contentsOf: file), now: .distantFuture)
        XCTAssertEqual(catalog.origin.url, PublishedPricingCatalog.url.absoluteString)
        XCTAssertGreaterThan(catalog.models.count, 50)
    }

    func testModelsOfAToolThisVersionDoesNotKnowAreLeftOut() throws {
        let data = catalog(models: [model("gpt-a"), model("future", provider: "tool_from_2030"), model("pi-x", provider: "pi")])
        XCTAssertEqual(try PublishedPricingCatalog.load(data, now: now).models.map(\.canonicalModelID), ["gpt-a"])
        XCTAssertThrowsError(try PricingCatalogLoader().load(data), "a local file stays strict")
    }

    func testAnInvalidModelOfAKnownToolStillRefusesTheWholeList() {
        for bad in [
            model("gpt-a", output: "-1"),
            model("gpt-a", provenance: "https://prices.example/"),
            #"{"provider":7,"canonicalModelID":"x","aliases":[],"rates":[]}"#,
        ] {
            XCTAssertThrowsError(try PublishedPricingCatalog.load(catalog(models: [model("gpt-b"), bad]), now: now))
        }
    }

    func testOnlyTheProjectsOwnAddressIsAcceptedAsOrigin() {
        for url in [
            "https://raw.githubusercontent.com/Typiqally/tokenboard/other/Resources/tokenboard-pricing.json",
            "https://openai.com/api/pricing/",
        ] {
            XCTAssertThrowsError(try PublishedPricingCatalog.load(catalog(origin: url), now: now))
        }
        XCTAssertThrowsError(
            try PublishedPricingCatalog.load(catalog(kind: "official_research", origin: "https://openai.com/api/pricing/"), now: now)
        ) { XCTAssertEqual($0 as? PublishedCatalogError, .unexpectedOrigin) }
    }

    func testAListDatedInTheFutureIsRefusedSoItCannotBlockLaterOnes() throws {
        XCTAssertNoThrow(try PublishedPricingCatalog.load(catalog(generatedAt: "2026-12-30T11:00:00Z"), now: now))
        XCTAssertThrowsError(try PublishedPricingCatalog.load(catalog(generatedAt: "2026-12-30T13:00:00Z"), now: now)) {
            XCTAssertEqual($0 as? PublishedCatalogError, .datedInTheFuture)
        }
    }

    func testAListWithoutAnyModelToPriceIsRefused() {
        for models in [[], [model("future", provider: "tool_from_2030")]] {
            XCTAssertThrowsError(try PublishedPricingCatalog.load(catalog(models: models), now: now)) {
                XCTAssertEqual($0 as? PublishedCatalogError, .empty)
            }
        }
    }

    // MARK: Combining

    func testPeriodsBeforeTheNewerListBeginsKeepTheUsersPrices() throws {
        let mine = try researched(generatedAt: "2026-12-01T00:00:00Z", models: [
            model("gpt-a", output: "9", from: "2026-01-01"),
        ])
        let theirs = try published(generatedAt: "2026-12-02T00:00:00Z", models: [
            model("gpt-a", output: "5", from: "2026-06-01"),
        ])

        let merged = try XCTUnwrap(PublishedPricingCatalog.combine(installed: mine, published: theirs, now: now))

        let gpt = try XCTUnwrap(merged.models.first)
        XCTAssertEqual(gpt.rates.map(\.effectiveFrom), ["2026-01-01", "2026-06-01"])
        XCTAssertEqual(gpt.rates.map(\.effectiveTo), ["2026-06-01", nil])
        XCTAssertEqual(gpt.rates.map { $0.prices[.output] }, [9, 5])
        XCTAssertEqual(gpt.aliases.map(\.effectiveTo), ["2026-06-01", nil])
        XCTAssertNil(try PublishedPricingCatalog.combine(installed: merged, published: theirs, now: now))
    }

    func testAProjectListIsReplacedOnlyByANewerOne() throws {
        let old = try published(generatedAt: "2026-12-01T00:00:00Z", models: [model("gpt-old")])
        let new = try published(generatedAt: "2026-12-02T00:00:00Z", models: [model("gpt-new")])
        XCTAssertEqual(try PublishedPricingCatalog.combine(installed: old, published: new, now: now), new)
        XCTAssertNil(try PublishedPricingCatalog.combine(installed: new, published: old, now: now))
        XCTAssertNil(try PublishedPricingCatalog.combine(installed: new, published: new, now: now))
    }

    func testANewerProjectListKeepsModelsOnlyTheUsersListHas() throws {
        let mine = try researched(generatedAt: "2026-12-01T00:00:00Z", models: [model("gpt-a", output: "9"), model("gpt-mine")])
        let theirs = try published(generatedAt: "2026-12-02T00:00:00Z", models: [model("gpt-a", output: "5"), model("gpt-b")])

        let merged = try XCTUnwrap(PublishedPricingCatalog.combine(installed: mine, published: theirs, now: now))

        XCTAssertEqual(merged.models.map(\.canonicalModelID), ["gpt-a", "gpt-b", "gpt-mine"])
        XCTAssertEqual(output(of: "gpt-a", in: merged), 5, "the newer list decides a price both have")
        XCTAssertEqual(merged.catalogID, "published-merged")
        XCTAssertEqual(merged.origin, mine.origin, "still the user's list, so a bundled one never replaces it")
        XCTAssertEqual(merged.generatedAt, theirs.generatedAt)
        XCTAssertNotNil(merged.exchangeRates)
        XCTAssertNil(try PublishedPricingCatalog.combine(installed: merged, published: theirs, now: now), "the next check changes nothing")
    }

    func testAnOlderProjectListOnlyAddsWhatTheUsersListLacks() throws {
        let mine = try researched(generatedAt: "2026-12-05T00:00:00Z", models: [model("gpt-a", output: "9")])
        let theirs = try published(generatedAt: "2026-12-02T00:00:00Z", models: [model("gpt-a", output: "5"), model("gpt-b")])

        let merged = try XCTUnwrap(PublishedPricingCatalog.combine(installed: mine, published: theirs, now: now))

        XCTAssertEqual(merged.models.map(\.canonicalModelID), ["gpt-a", "gpt-b"])
        XCTAssertEqual(output(of: "gpt-a", in: merged), 9)
        XCTAssertNil(try PublishedPricingCatalog.combine(installed: merged, published: theirs, now: now))
        let nothingNew = try published(generatedAt: "2026-12-03T00:00:00Z", models: [model("gpt-a")])
        XCTAssertNil(try PublishedPricingCatalog.combine(installed: mine, published: nothingNew, now: now))
    }

    func testAWithdrawnModelLosesItsPriceInAMergedListToo() throws {
        let mine = try researched(generatedAt: "2026-12-01T00:00:00Z", models: [model("gpt-mine"), model("gpt-wrong")])
        let withdrawn = #"{"provider":"codex","canonicalModelID":"gpt-wrong","aliases":[{"observedModelID":"gpt-wrong","effectiveFrom":"2026-01-01","effectiveTo":null}],"rates":[]}"#
        let theirs = try published(generatedAt: "2026-12-02T00:00:00Z", models: [withdrawn])

        let merged = try XCTUnwrap(PublishedPricingCatalog.combine(installed: mine, published: theirs, now: now))

        XCTAssertNil(output(of: "gpt-wrong", in: merged))
        XCTAssertNotNil(output(of: "gpt-mine", in: merged))
    }

    func testAUsersListDatedInTheFutureDoesNotKeepPublishedPricesOut() throws {
        let mine = try researched(generatedAt: "2036-12-01T00:00:00Z", models: [model("gpt-a", output: "9"), model("gpt-mine")])
        let theirs = try published(generatedAt: "2026-12-02T00:00:00Z", models: [model("gpt-a", output: "5")])

        let merged = try XCTUnwrap(PublishedPricingCatalog.combine(installed: mine, published: theirs, now: now))

        XCTAssertEqual(output(of: "gpt-a", in: merged), 5)
        XCTAssertEqual(merged.generatedAt, theirs.generatedAt)
        XCTAssertNil(try PublishedPricingCatalog.combine(installed: merged, published: theirs, now: now))
    }

    func testAnUpdatedAppAddsTheModelsItsOlderVersionLeftOutOfTheSameList() throws {
        let filtered = try published(generatedAt: "2026-12-02T00:00:00Z", models: [model("gpt-a")])
        let whole = try published(generatedAt: "2026-12-02T00:00:00Z", models: [model("gpt-a"), model("gpt-b")])
        XCTAssertEqual(try PublishedPricingCatalog.combine(installed: filtered, published: whole, now: now), whole)
        XCTAssertNil(try PublishedPricingCatalog.combine(installed: whole, published: filtered, now: now))
    }

    func testAUsersListWithNothingOfItsOwnBecomesTheProjectList() throws {
        let mine = try researched(generatedAt: "2026-12-01T00:00:00Z", models: [model("gpt-a")])
        let theirs = try published(generatedAt: "2026-12-02T00:00:00Z", models: [model("gpt-a"), model("gpt-b")])
        XCTAssertEqual(try PublishedPricingCatalog.combine(installed: mine, published: theirs, now: now), theirs)
    }

    func testAnAliasOnlyTheUsersListKnowsIsKeptAndNeverClaimsAModelTwice() throws {
        let mine = try researched(generatedAt: "2026-12-01T00:00:00Z", models: [
            model("gpt-a", aliases: ["gpt-a", "gpt-a-preview"]), model("gpt-wrong", aliases: ["gpt-b"]),
        ])
        let theirs = try published(generatedAt: "2026-12-02T00:00:00Z", models: [model("gpt-a"), model("gpt-b")])

        let merged = try XCTUnwrap(PublishedPricingCatalog.combine(installed: mine, published: theirs, now: now))

        XCTAssertEqual(merged.models.map { $0.aliases.map(\.observedModelID) }, [["gpt-a", "gpt-a-preview"], ["gpt-b"]])
    }

    func testMergedIdentifiersStayWithinTheirLimitAndDoNotGrow() throws {
        let long = String(repeating: "x", count: 256)
        let mine = try researched(generatedAt: "2026-12-05T00:00:00Z", id: long, models: [model("gpt-a")])
        let first = try XCTUnwrap(PublishedPricingCatalog.combine(
            installed: mine, published: published(generatedAt: "2026-12-02T00:00:00Z", models: [model("gpt-b")]), now: now
        ))
        let second = try XCTUnwrap(PublishedPricingCatalog.combine(
            installed: first, published: published(generatedAt: "2026-12-03T00:00:00Z", models: [model("gpt-c")]), now: now
        ))
        XCTAssertEqual(first.catalogID.count, 256)
        XCTAssertEqual(second.catalogID, first.catalogID)
    }

    // MARK: Fixtures

    private func output(of model: String, in catalog: ValidatedPricingCatalog) -> Decimal? {
        catalog.models.first { $0.canonicalModelID == model }?.rates.first?.prices[.output]
    }

    private func published(generatedAt: String, models: [String]) throws -> ValidatedPricingCatalog {
        try PublishedPricingCatalog.load(catalog(generatedAt: generatedAt, models: models), now: now)
    }

    private func researched(generatedAt: String, id: String = "mine", models: [String]) throws -> ValidatedPricingCatalog {
        try PricingCatalogValidator().validate(PricingCatalogLoader().load(catalog(
            id: id, generatedAt: generatedAt, kind: "official_research", origin: "https://openai.com/api/pricing/", models: models
        )))
    }

    private func catalog(
        id: String = "published",
        generatedAt: String = "2026-12-29T00:00:00Z",
        kind: String = "tokenboard_repository",
        origin: String = PublishedPricingCatalog.url.absoluteString,
        models: [String]? = nil
    ) -> Data {
        publishedCatalogData(id: id, generatedAt: generatedAt, kind: kind, origin: origin, models: models ?? [model("gpt-a")])
    }

    private func model(
        _ id: String,
        provider: String = "codex",
        aliases: [String]? = nil,
        output: String = "30",
        provenance: String = "https://openai.com/api/pricing/",
        from: String = "2026-01-01"
    ) -> String {
        publishedCatalogModel(
            id, provider: provider, aliases: aliases, output: output, provenance: provenance, from: from
        )
    }
}

func publishedCatalogData(
    id: String,
    generatedAt: String,
    kind: String = "tokenboard_repository",
    origin: String = PublishedPricingCatalog.url.absoluteString,
    models: [String]
) -> Data {
    Data(#"""
    {"schemaVersion":2,"catalogID":"\#(id)","generatedAt":"\#(generatedAt)","origin":{"kind":"\#(kind)","url":"\#(origin)"},
    "exchangeRates":{"baseCurrency":"USD","effectiveDate":"2026-12-22","verifiedAt":"2026-12-22","provenanceURL":"https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml","rates":{"USD":"1","EUR":"0.85","JPY":"150","GBP":"0.75","CNY":"7"}},
    "models":[\#(models.joined(separator: ","))]}
    """#.utf8)
}

func publishedCatalogModel(
    _ id: String,
    provider: String = "codex",
    aliases: [String]? = nil,
    output: String = "30",
    provenance: String = "https://openai.com/api/pricing/",
    from: String = "2026-01-01"
) -> String {
    let aliases = (aliases ?? [id]).map { #"{"observedModelID":"\#($0)","effectiveFrom":"\#(from)","effectiveTo":null}"# }
    return #"""
    {"provider":"\#(provider)","canonicalModelID":"\#(id)","aliases":[\#(aliases.joined(separator: ","))],
    "rates":[{"effectiveFrom":"\#(from)","effectiveTo":null,"prices":{"input_uncached":"5","output":"\#(output)"},
    "provenanceURL":"\#(provenance)","verifiedAt":"2026-12-01"}]}
    """#
}
