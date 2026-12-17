import Foundation

public enum QuotaWindowDuration {
    public static let session: TimeInterval = 18000
    public static let weekly: TimeInterval = 604_800
}

public enum QuotaProviderKey {
    private static let displayNames: [String: String] = [
        "z.ai": "Z.ai",
        "google-one": "Google One",
        "claude": "Claude",
        "codex": "Codex",
        "copilot": "Copilot",
        "kimi": "Kimi",
        "minimax": "MiniMax",
        "opencode-go": "OpenCode Go",
        "cursor": "Cursor",
        "grok": "Grok",
        "amp": "Amp",
        "sakana": "Sakana"
    ]

    public static func canonicalKey(for raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.isEmpty { return "" }
        if isZaiKey(key) { return "z.ai" }
        if isGoogleOneKey(key) { return "google-one" }
        switch key {
        case "anthropic", "claude": return "claude"
        case "openai-codex", "codex": return "codex"
        case "github-copilot", "copilot": return "copilot"
        case "kimi", "kimi-code": return "kimi"
        case "minimax": return "minimax"
        case "opencode", "opencode-go": return "opencode-go"
        default: return key
        }
    }

    private static func isZaiKey(_ key: String) -> Bool {
        key == "z.ai" || key == "zai" || key == "bigmodel"
            || key.hasPrefix("zhipu") || key.contains("z.ai") || key.contains("zhipu")
    }

    private static func isGoogleOneKey(_ key: String) -> Bool {
        let exact: Set = [
            "google-one", "google_one", "google one",
            "google-antigravity", "google_antigravity",
            "google-ai-ultra", "google_ai_ultra", "antigravity"
        ]
        if exact.contains(key) { return true }
        return key.hasPrefix("google-one") || key.hasPrefix("google_one")
            || key.hasPrefix("google-antigravity") || key.hasPrefix("google-ai-")
    }

    public static func subscriptionCanonicalKey(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty { return "" }
        switch trimmed {
        case "zcode", "glm": return "z.ai"
        case "antigravity-cli", "gemini": return "google-one"
        case "openai": return "codex"
        case "moonshot", "moonshotai": return "kimi"
        default: return canonicalKey(for: trimmed)
        }
    }

    public static func displayName(forProvider raw: String) -> String {
        if let mapped = displayNames[canonicalKey(for: raw)] {
            return mapped
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? raw : trimmed
    }
}

public struct QuotaMetricItem: Codable, Equatable, Sendable {
    public let label: String
    public let remainingPercent: Double?
    public let remainingLabel: String?
    public let resetsAt: Date?
    public let windowDuration: TimeInterval?

    public init(
        label: String,
        remainingPercent: Double?,
        remainingLabel: String?,
        resetsAt: Date?,
        windowDuration: TimeInterval? = nil
    ) {
        self.label = label
        self.remainingPercent = remainingPercent
        self.remainingLabel = remainingLabel
        self.resetsAt = resetsAt
        self.windowDuration = windowDuration
    }
}

public struct ProviderQuota: Codable, Identifiable, Equatable, Sendable {
    public var id: String { canonicalKey }
    public let canonicalKey: String
    public let provider: String
    public let plan: String
    public let sessionRemainingPercent: Double?
    public let sessionResetsAt: Date?
    public let sessionWindowDuration: TimeInterval?
    public let weeklyRemainingPercent: Double?
    public let weeklyResetsAt: Date?
    public let weeklyWindowDuration: TimeInterval?
    public let metrics: [QuotaMetricItem]

    public init(
        provider: String,
        canonicalKey: String? = nil,
        plan: String,
        sessionRemainingPercent: Double?,
        sessionResetsAt: Date?,
        sessionWindowDuration: TimeInterval? = nil,
        weeklyRemainingPercent: Double?,
        weeklyResetsAt: Date?,
        weeklyWindowDuration: TimeInterval? = nil,
        metrics: [QuotaMetricItem]
    ) {
        self.canonicalKey = canonicalKey ?? QuotaProviderKey.canonicalKey(for: provider)
        self.provider = provider
        self.plan = plan
        self.sessionRemainingPercent = sessionRemainingPercent
        self.sessionResetsAt = sessionResetsAt
        self.sessionWindowDuration = sessionWindowDuration
        self.weeklyRemainingPercent = weeklyRemainingPercent
        self.weeklyResetsAt = weeklyResetsAt
        self.weeklyWindowDuration = weeklyWindowDuration
        self.metrics = metrics
    }

    public var hasWindowQuota: Bool {
        sessionRemainingPercent != nil || weeklyRemainingPercent != nil
    }
}
