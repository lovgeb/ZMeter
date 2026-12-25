import Foundation

/// Relative per-token API pricing ratios for a canonical model family,
/// normalized to `1.0` per fresh input token.
public struct PromptCachePricingRatio: Equatable, Sendable {
    public let outputMultiplier: Double
    public let cacheReadMultiplier: Double
    public let cacheWriteMultiplier: Double

    public init(
        outputMultiplier: Double,
        cacheReadMultiplier: Double,
        cacheWriteMultiplier: Double
    ) {
        self.outputMultiplier = outputMultiplier
        self.cacheReadMultiplier = cacheReadMultiplier
        self.cacheWriteMultiplier = cacheWriteMultiplier
    }
}

/// Estimated prompt-cache USD savings for a single priced usage row.
public struct PromptCacheSavingsEstimate: Equatable, Sendable {
    public let savingsUSD: Double
    public let pricedCacheTokens: Int

    public init(savingsUSD: Double, pricedCacheTokens: Int) {
        self.savingsUSD = savingsUSD
        self.pricedCacheTokens = pricedCacheTokens
    }
}

/// Period- or bucket-level prompt-cache efficiency summary for UI and CLI rendering.
public struct PromptCacheSummary: Equatable, Sendable {
    public let cacheRead: Int
    public let cacheWrite: Int
    public let freshInput: Int
    public let hitRate: Double?
    public let estimatedSavingsUSD: Double
    public let savingsPercent: Double?
    public let pricedCacheTokens: Int
    public let hasPartialCoverage: Bool
    public let unpricedAgentCount: Int

    public init(
        cacheRead: Int,
        cacheWrite: Int,
        freshInput: Int,
        hitRate: Double?,
        estimatedSavingsUSD: Double,
        savingsPercent: Double?,
        pricedCacheTokens: Int,
        hasPartialCoverage: Bool,
        unpricedAgentCount: Int = 0
    ) {
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.freshInput = freshInput
        self.hitRate = hitRate
        self.estimatedSavingsUSD = estimatedSavingsUSD
        self.savingsPercent = savingsPercent
        self.pricedCacheTokens = pricedCacheTokens
        self.hasPartialCoverage = hasPartialCoverage
        self.unpricedAgentCount = unpricedAgentCount
    }

    public var totalInputTokens: Int {
        PromptCacheMetrics.totalInputTokens(
            input: freshInput,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite
        )
    }

    public var hasEstimatedSavings: Bool {
        estimatedSavingsUSD.isFinite && estimatedSavingsUSD > 0.0001
    }

    public var shouldDisplay: Bool {
        cacheRead > 0 && hitRate != nil
    }
}

/// Pure calculations for prompt-cache hit rate and estimated USD savings across
/// canonical Anthropic, OpenAI, and Google model families.
public enum PromptCacheMetrics {
    /// Anthropic Claude: 0.10x cache read, 1.25x cache write (5m TTL), 5x output.
    private static let anthropicClaudeRatio = PromptCachePricingRatio(
        outputMultiplier: 5.0,
        cacheReadMultiplier: 0.10,
        cacheWriteMultiplier: 1.25
    )

    /// OpenAI GPT-5 / Codex family: 0.10x cache read, 1.0x cache write, 8x output.
    private static let openAIGPT5Ratio = PromptCachePricingRatio(
        outputMultiplier: 8.0,
        cacheReadMultiplier: 0.10,
        cacheWriteMultiplier: 1.0
    )

    /// OpenAI GPT-4.1 & o3/o4 reasoning family: 0.25x cache read, 1.0x cache write, 4x output.
    private static let openAIQuarterCacheRatio = PromptCachePricingRatio(
        outputMultiplier: 4.0,
        cacheReadMultiplier: 0.25,
        cacheWriteMultiplier: 1.0
    )

    /// OpenAI GPT-4o & o1 family: 0.50x cache read, 1.0x cache write, 4x output.
    private static let openAIHalfCacheRatio = PromptCachePricingRatio(
        outputMultiplier: 4.0,
        cacheReadMultiplier: 0.50,
        cacheWriteMultiplier: 1.0
    )

    /// Google Gemini 2.5 / 3 family: 0.10x cache read, 1.0x cache write, 8x output.
    private static let googleGeminiModernRatio = PromptCachePricingRatio(
        outputMultiplier: 8.0,
        cacheReadMultiplier: 0.10,
        cacheWriteMultiplier: 1.0
    )

    /// Google Gemini 1.5 / 2.0 family: 0.25x cache read, 1.0x cache write, 4x output.
    private static let googleGeminiLegacyRatio = PromptCachePricingRatio(
        outputMultiplier: 4.0,
        cacheReadMultiplier: 0.25,
        cacheWriteMultiplier: 1.0
    )

    /// Returns saturating total input tokens: `input + cacheRead + cacheWrite`.
    public static func totalInputTokens(input: Int, cacheRead: Int, cacheWrite: Int) -> Int {
        SafeNumerics.sumSaturating(input, cacheRead, cacheWrite)
    }

    /// Computes input cache hit rate as `cacheRead / (cacheRead + cacheWrite + input)` in `0...1`,
    /// returning `nil` when total input tokens is zero.
    public static func hitRate(input: Int, cacheRead: Int, cacheWrite: Int) -> Double? {
        let total = totalInputTokens(input: input, cacheRead: cacheRead, cacheWrite: cacheWrite)
        guard total > 0 else { return nil }
        let clampedRead = SafeNumerics.clampNonNegative(cacheRead)
        let ratio = Double(clampedRead) / Double(total)
        guard ratio.isFinite else { return nil }
        return min(max(ratio, 0), 1)
    }

    /// Looks up the canonical model-family pricing ratio for Anthropic, OpenAI, and Google families.
    /// Returns `nil` for unknown or unpriced model families so savings are never fabricated.
    public static func pricingRatio(forCanonicalModel model: String) -> PromptCachePricingRatio? {
        let normalized = ModelName.canonical(model)
        guard !normalized.isEmpty else { return nil }

        if normalized.hasPrefix("claude") {
            return anthropicClaudeRatio
        }
        if let openAI = openAIPricingRatio(for: normalized) {
            return openAI
        }
        if let google = googlePricingRatio(for: normalized) {
            return google
        }
        return nil
    }

    /// Estimates prompt-cache USD savings for a single priced usage row.
    /// Returns `nil` when the row has no valid API cost, zero cache reads, or an unknown model family.
    public static func estimateSavings(
        canonicalModel: String,
        tokens: GraphJSON.TokenBreakdown,
        costUSD: Double?
    ) -> PromptCacheSavingsEstimate? {
        guard let costUSD, costUSD.isFinite, costUSD > 0 else { return nil }
        let cacheRead = SafeNumerics.clampNonNegative(tokens.cacheRead)
        guard cacheRead > 0, let ratio = pricingRatio(forCanonicalModel: canonicalModel) else { return nil }

        let inputCount = Double(SafeNumerics.clampNonNegative(tokens.input))
        let outputCount = Double(SafeNumerics.addingSaturating(tokens.output, tokens.reasoning))
        let cacheReadCount = Double(cacheRead)
        let cacheWriteCount = Double(SafeNumerics.clampNonNegative(tokens.cacheWrite))

        let actualUnits = inputCount
            + outputCount * ratio.outputMultiplier
            + cacheReadCount * ratio.cacheReadMultiplier
            + cacheWriteCount * ratio.cacheWriteMultiplier
        guard actualUnits.isFinite, actualUnits > 0 else { return nil }

        let uncachedUnits = (inputCount + cacheReadCount + cacheWriteCount)
            + outputCount * ratio.outputMultiplier
        let deltaUnits = uncachedUnits - actualUnits
        let rawSavings = costUSD * (deltaUnits / actualUnits)
        guard rawSavings.isFinite else { return nil }

        return PromptCacheSavingsEstimate(
            savingsUSD: max(0, rawSavings),
            pricedCacheTokens: cacheRead
        )
    }

    /// Computes percentage of hypothetical uncached API spend saved by prompt caching (`0...100`),
    /// returning `nil` when either actual cost or savings is non-positive or non-finite.
    public static func savingsPercent(
        estimatedCostUSD: Double,
        estimatedCacheSavingsUSD: Double
    ) -> Double? {
        let hasValidCost = estimatedCostUSD.isFinite && estimatedCostUSD > 0.0001
        let hasValidSavings = estimatedCacheSavingsUSD.isFinite && estimatedCacheSavingsUSD > 0.0001
        guard hasValidCost, hasValidSavings else { return nil }
        let baseline = estimatedCostUSD + estimatedCacheSavingsUSD
        guard baseline.isFinite, baseline > 0 else { return nil }
        return SafeNumerics.clampedPercent((estimatedCacheSavingsUSD / baseline) * 100.0)
    }

    private static func openAIPricingRatio(for normalized: String) -> PromptCachePricingRatio? {
        if normalized.hasPrefix("gpt-5") || normalized.hasPrefix("codex") {
            return openAIGPT5Ratio
        }
        let isQuarterTier = normalized.hasPrefix("gpt-4.1")
            || normalized.hasPrefix("o3")
            || normalized.hasPrefix("o4")
        if isQuarterTier {
            return openAIQuarterCacheRatio
        }
        if normalized.hasPrefix("gpt-4o") || normalized.hasPrefix("o1") {
            return openAIHalfCacheRatio
        }
        return nil
    }

    private static func googlePricingRatio(for normalized: String) -> PromptCachePricingRatio? {
        guard normalized.hasPrefix("gemini") else { return nil }
        let isModernGemini = normalized.hasPrefix("gemini-2.5")
            || normalized.hasPrefix("gemini-3")
            || normalized.hasPrefix("gemini-4")
        if isModernGemini {
            return googleGeminiModernRatio
        }
        let isLegacyGemini = normalized.hasPrefix("gemini-2.0") || normalized.hasPrefix("gemini-1.5")
        if isLegacyGemini {
            return googleGeminiLegacyRatio
        }
        return nil
    }
}

public extension CLIFormatter {
    /// Formats the `Today:` token line (including `cacheW` when positive) plus an optional
    /// `Cache:` efficiency line when cache reads are positive.
    static func formatUsageTodayLines(_ today: Bucket) -> [String] {
        let cacheWritePart = today.cacheWrite > 0
            ? " · cacheW \(Fmt.tokens(today.cacheWrite))"
            : ""
        var lines = [
            "Today: \(Fmt.tokens(today.tokens)) tok"
                + " (in \(Fmt.tokens(today.input))"
                + " · out \(Fmt.tokens(today.output))"
                + " · cache \(Fmt.tokens(today.cacheRead))"
                + "\(cacheWritePart))"
        ]
        if let cacheLine = formatUsageCacheLine(today) {
            lines.append(cacheLine)
        }
        return lines
    }

    /// Formats a compact `Cache:` line for `zmeter usage` text output, returning `nil` when
    /// there are no cache reads or no input tokens.
    static func formatUsageCacheLine(_ bucket: Bucket) -> String? {
        let hitPct = bucket.cacheRead > 0
            ? bucket.cacheHitRate.flatMap { SafeNumerics.clampedRoundedPercent($0 * 100.0) }
            : nil
        guard let hitPct else { return nil }

        var tokenParts = ["\(Fmt.tokens(bucket.cacheRead)) read"]
        if bucket.cacheWrite > 0 {
            tokenParts.append("\(Fmt.tokens(bucket.cacheWrite)) written")
        }
        var line = "Cache: \(hitPct)% hit (\(tokenParts.joined(separator: " · ")))"

        if bucket.hasEstimatedCacheSavings {
            var savingsText = "Saved \(Fmt.usd(bucket.estimatedCacheSavingsUSD))"
            let roundedPct = bucket.cacheSavingsPercent.flatMap { SafeNumerics.clampedRoundedPercent($0) }
            if let roundedPct {
                savingsText += " (\(roundedPct)%)"
            }
            if bucket.hasPartialCacheSavingsCoverage {
                savingsText += " [partial]"
            }
            line += " · \(savingsText)"
        }
        return line
    }
}
