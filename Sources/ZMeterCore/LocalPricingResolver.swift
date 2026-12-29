import Foundation

/// Per-million-token USD pricing rates for a single model or `provider/model` key.
public struct TokenPricingRate: Equatable, Sendable {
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

/// Offline-first pricing engine with three precedence tiers:
/// 1. User `custom-pricing.json` overlay (`provider/model` then bare `model`), overriding even `tokscale` rates.
/// 2. Automatic `$0.00` local-model rules for local providers and open-weight model families.
/// 3. Bundled fallback USD rate table for common cloud models when `tokscale` cost is absent.
public struct LocalPricingResolver: Equatable, Sendable {
    public static let fileName = "custom-pricing.json"
    public static let maxCustomPricingBytes = BoundedFileReader.maxLocalConfigBytes

    public let customRates: [String: TokenPricingRate]
    public let autoPriceLocalModels: Bool
    public let overlayStatus: LocalPricingOverlayStatus
    public let useBundledFallback: Bool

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
        useBundledFallback: Bool = true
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
    }

    /// Loads `custom-pricing.json` through `BoundedFileReader` while enforcing directory
    /// containment and rejecting symlinks or non-regular files.
    public static func load(
        from fileURL: URL = defaultFileURL,
        allowedDirectory: URL? = nil,
        autoPriceLocalModels: Bool = true,
        useBundledFallback: Bool = true
    ) -> LocalPricingResolver {
        let expectedDirectory = allowedDirectory ?? defaultDirectoryURL
        guard isContainedInDirectory(fileURL: fileURL, allowedDirectory: expectedDirectory) else {
            logWarning(
                "Rejected custom-pricing.json outside allowed directory",
                path: fileURL.path(percentEncoded: false)
            )
            return LocalPricingResolver(
                customRates: [:],
                autoPriceLocalModels: autoPriceLocalModels,
                overlayStatus: .invalid("Path outside allowed directory"),
                useBundledFallback: useBundledFallback
            )
        }

        let filePath = POSIXFileSecurity.trimmedTrailingSlash(fileURL.path(percentEncoded: false))
        guard FileManager.default.fileExists(atPath: filePath) else {
            return LocalPricingResolver(
                customRates: [:],
                autoPriceLocalModels: autoPriceLocalModels,
                overlayStatus: .missing,
                useBundledFallback: useBundledFallback
            )
        }

        guard let data = BoundedFileReader.readData(
            at: fileURL,
            maxBytes: maxCustomPricingBytes,
            followSymlinks: false
        ) else {
            logWarning("Rejected unreadable, oversized, or symlinked custom-pricing.json", path: filePath)
            return LocalPricingResolver(
                customRates: [:],
                autoPriceLocalModels: autoPriceLocalModels,
                overlayStatus: .invalid("Unreadable or disallowed file"),
                useBundledFallback: useBundledFallback
            )
        }

        let parsed = parseOverlay(from: data, sourcePath: filePath)
        return LocalPricingResolver(
            customRates: parsed.rates,
            autoPriceLocalModels: autoPriceLocalModels,
            overlayStatus: parsed.status,
            useBundledFallback: useBundledFallback
        )
    }

    /// Resolves the final USD cost for a usage row, or `nil` when genuinely unpriced.
    /// Precedence: custom overlay > existing `tokscale` cost > `$0` local rules > bundled fallback.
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
        let normalizedRaw = Self.normalizeKey(rawModelId)
        let normalizedCanonical = Self.normalizeKey(canonicalModel)
        let normalizedProvider = Self.normalizeKey(providerId ?? "")
        let normalizedClient = Self.normalizeKey(client)

        if !normalizedProvider.isEmpty {
            if let rate = customRates["\(normalizedProvider)/\(normalizedRaw)"] {
                return rate
            }
            if let rate = customRates["\(normalizedProvider)/\(normalizedCanonical)"] {
                return rate
            }
        }

        if normalizedRaw.contains("/"), let rate = customRates[normalizedRaw] {
            return rate
        }

        if !normalizedClient.isEmpty {
            if let rate = customRates["\(normalizedClient)/\(normalizedRaw)"] {
                return rate
            }
            if let rate = customRates["\(normalizedClient)/\(normalizedCanonical)"] {
                return rate
            }
        }

        if let rate = customRates[normalizedRaw] {
            return rate
        }
        return customRates[normalizedCanonical]
    }

    /// Returns `true` when the row comes from a local inference provider or recognized open-weight family.
    public func isLocalZeroCostRow(
        providerId: String?,
        client: String,
        rawModelId: String,
        canonicalModel: String
    ) -> Bool {
        let normalizedProvider = Self.normalizeKey(providerId ?? "")
        if Self.isLocalProvider(normalizedProvider) {
            return true
        }
        let normalizedClient = Self.normalizeKey(client)
        if Self.isLocalProvider(normalizedClient) {
            return true
        }
        let normalizedRaw = Self.normalizeKey(rawModelId)
        if let slashIndex = normalizedRaw.firstIndex(of: "/") {
            let prefix = String(normalizedRaw[..<slashIndex])
            if Self.isLocalProvider(prefix) {
                return true
            }
        }
        let normalizedCanonical = Self.normalizeKey(canonicalModel)
        return Self.isOpenWeightModelFamily(normalizedCanonical) || Self.isOpenWeightModelFamily(normalizedRaw)
    }

    // MARK: - Overlay Parsing & Security

    static func isContainedInDirectory(fileURL: URL, allowedDirectory: URL) -> Bool {
        guard fileURL.isFileURL, allowedDirectory.isFileURL else { return false }
        let expectedDir = POSIXFileSecurity.trimmedTrailingSlash(
            allowedDirectory.resolvingSymlinksInPath().path(percentEncoded: false)
        )
        let actualParent = POSIXFileSecurity.trimmedTrailingSlash(
            fileURL.deletingLastPathComponent().resolvingSymlinksInPath().path(percentEncoded: false)
        )
        return actualParent == expectedDir
    }

    static func parseOverlay(
        from data: Data,
        sourcePath: String = fileName
    ) -> (rates: [String: TokenPricingRate], status: LocalPricingOverlayStatus) {
        guard !data.isEmpty else {
            return ([:], .loaded(count: 0, skippedCount: 0))
        }
        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            logWarning("Malformed JSON in custom-pricing.json: \(error.localizedDescription)", path: sourcePath)
            return ([:], .invalid("Invalid JSON"))
        }

        guard let rootDict = rawObject as? [String: Any] else {
            logWarning("Root of custom-pricing.json must be a JSON object", path: sourcePath)
            return ([:], .invalid("Root must be a JSON object"))
        }

        let entriesDict: [String: Any] = if let wrapped = rootDict["models"] as? [String: Any] {
            wrapped
        } else {
            rootDict
        }

        var rates: [String: TokenPricingRate] = [:]
        var skipped = 0
        for (rawKey, rawValue) in entriesDict {
            if Self.ignoredMetadataKeys.contains(rawKey) {
                continue
            }
            let normalizedKey = normalizeKey(rawKey)
            guard !normalizedKey.isEmpty, let entryDict = rawValue as? [String: Any] else {
                skipped += 1
                logWarning("Ignoring invalid pricing entry for key '\(rawKey)'", path: sourcePath)
                continue
            }
            if let rate = parseRateEntry(entryDict, key: rawKey, sourcePath: sourcePath) {
                rates[normalizedKey] = rate
            } else {
                skipped += 1
            }
        }
        return (rates, .loaded(count: rates.count, skippedCount: skipped))
    }

    private static let ignoredMetadataKeys: Set<String> = [
        "$schema", "comment", "_comment", "version", "description"
    ]

    private static func parseRateEntry(
        _ entry: [String: Any],
        key: String,
        sourcePath: String
    ) -> TokenPricingRate? {
        let inputResult = extractRateField(entry, keys: ["input", "inputPerMillion", "input_per_million"])
        let outputResult = extractRateField(entry, keys: ["output", "outputPerMillion", "output_per_million"])
        let cacheReadResult = extractRateField(
            entry,
            keys: ["cacheRead", "cache_read", "cacheReadPerMillion", "cache_read_per_million"]
        )
        let cacheWriteResult = extractRateField(
            entry,
            keys: ["cacheWrite", "cache_write", "cacheWritePerMillion", "cache_write_per_million"]
        )

        guard inputResult.isValid, outputResult.isValid, cacheReadResult.isValid, cacheWriteResult.isValid else {
            logWarning("Ignoring entry '\(key)' with negative or non-finite rate", path: sourcePath)
            return nil
        }

        let hasAnyField = inputResult.value != nil
            || outputResult.value != nil
            || cacheReadResult.value != nil
            || cacheWriteResult.value != nil
        guard hasAnyField else {
            logWarning("Ignoring entry '\(key)' with no recognized rate fields", path: sourcePath)
            return nil
        }

        return TokenPricingRate(
            inputPerMillionUSD: inputResult.value ?? 0,
            outputPerMillionUSD: outputResult.value ?? 0,
            cacheReadPerMillionUSD: cacheReadResult.value ?? 0,
            cacheWritePerMillionUSD: cacheWriteResult.value ?? 0
        )
    }

    private static func extractRateField(
        _ entry: [String: Any],
        keys: [String]
    ) -> (value: Double?, isValid: Bool) {
        for candidateKey in keys {
            guard let rawValue = entry[candidateKey] else { continue }
            guard let number = rawValue as? NSNumber else {
                return (nil, false)
            }
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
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

    // MARK: - Local Zero-Cost Rules

    private static let localProviderNames: Set<String> = [
        "ollama", "ollama_launch", "ollama-launch",
        "lmstudio", "lm-studio", "lm_studio",
        "llamacpp", "llama.cpp", "llama-cpp", "llama_cpp",
        "vllm", "mlx", "mlx-lm", "local", "localhost", "127.0.0.1"
    ]

    private static let openWeightModelPrefixes: [String] = [
        "qwen", "llama", "codellama", "gemma",
        "mistral", "mixtral", "phi3", "phi4", "phi-",
        "starcoder", "olmo", "granite", "smollm"
    ]

    static func isLocalProvider(_ normalizedProvider: String) -> Bool {
        guard !normalizedProvider.isEmpty else { return false }
        if localProviderNames.contains(normalizedProvider) {
            return true
        }
        return normalizedProvider.hasPrefix("ollama:")
            || normalizedProvider.hasPrefix("lmstudio:")
            || normalizedProvider.hasPrefix("llamacpp:")
    }

    static func isOpenWeightModelFamily(_ normalizedModel: String) -> Bool {
        guard !normalizedModel.isEmpty else { return false }
        return openWeightModelPrefixes.contains { normalizedModel.hasPrefix($0) }
    }

    public static func bundledFallbackRate(forCanonicalModel model: String) -> TokenPricingRate? {
        BundledFallbackPricingTable.rate(forNormalizedModel: normalizeKey(model))
    }

    private static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func logWarning(_ message: String, path: String) {
        ZMeterLogger.shared.warning(
            message,
            category: "pricing",
            stage: "load",
            metadata: ["path": path]
        )
    }
}

/// Offline bundled USD per-million-token fallback table for common cloud models.
private enum BundledFallbackPricingTable {
    private struct Entry {
        let prefix: String
        let rate: TokenPricingRate
    }

    private static func entry(
        _ prefix: String,
        _ input: Double,
        _ output: Double,
        _ cacheRead: Double,
        _ cacheWrite: Double = 0
    ) -> Entry {
        Entry(
            prefix: prefix,
            rate: TokenPricingRate(
                inputPerMillionUSD: input,
                outputPerMillionUSD: output,
                cacheReadPerMillionUSD: cacheRead,
                cacheWritePerMillionUSD: cacheWrite
            )
        )
    }

    private static let entries: [Entry] = [
        // Anthropic Claude
        entry("claude-opus-4-6", 5.0, 25.0, 0.50, 6.25),
        entry("claude-opus-4.6", 5.0, 25.0, 0.50, 6.25),
        entry("claude-opus-4-5", 5.0, 25.0, 0.50, 6.25),
        entry("claude-opus-4.5", 5.0, 25.0, 0.50, 6.25),
        entry("claude-opus-4", 15.0, 75.0, 1.50, 18.75),
        entry("claude-3-opus", 15.0, 75.0, 1.50, 18.75),
        entry("claude-sonnet-4", 3.0, 15.0, 0.30, 3.75),
        entry("claude-3-7-sonnet", 3.0, 15.0, 0.30, 3.75),
        entry("claude-3.7-sonnet", 3.0, 15.0, 0.30, 3.75),
        entry("claude-3-5-sonnet", 3.0, 15.0, 0.30, 3.75),
        entry("claude-3.5-sonnet", 3.0, 15.0, 0.30, 3.75),
        entry("claude-haiku-4", 1.0, 5.0, 0.10, 1.25),
        entry("claude-3-5-haiku", 0.80, 4.0, 0.08, 1.0),
        entry("claude-3.5-haiku", 0.80, 4.0, 0.08, 1.0),
        // OpenAI GPT & o-series
        entry("gpt-5-nano", 0.05, 0.40, 0.005),
        entry("gpt-5-mini", 0.25, 2.0, 0.025),
        entry("gpt-5", 1.25, 10.0, 0.125),
        entry("codex", 1.25, 10.0, 0.125),
        entry("gpt-4.1-nano", 0.10, 0.40, 0.025),
        entry("gpt-4.1-mini", 0.40, 1.60, 0.10),
        entry("gpt-4.1", 2.0, 8.0, 0.50),
        entry("gpt-4o-mini", 0.15, 0.60, 0.075),
        entry("gpt-4o", 2.50, 10.0, 1.25),
        entry("o4-mini", 1.10, 4.40, 0.275),
        entry("o3-mini", 1.10, 4.40, 0.275),
        entry("o3", 2.0, 8.0, 0.50),
        entry("o1-mini", 1.10, 4.40, 0.55),
        entry("o1", 15.0, 60.0, 7.50),
        // Google Gemini
        entry("gemini-2.5-flash-lite", 0.10, 0.40, 0.01),
        entry("gemini-2.5-flash", 0.30, 2.50, 0.03),
        entry("gemini-2.5-pro", 1.25, 10.0, 0.125),
        entry("gemini-3-flash", 0.30, 2.50, 0.03),
        entry("gemini-3.0-flash", 0.30, 2.50, 0.03),
        entry("gemini-3", 1.25, 10.0, 0.125),
        entry("gemini-2.0-flash", 0.10, 0.40, 0.025),
        entry("gemini-1.5-pro", 1.25, 5.0, 0.3125),
        entry("gemini-1.5-flash", 0.075, 0.30, 0.01875),
        // DeepSeek
        entry("deepseek-reasoner", 0.55, 2.19, 0.14),
        entry("deepseek-r1", 0.55, 2.19, 0.14),
        entry("deepseek-chat", 0.27, 1.10, 0.07),
        entry("deepseek-v3", 0.27, 1.10, 0.07),
        // Z.ai / GLM
        entry("glm-4.5-air", 0.20, 1.10, 0.03),
        entry("glm-4.5-flash", 0.20, 1.10, 0.03),
        entry("glm-4-flash", 0.20, 1.10, 0.03),
        entry("glm-4.7", 0.60, 2.20, 0.11),
        entry("glm-4.6", 0.60, 2.20, 0.11),
        entry("glm-4.5", 0.60, 2.20, 0.11),
        entry("glm-5", 0.60, 2.20, 0.11),
        // Moonshot Kimi & MiniMax
        entry("kimi-k2", 0.60, 2.50, 0.15),
        entry("minimax-m", 0.40, 1.60, 0.04)
    ]

    static func rate(forNormalizedModel normalized: String) -> TokenPricingRate? {
        guard !normalized.isEmpty else { return nil }
        for item in entries where normalized.hasPrefix(item.prefix) {
            return item.rate
        }
        return nil
    }
}
