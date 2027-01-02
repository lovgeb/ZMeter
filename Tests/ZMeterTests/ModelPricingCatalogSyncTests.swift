import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class ModelPricingCatalogSyncTests: XCTestCase {
    static let sampleModelsDevJSON = """
    {
      "openrouter": {
        "id": "openrouter",
        "models": {
          "nova-pro-2027": {
            "id": "nova-pro-2027",
            "cost": { "input": 9.0, "output": 27.0, "cache_read": 0.9, "cache_write": 11.0 }
          }
        }
      },
      "acme": {
        "id": "acme",
        "models": {
          "nova-pro-2027": {
            "id": "nova-pro-2027",
            "cost": { "input": 4.0, "output": 16.0, "cache_read": 0.4, "cache_write": 5.0 }
          },
          "broken-negative": {
            "id": "broken-negative",
            "cost": { "input": -1.0, "output": 5.0 }
          },
          "broken-bool": {
            "id": "broken-bool",
            "cost": { "input": true, "output": 5.0 }
          },
          "missing-cost": {
            "id": "missing-cost"
          }
        }
      },
      "anthropic": {
        "id": "anthropic",
        "models": {
          "claude-sonnet-4": {
            "id": "claude-sonnet-4",
            "cost": { "input": 6.0, "output": 24.0, "cache_read": 0.6, "cache_write": 7.5 }
          }
        }
      }
    }
    """

    func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-models-dev-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func makeIsolatedDefaults() throws -> UserDefaults {
        let suite = "ZMeterTests.ModelPricingCatalog.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    func testParserSkipsMalformedEntriesAndPrefersFirstPartyForBareKeys() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = Data(Self.sampleModelsDevJSON.utf8)
        let catalog = try XCTUnwrap(ModelPricingCatalogParser.parse(data, fetchedAt: now, etag: "\"v1\""))

        XCTAssertEqual(catalog.modelCount, 3)
        XCTAssertEqual(catalog.etag, "\"v1\"")
        XCTAssertEqual(catalog.rates["openrouter/nova-pro-2027"]?.inputPerMillionUSD, 9.0)
        XCTAssertEqual(catalog.rates["acme/nova-pro-2027"]?.inputPerMillionUSD, 4.0)
        XCTAssertEqual(catalog.rates["nova-pro-2027"]?.inputPerMillionUSD, 4.0)
        XCTAssertNil(catalog.rates["acme/broken-negative"])
        XCTAssertNil(catalog.rates["acme/broken-bool"])
        XCTAssertNil(catalog.rates["acme/missing-cost"])

        XCTAssertNil(ModelPricingCatalogParser.parse(Data("not json".utf8)))
        XCTAssertNil(ModelPricingCatalogParser.parse(Data("{}".utf8)))
    }

    func testPrecedenceCustomBeatsTokscaleBeatsLocalZeroBeatsModelsDevBeatsBundled() throws {
        let catalog = try XCTUnwrap(
            ModelPricingCatalogParser.parse(Data(Self.sampleModelsDevJSON.utf8), fetchedAt: Date())
        )
        let customRate = TokenPricingRate(inputPerMillionUSD: 100.0, outputPerMillionUSD: 200.0)
        let resolver = LocalPricingResolver(
            customRates: ["anthropic/claude-sonnet-4": customRate],
            autoPriceLocalModels: true,
            overlayStatus: .loaded(count: 1, skippedCount: 0),
            useBundledFallback: true,
            remoteCatalog: catalog
        )
        let tokens = GraphJSON.TokenBreakdown(
            input: 1_000_000, output: 1_000_000, cacheRead: 0, cacheWrite: 0, reasoning: 0
        )

        // 1. custom-pricing.json beats tokscale, models.dev, and bundled
        let customRow = GraphJSON.ClientRow(
            client: "claude", modelId: "claude-sonnet-4", providerId: "anthropic", tokens: tokens, cost: 42.0
        )
        XCTAssertEqual(try XCTUnwrap(resolver.resolveCostUSD(for: customRow)), 300.0, accuracy: 0.0001)

        // 2. existing tokscale cost beats models.dev and bundled
        let tokscaleRow = GraphJSON.ClientRow(
            client: "claude", modelId: "nova-pro-2027", providerId: "acme", tokens: tokens, cost: 12.5
        )
        XCTAssertEqual(try XCTUnwrap(resolver.resolveCostUSD(for: tokscaleRow)), 12.5, accuracy: 0.0001)

        // 3. $0 local-model rule beats models.dev even when model name matches catalog
        let localRow = GraphJSON.ClientRow(
            client: "opencode", modelId: "nova-pro-2027", providerId: "ollama", tokens: tokens, cost: nil
        )
        XCTAssertEqual(try XCTUnwrap(resolver.resolveCostUSD(for: localRow)), 0.0, accuracy: 0.0001)

        // 4. models.dev catalog beats BundledFallbackPricingTable (claude-sonnet-4 bare = 6 + 24 = 30 vs bundled 18)
        let remoteOverridesBundledRow = GraphJSON.ClientRow(
            client: "claude", modelId: "claude-sonnet-4", providerId: nil, tokens: tokens, cost: nil
        )
        XCTAssertEqual(
            try XCTUnwrap(resolver.resolveCostUSD(for: remoteOverridesBundledRow)),
            30.0,
            accuracy: 0.0001
        )

        // 5. models.dev resolves newly launched cloud model absent from bundled table
        let newCloudModelRow = GraphJSON.ClientRow(
            client: "opencode", modelId: "nova-pro-2027", providerId: "acme", tokens: tokens, cost: nil
        )
        XCTAssertEqual(try XCTUnwrap(resolver.resolveCostUSD(for: newCloudModelRow)), 20.0, accuracy: 0.0001)

        // 6. BundledFallbackPricingTable still resolves models absent from models.dev catalog
        let bundledOnlyRow = GraphJSON.ClientRow(
            client: "codex", modelId: "gpt-4o", providerId: "openai", tokens: tokens, cost: nil
        )
        XCTAssertEqual(try XCTUnwrap(resolver.resolveCostUSD(for: bundledOnlyRow)), 12.5, accuracy: 0.0001)
    }

    func testCacheTTLAndConditional304PreservesPricingFingerprint() async throws {
        let dir = try makeTempDirectory()
        let cacheURL = dir
            .appending(component: "model-pricing", directoryHint: .isDirectory)
            .appending(component: "models-dev-v1.json", directoryHint: .notDirectory)

        let payload = Data(Self.sampleModelsDevJSON.utf8)
        let transport = RecordingModelPricingTransport { _, etag in
            if etag == "\"etag-1\"" {
                return .notModified(etag: "\"etag-1\"")
            }
            return .fetched(data: payload, etag: "\"etag-1\"")
        }

        let store = ModelPricingCatalogStore(
            cacheFileURL: cacheURL,
            ttl: 24 * 60 * 60,
            unknownModelRetryCooldown: 15 * 60,
            transport: transport
        )

        let initialTime = Date(timeIntervalSince1970: 1_800_000_000)
        let initial = await store.refreshIfNeeded(reason: .automatic, now: initialTime)
        XCTAssertFalse(initial.wasSkipped)
        XCTAssertTrue(initial.didChangeRates)
        XCTAssertNil(initial.failure)
        XCTAssertEqual(transport.requestCount, 1)
        XCTAssertEqual(transport.receivedETags, [nil])
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path(percentEncoded: false)))

        let resolverV1 = LocalPricingResolver(remoteCatalog: initial.catalog)

        // Within 24h: automatic refresh skips network completely
        let withinTTLTime = initialTime.addingTimeInterval(6 * 60 * 60)
        let skipped = await store.refreshIfNeeded(reason: .automatic, now: withinTTLTime)
        XCTAssertTrue(skipped.wasSkipped)
        XCTAssertFalse(skipped.didChangeRates)
        XCTAssertEqual(transport.requestCount, 1)

        // Past 24h: sends If-None-Match and handles HTTP 304 without changing pricingFingerprint
        let expiredTime = initialTime.addingTimeInterval(25 * 60 * 60)
        let notModified = await store.refreshIfNeeded(reason: .automatic, now: expiredTime)
        XCTAssertFalse(notModified.wasSkipped)
        XCTAssertTrue(notModified.wasNotModified)
        XCTAssertFalse(notModified.didChangeRates)
        XCTAssertNil(notModified.failure)
        XCTAssertEqual(transport.requestCount, 2)
        XCTAssertEqual(transport.receivedETags, [nil, "\"etag-1\""])
        XCTAssertEqual(notModified.catalog?.fetchedAt, expiredTime)

        let resolverAfter304 = LocalPricingResolver(remoteCatalog: notModified.catalog)
        XCTAssertEqual(resolverV1.pricingFingerprint, resolverAfter304.pricingFingerprint)
    }

    func testUnpricedModelTriggerEnforces15MinuteCooldownAndResolvesCost() async throws {
        let dir = try makeTempDirectory()
        let cacheURL = dir.appending(component: "models-dev-v1.json", directoryHint: .notDirectory)

        let payload = Data(Self.sampleModelsDevJSON.utf8)
        let transport = RecordingModelPricingTransport { _, _ in
            .fetched(data: payload, etag: "\"v2\"")
        }

        let catalogStore = ModelPricingCatalogStore(
            cacheFileURL: cacheURL,
            ttl: 24 * 60 * 60,
            unknownModelRetryCooldown: 15 * 60,
            transport: transport
        )

        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let first = await catalogStore.refreshIfNeeded(reason: .unpricedModel, now: baseTime)
        XCTAssertFalse(first.wasSkipped)
        XCTAssertTrue(first.didChangeRates)
        XCTAssertEqual(transport.requestCount, 1)

        // Within 15-minute cooldown: skipped
        let withinCooldown = await catalogStore.refreshIfNeeded(
            reason: .unpricedModel,
            now: baseTime.addingTimeInterval(10 * 60)
        )
        XCTAssertTrue(withinCooldown.wasSkipped)
        XCTAssertEqual(transport.requestCount, 1)

        // After 15-minute cooldown: allowed again
        let afterCooldown = await catalogStore.refreshIfNeeded(
            reason: .unpricedModel,
            now: baseTime.addingTimeInterval(16 * 60)
        )
        XCTAssertFalse(afterCooldown.wasSkipped)
        XCTAssertEqual(transport.requestCount, 2)

        let tokens = GraphJSON.TokenBreakdown(
            input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
        )
        let row = GraphJSON.ClientRow(
            client: "opencode", modelId: "nova-pro-2027", providerId: "acme", tokens: tokens, cost: nil
        )
        let resolverBefore = LocalPricingResolver()
        XCTAssertNil(resolverBefore.resolveCostUSD(for: row))
        let resolverAfter = LocalPricingResolver(remoteCatalog: first.catalog)
        XCTAssertEqual(try XCTUnwrap(resolverAfter.resolveCostUSD(for: row)), 4.0, accuracy: 0.0001)
    }
}
