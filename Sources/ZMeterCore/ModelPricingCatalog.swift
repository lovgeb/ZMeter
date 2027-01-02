import CryptoKit
import Foundation

/// Validated pricing catalog downloaded from `models.dev/api.json` and cached locally.
public struct ModelPricingCatalog: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let fetchedAt: Date
    public let etag: String?
    public let modelCount: Int
    public let contentHash: String
    public let rates: [String: TokenPricingRate]

    public init(
        schemaVersion: Int = currentSchemaVersion,
        fetchedAt: Date,
        etag: String?,
        modelCount: Int,
        contentHash: String? = nil,
        rates: [String: TokenPricingRate]
    ) {
        var sanitized: [String: TokenPricingRate] = [:]
        sanitized.reserveCapacity(rates.count)
        for (rawKey, rate) in rates {
            let key = LocalPricingResolver.normalizeKey(rawKey)
            guard !key.isEmpty, rate.isValid else { continue }
            sanitized[key] = rate
        }
        self.schemaVersion = schemaVersion
        self.fetchedAt = fetchedAt
        self.etag = Self.normalizedETag(etag)
        self.modelCount = max(0, modelCount)
        self.rates = sanitized
        self.contentHash = contentHash ?? Self.computeContentHash(rates: sanitized)
    }

    public func isStale(
        now: Date = Date(),
        ttl: TimeInterval = ModelPricingCatalogStore.defaultTTL
    ) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return !age.isFinite || age >= ttl || age < -3600
    }

    /// Returns a copy with updated freshness metadata after an HTTP 304 Not Modified response
    /// while preserving `rates`, `modelCount`, and `contentHash` unchanged.
    public func refreshingMetadata(fetchedAt: Date, etag: String?) -> ModelPricingCatalog {
        ModelPricingCatalog(
            schemaVersion: schemaVersion,
            fetchedAt: fetchedAt,
            etag: Self.normalizedETag(etag) ?? self.etag,
            modelCount: modelCount,
            contentHash: contentHash,
            rates: rates
        )
    }

    public static func computeContentHash(rates: [String: TokenPricingRate]) -> String {
        var parts: [String] = ["models-dev-v1"]
        parts.reserveCapacity(rates.count + 1)
        for key in rates.keys.sorted() {
            guard let rate = rates[key] else { continue }
            let inputBits = canonicalRateBits(rate.inputPerMillionUSD)
            let outputBits = canonicalRateBits(rate.outputPerMillionUSD)
            let cacheReadBits = canonicalRateBits(rate.cacheReadPerMillionUSD)
            let cacheWriteBits = canonicalRateBits(rate.cacheWritePerMillionUSD)
            parts.append("\(key)=\(inputBits):\(outputBits):\(cacheReadBits):\(cacheWriteBits)")
        }
        let digest = SHA256.hash(data: Data(parts.joined(separator: "|").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func normalizedETag(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func canonicalRateBits(_ value: Double) -> UInt64 {
        let normalized = value == 0 ? 0.0 : value
        return normalized.bitPattern
    }
}

/// Parses `https://models.dev/api.json` payloads into a validated `ModelPricingCatalog`.
public enum ModelPricingCatalogParser {
    /// Aggregator / reseller providers whose bare model IDs should not overwrite
    /// first-party provider rates when building bare-model fallback entries.
    private static let aggregatorProviders: Set<String> = [
        "openrouter",
        "amazon-bedrock",
        "google-vertex",
        "google-vertex-anthropic",
        "azure",
        "github-copilot",
        "github-models",
        "vercel",
        "cloudflare-workers-ai",
        "cloudflare-ai-gateway",
        "opencode",
        "helicone",
        "poe",
        "requesty"
    ]

    public static func parse(
        _ data: Data,
        fetchedAt: Date = Date(),
        etag: String? = nil
    ) -> ModelPricingCatalog? {
        guard !data.isEmpty else { return nil }
        guard let rawObject = try? JSONSerialization.jsonObject(with: data, options: []),
              let rootDict = rawObject as? [String: Any] else { return nil }

        var rates: [String: TokenPricingRate] = [:]
        var bareProviderPriority: [String: Int] = [:]
        var parsedModelCount = 0

        for providerKey in rootDict.keys.sorted() {
            guard let providerDict = rootDict[providerKey] as? [String: Any],
                  let modelsDict = providerDict["models"] as? [String: Any] else { continue }
            let rawProviderID = (providerDict["id"] as? String) ?? providerKey
            let normalizedProvider = LocalPricingResolver.normalizeKey(rawProviderID)
            guard !normalizedProvider.isEmpty else { continue }
            let priority = aggregatorProviders.contains(normalizedProvider) ? 1 : 2

            parsedModelCount += ingestProviderModels(
                modelsDict,
                provider: normalizedProvider,
                priority: priority,
                rates: &rates,
                bareProviderPriority: &bareProviderPriority
            )
        }

        guard parsedModelCount > 0, !rates.isEmpty else { return nil }
        return ModelPricingCatalog(
            fetchedAt: fetchedAt,
            etag: etag,
            modelCount: parsedModelCount,
            rates: rates
        )
    }

    private static func ingestProviderModels(
        _ modelsDict: [String: Any],
        provider: String,
        priority: Int,
        rates: inout [String: TokenPricingRate],
        bareProviderPriority: inout [String: Int]
    ) -> Int {
        var parsedCount = 0
        for modelKey in modelsDict.keys.sorted() {
            guard let modelDict = modelsDict[modelKey] as? [String: Any],
                  let costDict = modelDict["cost"] as? [String: Any],
                  let rate = parseCostObject(costDict),
                  rate.isValid else { continue }

            let rawModelID = (modelDict["id"] as? String) ?? modelKey
            let normalizedModel = LocalPricingResolver.normalizeKey(rawModelID)
            guard !normalizedModel.isEmpty else { continue }

            parsedCount += 1
            let canonicalModel = LocalPricingResolver.normalizeKey(ModelName.canonical(normalizedModel))
            rates["\(provider)/\(normalizedModel)"] = rate
            if !canonicalModel.isEmpty, canonicalModel != normalizedModel {
                let providerCanonicalKey = "\(provider)/\(canonicalModel)"
                if rates[providerCanonicalKey] == nil {
                    rates[providerCanonicalKey] = rate
                }
            }
            insertBareRate(
                rate,
                key: normalizedModel,
                priority: priority,
                rates: &rates,
                priorities: &bareProviderPriority
            )
            if !canonicalModel.isEmpty, canonicalModel != normalizedModel {
                insertBareRate(
                    rate,
                    key: canonicalModel,
                    priority: priority,
                    rates: &rates,
                    priorities: &bareProviderPriority
                )
            }
        }
        return parsedCount
    }

    private static func insertBareRate(
        _ rate: TokenPricingRate,
        key: String,
        priority: Int,
        rates: inout [String: TokenPricingRate],
        priorities: inout [String: Int]
    ) {
        let existingPriority = priorities[key] ?? 0
        if priority > existingPriority {
            rates[key] = rate
            priorities[key] = priority
        }
    }

    private static func parseCostObject(_ costDict: [String: Any]) -> TokenPricingRate? {
        let inputResult = extractRateField(costDict, keys: ["input", "inputPerMillion", "input_per_million"])
        let outputResult = extractRateField(costDict, keys: ["output", "outputPerMillion", "output_per_million"])
        let cacheReadResult = extractRateField(
            costDict,
            keys: ["cache_read", "cacheRead", "cache_read_per_million", "cacheReadPerMillion"]
        )
        let cacheWriteResult = extractRateField(
            costDict,
            keys: ["cache_write", "cacheWrite", "cache_write_per_million", "cacheWritePerMillion"]
        )

        guard inputResult.isValid, outputResult.isValid, cacheReadResult.isValid, cacheWriteResult.isValid else {
            return nil
        }

        let hasAnyField = inputResult.value != nil
            || outputResult.value != nil
            || cacheReadResult.value != nil
            || cacheWriteResult.value != nil
        guard hasAnyField else { return nil }

        let rate = TokenPricingRate(
            inputPerMillionUSD: inputResult.value ?? 0,
            outputPerMillionUSD: outputResult.value ?? 0,
            cacheReadPerMillionUSD: cacheReadResult.value ?? 0,
            cacheWritePerMillionUSD: cacheWriteResult.value ?? 0
        )
        return rate.isValid ? rate : nil
    }

    private static func extractRateField(
        _ entry: [String: Any],
        keys: [String]
    ) -> (value: Double?, isValid: Bool) {
        for candidateKey in keys {
            guard let rawValue = entry[candidateKey] else { continue }
            if rawValue is NSNull {
                continue
            }
            guard let number = rawValue as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return (nil, false)
            }
            let doubleValue = number.doubleValue
            guard TokenPricingRate.isValidRate(doubleValue) else {
                return (nil, false)
            }
            return (doubleValue, true)
        }
        return (nil, true)
    }
}
