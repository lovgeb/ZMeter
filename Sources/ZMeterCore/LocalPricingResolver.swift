import CryptoKit
import Foundation

/// Per-million-token USD pricing rates for a single model or `provider/model` key.
public struct TokenPricingRate: Codable, Equatable, Sendable {
    public let inputPerMillionUSD: Double
    public let outputPerMillionUSD: Double
    public let cacheReadPerMillionUSD: Double
    public let cacheWritePerMillionUSD: Double

    public static let zero = TokenPricingRate(
        inputPerMillionUSD: 0,
        outputPerMillionUSD: 0,
        cacheReadPerMillionUSD: 0,
        cacheWritePerMillionUSD: 0
    )

    public init(
        inputPerMillionUSD: Double,
        outputPerMillionUSD: Double,
        cacheReadPerMillionUSD: Double = 0,
        cacheWritePerMillionUSD: Double = 0
    ) {
        self.inputPerMillionUSD = inputPerMillionUSD
        self.outputPerMillionUSD = outputPerMillionUSD
        self.cacheReadPerMillionUSD = cacheReadPerMillionUSD
        self.cacheWritePerMillionUSD = cacheWritePerMillionUSD
    }

    public var isValid: Bool {
        Self.isValidRate(inputPerMillionUSD)
            && Self.isValidRate(outputPerMillionUSD)
            && Self.isValidRate(cacheReadPerMillionUSD)
            && Self.isValidRate(cacheWritePerMillionUSD)
    }

    public func costUSD(for tokens: GraphJSON.TokenBreakdown) -> Double {
        let inputCount = Double(SafeNumerics.clampNonNegative(tokens.input))
        let outputCount = Double(SafeNumerics.addingSaturating(tokens.output, tokens.reasoning))
        let cacheReadCount = Double(SafeNumerics.clampNonNegative(tokens.cacheRead))
        let cacheWriteCount = Double(SafeNumerics.clampNonNegative(tokens.cacheWrite))
        let weighted = inputCount * inputPerMillionUSD
            + outputCount * outputPerMillionUSD
            + cacheReadCount * cacheReadPerMillionUSD
            + cacheWriteCount * cacheWritePerMillionUSD
        let total = weighted / 1_000_000.0
        guard total.isFinite, total >= 0 else { return 0 }
        return total
    }

    static func isValidRate(_ value: Double) -> Bool {
        value.isFinite && value >= 0
    }
}

/// Load state for `custom-pricing.json`.
public enum LocalPricingOverlayStatus: Equatable, Sendable {
    case missing
    case loaded(count: Int, skippedCount: Int)
    case invalid(String)

    public var loadedCount: Int {
        switch self {
        case let .loaded(count, _):
            count
        case .missing, .invalid:
            0
        }
    }

    public var isActive: Bool {
        loadedCount > 0
    }

    public var isInvalid: Bool {
        if case .invalid = self {
            return true
        }
        return false
    }
}

/// Persistence for local pricing preferences kept outside `PortablePreferencesBundle` v1.
public enum LocalPricingPersistence {
    public static let autoPriceLocalModelsKey = "localPricingAutoZeroEnabled"
    public static let autoSyncPricingCatalogKey = "remotePricingAutoSyncEnabled"

    public static func loadAutoPriceLocalModels(
        from defaults: UserDefaults = ZMeterDefaults.shared
    ) -> Bool {
        guard defaults.object(forKey: autoPriceLocalModelsKey) != nil else {
            return true
        }
        return defaults.bool(forKey: autoPriceLocalModelsKey)
    }

    public static func saveAutoPriceLocalModels(
        _ enabled: Bool,
        to defaults: UserDefaults = ZMeterDefaults.shared
    ) {
        defaults.set(enabled, forKey: autoPriceLocalModelsKey)
    }
}

/// Offline-first pricing engine with strict precedence tiers:
/// 1. User `custom-pricing.json` overlay (`provider/model` then bare `model`), overriding even `tokscale` rates.
/// 2. Existing `tokscale` row cost when valid.
/// 3. Automatic `$0.00` local-model rules for local providers and open-weight model families.
/// 4. Cached `models.dev` live pricing catalog (`provider/model` then bare `model`).
/// 5. Bundled fallback USD rate table for common cloud models when `tokscale` cost is absent.
public struct LocalPricingResolver: Equatable, Sendable {
    public static let fileName = "custom-pricing.json"
    public static let maxCustomPricingBytes = BoundedFileReader.maxLocalConfigBytes

    public let customRates: [String: TokenPricingRate]
    public let autoPriceLocalModels: Bool
    public let overlayStatus: LocalPricingOverlayStatus
    public let useBundledFallback: Bool
    public let remoteCatalog: ModelPricingCatalog?

    /// Deterministic SHA-256 fingerprint of all pricing inputs that affect cost resolution
    /// (`customRates`, `autoPriceLocalModels`, `useBundledFallback`, and `remoteCatalog.contentHash`).
    /// Intentionally excludes `remoteCatalog.fetchedAt` and `etag` so unchanged HTTP 304 checks
    /// skip redundant session-index rescans.
    public var pricingFingerprint: String {
        var parts: [String] = [
            "v1",
            "auto=\(autoPriceLocalModels ? 1 : 0)",
            "bundled=\(useBundledFallback ? 1 : 0)"
        ]
        if let remoteHash = remoteCatalog?.contentHash, !remoteHash.isEmpty {
            parts.append("remote=\(remoteHash)")
        }
        parts.reserveCapacity(customRates.count + 4)
        for key in customRates.keys.sorted() {
            guard let rate = customRates[key] else { continue }
            let inputBits = Self.canonicalRateBits(rate.inputPerMillionUSD)
            let outputBits = Self.canonicalRateBits(rate.outputPerMillionUSD)
            let cacheReadBits = Self.canonicalRateBits(rate.cacheReadPerMillionUSD)
            let cacheWriteBits = Self.canonicalRateBits(rate.cacheWritePerMillionUSD)
            parts.append("\(key)=\(inputBits):\(outputBits):\(cacheReadBits):\(cacheWriteBits)")
        }
        let digest = SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static var defaultDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return base.appending(component: "ZMeter", directoryHint: .isDirectory)
    }

    public static var defaultFileURL: URL {
        defaultDirectoryURL.appending(component: fileName, directoryHint: .notDirectory)
    }

    public static let starterTemplateJSON = """
    {
      "anthropic/claude-sonnet-4": {
        "input": 3.0,
        "output": 15.0,
        "cacheRead": 0.3,
        "cacheWrite": 3.75
      },
      "ollama/qwen3-coder": {
        "input": 0,
        "output": 0,
        "cacheRead": 0,
        "cacheWrite": 0
      }
    }
    """

    public init(
        customRates: [String: TokenPricingRate] = [:],
        autoPriceLocalModels: Bool = true,
        overlayStatus: LocalPricingOverlayStatus = .missing,
        useBundledFallback: Bool = true,
        remoteCatalog: ModelPricingCatalog? = nil
    ) {
        var normalized: [String: TokenPricingRate] = [:]
        normalized.reserveCapacity(customRates.count)
        for (rawKey, rate) in customRates {
            let key = Self.normalizeKey(rawKey)
            guard !key.isEmpty, rate.isValid else { continue }
            normalized[key] = rate
        }
        self.customRates = normalized
        self.autoPriceLocalModels = autoPriceLocalModels
        self.overlayStatus = overlayStatus
        self.useBundledFallback = useBundledFallback
        self.remoteCatalog = remoteCatalog
    }

    /// Loads `custom-pricing.json` through `BoundedFileReader` while enforcing directory
    /// containment and rejecting symlinks or non-regular files.
    public static func load(
        from fileURL: URL = defaultFileURL,
        allowedDirectory: URL? = nil,
        autoPriceLocalModels: Bool = true,
        useBundledFallback: Bool = true,
        remoteCatalog: ModelPricingCatalog? = nil
    ) -> LocalPricingResolver {
        let expectedDirectory = allowedDirectory ?? defaultDirectoryURL
        let filePath = POSIXFileSecurity.trimmedTrailingSlash(fileURL.path(percentEncoded: false))
        guard isContainedInDirectory(fileURL: fileURL, allowedDirectory: expectedDirectory) else {
            logWarning("Rejected custom-pricing.json outside allowed directory", path: filePath)
            return emptyResolver(
                status: .invalid("Path outside allowed directory"),
                autoPriceLocalModels: autoPriceLocalModels,
                useBundledFallback: useBundledFallback,
                remoteCatalog: remoteCatalog
            )
        }
        guard FileManager.default.fileExists(atPath: filePath) else {
            return emptyResolver(
                status: .missing,
                autoPriceLocalModels: autoPriceLocalModels,
                useBundledFallback: useBundledFallback,
                remoteCatalog: remoteCatalog
            )
        }
        guard let data = BoundedFileReader.readData(
            at: fileURL,
            maxBytes: maxCustomPricingBytes,
            followSymlinks: false
        ) else {
            logWarning("Rejected unreadable, oversized, or symlinked custom-pricing.json", path: filePath)
            return emptyResolver(
                status: .invalid("Unreadable or disallowed file"),
                autoPriceLocalModels: autoPriceLocalModels,
                useBundledFallback: useBundledFallback,
                remoteCatalog: remoteCatalog
            )
        }
        let parsed = parseOverlay(from: data, sourcePath: filePath)
        return LocalPricingResolver(
            customRates: parsed.rates,
            autoPriceLocalModels: autoPriceLocalModels,
            overlayStatus: parsed.status,
            useBundledFallback: useBundledFallback,
            remoteCatalog: remoteCatalog
        )
    }

    /// Resolves the final USD cost for a usage row, or `nil` when genuinely unpriced.
    /// Precedence: custom overlay > existing `tokscale` cost > `$0` local rules > cached `models.dev` catalog
    /// > bundled fallback.
    public func resolveCostUSD(
        for row: GraphJSON.ClientRow,
        canonicalModel: String? = nil
    ) -> Double? {
        let canonical = canonicalModel ?? ModelName.canonical(row.modelId)

        if let customRate = matchCustomRate(
            providerId: row.providerId,
            client: row.client,
            rawModelId: row.modelId,
            canonicalModel: canonical
        ) {
            return customRate.costUSD(for: row.tokens)
        }

        if let existingCost = row.validCostUSD {
            return existingCost
        }

        if autoPriceLocalModels, isLocalZeroCostRow(
            providerId: row.providerId,
            client: row.client,
            rawModelId: row.modelId,
            canonicalModel: canonical
        ) {
            return 0.0
        }

        if let remoteRate = matchRemoteCatalogRate(
            providerId: row.providerId,
            client: row.client,
            rawModelId: row.modelId,
            canonicalModel: canonical
        ) {
            return remoteRate.costUSD(for: row.tokens)
        }

        if useBundledFallback, let bundledRate = Self.bundledFallbackRate(forCanonicalModel: canonical) {
            return bundledRate.costUSD(for: row.tokens)
        }

        return nil
    }

    /// Matches custom overlay rates in priority order:
    /// `provider/rawModel`, exact `rawModel` (when provider-qualified), `provider/canonicalModel`,
    /// `client/rawModel`, `client/canonicalModel`, bare `rawModel`, bare `canonicalModel`.
    public func matchCustomRate(
        providerId: String?,
        client: String,
        rawModelId: String,
        canonicalModel: String
    ) -> TokenPricingRate? {
        guard !customRates.isEmpty else { return nil }
        return matchRate(
            in: customRates,
            providerId: providerId,
            client: client,
            rawModelId: rawModelId,
            canonicalModel: canonicalModel
        )
    }

    func matchRate(
        in table: [String: TokenPricingRate],
        providerId: String?,
        client: String,
        rawModelId: String,
        canonicalModel: String
    ) -> TokenPricingRate? {
        let normalizedRaw = Self.normalizeKey(rawModelId)
        let normalizedCanonical = Self.normalizeKey(canonicalModel)
        let normalizedProvider = Self.normalizeKey(providerId ?? "")
        let normalizedClient = Self.normalizeKey(client)

        let candidates = candidateKeys(
            provider: normalizedProvider,
            client: normalizedClient,
            rawModel: normalizedRaw,
            canonicalModel: normalizedCanonical
        )
        for key in candidates {
            if let rate = table[key] {
                return rate
            }
        }
        return nil
    }

    /// Returns `true` when the row comes from a local inference provider or recognized open-weight family.
    public func isLocalZeroCostRow(
        providerId: String?,
        client: String,
        rawModelId: String,
        canonicalModel: String
    ) -> Bool {
        let normalizedProvider = Self.normalizeKey(providerId ?? "")
        let normalizedClient = Self.normalizeKey(client)
        let normalizedRaw = Self.normalizeKey(rawModelId)
        let normalizedCanonical = Self.normalizeKey(canonicalModel)

        if Self.isLocalProvider(normalizedProvider) || Self.isLocalProvider(normalizedClient) {
            return true
        }
        if let slashIndex = normalizedRaw.firstIndex(of: "/"),
           Self.isLocalProvider(String(normalizedRaw[..<slashIndex]))
        {
            return true
        }
        return Self.isOpenWeightModelFamily(normalizedCanonical) || Self.isOpenWeightModelFamily(normalizedRaw)
    }

    private static func canonicalRateBits(_ value: Double) -> UInt64 {
        let normalized = value == 0 ? 0.0 : value
        return normalized.bitPattern
    }

    private static func emptyResolver(
        status: LocalPricingOverlayStatus,
        autoPriceLocalModels: Bool,
        useBundledFallback: Bool,
        remoteCatalog: ModelPricingCatalog?
    ) -> LocalPricingResolver {
        LocalPricingResolver(
            customRates: [:],
            autoPriceLocalModels: autoPriceLocalModels,
            overlayStatus: status,
            useBundledFallback: useBundledFallback,
            remoteCatalog: remoteCatalog
        )
    }
}
