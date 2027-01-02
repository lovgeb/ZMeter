import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class RecordingModelPricingTransport: ModelPricingCatalogTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedETags: [String?] = []
    private var handler: @Sendable (URL, String?) async throws -> ModelPricingCatalogFetchOutcome

    init(
        handler: @escaping @Sendable (URL, String?) async throws -> ModelPricingCatalogFetchOutcome
    ) {
        self.handler = handler
    }

    func setHandler(
        _ next: @escaping @Sendable (URL, String?) async throws -> ModelPricingCatalogFetchOutcome
    ) {
        lock.lock()
        handler = next
        lock.unlock()
    }

    var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedETags.count
    }

    var receivedETags: [String?] {
        lock.lock()
        defer { lock.unlock() }
        return recordedETags
    }

    func fetchCatalog(
        from url: URL,
        ifNoneMatch etag: String?
    ) async throws -> ModelPricingCatalogFetchOutcome {
        let activeHandler: @Sendable (URL, String?) async throws -> ModelPricingCatalogFetchOutcome
        lock.lock()
        recordedETags.append(etag)
        activeHandler = handler
        lock.unlock()
        return try await activeHandler(url, etag)
    }
}

extension ModelPricingCatalogSyncTests {
    func testNetworkErrorOversizedAndCorruptPayloadPreserveLastValidCache() async throws {
        let dir = try makeTempDirectory()
        let cacheURL = dir.appending(component: "models-dev-v1.json", directoryHint: .notDirectory)

        let payload = Data(Self.sampleModelsDevJSON.utf8)
        let transport = RecordingModelPricingTransport { _, _ in
            .fetched(data: payload, etag: "\"good\"")
        }
        let store = ModelPricingCatalogStore(cacheFileURL: cacheURL, transport: transport)

        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let seeded = await store.refreshIfNeeded(reason: .manual, now: baseTime)
        let validCatalog = try XCTUnwrap(seeded.catalog)

        // Network failure keeps valid cache
        transport.setHandler { _, _ in throw URLError(.notConnectedToInternet) }
        let networkFailure = await store.refreshIfNeeded(reason: .manual, now: baseTime.addingTimeInterval(60))
        XCTAssertEqual(networkFailure.catalog, validCatalog)
        XCTAssertEqual(networkFailure.failure, .networkUnavailable)

        // Oversized response keeps valid cache
        transport.setHandler { _, _ in
            throw ModelPricingCatalogError.responseTooLarge(maxBytes: 2 * 1024 * 1024)
        }
        let oversizedFailure = await store.refreshIfNeeded(reason: .manual, now: baseTime.addingTimeInterval(120))
        XCTAssertEqual(oversizedFailure.catalog, validCatalog)
        XCTAssertEqual(oversizedFailure.failure, .responseTooLarge)

        // Corrupt JSON keeps valid cache
        transport.setHandler { _, _ in .fetched(data: Data("{corrupt".utf8), etag: "\"bad\"") }
        let corruptFailure = await store.refreshIfNeeded(reason: .manual, now: baseTime.addingTimeInterval(180))
        XCTAssertEqual(corruptFailure.catalog, validCatalog)
        XCTAssertEqual(corruptFailure.failure, .invalidPayload)
        XCTAssertEqual(store.loadCached(), validCatalog)
    }

    func testURLSessionTransportRejectsNonHTTPS() async {
        let transport = URLSessionModelPricingCatalogTransport()
        guard let insecureURL = URL(string: "http://models.dev/api.json") else {
            XCTFail("Expected URL")
            return
        }
        do {
            _ = try await transport.fetchCatalog(from: insecureURL, ifNoneMatch: nil)
            XCTFail("Expected non-HTTPS request to be rejected")
        } catch let error as ModelPricingCatalogError {
            XCTAssertEqual(error, .invalidURL)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testAutoSyncToggleBlocksBackgroundSyncWhileKeepingManualSyncAvailable() async throws {
        let dir = try makeTempDirectory()
        let defaults = try makeIsolatedDefaults()
        let cacheURL = dir.appending(component: "models-dev-v1.json", directoryHint: .notDirectory)
        let payload = Data(Self.sampleModelsDevJSON.utf8)
        let transport = RecordingModelPricingTransport { _, _ in
            .fetched(data: payload, etag: "\"manual-ok\"")
        }
        let catalogStore = ModelPricingCatalogStore(cacheFileURL: cacheURL, transport: transport)
        let store = Store(
            defaults: defaults,
            modelPricingCatalogStore: catalogStore,
            customPricingFileURL: dir.appending(component: LocalPricingResolver.fileName, directoryHint: .notDirectory),
            customPricingDirectoryURL: dir
        )

        XCTAssertTrue(store.autoSyncPricingCatalog)
        store.setAutoSyncPricingCatalog(false)
        XCTAssertFalse(store.autoSyncPricingCatalog)
        XCTAssertFalse(LocalPricingPersistence.loadAutoSyncPricingCatalog(from: defaults))

        // Automatic and unpriced-model syncs do nothing when auto-sync is disabled
        store.maybeRefreshModelPricingCatalog(reason: .automatic)
        store.maybeRefreshModelPricingCatalog(reason: .unpricedModel)
        XCTAssertFalse(store.isSyncingPricingCatalog)
        XCTAssertEqual(transport.requestCount, 0)

        // Manual "Sync now" still works
        store.syncPricingCatalogNow()
        let deadline = Date().addingTimeInterval(2.0)
        while store.modelPricingCatalog == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(transport.requestCount, 1)
        XCTAssertEqual(store.modelPricingCatalog?.modelCount, 3)
        XCTAssertEqual(store.localPricingResolver.remoteCatalog?.modelCount, 3)
    }

    @MainActor
    func testCustomPricingLiveCatalogCopyInEnglishAndChinese() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let twoHoursAgo = now.addingTimeInterval(-2 * 60 * 60)
        let catalog = try XCTUnwrap(
            ModelPricingCatalogParser.parse(Data(Self.sampleModelsDevJSON.utf8), fetchedAt: twoHoursAgo)
        )

        XCTAssertEqual(
            CustomPricingSectionView.catalogBadgeTitle(for: catalog, now: now, chinese: false),
            "Synced"
        )
        XCTAssertEqual(
            CustomPricingSectionView.catalogBadgeTitle(for: catalog, now: now, chinese: true),
            "已同步"
        )
        XCTAssertEqual(
            CustomPricingSectionView.catalogSubtitle(for: catalog, now: now, chinese: false),
            "models.dev · 3 models · Updated 2h ago"
        )
        XCTAssertEqual(
            CustomPricingSectionView.catalogSubtitle(for: catalog, now: now, chinese: true),
            "models.dev · 3 个模型 · 更新于 2 小时前"
        )
        XCTAssertEqual(
            CustomPricingSectionView.collapsedSummaryTitle(
                for: .loaded(count: 2, skippedCount: 0),
                catalog: catalog,
                now: now,
                chinese: false
            ),
            "Synced · 2 overrides"
        )
        XCTAssertEqual(
            CustomPricingSectionView.collapsedSummaryTitle(
                for: .loaded(count: 2, skippedCount: 0),
                catalog: catalog,
                now: now,
                chinese: true
            ),
            "已同步 · 2 条自定义"
        )
    }

    func testPricingCatalogSyncFailureLocalizedMessages() {
        let enErr = ModelPricingCatalogSyncFailure.responseTooLarge.localizedMessage(
            hasCachedCatalog: true,
            chinese: false
        )
        let zhErr = ModelPricingCatalogSyncFailure.responseTooLarge.localizedMessage(
            hasCachedCatalog: true,
            chinese: true
        )
        XCTAssertTrue(enErr.contains("2 MiB"))
        XCTAssertTrue(enErr.contains("cached catalog"))
        XCTAssertTrue(zhErr.contains("2 MiB"))
        XCTAssertTrue(zhErr.contains("本地缓存目录"))
    }
}
