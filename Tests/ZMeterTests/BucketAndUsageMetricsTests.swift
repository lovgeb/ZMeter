import Foundation
import XCTest
@testable import ZMeterCore

final class BucketAndUsageMetricsTests: XCTestCase {
    func testBucketAddMatchesAddBreakdownAndSaturates() {
        var viaAdd = Bucket()
        viaAdd.add(
            tokens: 1500, input: 200, output: 300, cacheRead: 700, cacheWrite: 200, reasoning: 100,
            estimatedCostUSD: 1.25, pricedTokens: 1200, estimatedCacheSavingsUSD: 0.75, pricedCacheTokens: 600
        )

        var viaBreakdown = Bucket(tokens: 1500)
        viaBreakdown.addBreakdown(
            input: 200, output: 300, cacheRead: 700, cacheWrite: 200, reasoning: 100,
            estimatedCostUSD: 1.25, pricedTokens: 1200, estimatedCacheSavingsUSD: 0.75, pricedCacheTokens: 600
        )
        XCTAssertEqual(viaAdd, viaBreakdown)

        var saturated = Bucket(
            tokens: 42, input: Int.max, output: Int.max, cacheRead: Int.max, cacheWrite: Int.max,
            reasoning: Int.max, pricedTokens: Int.max, pricedCacheTokens: Int.max
        )
        saturated.addBreakdown(
            input: 1, output: 1, cacheRead: 1, cacheWrite: 1, reasoning: 1,
            estimatedCostUSD: 0.5, pricedTokens: 1, estimatedCacheSavingsUSD: 0.25, pricedCacheTokens: 1
        )
        XCTAssertEqual(saturated.tokens, 42)
        XCTAssertEqual(saturated.input, Int.max)
        XCTAssertEqual(saturated.output, Int.max)
        XCTAssertEqual(saturated.cacheRead, Int.max)
        XCTAssertEqual(saturated.cacheWrite, Int.max)
        XCTAssertEqual(saturated.reasoning, Int.max)
        XCTAssertEqual(saturated.pricedTokens, Int.max)
        XCTAssertEqual(saturated.pricedCacheTokens, Int.max)
    }

    func testModelSegmentAndAgentModelRowCacheProperties() throws {
        let row = AgentModelRow(
            model: "claude-sonnet-4", tokens: 1000, input: 100, output: 150, cacheRead: 700,
            cacheWrite: 50, estimatedCostUSD: 1.5, pricedTokens: 1000
        )
        XCTAssertEqual(try XCTUnwrap(row.cacheHitRate), 700.0 / 850.0, accuracy: 1e-9)
        XCTAssertNil(AgentModelRow(model: "claude-sonnet-4", tokens: 0, input: 0, output: 0, cacheRead: 0).cacheHitRate)

        let segment = ModelSegment(
            model: "claude-sonnet-4", tokens: 2000, input: 200, output: 300, cacheRead: 1000, cacheWrite: 500,
            reasoning: 0, estimatedCostUSD: 2.0, pricedTokens: 1500, estimatedCacheSavingsUSD: 3.0,
            pricedCacheTokens: 800
        )
        let bucket = Bucket(
            tokens: 2000, input: 200, output: 300, cacheRead: 1000, cacheWrite: 500, reasoning: 0,
            estimatedCostUSD: 2.0, pricedTokens: 1500, estimatedCacheSavingsUSD: 3.0, pricedCacheTokens: 800
        )
        XCTAssertTrue(segment.hasEstimatedCost)
        XCTAssertTrue(segment.hasPartialCostCoverage)
        XCTAssertTrue(segment.hasEstimatedCacheSavings)
        XCTAssertTrue(segment.hasPartialCacheSavingsCoverage)
        XCTAssertEqual(try XCTUnwrap(segment.cacheHitRate), 1000.0 / 1700.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(segment.cacheSavingsPercent), 60.0, accuracy: 1e-9)
        XCTAssertEqual(segment.hasEstimatedCost, bucket.hasEstimatedCost)
        XCTAssertEqual(segment.hasPartialCostCoverage, bucket.hasPartialCostCoverage)
        XCTAssertEqual(segment.hasEstimatedCacheSavings, bucket.hasEstimatedCacheSavings)
        XCTAssertEqual(segment.hasPartialCacheSavingsCoverage, bucket.hasPartialCacheSavingsCoverage)
        XCTAssertEqual(try XCTUnwrap(segment.cacheHitRate), try XCTUnwrap(bucket.cacheHitRate), accuracy: 1e-9)
        XCTAssertEqual(
            try XCTUnwrap(segment.cacheSavingsPercent),
            try XCTUnwrap(bucket.cacheSavingsPercent),
            accuracy: 1e-9
        )
    }

    func testUsageMetricsThresholdBoundariesAndNonFiniteSavings() throws {
        let atThresholdBucket = Bucket(
            tokens: 1000, input: 100, cacheRead: 900, estimatedCostUSD: 0.0001, pricedTokens: 500,
            estimatedCacheSavingsUSD: 0.0001, pricedCacheTokens: 500
        )
        XCTAssertFalse(atThresholdBucket.hasEstimatedCost)
        XCTAssertFalse(atThresholdBucket.hasPartialCostCoverage)
        XCTAssertFalse(atThresholdBucket.hasEstimatedCacheSavings)
        XCTAssertNil(atThresholdBucket.cacheSavingsPercent)

        let aboveBucket = Bucket(
            tokens: 1000, input: 100, cacheRead: 900, estimatedCostUSD: 0.00011, pricedTokens: 500,
            estimatedCacheSavingsUSD: 0.00011, pricedCacheTokens: 500
        )
        XCTAssertTrue(aboveBucket.hasEstimatedCost)
        XCTAssertTrue(aboveBucket.hasPartialCostCoverage)
        XCTAssertTrue(aboveBucket.hasEstimatedCacheSavings)
        XCTAssertEqual(try XCTUnwrap(aboveBucket.cacheSavingsPercent), 50.0, accuracy: 1e-9)

        let atThresholdSegment = ModelSegment(
            model: "claude-sonnet-4", tokens: 1000, input: 100, output: 0, cacheRead: 900, cacheWrite: 0,
            reasoning: 0, estimatedCostUSD: 0.0001, pricedTokens: 500, estimatedCacheSavingsUSD: 0.0001,
            pricedCacheTokens: 500
        )
        XCTAssertFalse(atThresholdSegment.hasEstimatedCost)
        XCTAssertFalse(atThresholdSegment.hasPartialCostCoverage)
        XCTAssertFalse(atThresholdSegment.hasEstimatedCacheSavings)
        XCTAssertNil(atThresholdSegment.cacheSavingsPercent)

        for nonFinite in [Double.nan, Double.infinity, -Double.infinity] {
            let bucket = Bucket(
                tokens: 1000, input: 100, cacheRead: 900, estimatedCostUSD: 1.0, pricedTokens: 1000,
                estimatedCacheSavingsUSD: nonFinite, pricedCacheTokens: 900
            )
            let segment = ModelSegment(
                model: "claude-sonnet-4", tokens: 1000, input: 100, output: 0, cacheRead: 900, cacheWrite: 0,
                reasoning: 0, estimatedCostUSD: 1.0, pricedTokens: 1000, estimatedCacheSavingsUSD: nonFinite,
                pricedCacheTokens: 900
            )
            XCTAssertFalse(bucket.hasEstimatedCacheSavings)
            XCTAssertNil(bucket.cacheSavingsPercent)
            XCTAssertFalse(segment.hasEstimatedCacheSavings)
            XCTAssertNil(segment.cacheSavingsPercent)
        }
    }

    func testBucketJSONEncodingIncludesDerivedCacheAndCoverageFields() throws {
        let bucket = Bucket(
            tokens: 1500, messages: 5, input: 200, output: 300, cacheRead: 800, cacheWrite: 200, reasoning: 0,
            estimatedCostUSD: 2.5, pricedTokens: 1000, estimatedCacheSavingsUSD: 1.5, pricedCacheTokens: 500
        )
        let data = try JSONEncoder().encode(bucket)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["tokens"] as? Int, 1500)
        XCTAssertEqual(json["messages"] as? Int, 5)
        XCTAssertEqual(try XCTUnwrap(json["cacheHitRate"] as? Double), 800.0 / 1200.0, accuracy: 1e-9)
        XCTAssertEqual(json["hasPartialCacheSavingsCoverage"] as? Bool, true)
        XCTAssertEqual(json["hasPartialCostCoverage"] as? Bool, true)
        XCTAssertEqual(try JSONDecoder().decode(Bucket.self, from: data), bucket)

        let emptyData = try JSONEncoder().encode(Bucket())
        let emptyJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: emptyData) as? [String: Any])
        XCTAssertNil(emptyJSON["cacheHitRate"])
        XCTAssertEqual(emptyJSON["hasPartialCacheSavingsCoverage"] as? Bool, false)
        XCTAssertEqual(emptyJSON["hasPartialCostCoverage"] as? Bool, false)
    }
}
