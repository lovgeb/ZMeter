import Foundation

/// Trigger reason for a `models.dev` pricing catalog refresh.
public enum ModelPricingCatalogRefreshReason: Equatable, Sendable {
    /// Background periodic/startup refresh governed by the 24-hour cache TTL.
    case automatic
    /// Asynchronous refresh triggered by encountering an unpriced cloud model,
    /// governed by the 15-minute retry cooldown.
    case unpricedModel
    /// User-initiated refresh from Settings ("Sync now"), bypassing TTL and cooldown.
    case manual
}

/// Outcome of a conditional `models.dev` pricing catalog refresh attempt.
public struct ModelPricingCatalogRefreshResult: Equatable, Sendable {
    public let catalog: ModelPricingCatalog?
    public let didChangeRates: Bool
    public let wasSkipped: Bool
    public let wasNotModified: Bool
    public let failure: ModelPricingCatalogSyncFailure?

    public init(
        catalog: ModelPricingCatalog?,
        didChangeRates: Bool = false,
        wasSkipped: Bool = false,
        wasNotModified: Bool = false,
        failure: ModelPricingCatalogSyncFailure? = nil
    ) {
        self.catalog = catalog
        self.didChangeRates = didChangeRates
        self.wasSkipped = wasSkipped
        self.wasNotModified = wasNotModified
        self.failure = failure
    }
}

/// Conditional ETag-backed cache and refresher for `https://models.dev/api.json`.
/// Persists validated catalogs atomically under `Caches/ZMeter/model-pricing/models-dev-v1.json`
/// and preserves the last valid cache whenever network or parsing errors occur.
public final class ModelPricingCatalogStore: @unchecked Sendable {
    public static let defaultTTL: TimeInterval = 24 * 60 * 60
    public static let defaultUnknownModelRetryCooldown: TimeInterval = 15 * 60
    public static let maxCacheFileBytes = 4 * 1024 * 1024

    public static let defaultEndpointURL: URL = {
        guard let url = URL(string: "https://models.dev/api.json") else {
            preconditionFailure("Invalid default models.dev endpoint URL")
        }
        return url
    }()

    public static var defaultCacheDirectoryURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Caches", directoryHint: .isDirectory)
        return base
            .appending(component: "ZMeter", directoryHint: .isDirectory)
            .appending(component: "model-pricing", directoryHint: .isDirectory)
    }

    public static var defaultCacheFileURL: URL {
        defaultCacheDirectoryURL.appending(component: "models-dev-v1.json", directoryHint: .notDirectory)
    }

    private let cacheFileURL: URL
    private let endpointURL: URL
    private let ttl: TimeInterval
    private let unknownModelRetryCooldown: TimeInterval
    private let transport: any ModelPricingCatalogTransport
    private let lock = NSLock()
    private var lastUnpricedModelRefreshAttemptAt: Date?

    public init(
        cacheFileURL: URL = ModelPricingCatalogStore.defaultCacheFileURL,
        endpointURL: URL = ModelPricingCatalogStore.defaultEndpointURL,
        ttl: TimeInterval = ModelPricingCatalogStore.defaultTTL,
        unknownModelRetryCooldown: TimeInterval = ModelPricingCatalogStore.defaultUnknownModelRetryCooldown,
        transport: any ModelPricingCatalogTransport = URLSessionModelPricingCatalogTransport()
    ) {
        self.cacheFileURL = cacheFileURL
        self.endpointURL = endpointURL
        self.ttl = max(0, ttl)
        self.unknownModelRetryCooldown = max(0, unknownModelRetryCooldown)
        self.transport = transport
    }

    /// Loads the last valid cached catalog from disk using `BoundedFileReader` (rejecting symlinks
    /// and oversized files). Returns `nil` when missing or corrupt.
    public func loadCached() -> ModelPricingCatalog? {
        lock.lock()
        let url = cacheFileURL
        lock.unlock()

        let path = POSIXFileSecurity.trimmedTrailingSlash(url.path(percentEncoded: false))
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let data = BoundedFileReader.readData(
            at: url,
            maxBytes: Self.maxCacheFileBytes,
            followSymlinks: false
        ) else {
            ZMeterLogger.shared.warning(
                "Rejected unreadable, oversized, or symlinked model pricing cache",
                category: "pricing",
                stage: "load",
                metadata: ["path": path]
            )
            return nil
        }

        let decoder = JSONFilePersistence.makeISO8601Decoder()
        let decoded = try? decoder.decode(ModelPricingCatalog.self, from: data)
        let isValidCatalog = decoded.map {
            $0.schemaVersion == ModelPricingCatalog.currentSchemaVersion && !$0.rates.isEmpty && $0.modelCount > 0
        } ?? false
        guard let decoded, isValidCatalog else {
            ZMeterLogger.shared.warning(
                "Ignoring corrupt or empty model pricing cache file",
                category: "pricing",
                stage: "load",
                metadata: ["path": path]
            )
            return nil
        }

        let sanitized = ModelPricingCatalog(
            schemaVersion: decoded.schemaVersion,
            fetchedAt: decoded.fetchedAt,
            etag: decoded.etag,
            modelCount: decoded.modelCount,
            rates: decoded.rates
        )
        guard !sanitized.rates.isEmpty else { return nil }
        return sanitized
    }

    /// Writes a validated catalog atomically to disk.
    public func save(_ catalog: ModelPricingCatalog) throws {
        guard !catalog.rates.isEmpty else { return }
        lock.lock()
        let url = cacheFileURL
        lock.unlock()
        try JSONFilePersistence.writeAtomically(catalog, to: url)
    }

    /// Returns whether an unpriced-model-triggered refresh is currently blocked by the 15-minute cooldown.
    public func isUnpricedModelRefreshInCooldown(now: Date = Date()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let lastAttempt = lastUnpricedModelRefreshAttemptAt else { return false }
        let elapsed = now.timeIntervalSince(lastAttempt)
        return elapsed.isFinite && elapsed >= 0 && elapsed < unknownModelRetryCooldown
    }

    /// Refreshes `models.dev/api.json` with conditional `If-None-Match` headers when required by `reason`.
    /// Keeps the last valid cached catalog active on network errors, oversized responses, or corrupt JSON.
    public func refreshIfNeeded(
        reason: ModelPricingCatalogRefreshReason = .automatic,
        now: Date = Date()
    ) async -> ModelPricingCatalogRefreshResult {
        let cached = loadCached()
        if let skipped = skippedRefreshResult(reason: reason, cached: cached, now: now) {
            return skipped
        }

        do {
            let outcome = try await transport.fetchCatalog(from: endpointURL, ifNoneMatch: cached?.etag)
            switch outcome {
            case let .notModified(etag):
                return handleNotModified(cached: cached, etag: etag, now: now)
            case let .fetched(data, etag):
                return handleFetched(data: data, etag: etag, cached: cached, now: now)
            }
        } catch {
            let failure = ModelPricingCatalogSyncFailure.from(error)
            ZMeterLogger.shared.warning(
                "models.dev pricing sync failed: \(ZMeterLogger.redact(String(describing: error)))",
                category: "pricing",
                stage: "sync"
            )
            return ModelPricingCatalogRefreshResult(
                catalog: cached,
                didChangeRates: false,
                wasSkipped: false,
                failure: failure
            )
        }
    }

    private func skippedRefreshResult(
        reason: ModelPricingCatalogRefreshReason,
        cached: ModelPricingCatalog?,
        now: Date
    ) -> ModelPricingCatalogRefreshResult? {
        switch reason {
        case .automatic:
            if let cached, !cached.isStale(now: now, ttl: ttl) {
                return ModelPricingCatalogRefreshResult(
                    catalog: cached,
                    didChangeRates: false,
                    wasSkipped: true
                )
            }
        case .unpricedModel:
            if isUnpricedModelRefreshInCooldown(now: now) {
                return ModelPricingCatalogRefreshResult(
                    catalog: cached,
                    didChangeRates: false,
                    wasSkipped: true
                )
            }
            recordUnpricedModelAttempt(at: now)
        case .manual:
            break
        }
        return nil
    }

    private func handleNotModified(
        cached: ModelPricingCatalog?,
        etag: String?,
        now: Date
    ) -> ModelPricingCatalogRefreshResult {
        guard let cached else {
            return ModelPricingCatalogRefreshResult(
                catalog: nil,
                didChangeRates: false,
                wasSkipped: false,
                wasNotModified: true
            )
        }
        let refreshed = cached.refreshingMetadata(fetchedAt: now, etag: etag)
        persistSafely(refreshed)
        return ModelPricingCatalogRefreshResult(
            catalog: refreshed,
            didChangeRates: false,
            wasSkipped: false,
            wasNotModified: true
        )
    }

    private func handleFetched(
        data: Data,
        etag: String?,
        cached: ModelPricingCatalog?,
        now: Date
    ) -> ModelPricingCatalogRefreshResult {
        guard let parsed = ModelPricingCatalogParser.parse(data, fetchedAt: now, etag: etag) else {
            ZMeterLogger.shared.warning(
                "Failed to parse models.dev pricing catalog; keeping previous cache",
                category: "pricing",
                stage: "sync"
            )
            return ModelPricingCatalogRefreshResult(
                catalog: cached,
                didChangeRates: false,
                wasSkipped: false,
                failure: .invalidPayload
            )
        }
        persistSafely(parsed)
        let didChange = parsed.contentHash != cached?.contentHash
        return ModelPricingCatalogRefreshResult(
            catalog: parsed,
            didChangeRates: didChange,
            wasSkipped: false
        )
    }

    private func recordUnpricedModelAttempt(at date: Date) {
        lock.lock()
        lastUnpricedModelRefreshAttemptAt = date
        lock.unlock()
    }

    private func persistSafely(_ catalog: ModelPricingCatalog) {
        do {
            try save(catalog)
        } catch {
            ZMeterLogger.shared.warning(
                "Failed to persist models.dev pricing cache: \(ZMeterLogger.redact(error.localizedDescription))",
                category: "pricing",
                stage: "write"
            )
        }
    }
}
