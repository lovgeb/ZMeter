import Foundation

/// Catalog entry representing a built-in quota provider, a known local coding agent,
/// or a common AI API provider searchable from the Providers & Keys dropdown.
public struct ProviderCatalogEntry: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let iconClientID: String
    public let agentIDs: [String]
    public let searchAliases: [String]
    public let isBuiltInCredentialProvider: Bool

    private static let extraDisplayNames: [String: (en: String, zh: String)] = [
        "deepseek": ("DeepSeek", "DeepSeek"),
        "openrouter": ("OpenRouter", "OpenRouter"),
        "mistral": ("Mistral", "Mistral"),
        "cohere": ("Cohere", "Cohere"),
        "perplexity": ("Perplexity", "Perplexity"),
        "doubao": ("Doubao", "豆包"),
        "hunyuan": ("Hunyuan", "腾讯混元"),
        "wenxin": ("Wenxin", "文心一言"),
        "stepfun": ("StepFun", "阶跃星辰"),
        "nvidia": ("NVIDIA", "NVIDIA"),
        "meta": ("Meta", "Meta")
    ]

    public init(
        key: String,
        iconClientID: String? = nil,
        agentIDs: [String] = [],
        searchAliases: [String] = [],
        isBuiltInCredentialProvider: Bool = false
    ) {
        self.key = ProviderCatalog.normalizeProviderKey(key)
        self.iconClientID = iconClientID ?? self.key
        self.agentIDs = agentIDs
        self.searchAliases = searchAliases
        self.isBuiltInCredentialProvider = isBuiltInCredentialProvider
    }

    public func displayName(chinese: Bool = prefersChinese) -> String {
        if let descriptor = ProviderCredentialRegistry.descriptor(for: key) {
            return descriptor.displayName(chinese: chinese)
        }
        if let localized = Self.extraDisplayNames[key] {
            return chinese ? localized.zh : localized.en
        }
        return AgentNaming.displayName(for: key)
    }

    public func inputPlaceholder(chinese: Bool = prefersChinese) -> String {
        if let descriptor = ProviderCredentialRegistry.descriptor(for: key) {
            return descriptor.inputPlaceholder(chinese: chinese)
        }
        return String(format: L("Enter %@ API key", chinese: chinese), displayName(chinese: chinese))
    }
}

/// Unified catalog mapping built-in providers, known coding agents, and common API services.
public enum ProviderCatalog {
    public static let builtInEntries: [ProviderCatalogEntry] = [
        ProviderCatalogEntry(
            key: "z.ai",
            iconClientID: "zai",
            agentIDs: ["zcode", "glm"],
            searchAliases: ["zhipu", "zhipuai", "glm", "zcode", "bigmodel", "智谱", "清言"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "google-one",
            iconClientID: "google",
            agentIDs: ["antigravity", "antigravity-cli", "gemini"],
            searchAliases: ["google", "gemini", "antigravity", "agy", "google ai", "谷歌"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "claude",
            iconClientID: "claude",
            agentIDs: ["claude"],
            searchAliases: ["anthropic", "claude code", "cc"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "codex",
            iconClientID: "codex",
            agentIDs: ["codex"],
            searchAliases: ["openai", "chatgpt", "gpt"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "copilot",
            iconClientID: "copilot",
            agentIDs: ["copilot"],
            searchAliases: ["github", "github copilot"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "kimi",
            iconClientID: "kimi",
            agentIDs: ["kimi"],
            searchAliases: ["moonshot", "moonshotai", "月之暗面"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "minimax",
            iconClientID: "minimax",
            agentIDs: ["minimax"],
            searchAliases: ["minimaxi", "hailuo", "海螺"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "opencode-go",
            iconClientID: "opencode",
            agentIDs: ["opencode", "opencodereview"],
            searchAliases: ["opencode", "opencode review"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "cursor",
            iconClientID: "cursor",
            agentIDs: ["cursor"],
            searchAliases: ["anysphere"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "kiro",
            iconClientID: "kiro",
            agentIDs: ["kiro"],
            searchAliases: ["amazon", "aws"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "warp",
            iconClientID: "warp",
            agentIDs: ["warp"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "amp",
            iconClientID: "amp",
            agentIDs: ["amp"],
            searchAliases: ["sourcegraph"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "droid",
            iconClientID: "droid",
            agentIDs: ["droid"],
            searchAliases: ["factory", "factory droid"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "zed",
            iconClientID: "zed",
            agentIDs: ["zed"],
            searchAliases: ["zed.dev"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "windsurf",
            iconClientID: "windsurf",
            agentIDs: ["windsurf"],
            searchAliases: ["codeium", "devin desktop", "devin"],
            isBuiltInCredentialProvider: true
        ),
        ProviderCatalogEntry(
            key: "jetbrains-ai",
            iconClientID: "jetbrains-ai",
            agentIDs: ["jetbrains-ai"],
            searchAliases: [
                "jetbrains",
                "intellij",
                "intellij idea",
                "pycharm",
                "webstorm",
                "rider",
                "goland",
                "android studio",
                "clion",
                "phpstorm",
                "rubymine",
                "datagrip"
            ],
            isBuiltInCredentialProvider: true
        )
    ]
}

public extension ProviderCatalog {
    static let knownAgentEntries: [ProviderCatalogEntry] = [
        ProviderCatalogEntry(key: "augment", agentIDs: ["augment"], searchAliases: ["auggie"]),
        ProviderCatalogEntry(key: "autoclaw", agentIDs: ["autoclaw"]),
        ProviderCatalogEntry(key: "cline", agentIDs: ["cline"], searchAliases: ["claude-dev"]),
        ProviderCatalogEntry(key: "codebuddy", agentIDs: ["codebuddy"], searchAliases: ["tencent", "buddycn", "腾讯"]),
        ProviderCatalogEntry(key: "crush", agentIDs: ["crush"]),
        ProviderCatalogEntry(key: "deveco", agentIDs: ["deveco"], searchAliases: ["huawei", "harmonyos", "华为"]),
        ProviderCatalogEntry(key: "dsh", agentIDs: ["dsh"], searchAliases: ["deepseek harness", "deepseek"]),
        ProviderCatalogEntry(key: "goose", agentIDs: ["goose"], searchAliases: ["block"]),
        ProviderCatalogEntry(key: "grok", agentIDs: ["grok"], searchAliases: ["xai", "x.ai"]),
        ProviderCatalogEntry(key: "hermes", agentIDs: ["hermes"], searchAliases: ["nous"]),
        ProviderCatalogEntry(key: "jcode", agentIDs: ["jcode"]),
        ProviderCatalogEntry(key: "kilocode", agentIDs: ["kilocode", "kilo"], searchAliases: ["kilo", "kilo code"]),
        ProviderCatalogEntry(key: "micode", agentIDs: ["micode", "mcode"], searchAliases: ["mimo", "xiaomi", "小米"]),
        ProviderCatalogEntry(key: "omp", agentIDs: ["omp"], searchAliases: ["oh my pi"]),
        ProviderCatalogEntry(key: "openchamber", agentIDs: ["openchamber"]),
        ProviderCatalogEntry(key: "openclaw", agentIDs: ["openclaw"]),
        ProviderCatalogEntry(key: "pi", agentIDs: ["pi"]),
        ProviderCatalogEntry(key: "qoder", agentIDs: ["qoder"], searchAliases: ["qodercli"]),
        ProviderCatalogEntry(key: "qwen", agentIDs: ["qwen"], searchAliases: ["qwen code", "alibaba", "通义", "千问"]),
        ProviderCatalogEntry(key: "roocode", agentIDs: ["roocode"], searchAliases: ["roo code", "roo"]),
        ProviderCatalogEntry(key: "t3", agentIDs: ["t3"], searchAliases: ["t3 code"]),
        ProviderCatalogEntry(key: "trae", agentIDs: ["trae"], searchAliases: ["bytedance", "字节"])
    ]

    static let extraAPIProviderEntries: [ProviderCatalogEntry] = [
        ProviderCatalogEntry(key: "deepseek", searchAliases: ["deep seek", "深度求索"]),
        ProviderCatalogEntry(key: "openrouter", searchAliases: ["open router"]),
        ProviderCatalogEntry(key: "mistral", searchAliases: ["mistral ai"]),
        ProviderCatalogEntry(key: "cohere"),
        ProviderCatalogEntry(key: "perplexity", searchAliases: ["pplx"]),
        ProviderCatalogEntry(key: "doubao", searchAliases: ["volcengine", "ark", "字节", "火山", "豆包"]),
        ProviderCatalogEntry(key: "hunyuan", searchAliases: ["tencent", "腾讯", "混元"]),
        ProviderCatalogEntry(key: "wenxin", searchAliases: ["baidu", "ernie", "百度", "文心"]),
        ProviderCatalogEntry(key: "stepfun", searchAliases: ["step", "阶跃"]),
        ProviderCatalogEntry(key: "nvidia", searchAliases: ["nim"]),
        ProviderCatalogEntry(key: "meta", searchAliases: ["llama"])
    ]

    static let localRuntimeEntries: [ProviderCatalogEntry] = [
        ProviderCatalogEntry(
            key: "ollama",
            agentIDs: ["ollama"],
            searchAliases: ["ollama_launch", "local", "local llm", "llama", "本地"]
        ),
        ProviderCatalogEntry(
            key: "lmstudio",
            agentIDs: ["lmstudio"],
            searchAliases: ["lm studio", "lm-studio", "lms", "local", "local llm", "本地"]
        ),
        ProviderCatalogEntry(
            key: "omlx",
            agentIDs: ["omlx"],
            searchAliases: ["o-mlx", "mlx", "apple silicon", "local", "local llm", "本地"]
        )
    ]

    static let allEntries: [ProviderCatalogEntry] =
        builtInEntries + knownAgentEntries + extraAPIProviderEntries + localRuntimeEntries

    private static let entriesByKey: [String: ProviderCatalogEntry] = Dictionary(
        uniqueKeysWithValues: allEntries.map { ($0.key, $0) }
    )

    static func entry(for rawKey: String) -> ProviderCatalogEntry? {
        entriesByKey[normalizeProviderKey(rawKey)]
    }
}

public extension ProviderCatalog {
    /// Returns `true` when `rawKey` normalizes to any built-in, catalog, or mapped API provider key
    /// that must not be shadowed by a user-defined `CustomProviderEntry`.
    static func isReservedProviderKey(_ rawKey: String) -> Bool {
        let key = normalizeProviderKey(rawKey)
        guard !key.isEmpty else { return false }
        return entry(for: key) != nil
            || ProviderCredentialRegistry.descriptor(for: key) != nil
            || ProviderCredentialRegistry.extraProviderEnvironmentVariables[key] != nil
    }

    static func normalizeProviderKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return "" }
        let canonical = SubscriptionAttribution.canonicalKey(for: trimmed)
        switch canonical {
        case "mcode": return "micode"
        case "kilo": return "kilocode"
        case "ollama_launch", "ollama-launch": return "ollama"
        case "lm-studio", "lm_studio", "lm studio", "lms": return "lmstudio"
        case "o-mlx": return "omlx"
        default: return canonical
        }
    }

    /// Generates a stable, unique Keychain-safe key for a custom provider display name.
    static func slugKey(for displayName: String, existingKeys: Set<String>) -> String {
        let lowered = displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var slug = ""
        var previousWasDash = false
        for scalar in lowered.unicodeScalars {
            let value = scalar.value
            let isAlphaNum = (0x30 ... 0x39).contains(value) || (0x61 ... 0x7A).contains(value)
            if isAlphaNum {
                slug.unicodeScalars.append(scalar)
                previousWasDash = false
            } else if !slug.isEmpty, !previousWasDash {
                slug.append("-")
                previousWasDash = true
            }
        }
        while slug.hasSuffix("-") {
            slug.removeLast()
        }
        let base: String = if slug.isEmpty {
            "custom-\(stableHexHash(lowered))"
        } else if isReservedProviderKey(slug) {
            "custom-\(slug)"
        } else {
            slug
        }
        var candidate = base
        var suffix = 2
        while existingKeys.contains(candidate) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        return candidate
    }

    static func matches(
        _ entry: ProviderCatalogEntry,
        query rawQuery: String,
        chinese: Bool = prefersChinese
    ) -> Bool {
        let needle = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        let candidates = [
            entry.key,
            entry.displayName(chinese: chinese),
            entry.displayName(chinese: !chinese)
        ] + entry.agentIDs + entry.searchAliases
        return candidates.contains { $0.lowercased().contains(needle) }
    }

    static func hasExactMatch(
        query rawQuery: String,
        customProviders: [CustomProviderEntry] = [],
        chinese: Bool = prefersChinese
    ) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lowered = trimmed.lowercased()
        if allEntries.contains(where: { entry in
            entry.key == lowered
                || entry.displayName(chinese: chinese).lowercased() == lowered
                || entry.displayName(chinese: !chinese).lowercased() == lowered
                || entry.agentIDs.contains { $0.lowercased() == lowered }
        }) {
            return true
        }
        return customProviders.contains {
            $0.key == lowered || $0.displayName.lowercased() == lowered
        }
    }

    static func iconClientID(for rawKey: String) -> String {
        let key = normalizeProviderKey(rawKey)
        return entriesByKey[key]?.iconClientID ?? key
    }

    static func displayName(
        for rawKey: String,
        customProviders: [CustomProviderEntry] = [],
        chinese: Bool = prefersChinese
    ) -> String {
        let key = normalizeProviderKey(rawKey)
        if let custom = customProviders.first(where: { $0.key == key }) {
            return custom.displayName
        }
        if let entry = entriesByKey[key] {
            return entry.displayName(chinese: chinese)
        }
        return QuotaParser.displayName(forProvider: key)
    }

    private static func stableHexHash(_ text: String) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash &*= 16_777_619
        }
        return String(format: "%08x", hash)
    }
}
