import Foundation
import XCTest
@testable import TokenboardCore

final class PriceResolverTests: XCTestCase {
    func testPreparedResolverReusesOneValidatedPricingSnapshot() throws {
        let rows = [
            row(day: "2026-08-05", model: "gpt-observed", metric: .output, quantity: 1_000_000),
            row(day: "2026-08-05", model: "missing", metric: .output, quantity: 25)
        ]
        let snapshot = pricing(
            aliases: [alias(model: "gpt-observed")],
            rates: [rate(metric: .output, usd: "4", from: "2026-01-01")]
        )

        let resolver = try PriceResolver(pricing: snapshot)

        XCTAssertEqual(
            try resolver.resolve(rows: rows),
            PriceResolution(tokenTotal: 1_000_025, knownUSD: 4, unpricedTokens: 25)
        )
        XCTAssertEqual(try resolver.unpricedUsage(rows: rows).map(\.tokenCount), [25])
    }

    func testUnpricedUsageGroupsMissingAliasesRatesAndOpaqueModelsByObservedModel() throws {
        let opaqueIdentifier = "unknown-" + String(repeating: "b", count: 64)
        let rows = [
            row(
                day: "2026-08-04",
                provider: .claudeCode,
                model: "claude-fable-5",
                metric: .inputCacheRead,
                quantity: 10
            ),
            row(
                day: "2026-08-05",
                provider: .claudeCode,
                model: "claude-fable-5",
                metric: .output,
                quantity: 20
            ),
            row(day: "2026-08-05", model: "gpt-observed", metric: .output, quantity: 40),
            row(day: "2026-08-05", model: opaqueIdentifier, metric: .inputUncached, quantity: 50),
            row(
                day: "2026-08-05",
                model: "gpt-observed",
                metric: .detailReasoningOutput,
                aggregation: .informationalSubset,
                quantity: 1_000
            )
        ]
        let snapshot = pricing(
            aliases: [alias(model: "gpt-observed")],
            rates: [rate(metric: .inputUncached, usd: "2", from: "2026-01-01")]
        )

        let groups = try PriceResolver().unpricedUsage(rows: rows, pricing: snapshot)

        XCTAssertEqual(groups, [
            UnpricedUsageGroup(
                provider: .codex,
                observedModelID: opaqueIdentifier,
                canonicalModelID: nil,
                reason: .opaqueModel,
                tokenCount: 50,
                firstObservedDay: "2026-08-05",
                lastObservedDay: "2026-08-05"
            ),
            UnpricedUsageGroup(
                provider: .codex,
                observedModelID: "gpt-observed",
                canonicalModelID: "gpt-canonical",
                reason: .missingRate,
                tokenCount: 40,
                firstObservedDay: "2026-08-05",
                lastObservedDay: "2026-08-05"
            ),
            UnpricedUsageGroup(
                provider: .claudeCode,
                observedModelID: "claude-fable-5",
                canonicalModelID: nil,
                reason: .missingAlias,
                tokenCount: 30,
                firstObservedDay: "2026-08-04",
                lastObservedDay: "2026-08-05"
            )
        ])
    }

    func testSplitsTokensKnownCostAndUnpricedTokensByModelInOnePass() throws {
        let opaqueIdentifier = "unknown-" + String(repeating: "c", count: 64)
        let rows = [
            row(day: "2026-08-05", model: "gpt-observed", metric: .inputUncached, quantity: 1_000_000),
            row(day: "2026-08-06", model: "gpt-observed", metric: .inputUncached, quantity: 1_000_000),
            // No output rate: this model is only partly priced.
            row(day: "2026-08-05", model: "gpt-observed", metric: .output, quantity: 500_000),
            row(day: "2026-08-05", model: "gpt-free", metric: .inputUncached, quantity: 700_000),
            row(day: "2026-08-05", provider: .claudeCode, model: "claude-new", metric: .output, quantity: 700_000),
            row(day: "2026-08-05", model: opaqueIdentifier, metric: .output, quantity: 5),
            row(
                day: "2026-08-05",
                model: "gpt-observed",
                metric: .detailReasoningOutput,
                aggregation: .informationalSubset,
                quantity: 9_000
            )
        ]
        let resolver = try PriceResolver(pricing: pricing(
            aliases: [alias(model: "gpt-observed"), alias(model: "gpt-free", canonical: "gpt-free")],
            rates: [
                rate(metric: .inputUncached, usd: "2", from: "2026-01-01"),
                rate(canonical: "gpt-free", metric: .inputUncached, usd: "0", from: "2026-01-01")
            ]
        ))

        let analysis = try resolver.analyze(rows: rows)

        XCTAssertEqual(analysis.models, [
            ModelUsageBreakdown(
                provider: .codex, observedModelID: "gpt-observed",
                tokenTotal: 2_500_000, knownAPIEquivalentUSD: 4, unpricedTokens: 500_000
            ),
            ModelUsageBreakdown(
                provider: .claudeCode, observedModelID: "claude-new",
                tokenTotal: 700_000, knownAPIEquivalentUSD: 0, unpricedTokens: 700_000
            ),
            ModelUsageBreakdown(
                provider: .codex, observedModelID: "gpt-free",
                tokenTotal: 700_000, knownAPIEquivalentUSD: 0, unpricedTokens: 0
            ),
            ModelUsageBreakdown(
                provider: .codex, observedModelID: opaqueIdentifier,
                tokenTotal: 5, knownAPIEquivalentUSD: 0, unpricedTokens: 5
            )
        ], "sorted by tokens, then provider; free and unpriced stay distinct")
        XCTAssertEqual(analysis.models.reduce(0) { $0 + $1.tokenTotal }, analysis.resolution.tokenTotal)
        XCTAssertEqual(analysis.models.reduce(0) { $0 + $1.unpricedTokens }, analysis.resolution.unpricedTokens)
        XCTAssertEqual(analysis.models.reduce(Decimal.zero) { $0 + $1.knownAPIEquivalentUSD }, analysis.resolution.knownUSD)
    }

    func testResolvesEachAdditiveRowUsingHistoricalAliasAndExactMetricRate() throws {
        let rows = [
            row(day: "2026-08-31", model: "gpt-observed", metric: .inputUncached, quantity: 1_000_000),
            row(day: "2026-09-01", model: "gpt-observed", metric: .inputUncached, quantity: 1_000_000),
            row(day: "2026-09-01", model: "unknown-hash", metric: .inputUncached, quantity: 300_000),
            row(
                day: "2026-09-01",
                model: "gpt-observed",
                metric: .detailReasoningOutput,
                aggregation: .informationalSubset,
                quantity: 900_000
            )
        ]
        let snapshot = pricing(
            aliases: [alias(model: "gpt-observed")],
            rates: [
                rate(metric: .inputUncached, usd: "2.00", from: "2026-01-01"),
                rate(metric: .inputUncached, usd: "3.00", from: "2026-09-01")
            ]
        )

        let result = try PriceResolver().resolve(rows: rows, pricing: snapshot)

        XCTAssertEqual(result.tokenTotal, 2_300_000)
        XCTAssertEqual(result.knownUSD, Decimal(string: "5.00"))
        XCTAssertEqual(result.unpricedTokens, 300_000)
    }

    func testExplicitZeroRateIsKnownFreeRatherThanUnpriced() throws {
        let snapshot = pricing(
            aliases: [alias(model: "gpt-free")],
            rates: [rate(metric: .output, usd: "0", from: "2026-01-01")]
        )

        let result = try PriceResolver().resolve(
            rows: [row(day: "2026-08-05", model: "gpt-free", metric: .output, quantity: 1_000_000)],
            pricing: snapshot
        )

        XCTAssertEqual(result.tokenTotal, 1_000_000)
        XCTAssertEqual(result.knownUSD, .zero)
        XCTAssertEqual(result.unpricedTokens, 0)
    }

    func testOpaqueUnknownRowRemainsUnpricedDespiteLegacyAliasAndRate() throws {
        let opaqueIdentifier = "unknown-" + String(repeating: "b", count: 64)
        let snapshot = pricing(
            aliases: [alias(model: opaqueIdentifier)],
            rates: [rate(metric: .inputUncached, usd: "9", from: "2026-01-01")]
        )

        let result = try PriceResolver().resolve(
            rows: [row(
                day: "2026-08-05",
                model: opaqueIdentifier,
                metric: .inputUncached,
                quantity: 1_000_000
            )],
            pricing: snapshot
        )

        XCTAssertEqual(result.tokenTotal, 1_000_000)
        XCTAssertEqual(result.knownUSD, .zero)
        XCTAssertEqual(result.unpricedTokens, 1_000_000)
    }

    func testAliasGapLeavesTokensUnpricedAtExclusiveEnd() throws {
        let snapshot = pricing(
            aliases: [alias(model: "gpt-observed", from: "2026-01-01", to: "2026-02-01")],
            rates: [rate(metric: .inputUncached, usd: "7", from: "2026-01-01")]
        )

        let result = try PriceResolver().resolve(
            rows: [row(day: "2026-02-01", model: "gpt-observed", metric: .inputUncached, quantity: 40)],
            pricing: snapshot
        )

        XCTAssertEqual(result.tokenTotal, 40)
        XCTAssertEqual(result.knownUSD, .zero)
        XCTAssertEqual(result.unpricedTokens, 40)
    }

    func testUnclassifiedAndMissingCacheMetricsNeverBorrowBaseInputRate() throws {
        let snapshot = pricing(
            aliases: [alias(model: "gpt-observed")],
            rates: [rate(metric: .inputUncached, usd: "2.50", from: "2026-01-01")]
        )
        let rows = [
            row(day: "2026-08-05", model: "gpt-observed", metric: .inputUnclassified, quantity: 11),
            row(day: "2026-08-05", model: "gpt-observed", metric: .inputCacheRead, quantity: 13),
            row(day: "2026-08-05", model: "gpt-observed", metric: .inputCacheWrite, quantity: 17),
            row(day: "2026-08-05", model: "gpt-observed", metric: .inputCacheWrite5m, quantity: 19),
            row(day: "2026-08-05", model: "gpt-observed", metric: .inputCacheWrite1h, quantity: 23)
        ]

        let result = try PriceResolver().resolve(rows: rows, pricing: snapshot)

        XCTAssertEqual(result.tokenTotal, 83)
        XCTAssertEqual(result.knownUSD, .zero)
        XCTAssertEqual(result.unpricedTokens, 83)
    }

    func testRateGapLeavesTokensUnpricedAtExclusiveEnd() throws {
        let snapshot = pricing(
            aliases: [alias(model: "gpt-observed")],
            rates: [rate(metric: .output, usd: "10", from: "2026-01-01", to: "2026-04-01")]
        )

        let result = try PriceResolver().resolve(
            rows: [row(day: "2026-04-01", model: "gpt-observed", metric: .output, quantity: 80)],
            pricing: snapshot
        )

        XCTAssertEqual(result, PriceResolution(tokenTotal: 80, knownUSD: .zero, unpricedTokens: 80))
    }

    func testDuplicateAliasEffectiveStartIsAnIntegrityError() throws {
        let snapshot = pricing(
            aliases: [
                alias(model: "gpt-observed", canonical: "gpt-a"),
                alias(model: "gpt-observed", canonical: "gpt-b")
            ],
            rates: []
        )

        do {
            _ = try PriceResolver().resolve(
                rows: [row(day: "2026-08-05", model: "gpt-observed", metric: .output, quantity: 1)],
                pricing: snapshot
            )
            XCTFail("expected duplicate alias start to throw")
        } catch let error as PriceResolverError {
            XCTAssertEqual(
                error,
                .duplicateAliasEffectiveStart(
                    provider: .codex,
                    observedModelID: "gpt-observed",
                    effectiveFrom: "2026-01-01"
                )
            )
        }
    }

    func testDuplicateRateEffectiveStartIsAnIntegrityError() throws {
        let snapshot = pricing(
            aliases: [alias(model: "gpt-observed")],
            rates: [
                rate(metric: .output, usd: "10", from: "2026-01-01"),
                rate(metric: .output, usd: "20", from: "2026-01-01")
            ]
        )

        do {
            _ = try PriceResolver().resolve(
                rows: [row(day: "2026-08-05", model: "gpt-observed", metric: .output, quantity: 1)],
                pricing: snapshot
            )
            XCTFail("expected duplicate rate start to throw")
        } catch let error as PriceResolverError {
            XCTAssertEqual(
                error,
                .duplicateRateEffectiveStart(
                    provider: .codex,
                    canonicalModelID: "gpt-canonical",
                    metric: .output,
                    effectiveFrom: "2026-01-01"
                )
            )
        }
    }

    func testTokenAccumulationOverflowThrowsInsteadOfTrappingOrSaturating() throws {
        let rows = [
            row(day: "2026-08-05", model: "unknown", metric: .output, quantity: .max),
            row(day: "2026-08-06", model: "unknown", metric: .output, quantity: 1)
        ]

        do {
            _ = try PriceResolver().resolve(rows: rows, pricing: pricing(aliases: [], rates: []))
            XCTFail("expected token overflow to throw")
        } catch let error as PriceResolverError {
            XCTAssertEqual(error, .tokenTotalOverflow)
        }
    }

    func testNegativeAdditiveQuantityIsAnIntegrityError() throws {
        do {
            _ = try PriceResolver().resolve(
                rows: [row(day: "2026-08-05", model: "unknown", metric: .output, quantity: -1)],
                pricing: pricing(aliases: [], rates: [])
            )
            XCTFail("expected negative quantity to throw")
        } catch let error as PriceResolverError {
            XCTAssertEqual(error, .negativeQuantity)
        }
    }

    func testDecimalOverflowThrowsInsteadOfReturningAnInexactCost() throws {
        let overflowingRate = StoredPriceRate(
            provider: .codex,
            canonicalModelID: "gpt-canonical",
            metric: .output,
            usdPerMillion: .greatestFiniteMagnitude,
            effectiveFrom: "2026-01-01",
            effectiveTo: nil,
            provenanceURL: URL(string: "https://openai.com/api/pricing/")!,
            verifiedAt: "2026-08-05"
        )

        do {
            _ = try PriceResolver().resolve(
                rows: [row(day: "2026-08-05", model: "gpt-observed", metric: .output, quantity: 2)],
                pricing: pricing(aliases: [alias(model: "gpt-observed")], rates: [overflowingRate])
            )
            XCTFail("expected decimal overflow to throw")
        } catch let error as PriceResolverError {
            XCTAssertEqual(error, .decimalArithmeticFailure)
        }
    }

    func testLaterExpiringAliasDoesNotFallBackToOlderOpenEndedAlias() throws {
        let snapshot = pricing(
            aliases: [
                alias(model: "gpt-observed", canonical: "gpt-old", from: "2026-01-01"),
                alias(
                    model: "gpt-observed",
                    canonical: "gpt-new",
                    from: "2026-09-01",
                    to: "2026-10-01"
                )
            ],
            rates: [
                rate(canonical: "gpt-old", metric: .output, usd: "2", from: "2026-01-01"),
                rate(canonical: "gpt-new", metric: .output, usd: "3", from: "2026-01-01")
            ]
        )
        let rows = [
            row(day: "2026-08-31", model: "gpt-observed", metric: .output, quantity: 1_000_000),
            row(day: "2026-09-01", model: "gpt-observed", metric: .output, quantity: 1_000_000),
            row(day: "2026-10-01", model: "gpt-observed", metric: .output, quantity: 1_000_000)
        ]

        let result = try PriceResolver().resolve(rows: rows, pricing: snapshot)

        XCTAssertEqual(result.tokenTotal, 3_000_000)
        XCTAssertEqual(result.knownUSD, Decimal(string: "5"))
        XCTAssertEqual(result.unpricedTokens, 1_000_000)
    }

    func testLaterExpiringRateDoesNotFallBackToOlderOpenEndedRate() throws {
        let snapshot = pricing(
            aliases: [alias(model: "gpt-observed")],
            rates: [
                rate(metric: .output, usd: "2", from: "2026-01-01"),
                rate(metric: .output, usd: "3", from: "2026-09-01", to: "2026-10-01")
            ]
        )
        let rows = [
            row(day: "2026-08-31", model: "gpt-observed", metric: .output, quantity: 1_000_000),
            row(day: "2026-09-01", model: "gpt-observed", metric: .output, quantity: 1_000_000),
            row(day: "2026-10-01", model: "gpt-observed", metric: .output, quantity: 1_000_000)
        ]

        let result = try PriceResolver().resolve(rows: rows, pricing: snapshot)

        XCTAssertEqual(result.tokenTotal, 3_000_000)
        XCTAssertEqual(result.knownUSD, Decimal(string: "5"))
        XCTAssertEqual(result.unpricedTokens, 1_000_000)
    }

    func testProviderIsolatesBothAliasAndRateLookupKeys() throws {
        let snapshot = pricing(
            aliases: [
                alias(provider: .codex, model: "shared-model", canonical: "shared-canonical"),
                alias(provider: .claudeCode, model: "shared-model", canonical: "shared-canonical")
            ],
            rates: [
                rate(
                    provider: .codex,
                    canonical: "shared-canonical",
                    metric: .output,
                    usd: "2",
                    from: "2026-01-01"
                ),
                rate(
                    provider: .claudeCode,
                    canonical: "shared-canonical",
                    metric: .output,
                    usd: "7",
                    from: "2026-01-01"
                )
            ]
        )
        let rows = [
            row(
                day: "2026-08-05",
                provider: .codex,
                model: "shared-model",
                metric: .output,
                quantity: 1_000_000
            ),
            row(
                day: "2026-08-05",
                provider: .claudeCode,
                model: "shared-model",
                metric: .output,
                quantity: 1_000_000
            )
        ]

        let result = try PriceResolver().resolve(rows: rows, pricing: snapshot)

        XCTAssertEqual(result.tokenTotal, 2_000_000)
        XCTAssertEqual(result.knownUSD, Decimal(string: "9"))
        XCTAssertEqual(result.unpricedTokens, 0)
    }

    func testRejectsMalformedAndImpossibleEffectiveDates() throws {
        assertResolverError(.invalidEffectiveDate("2026-8-01")) {
            _ = try PriceResolver().resolve(
                rows: [],
                pricing: pricing(
                    aliases: [alias(model: "gpt-observed", from: "2026-8-01")],
                    rates: []
                )
            )
        }
        assertResolverError(.invalidEffectiveDate("2026-02-30")) {
            _ = try PriceResolver().resolve(
                rows: [],
                pricing: pricing(
                    aliases: [],
                    rates: [rate(metric: .output, usd: "2", from: "2026-02-30")]
                )
            )
        }
    }

    func testRejectsEqualAndReversedEffectiveIntervals() throws {
        assertResolverError(.invalidEffectiveInterval(from: "2026-02-01", to: "2026-02-01")) {
            _ = try PriceResolver().resolve(
                rows: [],
                pricing: pricing(
                    aliases: [
                        alias(model: "gpt-observed", from: "2026-02-01", to: "2026-02-01")
                    ],
                    rates: []
                )
            )
        }
        assertResolverError(.invalidEffectiveInterval(from: "2026-03-01", to: "2026-02-01")) {
            _ = try PriceResolver().resolve(
                rows: [],
                pricing: pricing(
                    aliases: [],
                    rates: [
                        rate(metric: .output, usd: "2", from: "2026-03-01", to: "2026-02-01")
                    ]
                )
            )
        }
    }

    func testRejectsExplicitAliasAndRateIntervalsOverlappingLaterStarts() throws {
        assertResolverError(
            .overlappingAliasIntervals(
                provider: .codex,
                observedModelID: "gpt-observed",
                earlierEffectiveFrom: "2026-01-01",
                laterEffectiveFrom: "2026-02-01"
            )
        ) {
            _ = try PriceResolver().resolve(
                rows: [],
                pricing: pricing(
                    aliases: [
                        alias(model: "gpt-observed", from: "2026-01-01", to: "2026-03-01"),
                        alias(model: "gpt-observed", from: "2026-02-01")
                    ],
                    rates: []
                )
            )
        }
        assertResolverError(
            .overlappingRateIntervals(
                provider: .codex,
                canonicalModelID: "gpt-canonical",
                metric: .output,
                earlierEffectiveFrom: "2026-01-01",
                laterEffectiveFrom: "2026-02-01"
            )
        ) {
            _ = try PriceResolver().resolve(
                rows: [],
                pricing: pricing(
                    aliases: [],
                    rates: [
                        rate(metric: .output, usd: "2", from: "2026-01-01", to: "2026-03-01"),
                        rate(metric: .output, usd: "3", from: "2026-02-01")
                    ]
                )
            )
        }
    }

    private func assertResolverError(
        _ expected: PriceResolverError,
        operation: () throws -> Void
    ) {
        do {
            try operation()
            XCTFail("expected resolver error \(expected)")
        } catch let error as PriceResolverError {
            XCTAssertEqual(error, expected)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    private func row(
        day value: String,
        provider: Provider = .codex,
        model: String,
        metric: UsageMetric,
        aggregation: MetricAggregation = .additive,
        quantity: Int64
    ) -> DailyUsageRow {
        DailyUsageRow(
            localDay: localDay(value),
            provider: provider,
            observedModelID: model,
            metric: metric,
            aggregation: aggregation,
            quantity: quantity
        )
    }

    private func alias(
        provider: Provider = .codex,
        model: String,
        canonical: String = "gpt-canonical",
        from: String = "2026-01-01",
        to: String? = nil
    ) -> StoredModelAlias {
        StoredModelAlias(
            provider: provider,
            observedModelID: model,
            canonicalModelID: canonical,
            effectiveFrom: from,
            effectiveTo: to
        )
    }

    private func rate(
        provider: Provider = .codex,
        canonical: String = "gpt-canonical",
        metric: UsageMetric,
        usd: String,
        from: String,
        to: String? = nil
    ) -> StoredPriceRate {
        StoredPriceRate(
            provider: provider,
            canonicalModelID: canonical,
            metric: metric,
            usdPerMillion: Decimal(string: usd)!,
            effectiveFrom: from,
            effectiveTo: to,
            provenanceURL: URL(string: "https://openai.com/api/pricing/")!,
            verifiedAt: "2026-08-05"
        )
    }

    private func pricing(aliases: [StoredModelAlias], rates: [StoredPriceRate]) -> PricingSnapshot {
        PricingSnapshot(catalogIDs: ["test"], rates: rates, aliases: aliases)
    }

    private func localDay(_ value: String) -> LocalDay {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        return LocalDay(date: formatter.date(from: value)!, calendar: calendar)
    }
}
