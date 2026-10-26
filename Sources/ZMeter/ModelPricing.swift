import Foundation

/// Reference pricing for the models seen across agents, taken from
/// OpenRouter's public model list (openrouter.ai/api/v1/models) on
/// 2026-10-01. USD per million tokens.
///
/// Provider-reported costs are only trusted for models missing here:
/// proxies disagree wildly (some bill at plan rates, some report 0, and
/// a few report garbage inflated ~10⁶×), so whenever the model is known
/// the cost is recomputed locally from token counts at these rates.
/// This is a reference price — subscription plans and coding-plan
/// quotas bill differently.
enum ModelPricing {
    struct Price {
        let slug: String          // OpenRouter slug the rates come from
        let input: Double         // $/M prompt tokens
        let output: Double        // $/M completion tokens
        let cacheRead: Double     // $/M cache-read tokens
        let cacheWrite: Double    // $/M cache-write tokens

        static let zero = Price(slug: "free", input: 0, output: 0, cacheRead: 0, cacheWrite: 0)
    }

    /// Cost of one usage row at reference rates, or nil when the model is
    /// not in the table (caller falls back to the reported cost). Reasoning
    /// tokens are billed as output — they are generated completion tokens.
    static func cost(modelId: String, tokens: GraphJSON.TokenBreakdown) -> Double? {
        guard let price = price(for: modelId) else { return nil }
        let m = 1_000_000.0
        return (Double(tokens.input) * price.input
                + Double(tokens.output + tokens.reasoning) * price.output
                + Double(tokens.cacheRead) * price.cacheRead
                + Double(tokens.cacheWrite) * price.cacheWrite) / m
    }

    static func price(for modelId: String) -> Price? {
        var id = modelId.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        // hermes occasionally leaks a JSON config blob as the model id;
        // its "default" field holds the real model
        if id.hasPrefix("{"),
           let regex = try? NSRegularExpression(pattern: #""default"\s*:\s*"([^"]+)""#),
           let match = regex.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)),
           match.numberOfRanges > 1,
           let group = Range(match.range(at: 1), in: id) {
            return price(for: String(id[group]))
        }

        if id.hasPrefix("~") { id.removeFirst() }

        // route prefixes hide the underlying model
        let routePrefixes = ["cline-pass/", "cline-free/", "kilo-auto/", "antigravity/", "stealth/", "zai-org/"]
        var stripped = true
        while stripped {
            stripped = false
            for prefix in routePrefixes where id.hasPrefix(prefix) {
                id.removeFirst(prefix.count)
                stripped = true
            }
            if id.hasPrefix("deepseek-ai/") {
                id = "deepseek/" + id.dropFirst("deepseek-ai/".count)
                stripped = true
            }
        }

        // explicit free tiers and locally-run models cost nothing
        if id == "free" || id.hasSuffix(":free") || id.hasSuffix("-free") { return .zero }
        if id.hasPrefix("custom-local:") || id.hasPrefix("mlx-community/") { return .zero }

        return table[id]
    }

    private static func rate(_ slug: String, _ input: Double, _ output: Double,
                             _ cacheRead: Double, _ cacheWrite: Double = 0,
                             also knownAs: [String] = []) -> [(String, Price)] {
        let price = Price(slug: slug, input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite)
        return [(slug, price)] + knownAs.map { ($0, price) }
    }

    private static let table: [String: Price] = {
        var t: [String: Price] = [:]
        let entries: [[(String, Price)]] = [
            // z.ai GLM
            rate("z-ai/glm-5.3", 0.300, 4.400, 0.240, also: ["glm-5.3"]),
            rate("z-ai/glm-5.2", 1.400, 4.400, 0.260, also: ["glm-5.2"]),
            rate("z-ai/glm-5.1", 0.965, 3.032, 0.179, also: ["glm-5.1"]),
            rate("z-ai/glm-5", 0.600, 1.920, 0.120, also: ["glm-5"]),
            rate("z-ai/glm-5.3-flash", 0.150, 0.500, 0.030, also: ["glm-5.3-flash"]),
            rate("z-ai/glm-5.3-flashx", 0.370, 1.250, 0.090, also: ["glm-5.3-flashx"]),
            rate("z-ai/glm-5v-turbo", 1.200, 4.000, 0.240, also: ["glm-5v-turbo"]),
            // DeepSeek
            rate("deepseek/deepseek-v4-flash", 0.042, 0.084, 0.008, also: ["deepseek-v4-flash"]),
            rate("deepseek/deepseek-v4-flash-0731", 0.017, 1.280, 0.017, also: ["deepseek-v4-flash-0731"]),
            rate("deepseek/deepseek-v4-flash-vision-exp", 0.216, 0.647, 0.007,
                 also: ["deepseek-v4-flash-vision", "dsv4-flash-vision"]),
            rate("deepseek/deepseek-v4-pro", 0.255, 0.510, 0.021,
                 also: ["deepseek-v4-pro", "deepseek/deepseek-v4-pro-202606"]),
            rate("~deepseek/deepseek-flash-latest", 0.016, 0.396, 0.003, also: ["deepseek-flash"]),
            // Moonshot
            rate("moonshotai/kimi-k2.6", 0.650, 3.410, 0.150, also: ["kimi-k2.6"]),
            rate("moonshotai/kimi-k3", 0.480, 10.000, 0.480, also: ["kimi-k3", "k3"]),
            // Kimi Code's reported model id is the bare "k3.1-pro" (tokscale
            // client "kimi"); OpenRouter 2026-10-24 snapshot
            rate("moonshotai/kimi-k3.1-pro", 2.000, 10.000, 0.200,
                 also: ["kimi-k3.1-pro", "k3.1-pro"]),
            rate("moonshotai/kimi-k2.7-code", 0.671, 3.350, 0.180, also: ["kimi-k2.7-code"]),
            // Google
            rate("google/gemini-3.5-flash", 1.500, 9.000, 0.150, 0.083, also: ["gemini-3.5-flash"]),
            rate("google/gemini-3.1-pro-preview", 2.000, 12.000, 0.200, 0.375,
                 also: ["gemini-3.1-pro", "google/gemini-3.1-pro"]),
            rate("google/gemini-3.6-flash", 0.750, 3.750, 0.075, 0.042,
                 also: ["gemini-3.6-flash", "gemini-3.6-flash-high"]),
            rate("google/gemini-3.7-flash", 0.750, 3.750, 0.075, 0.042, also: ["gemini-3.7-flash"]),
            rate("google/gemini-3.8-flash", 0.750, 3.750, 0.075, 0.042, also: ["gemini-3.8-flash"]),
            // OpenAI
            rate("openai/gpt-5.5", 5.000, 30.000, 0.500, also: ["gpt-5.5"]),
            rate("openai/gpt-5.6-luna", 0.200, 1.200, 0.020, 0.250,
                 also: ["gpt-5.6-luna", "openai/gpt-5.6-luna-pro", "gpt-5.6-luna-pro"]),
            rate("openai/gpt-5.6-sol", 2.000, 10.000, 0.200, 2.500,
                 also: ["gpt-5.6-sol", "openai/gpt-5.6-sol-pro", "gpt-5.6-sol-pro"]),
            rate("openai/gpt-5.6-terra", 2.000, 12.000, 0.200, 2.500,
                 also: ["gpt-5.6-terra", "openai/gpt-5.6-terra-pro", "gpt-5.6-terra-pro"]),
            // Anthropic
            rate("anthropic/claude-opus-4.6", 5.000, 25.000, 0.500, 6.250,
                 also: ["claude-opus-4-6", "anthropic/claude-opus-4-6", "claude-opus-4.6"]),
            rate("anthropic/claude-sonnet-4.6", 3.000, 15.000, 0.300, 3.750,
                 also: ["claude-sonnet-4-6", "anthropic/claude-sonnet-4-6", "claude-sonnet-4.6"]),
            rate("anthropic/claude-fable-5.1", 10.000, 50.000, 0.250, 12.500,
                 also: ["anthropic/claude-fable-latest", "claude-fable-latest"]),
            // Qwen
            rate("qwen/qwen3.8-max-0902", 2.000, 6.000, 0.250, 2.500,
                 also: ["qwen3.8-max", "qwen/qwen3.8-max"]),
            rate("qwen/qwen3.7-max", 1.475, 4.425, 0.295, 1.844, also: ["qwen3.7-max"]),
            rate("qwen/qwen3.7-plus", 0.320, 1.280, 0.064, 0.400, also: ["qwen3.7-plus"]),
            rate("qwen/qwen3.5-plus-20260420", 0.300, 1.800, 0, 0.375,
                 also: ["qwen3.5-plus", "qwen/qwen3.5-plus"]),
            // misc CN providers
            rate("tencent/hy4-preview", 0.834, 2.501, 0.042, also: ["hy4-preview"]),
            rate("tencent/hy3", 0.132, 0.528, 0.033, also: ["hy3"]),
            rate("minimax/minimax-m3", 0.300, 1.200, 0.060, also: ["minimax-m3"]),
            rate("minimax/minimax-m2.5", 0.270, 1.080, 0.027, also: ["minimax-m2.5"]),
            rate("stepfun/step-3.7-flash", 0.200, 1.150, 0.040, also: ["step-3.7-flash"]),
            rate("nvidia/nemotron-3-ultra-550b-a55b", 0.600, 2.400, 0.120, also: ["nemotron-3-ultra-550b-a55b"]),
            rate("nvidia/nemotron-3-super-120b-a12b", 0.080, 0.450, 0, also: ["nemotron-3-super-120b-a12b"]),
            rate("inclusionai/ling-3.0-flash", 0.021, 0.063, 0.004, also: ["ling-3.0-flash"]),
            rate("inclusionai/ling-3.0-flash-fin", 0.060, 0.180, 0.012, also: ["ling-3.0-flash-fin"]),
            rate("meituan/longcat-2.0", 0.300, 1.200, 0.006, also: ["longcat-2.0"]),
        ]
        for (key, price) in entries.flatMap({ $0 }) {
            t[key] = price
        }
        return t
    }()
}
