import Foundation

/// Unified canonical provider attribution registry aligned with `QuotaParser.canonicalKey`.
///
/// Maps usage rows (client, raw/canonical model ID, provider ID) and configured
/// subscription keys to canonical provider identifiers (`z.ai`, `google-one`, `claude`,
/// `codex`, `copilot`, `kimi`, `minimax`, `opencode-go`, `cursor`, and exact-key
/// fallback for all other popular and custom agents).
public enum SubscriptionAttribution {
    /// Known shared first-party subscription provider keys.
    public static let knownProviderKeys: [String] = [
        "z.ai",
        "google-one",
        "claude",
        "codex",
        "copilot",
        "kimi",
        "minimax",
        "opencode-go",
        "cursor"
    ]

    /// Normalizes a subscription agent/provider key to its canonical provider key,
    /// aligned with `QuotaParser.canonicalKey(for:)`.
    public static func canonicalKey(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return "" }
        switch trimmed {
        case "zcode", "glm":
            return "z.ai"
        case "antigravity-cli", "gemini":
            return "google-one"
        case "openai":
            return "codex"
        case "moonshot", "moonshotai":
            return "kimi"
        default:
            return QuotaParser.canonicalKey(for: trimmed)
        }
    }

    public static func displayName(for providerKey: String) -> String {
        let canonical = canonicalKey(for: providerKey)
        if canonical == "z.ai" {
            return prefersChinese ? "智谱 GLM" : "Z.ai"
        }
        return QuotaParser.displayName(forProvider: canonical)
    }

    /// Classifies a usage row to a canonical subscription provider key based on client,
    /// raw/canonical model id, and tokscale `providerId`.
    ///
    /// Third-party relays (`qiniu`, `siliconflow`, `clinepass`, `magpie`, standalone
    /// `wecom_glm`, etc.) and search providers (`web`) return `nil`.
    public static func classify(
        client: String,
        rawModelId: String,
        canonicalModelId: String,
        providerId: String?
    ) -> String? {
        let c = client.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let raw = rawModelId.lowercased()
        let canon = canonicalModelId.lowercased()
        let providerTokens = (providerId ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        // Direct bigmodel.cn endpoint override (e.g. ollama_launch pointing to bigmodel.cn).
        if raw.contains("bigmodel.cn") {
            return "z.ai"
        }

        // Bundled first-party clients whose subscription owns all usage in that client.
        if c == "antigravity" || c == "antigravity-cli" || c == "gemini" {
            return "google-one"
        }
        if c == "zcode" {
            return "z.ai"
        }

        // Explicit third-party relays & web search are never attributed to first-party plans.
        if !providerTokens.isEmpty, providerTokens.allSatisfy(isExcludedRelayProvider) {
            return nil
        }

        // Bundled IDE/plan clients (after explicit relay exclusion).
        if c == "cursor" {
            return "cursor"
        }
        if c == "copilot" {
            return "copilot"
        }

        // Explicit provider tokens.
        if !providerTokens.isEmpty {
            if providerTokens.contains(where: isGoogleProvider) {
                return "google-one"
            }

            if providerTokens.contains(where: isZhipuProvider) {
                if providerTokens.count == 1 || isGLMModel(raw, canon) {
                    return "z.ai"
                }
                return nil
            }

            if providerTokens.contains(where: isClaudeProvider) {
                if providerTokens.count == 1 || isClaudeModel(raw, canon) {
                    return "claude"
                }
                return nil
            }

            if providerTokens.contains(where: isCodexProvider) {
                if providerTokens.count == 1 || isOpenAIModel(raw, canon) {
                    return "codex"
                }
                return nil
            }

            if providerTokens.contains(where: isCopilotProvider) {
                return "copilot"
            }

            if providerTokens.contains(where: isKimiProvider) {
                if providerTokens.count == 1 || isKimiModel(raw, canon) {
                    return "kimi"
                }
                return nil
            }

            if providerTokens.contains(where: isMiniMaxProvider) {
                if providerTokens.count == 1 || isMiniMaxModel(raw, canon) {
                    return "minimax"
                }
                return nil
            }

            if providerTokens.contains(where: isOpenCodeGoProvider) {
                return "opencode-go"
            }

            if providerTokens.contains(where: isCursorProvider) {
                return "cursor"
            }

            // If any token is an excluded relay, do not fall back.
            if providerTokens.contains(where: isExcludedRelayProvider) {
                return nil
            }

            // Exact-key fallback when providerId matches the client itself (e.g. cline, custom agent).
            if providerTokens.count == 1, !c.isEmpty, providerTokens[0] == c, !multiProviderHostClients.contains(c) {
                return canonicalKey(for: c)
            }

            return nil
        }

        // Empty providerId: infer from client + model for multi-provider hosts.
        if c == "autoclaw" || c == "deveco" || c == "t3" {
            if isGLMModel(raw, canon) {
                return "z.ai"
            }
            if c == "t3" {
                if canon.hasPrefix("gemini") || raw.hasPrefix("gemini") {
                    return "google-one"
                }
                if canon.hasPrefix("claude") || raw.hasPrefix("claude") {
                    return "claude"
                }
            }
            return nil
        }

        // Multi-provider harnesses without a providerId cannot be safely attributed.
        if multiProviderHostClients.contains(c) {
            return nil
        }

        // Exact-key fallback for all other popular and custom agents (claude, codex,
        // kimi, minimax, opencode, cline, custom agents, etc.).
        guard !c.isEmpty else { return nil }
        return canonicalKey(for: c)
    }

    private static let multiProviderHostClients: Set<String> = [
        "autoclaw", "deveco", "t3", "hermes", "omp", "pi", "dsh"
    ]

    private static let excludedRelayProviders: Set<String> = [
        "qiniu", "siliconflow", "clinepass", "magpie", "wecom_glm", "web",
        "openrouter", "together", "fireworks", "bedrock", "vertex", "azure",
        "ollama", "ollama_launch", "litellm"
    ]

    private static func isExcludedRelayProvider(_ p: String) -> Bool {
        excludedRelayProviders.contains(p)
    }

    private static func trimmedSlice(_ slice: Substring) -> Substring {
        let scalars = slice.unicodeScalars
        var start = scalars.startIndex
        var end = scalars.endIndex
        while start < end, CharacterSet.whitespacesAndNewlines.contains(scalars[start]) {
            start = scalars.index(after: start)
        }
        while end > start {
            let prev = scalars.index(before: end)
            if CharacterSet.whitespacesAndNewlines.contains(scalars[prev]) {
                end = prev
            } else {
                break
            }
        }
        return slice[start ..< end]
    }

    private static func isGoogleProvider(_ p: String) -> Bool {
        p == "google"
            || p == "google-antigravity"
            || p == "google-ai-ultra"
            || p == "google_ai_ultra"
            || p == "google-one"
            || p == "google_one"
            || p == "antigravity"
            || p.hasPrefix("google-antigravity")
            || p.hasPrefix("google-ai-")
            || p.hasPrefix("google_ai_")
            || p.hasPrefix("google-one")
            || p.hasPrefix("google_one")
            || p.hasPrefix("antigravity")
    }

    private static func isZhipuProvider(_ p: String) -> Bool {
        p == "zhipu"
            || p == "zhipuai"
            || p == "zai"
            || p == "z.ai"
            || p == "bigmodel"
            || p.hasPrefix("zhipu")
            || p.hasPrefix("zai-")
            || p.hasPrefix("zai_")
    }

    private static func isClaudeProvider(_ p: String) -> Bool {
        p == "anthropic"
            || p == "claude"
            || p.hasPrefix("anthropic-")
            || p.hasPrefix("anthropic_")
            || p.hasPrefix("claude-")
            || p.hasPrefix("claude_")
    }

    private static func isCodexProvider(_ p: String) -> Bool {
        p == "openai"
            || p == "openai-codex"
            || p == "openai_codex"
            || p == "codex"
            || p.hasPrefix("openai-codex")
            || p.hasPrefix("openai_codex")
            || p.hasPrefix("codex-")
            || p.hasPrefix("codex_")
    }

    private static func isCopilotProvider(_ p: String) -> Bool {
        p == "copilot"
            || p == "github-copilot"
            || p == "github_copilot"
            || p.hasPrefix("github-copilot")
            || p.hasPrefix("github_copilot")
    }

    private static func isKimiProvider(_ p: String) -> Bool {
        p == "kimi"
            || p == "kimi-code"
            || p == "kimi_code"
            || p == "moonshot"
            || p == "moonshotai"
            || p.hasPrefix("kimi-")
            || p.hasPrefix("kimi_")
            || p.hasPrefix("moonshot")
    }

    private static func isMiniMaxProvider(_ p: String) -> Bool {
        p == "minimax"
            || p.hasPrefix("minimax-")
            || p.hasPrefix("minimax_")
    }

    private static func isOpenCodeGoProvider(_ p: String) -> Bool {
        p == "opencode"
            || p == "opencode-go"
            || p == "opencode_go"
    }

    private static func isCursorProvider(_ p: String) -> Bool {
        p == "cursor"
            || p.hasPrefix("cursor-")
            || p.hasPrefix("cursor_")
    }

    private static func isGLMModel(_ raw: String, _ canon: String) -> Bool {
        canon.hasPrefix("glm")
            || canon.hasPrefix("zai")
            || canon.contains("glm-")
            || raw.contains("glm")
            || raw.hasPrefix("zai")
            || raw.contains("bigmodel.cn")
    }

    private static func isClaudeModel(_ raw: String, _ canon: String) -> Bool {
        canon.hasPrefix("claude")
            || raw.contains("claude")
    }

    private static func isOpenAIModel(_ raw: String, _ canon: String) -> Bool {
        canon.hasPrefix("gpt")
            || canon.hasPrefix("o1")
            || canon.hasPrefix("o3")
            || canon.hasPrefix("o4")
            || canon.contains("codex")
            || raw.contains("gpt")
            || raw.contains("codex")
    }

    private static func isKimiModel(_ raw: String, _ canon: String) -> Bool {
        canon.hasPrefix("kimi")
            || canon.hasPrefix("moonshot")
            || raw.contains("kimi")
            || raw.contains("moonshot")
    }

    private static func isMiniMaxModel(_ raw: String, _ canon: String) -> Bool {
        canon.hasPrefix("minimax")
            || raw.contains("minimax")
    }
}

/// Aggregated usage under a single canonical subscription provider within a period.
public struct SubscriptionSourceUsage: Identifiable {
    public var id: String { providerKey }
    public let providerKey: String
    public let bucket: Bucket
    /// Sorted by tokens descending; `model` holds the client/agent ID.
    public let agents: [ModelSegment]
    /// Sorted by tokens descending; canonical model names.
    public let models: [ModelSegment]
    /// clientID -> top canonical model names sorted by tokens descending under this provider.
    public let agentModels: [String: [String]]

    public static func empty(_ providerKey: String) -> SubscriptionSourceUsage {
        SubscriptionSourceUsage(
            providerKey: providerKey,
            bucket: Bucket(),
            agents: [],
            models: [],
            agentModels: [:]
        )
    }
}
