import Foundation

extension LocalPricingResolver {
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

        let entriesDict = (rootDict["models"] as? [String: Any]) ?? rootDict
        return parseEntriesDict(entriesDict, sourcePath: sourcePath)
    }

    private static let ignoredMetadataKeys: Set<String> = [
        "$schema", "comment", "_comment", "version", "description"
    ]

    private static func parseEntriesDict(
        _ entriesDict: [String: Any],
        sourcePath: String
    ) -> (rates: [String: TokenPricingRate], status: LocalPricingOverlayStatus) {
        var rates: [String: TokenPricingRate] = [:]
        var skipped = 0
        for (rawKey, rawValue) in entriesDict {
            if ignoredMetadataKeys.contains(rawKey) {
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

    static func normalizeKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func logWarning(_ message: String, path: String) {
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
