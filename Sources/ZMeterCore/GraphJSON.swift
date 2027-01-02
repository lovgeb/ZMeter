import Foundation

// Shapes for `tokscale usage --json` output (subscription quota).

public struct UsageMetric: Decodable {
    public let label: String
    public let remaining_percent: Double?
    public let remaining_label: String?
    public let resets_at: String?
}

public struct UsageEntry: Decodable {
    public let provider: String
    public let plan: String?
    public let metrics: [UsageMetric]
}

public enum QuotaWindowDuration {
    public static let session: TimeInterval = 18000
    public static let weekly: TimeInterval = 604_800
    /// Upper bound for realistic quota window durations (10 years in seconds).
    public static let maxValidDuration: TimeInterval = 10 * 365 * 86400

    /// Validates that a quota window duration is finite, strictly positive,
    /// and within realistic bounds (`0 < duration <= maxValidDuration`).
    public static func sanitized(_ duration: TimeInterval?) -> TimeInterval? {
        guard let duration, duration.isFinite, duration > 0, duration <= maxValidDuration else {
            return nil
        }
        return duration
    }
}

public struct QuotaMetricItem: Codable, Equatable, Sendable {
    public let label: String
    public let remainingPercent: Double?
    public let remainingLabel: String?
    public let resetsAt: Date?
    public let windowDuration: TimeInterval?

    private enum CodingKeys: String, CodingKey {
        case label
        case remainingPercent
        case remainingLabel
        case resetsAt
        case windowDuration
    }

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

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decode(String.self, forKey: .label)
        remainingPercent = try container
            .decodeIfPresent(Double.self, forKey: .remainingPercent)
            .flatMap(SafeNumerics.clampedPercent)
        remainingLabel = try container.decodeIfPresent(String.self, forKey: .remainingLabel)
        resetsAt = try container.decodeIfPresent(Date.self, forKey: .resetsAt)
        windowDuration = try QuotaWindowDuration.sanitized(
            container.decodeIfPresent(TimeInterval.self, forKey: .windowDuration)
        )
    }
}

public struct ProviderQuota: Codable, Identifiable, Equatable, Sendable {
    public var id: String { accountKey }
    public let canonicalKey: String
    public let accountKey: String
    public let accountLabel: String?
    public let provider: String
    public let plan: String
    public let sessionRemainingPercent: Double?
    public let sessionResetsAt: Date?
    public let sessionWindowDuration: TimeInterval?
    public let weeklyRemainingPercent: Double?
    public let weeklyResetsAt: Date?
    public let weeklyWindowDuration: TimeInterval?
    public let metrics: [QuotaMetricItem]
    public let spendOverage: ProviderSpendOverage?
    public let creditBalance: ProviderCreditBalance?
    public let modelQuotas: [ProviderModelQuota]?

    private enum CodingKeys: String, CodingKey {
        case canonicalKey
        case accountKey
        case accountLabel
        case provider
        case plan
        case sessionRemainingPercent
        case sessionResetsAt
        case sessionWindowDuration
        case weeklyRemainingPercent
        case weeklyResetsAt
        case weeklyWindowDuration
        case metrics
        case spendOverage
        case creditBalance
        case modelQuotas
    }

    public init(
        provider: String,
        canonicalKey: String? = nil,
        accountKey: String? = nil,
        accountLabel: String? = nil,
        plan: String,
        sessionRemainingPercent: Double?,
        sessionResetsAt: Date?,
        sessionWindowDuration: TimeInterval? = nil,
        weeklyRemainingPercent: Double?,
        weeklyResetsAt: Date?,
        weeklyWindowDuration: TimeInterval? = nil,
        metrics: [QuotaMetricItem],
        spendOverage: ProviderSpendOverage? = nil,
        creditBalance: ProviderCreditBalance? = nil,
        modelQuotas: [ProviderModelQuota]? = nil
    ) {
        let resolvedCanonical = canonicalKey ?? QuotaParser.canonicalKey(for: provider)
        self.canonicalKey = resolvedCanonical
        let normalizedAccount = accountKey.map { QuotaParser.accountKey(for: $0) } ?? ""
        self.accountKey = normalizedAccount.isEmpty ? resolvedCanonical : normalizedAccount
        let trimmedLabel = accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accountLabel = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        self.provider = provider
        self.plan = plan
        self.sessionRemainingPercent = sessionRemainingPercent
        self.sessionResetsAt = sessionResetsAt
        self.sessionWindowDuration = sessionWindowDuration
        self.weeklyRemainingPercent = weeklyRemainingPercent
        self.weeklyResetsAt = weeklyResetsAt
        self.weeklyWindowDuration = weeklyWindowDuration
        self.metrics = metrics
        self.spendOverage = spendOverage
        self.creditBalance = creditBalance
        self.modelQuotas = (modelQuotas?.isEmpty == false) ? modelQuotas : nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedProvider = try container.decode(String.self, forKey: .provider)
        provider = decodedProvider
        let decodedCanonical = try container.decodeIfPresent(String.self, forKey: .canonicalKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCanonical = (decodedCanonical?.isEmpty == false ? decodedCanonical : nil)
            ?? QuotaParser.canonicalKey(for: decodedProvider)
        canonicalKey = resolvedCanonical
        let decodedAccount = try container.decodeIfPresent(String.self, forKey: .accountKey)
            .map { QuotaParser.accountKey(for: $0) } ?? ""
        accountKey = decodedAccount.isEmpty ? resolvedCanonical : decodedAccount
        let decodedLabel = try container.decodeIfPresent(String.self, forKey: .accountLabel)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        accountLabel = (decodedLabel?.isEmpty == false) ? decodedLabel : nil
        plan = try container.decodeIfPresent(String.self, forKey: .plan) ?? ""
        sessionRemainingPercent = try container
            .decodeIfPresent(Double.self, forKey: .sessionRemainingPercent)
            .flatMap(SafeNumerics.clampedPercent)
        sessionResetsAt = try container.decodeIfPresent(Date.self, forKey: .sessionResetsAt)
        sessionWindowDuration = try QuotaWindowDuration.sanitized(
            container.decodeIfPresent(TimeInterval.self, forKey: .sessionWindowDuration)
        )
        weeklyRemainingPercent = try container
            .decodeIfPresent(Double.self, forKey: .weeklyRemainingPercent)
            .flatMap(SafeNumerics.clampedPercent)
        weeklyResetsAt = try container.decodeIfPresent(Date.self, forKey: .weeklyResetsAt)
        weeklyWindowDuration = try QuotaWindowDuration.sanitized(
            container.decodeIfPresent(TimeInterval.self, forKey: .weeklyWindowDuration)
        )
        metrics = try container.decodeIfPresent([QuotaMetricItem].self, forKey: .metrics) ?? []
        spendOverage = try container.decodeIfPresent(ProviderSpendOverage.self, forKey: .spendOverage)
        creditBalance = try container.decodeIfPresent(ProviderCreditBalance.self, forKey: .creditBalance)
        let decodedModelQuotas = try container.decodeIfPresent([ProviderModelQuota].self, forKey: .modelQuotas)
        modelQuotas = (decodedModelQuotas?.isEmpty == false) ? decodedModelQuotas : nil
    }

    public var hasWindowQuota: Bool {
        sessionRemainingPercent != nil || weeklyRemainingPercent != nil
    }

    /// Provider display name qualified with the account label when present.
    public var displayTitle: String {
        if let accountLabel, !accountLabel.isEmpty {
            return "\(provider) (\(accountLabel))"
        }
        return provider
    }

    public var monogram: String {
        QuotaParser.monogram(forProvider: canonicalKey.isEmpty ? provider : canonicalKey)
    }

    /// Returns a copy tagged with a specific `accountKey` and optional `accountLabel`.
    public func withAccount(accountKey: String, accountLabel: String?) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            accountKey: accountKey,
            accountLabel: accountLabel,
            plan: plan,
            sessionRemainingPercent: sessionRemainingPercent,
            sessionResetsAt: sessionResetsAt,
            sessionWindowDuration: sessionWindowDuration,
            weeklyRemainingPercent: weeklyRemainingPercent,
            weeklyResetsAt: weeklyResetsAt,
            weeklyWindowDuration: weeklyWindowDuration,
            metrics: metrics,
            spendOverage: spendOverage,
            creditBalance: creditBalance,
            modelQuotas: modelQuotas
        )
    }

    /// Returns a copy tagged with the identity and label of `profile`.
    public func withAccount(profile: AccountProfile) -> ProviderQuota {
        withAccount(accountKey: profile.accountKey, accountLabel: profile.label)
    }
}

public enum QuotaParser {
    public static func canonicalKey(for raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.isEmpty { return "" }
        if key == "z.ai" || key == "zai" || key == "bigmodel"
            || key.hasPrefix("zhipu") || key.contains("z.ai") || key.contains("zhipu")
        {
            return "z.ai"
        }
        if key == "google-one" || key == "google_one" || key == "google one"
            || key == "google-antigravity" || key == "google_antigravity"
            || key == "google-ai-ultra" || key == "google_ai_ultra"
            || key == "antigravity"
            || key.hasPrefix("google-one") || key.hasPrefix("google_one")
            || key.hasPrefix("google-antigravity") || key.hasPrefix("google-ai-")
        {
            return "google-one"
        }
        if key == "anthropic" || key == "claude" || key == "claude code"
            || key == "claude-code" || key == "claude_code"
        {
            return "claude"
        }
        if key == "openai-codex" || key == "codex" {
            return "codex"
        }
        if key == "github-copilot" || key == "copilot" {
            return "copilot"
        }
        if key == "kimi" || key == "kimi-code" {
            return "kimi"
        }
        if key == "minimax" {
            return "minimax"
        }
        if key == "opencode" || key == "opencode-go" {
            return "opencode-go"
        }
        if key == "factory" || key == "factory-droid" || key == "factory_droid" || key == "factory droid" {
            return "droid"
        }
        if let localIDEKey = canonicalLocalIDEKey(for: key) {
            return localIDEKey
        }
        return key
    }

    private static let localIDEKeyAliases: [String: String] = [
        "windsurf": "windsurf",
        "codeium": "windsurf",
        "devin": "windsurf",
        "devin-desktop": "windsurf",
        "devin_desktop": "windsurf",
        "devin desktop": "windsurf",
        "jetbrains-ai": "jetbrains-ai",
        "jetbrains_ai": "jetbrains-ai",
        "jetbrains ai": "jetbrains-ai",
        "jetbrains": "jetbrains-ai",
        "intellij": "jetbrains-ai",
        "intellij-idea": "jetbrains-ai",
        "intellij idea": "jetbrains-ai",
        "pycharm": "jetbrains-ai",
        "webstorm": "jetbrains-ai",
        "rider": "jetbrains-ai",
        "goland": "jetbrains-ai",
        "android-studio": "jetbrains-ai",
        "android_studio": "jetbrains-ai",
        "android studio": "jetbrains-ai",
        "clion": "jetbrains-ai",
        "phpstorm": "jetbrains-ai",
        "rubymine": "jetbrains-ai",
        "datagrip": "jetbrains-ai"
    ]

    private static func canonicalLocalIDEKey(for key: String) -> String? {
        localIDEKeyAliases[key]
    }

    /// Normalizes a provider or account key (`<canonicalKey>` or `<canonicalKey>:<profileId>`),
    /// canonicalizing the provider prefix while preserving any non-empty `:<profileId>` suffix.
    public static func accountKey(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let colonIndex = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colonIndex])
            let suffix = String(trimmed[trimmed.index(after: colonIndex)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let canonicalPrefix = canonicalKey(for: prefix)
            guard !canonicalPrefix.isEmpty else { return "" }
            return suffix.isEmpty ? canonicalPrefix : "\(canonicalPrefix):\(suffix)"
        }
        return canonicalKey(for: trimmed)
    }

    /// Builds a canonical account key from a provider key and optional profile identifier.
    public static func accountKey(providerKey: String, profileID: String?) -> String {
        let canonical = canonicalKey(for: providerKey)
        guard !canonical.isEmpty else { return "" }
        guard let profileID else { return canonical }
        let trimmed = profileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return canonical }
        return "\(canonical):\(trimmed)"
    }

    /// Extracts the canonical provider key prefix from an account key.
    public static func providerKey(fromAccountKey raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let colonIndex = trimmed.firstIndex(of: ":") {
            return canonicalKey(for: String(trimmed[..<colonIndex]))
        }
        return canonicalKey(for: trimmed)
    }

    /// Extracts the optional profile identifier suffix from an account key.
    public static func profileID(fromAccountKey raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colonIndex = trimmed.firstIndex(of: ":") else { return nil }
        let suffix = String(trimmed[trimmed.index(after: colonIndex)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return suffix.isEmpty ? nil : suffix
    }

    /// Formats a human-readable display name for an account key, consulting saved profiles
    /// to resolve the user's label when available.
    public static func displayName(forAccountKey raw: String, profiles: [AccountProfile] = []) -> String {
        let normalized = accountKey(for: raw)
        let provider = providerKey(fromAccountKey: normalized)
        let baseName = displayName(forProvider: provider)
        if let profile = profiles.first(where: { $0.accountKey == normalized }) {
            let trimmed = profile.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return "\(baseName) (\(trimmed))"
            }
        }
        if let suffix = profileID(fromAccountKey: normalized) {
            return "\(baseName) (\(suffix))"
        }
        return baseName
    }

    private static let providerDisplayNames: [String: String] = [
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
        "droid": "Factory Droid",
        "zed": "Zed",
        "sakana": "Sakana",
        "deepseek": "DeepSeek",
        "openrouter": "OpenRouter",
        "windsurf": "Windsurf",
        "jetbrains-ai": "JetBrains AI"
    ]

    public static func displayName(forProvider raw: String) -> String {
        if let mapped = providerDisplayNames[canonicalKey(for: raw)] {
            return mapped
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? raw : trimmed
    }

    private static let canonicalMonograms: [String: String] = [
        "z.ai": "Z",
        "google-one": "G",
        "claude": "C",
        "codex": "X",
        "kimi": "K",
        "minimax": "M",
        "opencode-go": "O"
    ]

    public static func monogram(forProvider raw: String) -> String {
        let key = canonicalKey(for: raw)
        if let mapped = canonicalMonograms[key] {
            return mapped
        }
        let candidate = displayName(forProvider: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = candidate.first(where: { $0.isLetter || $0.isNumber }) ?? candidate.first else {
            return ""
        }
        return String(first).uppercased()
    }

    public static func build(from entries: [UsageEntry]) -> ProviderQuota? {
        buildAll(from: entries).first { $0.canonicalKey == "z.ai" }
    }

    public static func buildAll(from entries: [UsageEntry]) -> [ProviderQuota] {
        let parsers = ReaderDateParsers()

        let mapped = entries.compactMap { entry -> ProviderQuota? in
            guard !entry.metrics.isEmpty else { return nil }
            let sessionLabels = ["Session", "5h", "5-hour", "5 hour"]
            let weeklyLabels = ["Weekly", "7d", "7-day", "Week"]
            func metric(_ labels: [String]) -> UsageMetric? {
                entry.metrics.first { m in
                    labels.contains { m.label.caseInsensitiveCompare($0) == .orderedSame }
                }
            }
            func defaultDuration(for label: String) -> TimeInterval? {
                if sessionLabels.contains(where: { label.caseInsensitiveCompare($0) == .orderedSame }) {
                    return QuotaWindowDuration.session
                }
                if weeklyLabels.contains(where: { label.caseInsensitiveCompare($0) == .orderedSame }) {
                    return QuotaWindowDuration.weekly
                }
                return nil
            }
            let items = entry.metrics.map { m in
                QuotaMetricItem(
                    label: m.label,
                    remainingPercent: m.remaining_percent.flatMap(SafeNumerics.clampedPercent),
                    remainingLabel: m.remaining_label,
                    resetsAt: parsers.parseISO8601OrDay(m.resets_at),
                    windowDuration: defaultDuration(for: m.label)
                )
            }
            let session = metric(sessionLabels)
            let weekly = metric(weeklyLabels)
            return ProviderQuota(
                provider: entry.provider,
                plan: entry.plan ?? "",
                sessionRemainingPercent: session?.remaining_percent.flatMap(SafeNumerics.clampedPercent),
                sessionResetsAt: parsers.parseISO8601OrDay(session?.resets_at),
                sessionWindowDuration: session != nil ? QuotaWindowDuration.session : nil,
                weeklyRemainingPercent: weekly?.remaining_percent.flatMap(SafeNumerics.clampedPercent),
                weeklyResetsAt: parsers.parseISO8601OrDay(weekly?.resets_at),
                weeklyWindowDuration: weekly != nil ? QuotaWindowDuration.weekly : nil,
                metrics: items
            )
        }
        return sortQuotas(mapped)
    }

    /// Merges live quotas from `agy`, `tokscale`, `omp`, direct API balance pollers, and local extensions by
    /// `accountKey`.
    /// Official first-party `agy` takes precedence over `tokscale`, `omp`, direct API, and local extensions on key
    /// collision,
    /// while still allowing a later source carrying 5h/weekly window metrics to replace one without.
    public static func merge(
        tokscale: [ProviderQuota],
        omp: [ProviderQuota],
        agy: [ProviderQuota] = [],
        amp: [ProviderQuota] = [],
        extensions: [ProviderQuota] = [],
        directAPI: [ProviderQuota] = [],
        webSession: [ProviderQuota] = [],
        localIDE: [ProviderQuota] = []
    ) -> [ProviderQuota] {
        var byKey: [String: ProviderQuota] = [:]
        var keyOrder: [String] = []

        for source in [agy, amp, tokscale, omp, webSession, directAPI, localIDE, extensions] {
            for item in source {
                let key = item.accountKey
                if let existing = byKey[key] {
                    if !existing.hasWindowQuota, item.hasWindowQuota {
                        byKey[key] = item
                    }
                } else {
                    byKey[key] = item
                    keyOrder.append(key)
                }
            }
        }
        return sortQuotas(keyOrder.compactMap { byKey[$0] })
    }

    private static func sortQuotas(_ list: [ProviderQuota]) -> [ProviderQuota] {
        let indexed = Array(list.enumerated())
        return indexed.sorted { lhs, rhs in
            let lp = sortPriority(lhs.element)
            let rp = sortPriority(rhs.element)
            if lp != rp { return lp < rp }
            let lk = lhs.element.canonicalKey
            let rk = rhs.element.canonicalKey
            if lk != rk { return lk < rk }
            let lDefault = lhs.element.accountKey == lhs.element.canonicalKey
            let rDefault = rhs.element.accountKey == rhs.element.canonicalKey
            if lDefault != rDefault { return lDefault }
            if lhs.element.accountKey != rhs.element.accountKey {
                return lhs.element.accountKey < rhs.element.accountKey
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func sortPriority(_ quota: ProviderQuota) -> Int {
        quota.hasWindowQuota ? 0 : 1
    }

    public static func parseDate(_ string: String?) -> Date? {
        ReaderDateParsers().parseISO8601OrDay(string)
    }
}

// Shapes and parser for `omp usage --json` live quota output.

public enum OmpUsageParser {
    /// Upper bound for realistic Unix epoch reset timestamps (2100-01-01T00:00:00Z).
    private static let maxResetEpochSeconds: TimeInterval = 4_102_444_800

    private struct FlexibleDateValue: Decodable {
        let date: Date?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let timestamp = try? container.decode(Double.self) {
                // omp timestamps are epoch ms (13 digits), accept seconds too
                let seconds = timestamp > 100_000_000_000 ? timestamp / 1000.0 : timestamp
                if seconds.isFinite, seconds > 0, seconds <= OmpUsageParser.maxResetEpochSeconds {
                    date = Date(timeIntervalSince1970: seconds)
                } else {
                    date = nil
                }
            } else if let str = try? container.decode(String.self) {
                date = QuotaParser.parseDate(str)
            } else {
                date = nil
            }
        }
    }

    private struct FlexibleStringValue: Decodable {
        let stringValue: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let s = try? container.decode(String.self) {
                stringValue = s
            } else {
                stringValue = nil
            }
        }
    }

    private struct UsageOutput: Decodable {
        let reports: [UsageReport]?
        let accountsWithoutUsage: [AccountWithoutUsage]?
    }

    private struct AccountWithoutUsage: Decodable {
        let provider: String
    }

    private struct UsageReport: Decodable {
        let provider: String
        let plan: String?
        let tier: String?
        let metadata: [String: FlexibleStringValue]?
        let limits: [UsageLimit]?
    }

    private struct UsageLimit: Decodable {
        struct Scope: Decodable {
            let windowId: String?
            let modelFamily: String?
        }

        struct Window: Decodable {
            let id: String?
            let label: String?
            let durationMs: Double?
            let resetsAt: FlexibleDateValue?
        }

        struct Amount: Decodable {
            let remainingFraction: Double?
            let usedFraction: Double?
            let remaining: Double?
            let used: Double?
            let limit: Double?
            let unit: String?
        }

        let id: String?
        let label: String?
        let scope: Scope?
        let window: Window?
        let amount: Amount?
        let status: String?
    }

    public struct ParsedResult: Equatable {
        public let quotas: [ProviderQuota]
        /// Canonical display names for OAuth accounts without live usage data (zero PII).
        public let unavailableProviders: [String]
    }

    public static func parse(data: Data) throws -> ParsedResult {
        let output = try JSONDecoder().decode(UsageOutput.self, from: data)
        var quotas: [ProviderQuota] = []
        var liveAccountKeys = Set<String>()
        var liveProviderKeys = Set<String>()

        for report in output.reports ?? [] {
            guard let quota = convert(report), liveAccountKeys.insert(quota.accountKey).inserted else { continue }
            quotas.append(quota)
            liveProviderKeys.insert(quota.canonicalKey)
        }

        var unavailable: [String] = []
        var seenUnavailable = Set<String>()
        for account in output.accountsWithoutUsage ?? [] {
            let key = QuotaParser.canonicalKey(for: account.provider)
            guard !key.isEmpty, !liveProviderKeys.contains(key), seenUnavailable.insert(key).inserted else {
                continue
            }
            unavailable.append(QuotaParser.displayName(forProvider: account.provider))
        }

        return ParsedResult(quotas: quotas, unavailableProviders: unavailable)
    }

    private static func convert(_ report: UsageReport) -> ProviderQuota? {
        guard let limits = report.limits, !limits.isEmpty else { return nil }
        let candidates = limits.compactMap(makeCandidate(from:))
        let planText = report.plan
            ?? report.tier
            ?? report.metadata?["planType"]?.stringValue
            ?? report.metadata?["tier"]?.stringValue
            ?? ""

        return QuotaCandidateEngine.assembleQuota(
            provider: QuotaParser.displayName(forProvider: report.provider),
            canonicalKey: QuotaParser.canonicalKey(for: report.provider),
            plan: planText,
            candidates: candidates,
            policy: .omp
        )
    }

    private static func makeCandidate(from limit: UsageLimit) -> QuotaCandidate? {
        let pct = remainingPercent(for: limit)
        let remLabel = remainingLabel(for: limit)
        guard pct != nil || remLabel != nil else { return nil }

        let kind = QuotaCandidateEngine.classifyWindow(
            tokens: [
                limit.window?.id,
                limit.window?.label,
                limit.scope?.windowId,
                limit.id,
                limit.label
            ],
            durationMs: limit.window?.durationMs,
            policy: .omp
        )
        let displayLabel = metricDisplayLabel(for: limit, kind: kind)
        let resetsAt = limit.window?.resetsAt?.date
        let windowTag = (limit.window?.label ?? limit.scope?.windowId ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let dedupKey = "\(displayLabel.lowercased())|\(windowTag)"
        let windowDuration = QuotaCandidateEngine.resolveWindowDuration(
            durationMs: limit.window?.durationMs,
            kind: kind
        )
        let item = QuotaMetricItem(
            label: displayLabel,
            remainingPercent: pct,
            remainingLabel: remLabel,
            resetsAt: resetsAt,
            windowDuration: windowDuration
        )
        let score = QuotaCandidateEngine.primaryScore(
            input: QuotaScoringInput(
                id: limit.id ?? "",
                labelOrGroup: limit.label ?? "",
                modelFamily: limit.scope?.modelFamily ?? ""
            ),
            kind: kind,
            policy: .omp
        )
        return QuotaCandidate(metric: item, kind: kind, primaryScore: score, dedupKey: dedupKey)
    }

    private static func remainingPercent(for limit: UsageLimit) -> Double? {
        let amount = limit.amount
        if let rem = amount?.remainingFraction, rem.isFinite {
            return min(max(rem * 100.0, 0), 100)
        }
        if let used = amount?.usedFraction, used.isFinite {
            return min(max((1.0 - used) * 100.0, 0), 100)
        }
        if let rem = amount?.remaining, let total = amount?.limit, total > 0, rem.isFinite {
            return min(max((rem / total) * 100.0, 0), 100)
        }
        if let used = amount?.used, let total = amount?.limit, total > 0, used.isFinite {
            return min(max((1.0 - used / total) * 100.0, 0), 100)
        }
        if limit.status?.lowercased() == "exhausted" {
            return 0
        }
        return nil
    }

    private static func remainingLabel(for limit: UsageLimit) -> String? {
        guard let amount = limit.amount,
              let unit = amount.unit?.trimmingCharacters(in: .whitespacesAndNewlines),
              !unit.isEmpty,
              unit.lowercased() != "percent",
              unit.lowercased() != "unknown" else
        {
            return nil
        }
        if let rem = amount.remaining, let total = amount.limit, total > 0 {
            guard let remInt = SafeNumerics.safeRoundedInt(rem),
                  let totalInt = SafeNumerics.safeRoundedInt(total) else
            {
                return nil
            }
            return "\(remInt)/\(totalInt) \(unit)"
        }
        if let rem = amount.remaining {
            guard let remInt = SafeNumerics.safeRoundedInt(rem) else {
                return nil
            }
            return "\(remInt) \(unit)"
        }
        return nil
    }

    private static func metricDisplayLabel(for limit: UsageLimit, kind: QuotaWindowKind) -> String {
        let rawLabel = (limit.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let windowLabel = (limit.window?.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerLabel = rawLabel.lowercased()
        let lowerId = (limit.id ?? "").lowercased()

        // Shorten multi-bucket labels cleanly while distinguishing 5h vs Weekly
        if lowerLabel == "gemini" || lowerId.contains("gemini-5h") || lowerId.contains("gemini-weekly") {
            if kind == .session { return "5h" }
            if kind == .weekly { return "Weekly" }
        }
        if !rawLabel.isEmpty, !windowLabel.isEmpty, lowerLabel != windowLabel.lowercased() {
            if lowerLabel.contains("argon") { return "Argon" }
            if lowerLabel.contains("claude & gpt") { return "Claude & GPT" }
            return "\(rawLabel) · \(windowLabel)"
        }
        if !rawLabel.isEmpty { return rawLabel }
        if !windowLabel.isEmpty { return windowLabel }
        if kind == .session { return "5h" }
        if kind == .weekly { return "Weekly" }
        return "Quota"
    }
}

// Shapes and parser for official `agy usage --json` quota output.

public enum AgyUsageParser {
    private struct UsageOutput: Decodable {
        let status: String?
        let command: Command?
    }

    private struct Command: Decodable {
        let name: String?
        let data: CommandData?
    }

    private struct CommandData: Decodable {
        let plan: String?
        let tier: String?
        let groups: [Group]?
    }

    private struct Group: Decodable {
        let name: String?
        let description: String?
        let buckets: [Bucket]?
    }

    private struct Bucket: Decodable {
        let id: String?
        let name: String?
        let window: String?
        let remaining_fraction: Double?
        let reset_time: String?
    }

    public static func parse(data: Data) throws -> ProviderQuota? {
        let output = try JSONDecoder().decode(UsageOutput.self, from: data)
        if let status = output.status, status.caseInsensitiveCompare("SUCCESS") != .orderedSame {
            return nil
        }
        guard let groups = output.command?.data?.groups, !groups.isEmpty else {
            return nil
        }

        var candidates: [QuotaCandidate] = []
        for group in groups {
            let groupName = (group.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            for bucket in group.buckets ?? [] {
                guard let frac = bucket.remaining_fraction, frac.isFinite else { continue }
                let percent = min(max(frac * 100.0, 0), 100)
                let resetsAt = QuotaParser.parseDate(bucket.reset_time)
                let kind = QuotaCandidateEngine.classifyWindow(
                    tokens: [bucket.window, bucket.id, bucket.name],
                    policy: .agy
                )
                let score = QuotaCandidateEngine.primaryScore(
                    input: QuotaScoringInput(id: bucket.id ?? "", labelOrGroup: groupName),
                    kind: kind,
                    policy: .agy
                )
                let label = displayLabel(groupName: groupName, bucket: bucket, kind: kind)
                guard !label.isEmpty else { continue }
                let windowDuration = QuotaCandidateEngine.resolveWindowDuration(kind: kind)
                let item = QuotaMetricItem(
                    label: label,
                    remainingPercent: percent,
                    remainingLabel: nil,
                    resetsAt: resetsAt,
                    windowDuration: windowDuration
                )
                candidates.append(QuotaCandidate(
                    metric: item, kind: kind, primaryScore: score, dedupKey: label.lowercased()
                ))
            }
        }

        let planText = (output.command?.data?.plan ?? output.command?.data?.tier ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return QuotaCandidateEngine.assembleQuota(
            provider: "Google One",
            canonicalKey: "google-one",
            plan: planText,
            candidates: candidates,
            policy: .agy
        )
    }

    private static func displayLabel(groupName: String, bucket: Bucket, kind: QuotaWindowKind) -> String {
        let lowerId = (bucket.id ?? "").lowercased()
        let lowerGroup = groupName.lowercased()
        let bucketName = (bucket.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isSecondary = [lowerId, lowerGroup].contains { text in
            QuotaCandidateEngine.secondaryKeywords.contains { text.contains($0) }
        }
        let windowText = windowDisplayText(for: kind, fallback: bucketName)

        if !isSecondary, [lowerId, lowerGroup].contains(where: { $0.contains("gemini") }) {
            return kind == .other ? (bucketName.isEmpty ? groupName : bucketName) : windowText
        }

        if lowerId.contains("3p") || ["claude", "gpt"].contains(where: { lowerGroup.contains($0) }) {
            return kind == .other ? "Claude & GPT" : "Claude & GPT · \(windowText)"
        }

        if !groupName.isEmpty, !windowText.isEmpty {
            return "\(groupName) · \(windowText)"
        }
        return groupName.isEmpty ? windowText : groupName
    }

    private static func windowDisplayText(for kind: QuotaWindowKind, fallback: String) -> String {
        switch kind {
        case .session: "5h"
        case .weekly: "Weekly"
        case .other: fallback
        }
    }
}

// Shapes for `tokscale hourly --today --json` (current-hour activity).

public struct HourlyJSON: Decodable, Equatable {
    public struct Entry: Decodable, Equatable {
        public let hour: String
        public let clients: [String]
        public let models: [String]?
        public let input: Int
        public let output: Int
        public let cacheRead: Int
        public let cacheWrite: Int
        public let messageCount: Int?

        public var tokens: Int {
            SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite)
        }
    }

    public let entries: [Entry]
}

// Shapes for `tokscale graph --no-spinner` JSON output (all clients).

public struct GraphJSON: Decodable, Equatable {
    /// fields are var so SnapshotBuilder can fold merged-in clients
    /// (AutoClaw, DevEco, T3, Antigravity) into the decoded payload
    public struct Summary: Decodable, Equatable {
        public var totalTokens: Int
        public var totalCost: Double? = nil
    }

    public struct TokenBreakdown: Decodable, Equatable, Sendable {
        public var input: Int
        public var output: Int
        public var cacheRead: Int
        public var cacheWrite: Int
        public var reasoning: Int

        public var total: Int {
            SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite, reasoning)
        }
    }

    public struct Totals: Decodable, Equatable, Sendable {
        public var tokens: Int
        public var messages: Int
        public var cost: Double? = nil
    }

    public struct ClientRow: Decodable, Equatable {
        public var client: String
        public var modelId: String
        public var providerId: String? = nil
        public var tokens: TokenBreakdown
        public var cost: Double? = nil

        public init(
            client: String,
            modelId: String,
            providerId: String? = nil,
            tokens: TokenBreakdown,
            cost: Double? = nil
        ) {
            self.client = client
            self.modelId = modelId
            self.providerId = providerId
            self.tokens = tokens
            self.cost = cost
        }

        /// Finite, non-negative USD cost (including `$0.00` for free/local models), or `nil` when unpriced.
        public var validCostUSD: Double? {
            guard let cost, cost.isFinite, cost >= 0 else { return nil }
            return cost
        }
    }

    public struct Contribution: Decodable, Equatable {
        public let date: String
        public var totals: Totals
        public var clients: [ClientRow]
    }

    public var summary: Summary
    public var contributions: [Contribution]
}

public protocol InputCacheMetricsProviding {
    var input: Int { get }
    var cacheRead: Int { get }
    var cacheWrite: Int { get }
}

public extension InputCacheMetricsProviding {
    var cacheHitRate: Double? {
        PromptCacheMetrics.hitRate(input: input, cacheRead: cacheRead, cacheWrite: cacheWrite)
    }
}

public protocol UsageCostAndCacheMetricsProviding: InputCacheMetricsProviding {
    var tokens: Int { get }
    var estimatedCostUSD: Double { get }
    var pricedTokens: Int { get }
    var estimatedCacheSavingsUSD: Double { get }
    var pricedCacheTokens: Int { get }
}

public extension UsageCostAndCacheMetricsProviding {
    static var minimumDisplayableUSD: Double { 0.0001 }
    var hasEstimatedCost: Bool { estimatedCostUSD > Self.minimumDisplayableUSD }
    var hasPricedUsage: Bool { pricedTokens > 0 }
    var hasPartialCostCoverage: Bool { hasEstimatedCost && pricedTokens < tokens }

    var hasEstimatedCacheSavings: Bool {
        estimatedCacheSavingsUSD.isFinite && estimatedCacheSavingsUSD > Self.minimumDisplayableUSD
    }

    var hasPartialCacheSavingsCoverage: Bool { cacheRead > 0 && pricedCacheTokens < cacheRead }

    var cacheSavingsPercent: Double? {
        PromptCacheMetrics.savingsPercent(
            estimatedCostUSD: estimatedCostUSD,
            estimatedCacheSavingsUSD: estimatedCacheSavingsUSD
        )
    }
}

public struct Bucket: Codable, Equatable, Sendable, UsageCostAndCacheMetricsProviding {
    public var tokens = 0
    public var messages = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    public var estimatedCostUSD: Double = 0
    public var pricedTokens = 0
    public var estimatedCacheSavingsUSD: Double = 0
    public var pricedCacheTokens = 0

    private enum CodingKeys: String, CodingKey {
        case tokens
        case messages
        case input
        case output
        case cacheRead
        case cacheWrite
        case reasoning
        case estimatedCostUSD
        case pricedTokens
        case estimatedCacheSavingsUSD
        case pricedCacheTokens
        case cacheHitRate
        case hasPartialCacheSavingsCoverage
        case hasPartialCostCoverage
    }

    public init(
        tokens: Int = 0,
        messages: Int = 0,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        estimatedCostUSD: Double = 0,
        pricedTokens: Int = 0,
        estimatedCacheSavingsUSD: Double = 0,
        pricedCacheTokens: Int = 0
    ) {
        self.tokens = tokens
        self.messages = messages
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.estimatedCostUSD = estimatedCostUSD
        self.pricedTokens = pricedTokens
        self.estimatedCacheSavingsUSD = estimatedCacheSavingsUSD
        self.pricedCacheTokens = pricedCacheTokens
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tokens = try container.decodeIfPresent(Int.self, forKey: .tokens) ?? 0
        messages = try container.decodeIfPresent(Int.self, forKey: .messages) ?? 0
        input = try container.decodeIfPresent(Int.self, forKey: .input) ?? 0
        output = try container.decodeIfPresent(Int.self, forKey: .output) ?? 0
        cacheRead = try container.decodeIfPresent(Int.self, forKey: .cacheRead) ?? 0
        cacheWrite = try container.decodeIfPresent(Int.self, forKey: .cacheWrite) ?? 0
        reasoning = try container.decodeIfPresent(Int.self, forKey: .reasoning) ?? 0
        estimatedCostUSD = try container.decodeIfPresent(Double.self, forKey: .estimatedCostUSD) ?? 0
        pricedTokens = try container.decodeIfPresent(Int.self, forKey: .pricedTokens) ?? 0
        estimatedCacheSavingsUSD =
            try container.decodeIfPresent(Double.self, forKey: .estimatedCacheSavingsUSD) ?? 0
        pricedCacheTokens = try container.decodeIfPresent(Int.self, forKey: .pricedCacheTokens) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(tokens, forKey: .tokens)
        try container.encode(messages, forKey: .messages)
        try container.encode(input, forKey: .input)
        try container.encode(output, forKey: .output)
        try container.encode(cacheRead, forKey: .cacheRead)
        try container.encode(cacheWrite, forKey: .cacheWrite)
        try container.encode(reasoning, forKey: .reasoning)
        try container.encode(estimatedCostUSD, forKey: .estimatedCostUSD)
        try container.encode(pricedTokens, forKey: .pricedTokens)
        try container.encode(estimatedCacheSavingsUSD, forKey: .estimatedCacheSavingsUSD)
        try container.encode(pricedCacheTokens, forKey: .pricedCacheTokens)
        try container.encodeIfPresent(cacheHitRate, forKey: .cacheHitRate)
        try container.encode(hasPartialCacheSavingsCoverage, forKey: .hasPartialCacheSavingsCoverage)
        try container.encode(hasPartialCostCoverage, forKey: .hasPartialCostCoverage)
    }

    public var unpricedTokens: Int { tokens.subtractingClampedToZero(pricedTokens) }

    public var totalInputTokens: Int {
        PromptCacheMetrics.totalInputTokens(input: input, cacheRead: cacheRead, cacheWrite: cacheWrite)
    }

    public mutating func add(tokens: Int, input: Int, output: Int,
                             cacheRead: Int, cacheWrite: Int = 0, reasoning: Int = 0,
                             estimatedCostUSD: Double = 0, pricedTokens: Int = 0,
                             estimatedCacheSavingsUSD: Double = 0, pricedCacheTokens: Int = 0)
    {
        self.tokens = self.tokens.addingSaturating(tokens)
        addBreakdown(
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning,
            estimatedCostUSD: estimatedCostUSD,
            pricedTokens: pricedTokens,
            estimatedCacheSavingsUSD: estimatedCacheSavingsUSD,
            pricedCacheTokens: pricedCacheTokens
        )
    }

    /// Kind subtotals without tokens/messages — the day `Totals` add
    /// covers those, so the two together decompose a bucket exactly.
    public mutating func addBreakdown(input: Int, output: Int, cacheRead: Int,
                                      cacheWrite: Int = 0, reasoning: Int,
                                      estimatedCostUSD: Double = 0, pricedTokens: Int = 0,
                                      estimatedCacheSavingsUSD: Double = 0,
                                      pricedCacheTokens: Int = 0)
    {
        self.input = self.input.addingSaturating(input)
        self.output = self.output.addingSaturating(output)
        self.cacheRead = self.cacheRead.addingSaturating(cacheRead)
        self.cacheWrite = self.cacheWrite.addingSaturating(cacheWrite)
        self.reasoning = self.reasoning.addingSaturating(reasoning)
        self.estimatedCostUSD += estimatedCostUSD
        self.pricedTokens = self.pricedTokens.addingSaturating(pricedTokens)
        self.estimatedCacheSavingsUSD += estimatedCacheSavingsUSD
        self.pricedCacheTokens = self.pricedCacheTokens.addingSaturating(pricedCacheTokens)
    }
}

public struct AgentModelRow: Codable, Identifiable, Equatable, Sendable, InputCacheMetricsProviding {
    public var id: String { model }
    public let model: String
    public let tokens: Int
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    public let estimatedCostUSD: Double
    public let pricedTokens: Int

    public init(
        model: String,
        tokens: Int,
        input: Int,
        output: Int,
        cacheRead: Int,
        cacheWrite: Int = 0,
        estimatedCostUSD: Double = 0,
        pricedTokens: Int = 0
    ) {
        self.model = model
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.estimatedCostUSD = estimatedCostUSD
        self.pricedTokens = pricedTokens
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decode(String.self, forKey: .model)
        tokens = try container.decode(Int.self, forKey: .tokens)
        input = try container.decode(Int.self, forKey: .input)
        output = try container.decode(Int.self, forKey: .output)
        cacheRead = try container.decode(Int.self, forKey: .cacheRead)
        cacheWrite = try container.decodeIfPresent(Int.self, forKey: .cacheWrite) ?? 0
        estimatedCostUSD = try container.decodeIfPresent(Double.self, forKey: .estimatedCostUSD) ?? 0
        pricedTokens = try container.decodeIfPresent(Int.self, forKey: .pricedTokens) ?? 0
    }
}

public struct AgentUsage: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let today: Bucket
    public let week: Bucket
    public let month: Bucket
    public let all: Bucket
    public let models: [AgentModelRow]

    public init(
        id: String,
        today: Bucket,
        week: Bucket,
        month: Bucket,
        all: Bucket,
        models: [AgentModelRow]
    ) {
        self.id = id
        self.today = today
        self.week = week
        self.month = month
        self.all = all
        self.models = models
    }

    public var isActiveToday: Bool { today.tokens > 0 }
}

/// One day's usage split by model, stacked in a fixed model order.
public struct ModelSegment: Codable, Identifiable, Equatable, Sendable, UsageCostAndCacheMetricsProviding {
    public var id: String { model }
    public let model: String
    public let tokens: Int
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    public let reasoning: Int
    public let estimatedCostUSD: Double
    public let pricedTokens: Int
    public let estimatedCacheSavingsUSD: Double
    public let pricedCacheTokens: Int

    public init(
        model: String,
        tokens: Int,
        input: Int,
        output: Int,
        cacheRead: Int,
        cacheWrite: Int,
        reasoning: Int,
        estimatedCostUSD: Double = 0,
        pricedTokens: Int = 0,
        estimatedCacheSavingsUSD: Double = 0,
        pricedCacheTokens: Int = 0
    ) {
        self.model = model
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.estimatedCostUSD = estimatedCostUSD
        self.pricedTokens = pricedTokens
        self.estimatedCacheSavingsUSD = estimatedCacheSavingsUSD
        self.pricedCacheTokens = pricedCacheTokens
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decode(String.self, forKey: .model)
        tokens = try container.decode(Int.self, forKey: .tokens)
        input = try container.decode(Int.self, forKey: .input)
        output = try container.decode(Int.self, forKey: .output)
        cacheRead = try container.decode(Int.self, forKey: .cacheRead)
        cacheWrite = try container.decode(Int.self, forKey: .cacheWrite)
        reasoning = try container.decode(Int.self, forKey: .reasoning)
        estimatedCostUSD = try container.decodeIfPresent(Double.self, forKey: .estimatedCostUSD) ?? 0
        pricedTokens = try container.decodeIfPresent(Int.self, forKey: .pricedTokens) ?? 0
        estimatedCacheSavingsUSD =
            try container.decodeIfPresent(Double.self, forKey: .estimatedCacheSavingsUSD) ?? 0
        pricedCacheTokens = try container.decodeIfPresent(Int.self, forKey: .pricedCacheTokens) ?? 0
    }
}

private struct ModelAgg {
    var tokens = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0
    var estimatedCostUSD: Double = 0
    var pricedTokens = 0
    var estimatedCacheSavingsUSD: Double = 0
    var pricedCacheTokens = 0

    mutating func add(_ row: GraphJSON.ClientRow, cacheEstimate: PromptCacheSavingsEstimate?) {
        tokens = tokens.addingSaturating(row.tokens.total)
        input = input.addingSaturating(row.tokens.input)
        output = output.addingSaturating(row.tokens.output)
        cacheRead = cacheRead.addingSaturating(row.tokens.cacheRead)
        cacheWrite = cacheWrite.addingSaturating(row.tokens.cacheWrite)
        reasoning = reasoning.addingSaturating(row.tokens.reasoning)
        if let cost = row.validCostUSD {
            estimatedCostUSD += cost
            pricedTokens = pricedTokens.addingSaturating(row.tokens.total)
            if let estimate = cacheEstimate {
                estimatedCacheSavingsUSD += estimate.savingsUSD
                pricedCacheTokens = pricedCacheTokens.addingSaturating(estimate.pricedCacheTokens)
            }
        }
    }

    mutating func add(_ other: ModelAgg) {
        tokens = tokens.addingSaturating(other.tokens)
        input = input.addingSaturating(other.input)
        output = output.addingSaturating(other.output)
        cacheRead = cacheRead.addingSaturating(other.cacheRead)
        cacheWrite = cacheWrite.addingSaturating(other.cacheWrite)
        reasoning = reasoning.addingSaturating(other.reasoning)
        estimatedCostUSD += other.estimatedCostUSD
        pricedTokens = pricedTokens.addingSaturating(other.pricedTokens)
        estimatedCacheSavingsUSD += other.estimatedCacheSavingsUSD
        pricedCacheTokens = pricedCacheTokens.addingSaturating(other.pricedCacheTokens)
    }

    func segment(name: String) -> ModelSegment {
        ModelSegment(
            model: name,
            tokens: tokens,
            input: input,
            output: output,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite,
            reasoning: reasoning,
            estimatedCostUSD: estimatedCostUSD,
            pricedTokens: pricedTokens,
            estimatedCacheSavingsUSD: estimatedCacheSavingsUSD,
            pricedCacheTokens: pricedCacheTokens
        )
    }
}

/// Time windows supported by the main dashboard cards.
public enum TimePeriod: String, CaseIterable, Identifiable, Equatable {
    case day
    case week
    case month
    case year

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .day: L("Day")
        case .week: L("Week (tab)")
        case .month: L("Month (tab)")
        case .year: L("Year")
        }
    }

    public var next: TimePeriod {
        switch self {
        case .day: .week
        case .week: .month
        case .month: .year
        case .year: .day
        }
    }

    public static func fromEnv(_ raw: String?) -> TimePeriod {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "day", "today": .day
        case "week": .week
        case "month", "30d", "last30days", "recent": .month
        case "year": .year
        default: .month
        }
    }
}

public enum PeriodChartGranularity: Equatable {
    case singleDay
    case daily
}

/// Precomputed usage snapshot for a single `TimePeriod`.
public struct PeriodSnapshot {
    public let period: TimePeriod
    public let offset: Int
    public let granularity: PeriodChartGranularity
    public let startKey: String
    public let endKey: String
    public let calendarStartDate: Date
    public let calendarEndDate: Date
    public let spanDays: Int
    public let activeDays: Int
    public let bucket: Bucket
    public let previousTokens: Int
    public let previousStartKey: String
    public let previousEndKey: String
    public let modelBars: [DayContribution]
    public let agentBars: [DayContribution]
    public let agentModelBars: [String: [DayContribution]]
    public let modelTotals: [ModelSegment]
    public let modelClients: [String: [String]]
    public let agentTotals: [ModelSegment]
    public let modelsByAgent: [String: [ModelSegment]]
    public let subscriptionUsage: [String: SubscriptionSourceUsage]
    public let projectTotals: [ProjectPeriodUsage]

    public init(
        period: TimePeriod,
        offset: Int = 0,
        granularity: PeriodChartGranularity,
        startKey: String,
        endKey: String,
        calendarStartDate: Date = Date(),
        calendarEndDate: Date = Date(),
        spanDays: Int,
        activeDays: Int,
        bucket: Bucket,
        previousTokens: Int,
        previousStartKey: String,
        previousEndKey: String,
        modelBars: [DayContribution],
        agentBars: [DayContribution],
        agentModelBars: [String: [DayContribution]],
        modelTotals: [ModelSegment],
        modelClients: [String: [String]],
        agentTotals: [ModelSegment],
        modelsByAgent: [String: [ModelSegment]],
        subscriptionUsage: [String: SubscriptionSourceUsage],
        projectTotals: [ProjectPeriodUsage] = []
    ) {
        self.period = period
        self.offset = offset
        self.granularity = granularity
        self.startKey = startKey
        self.endKey = endKey
        self.calendarStartDate = calendarStartDate
        self.calendarEndDate = calendarEndDate
        self.spanDays = spanDays
        self.activeDays = activeDays
        self.bucket = bucket
        self.previousTokens = previousTokens
        self.previousStartKey = previousStartKey
        self.previousEndKey = previousEndKey
        self.modelBars = modelBars
        self.agentBars = agentBars
        self.agentModelBars = agentModelBars
        self.modelTotals = modelTotals
        self.modelClients = modelClients
        self.agentTotals = agentTotals
        self.modelsByAgent = modelsByAgent
        self.subscriptionUsage = subscriptionUsage
        self.projectTotals = projectTotals
    }

    public func withProjectTotals(_ projectTotals: [ProjectPeriodUsage]) -> PeriodSnapshot {
        PeriodSnapshot(
            period: period,
            offset: offset,
            granularity: granularity,
            startKey: startKey,
            endKey: endKey,
            calendarStartDate: calendarStartDate,
            calendarEndDate: calendarEndDate,
            spanDays: spanDays,
            activeDays: activeDays,
            bucket: bucket,
            previousTokens: previousTokens,
            previousStartKey: previousStartKey,
            previousEndKey: previousEndKey,
            modelBars: modelBars,
            agentBars: agentBars,
            agentModelBars: agentModelBars,
            modelTotals: modelTotals,
            modelClients: modelClients,
            agentTotals: agentTotals,
            modelsByAgent: modelsByAgent,
            subscriptionUsage: subscriptionUsage,
            projectTotals: projectTotals
        )
    }

    public func subscription(for key: String) -> SubscriptionSourceUsage {
        let canonical = SubscriptionAttribution.canonicalKey(for: key)
        return subscriptionUsage[canonical] ?? SubscriptionSourceUsage.empty(canonical)
    }

    public func modelBars(forAgent agentID: String) -> [DayContribution] {
        agentModelBars[agentID] ?? []
    }

    public var deltaPercent: Double? {
        guard previousTokens > 0 else { return nil }
        return (Double(bucket.tokens) - Double(previousTokens)) / Double(previousTokens) * 100.0
    }

    public var formattedDeltaPercent: String? {
        guard let pct = deltaPercent, pct.isFinite else { return nil }
        if bucket.tokens == previousTokens { return "0%" }
        let mag: String
        if abs(pct) < 1 {
            mag = "<1"
        } else if let rounded = SafeNumerics.safeSaturatingRoundedInt(abs(pct)) {
            mag = "\(rounded)"
        } else {
            return nil
        }
        return "\(pct >= 0 ? "+" : "−")\(mag)%"
    }
}

/// Highest positive-token day in chronological contributions; ties favor the latest date.
private func findPeakDay(in days: [DayContribution]) -> MaxDayInfo? {
    var best: MaxDayInfo?
    for day in days where day.totalTokens > 0 {
        if let current = best {
            if day.totalTokens >= current.tokens {
                best = MaxDayInfo(date: day.date, tokens: day.totalTokens)
            }
        } else {
            best = MaxDayInfo(date: day.date, tokens: day.totalTokens)
        }
    }
    return best
}

public extension PeriodSnapshot {
    private var effectiveCacheWrite: Int {
        bucket.cacheWrite > 0
            ? bucket.cacheWrite
            : SafeNumerics.sumSaturating(modelTotals.map(\.cacheWrite))
    }

    var cacheHitRate: Double? {
        PromptCacheMetrics.hitRate(
            input: bucket.input,
            cacheRead: bucket.cacheRead,
            cacheWrite: effectiveCacheWrite
        )
    }

    var estimatedCacheSavingsUSD: Double { bucket.estimatedCacheSavingsUSD }
    var pricedCacheTokens: Int { bucket.pricedCacheTokens }
    var hasEstimatedCacheSavings: Bool { bucket.hasEstimatedCacheSavings }
    var hasPartialCacheSavingsCoverage: Bool { bucket.hasPartialCacheSavingsCoverage }
    var cacheSavingsPercent: Double? { bucket.cacheSavingsPercent }

    var cacheSummary: PromptCacheSummary {
        PromptCacheSummary(
            cacheRead: bucket.cacheRead,
            cacheWrite: effectiveCacheWrite,
            freshInput: bucket.input,
            hitRate: cacheHitRate,
            estimatedSavingsUSD: estimatedCacheSavingsUSD,
            savingsPercent: cacheSavingsPercent,
            pricedCacheTokens: pricedCacheTokens,
            hasPartialCoverage: hasPartialCacheSavingsCoverage || hasPartialCostCoverage,
            unpricedAgentCount: unpricedAgentCount
        )
    }

    func cacheSummary(forAgent agentID: String) -> PromptCacheSummary {
        guard let segment = agentSegment(for: agentID) else {
            return PromptCacheSummary(
                cacheRead: 0,
                cacheWrite: 0,
                freshInput: 0,
                hitRate: nil,
                estimatedSavingsUSD: 0,
                savingsPercent: nil,
                pricedCacheTokens: 0,
                hasPartialCoverage: false,
                unpricedAgentCount: 0
            )
        }
        let unpricedCount = (segment.tokens > 0 && segment.pricedTokens == 0) ? 1 : 0
        return PromptCacheSummary(
            cacheRead: segment.cacheRead,
            cacheWrite: segment.cacheWrite,
            freshInput: segment.input,
            hitRate: segment.cacheHitRate,
            estimatedSavingsUSD: segment.estimatedCacheSavingsUSD,
            savingsPercent: segment.cacheSavingsPercent,
            pricedCacheTokens: segment.pricedCacheTokens,
            hasPartialCoverage: segment.hasPartialCacheSavingsCoverage || segment.hasPartialCostCoverage,
            unpricedAgentCount: unpricedCount
        )
    }

    var dailyAverageTokens: Int {
        guard activeDays > 0 else { return 0 }
        return bucket.tokens / activeDays
    }

    /// Highest positive-token day inside this period; ties favor the latest date.
    var peakDay: MaxDayInfo? {
        findPeakDay(in: modelBars)
    }

    func agentSegment(for agentID: String) -> ModelSegment? {
        agentTotals.first { $0.model == agentID }
    }

    func activeDays(forAgent agentID: String) -> Int {
        modelBars(forAgent: agentID).filter { $0.totalTokens > 0 }.count
    }

    func dailyAverageTokens(forAgent agentID: String) -> Int {
        let days = activeDays(forAgent: agentID)
        guard days > 0, let seg = agentSegment(for: agentID) else { return 0 }
        return seg.tokens / days
    }

    func peakDay(forAgent agentID: String) -> MaxDayInfo? {
        findPeakDay(in: modelBars(forAgent: agentID))
    }

    var estimatedCostUSD: Double { bucket.estimatedCostUSD }
    var pricedTokens: Int { bucket.pricedTokens }
    var unpricedTokens: Int { bucket.unpricedTokens }
    var hasEstimatedCost: Bool { bucket.hasEstimatedCost }
    var hasPricedUsage: Bool { bucket.hasPricedUsage }
    var hasPartialCostCoverage: Bool { bucket.hasPartialCostCoverage }

    /// Count of active agents in this period whose tokens lack tokscale API pricing.
    var unpricedAgentCount: Int {
        agentTotals.filter { $0.tokens > 0 && $0.pricedTokens == 0 }.count
    }

    func estimatedCostUSD(forAgent agentID: String) -> Double {
        agentSegment(for: agentID)?.estimatedCostUSD ?? 0
    }
}

public struct DayContribution: Codable, Identifiable, Equatable, Sendable {
    public var id: String { date }
    public let date: String
    public let segments: [ModelSegment]
    public let totalTokens: Int

    public init(date: String, segments: [ModelSegment], totalTokens: Int) {
        self.date = date
        self.segments = segments
        self.totalTokens = totalTokens
    }
}

public struct MaxDayInfo: Codable, Equatable, Sendable {
    public let date: String
    public let tokens: Int

    public init(date: String, tokens: Int) {
        self.date = date
        self.tokens = tokens
    }
}

public struct NormalizedClientRow: Sendable {
    public let client: String
    public let canonicalModel: String
    public let rawModelId: String
    public let providerId: String?
    public let tokens: GraphJSON.TokenBreakdown
    public let subscriptionSource: String?
    public let cost: Double?

    public init(
        client: String,
        canonicalModel: String,
        rawModelId: String,
        providerId: String?,
        tokens: GraphJSON.TokenBreakdown,
        subscriptionSource: String? = nil,
        cost: Double? = nil
    ) {
        self.client = client
        self.canonicalModel = canonicalModel
        self.rawModelId = rawModelId
        self.providerId = providerId
        self.tokens = tokens
        self.subscriptionSource = subscriptionSource
        self.cost = cost
    }

    public var asClientRow: GraphJSON.ClientRow {
        GraphJSON.ClientRow(
            client: client,
            modelId: rawModelId,
            providerId: providerId,
            tokens: tokens,
            cost: cost
        )
    }
}

public struct NormalizedDay: Sendable {
    public let date: String
    public let totals: GraphJSON.Totals
    public let rows: [NormalizedClientRow]
}

private final class HistoricalPeriodCache: @unchecked Sendable {
    private struct CacheKey: Hashable {
        let period: TimePeriod
        let offset: Int
    }

    private let lock = NSLock()
    private var entries: [CacheKey: PeriodSnapshot] = [:]

    func get(period: TimePeriod, offset: Int) -> PeriodSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return entries[CacheKey(period: period, offset: offset)]
    }

    func set(_ snapshot: PeriodSnapshot, period: TimePeriod, offset: Int) {
        lock.lock()
        defer { lock.unlock() }
        entries[CacheKey(period: period, offset: offset)] = snapshot
    }
}

public struct UsageSnapshot {
    public let generatedAt: Date
    public let calendar: Calendar
    public let agents: [AgentUsage]
    public let agentByID: [String: AgentUsage]
    public let recentDays: [DayContribution]
    public let modelTotals: [ModelSegment]
    public let modelClients: [String: [String]]
    public let agentRecentDays: [DayContribution]
    public let agentTotals: [ModelSegment]
    public let activeDays: Int
    public let maxDay: MaxDayInfo?
    public let today: Bucket
    public let week: Bucket
    public let month: Bucket
    public let all: Bucket
    /// Precomputed multi-period breakdowns (day, natural week/month/year at offset 0).
    public let periods: [TimePeriod: PeriodSnapshot]
    /// Normalized daily contributions powering arbitrary historical period queries.
    public let dailyContributions: [NormalizedDay]
    /// ISO calendar-week rollups over the full history, newest first
    public let weeks: [WeekReport]
    /// calendar-month rollups over the full history, newest first
    /// (monthly export)
    public let months: [MonthReport]
    /// same months rolled up per calendar year, newest first (yearly export)
    public let years: [YearReport]
    /// Sanitized local project usage powering per-project breakdowns across periods.
    public let projectUsage: ProjectUsageSummary?
    private let historicalPeriodCache = HistoricalPeriodCache()

    public var recent30DailyAverageTokens: Int {
        let active = recentDays.filter { $0.totalTokens > 0 }
        guard !active.isEmpty else { return 0 }
        return SafeNumerics.sumSaturating(active.map(\.totalTokens)) / active.count
    }

    public var recent30PeakDay: MaxDayInfo? {
        findPeakDay(in: recentDays)
    }

    public func period(_ target: TimePeriod, offset: Int = 0) -> PeriodSnapshot {
        let clamped = min(0, offset)
        if clamped == 0, let found = periods[target] {
            return found
        }
        if let cached = historicalPeriodCache.get(period: target, offset: clamped) {
            return cached
        }
        let built = SnapshotBuilder.buildPeriodSnapshot(
            period: target,
            offset: clamped,
            days: dailyContributions,
            projectUsage: projectUsage,
            now: generatedAt,
            calendar: calendar
        )
        historicalPeriodCache.set(built, period: target, offset: clamped)
        return built
    }

    public func withProjectUsage(_ projectUsage: ProjectUsageSummary?) -> UsageSnapshot {
        let orderedPeriods = TimePeriod.allCases.compactMap { period -> (TimePeriod, PeriodSnapshot)? in
            guard let periodSnapshot = periods[period] else { return nil }
            return (period, periodSnapshot)
        }
        let windows = orderedPeriods.map { period, periodSnapshot in
            ProjectPeriodAggregator.PeriodWindow(
                period: period,
                bucket: periodSnapshot.bucket,
                includesDate: { date in
                    date >= periodSnapshot.startKey && date <= periodSnapshot.endKey
                }
            )
        }
        let projectsByPeriod = ProjectPeriodAggregator.aggregate(
            projectUsage: projectUsage,
            days: dailyContributions,
            windows: windows
        )
        let updatedPeriods = Dictionary(uniqueKeysWithValues: orderedPeriods.map { period, periodSnapshot in
            (period, periodSnapshot.withProjectTotals(projectsByPeriod[period] ?? []))
        })
        return UsageSnapshot(
            generatedAt: generatedAt,
            calendar: calendar,
            agents: agents,
            agentByID: agentByID,
            recentDays: recentDays,
            modelTotals: modelTotals,
            modelClients: modelClients,
            agentRecentDays: agentRecentDays,
            agentTotals: agentTotals,
            activeDays: activeDays,
            maxDay: maxDay,
            today: today,
            week: week,
            month: month,
            all: all,
            periods: updatedPeriods,
            dailyContributions: dailyContributions,
            weeks: weeks,
            months: months,
            years: years,
            projectUsage: projectUsage
        )
    }
}

public enum SnapshotBuilder {
    public static let recentDaysCount = 30
    public static let autoclawID = "autoclaw"
    public static let devecoID = "deveco"
    public static let t3ID = "t3"
    public static let antigravityID = AntigravityReader.clientID

    private final class SubscriptionAccumulator {
        var bucket = Bucket()
        var agents: [String: ModelAgg] = [:]

        func add(client: String, row: GraphJSON.ClientRow, cacheEstimate: PromptCacheSavingsEstimate?) {
            let validCost = row.validCostUSD
            let rowCost = validCost ?? 0
            let rowPriced = validCost != nil ? row.tokens.total : 0
            bucket.add(
                tokens: row.tokens.total,
                input: row.tokens.input,
                output: row.tokens.output,
                cacheRead: row.tokens.cacheRead,
                cacheWrite: row.tokens.cacheWrite,
                reasoning: row.tokens.reasoning,
                estimatedCostUSD: rowCost,
                pricedTokens: rowPriced,
                estimatedCacheSavingsUSD: cacheEstimate?.savingsUSD ?? 0,
                pricedCacheTokens: cacheEstimate?.pricedCacheTokens ?? 0
            )
            agents[client, default: ModelAgg()].add(row, cacheEstimate: cacheEstimate)
        }

        func finalize(_ providerKey: String) -> SubscriptionSourceUsage {
            let agentList = agents
                .sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { $0.value.segment(name: $0.key) }
            return SubscriptionSourceUsage(
                providerKey: providerKey,
                bucket: bucket,
                agents: agentList
            )
        }
    }

    private final class PeriodAccumulator {
        let period: TimePeriod
        let offset: Int
        let granularity: PeriodChartGranularity
        let startKey: String
        let endKey: String
        let calendarStartDate: Date
        let calendarEndDate: Date
        let spanDays: Int
        let slotKeys: [String]
        let prevStartKey: String
        let prevEndKey: String
        private let matcher: (String) -> Bool

        var bucket = Bucket()
        var previousTokens = 0
        var activeDaySet: Set<String> = []
        var slotModels: [String: [String: ModelAgg]] = [:]
        var slotAgents: [String: [String: ModelAgg]] = [:]
        var slotAgentModels: [String: [String: [String: ModelAgg]]] = [:]
        var modelTotals: [String: ModelAgg] = [:]
        var modelClients: [String: Set<String>] = [:]
        var agentTotals: [String: ModelAgg] = [:]
        var agentModels: [String: [String: ModelAgg]] = [:]
        var subscriptions: [String: SubscriptionAccumulator] = [:]

        init(period: TimePeriod, offset: Int, granularity: PeriodChartGranularity,
             startKey: String, endKey: String,
             calendarStartDate: Date, calendarEndDate: Date,
             spanDays: Int, slotKeys: [String], prevStartKey: String, prevEndKey: String,
             matcher: @escaping (String) -> Bool)
        {
            self.period = period
            self.offset = offset
            self.granularity = granularity
            self.startKey = startKey
            self.endKey = endKey
            self.calendarStartDate = calendarStartDate
            self.calendarEndDate = calendarEndDate
            self.spanDays = spanDays
            self.slotKeys = slotKeys
            self.prevStartKey = prevStartKey
            self.prevEndKey = prevEndKey
            self.matcher = matcher
        }

        func includes(_ date: String) -> Bool {
            matcher(date)
        }

        func includesPrevious(_ date: String) -> Bool {
            date >= prevStartKey && date <= prevEndKey
        }

        func addPreviousDayTotals(_ totals: GraphJSON.Totals) {
            previousTokens = previousTokens.addingSaturating(totals.tokens)
        }

        func addDayTotals(_ totals: GraphJSON.Totals, on date: String, hadRowCost: Bool) {
            bucket.tokens = bucket.tokens.addingSaturating(totals.tokens)
            bucket.messages = bucket.messages.addingSaturating(totals.messages)
            if !hadRowCost, let dayCost = totals.cost, dayCost.isFinite, dayCost > 0 {
                bucket.estimatedCostUSD += dayCost
                bucket.pricedTokens = bucket.pricedTokens.addingSaturating(totals.tokens)
            }
            if totals.tokens > 0 {
                activeDaySet.insert(date)
            }
        }

        func addRow(
            _ rawRow: GraphJSON.ClientRow,
            canonicalModel: String,
            subscriptionSource: String?,
            cacheEstimate: PromptCacheSavingsEstimate?,
            on date: String
        ) {
            let validCost = rawRow.validCostUSD
            let rowCost = validCost ?? 0
            let rowPriced = validCost != nil ? rawRow.tokens.total : 0
            bucket.addBreakdown(
                input: rawRow.tokens.input,
                output: rawRow.tokens.output,
                cacheRead: rawRow.tokens.cacheRead,
                cacheWrite: rawRow.tokens.cacheWrite,
                reasoning: rawRow.tokens.reasoning,
                estimatedCostUSD: rowCost,
                pricedTokens: rowPriced,
                estimatedCacheSavingsUSD: cacheEstimate?.savingsUSD ?? 0,
                pricedCacheTokens: cacheEstimate?.pricedCacheTokens ?? 0
            )
            guard rawRow.tokens.total > 0 else { return }

            let slot = date
            let client = rawRow.client

            slotModels[slot, default: [:]][canonicalModel, default: ModelAgg()]
                .add(rawRow, cacheEstimate: cacheEstimate)
            slotAgents[slot, default: [:]][client, default: ModelAgg()]
                .add(rawRow, cacheEstimate: cacheEstimate)
            slotAgentModels[client, default: [:]][slot, default: [:]][canonicalModel, default: ModelAgg()]
                .add(rawRow, cacheEstimate: cacheEstimate)

            modelTotals[canonicalModel, default: ModelAgg()].add(rawRow, cacheEstimate: cacheEstimate)
            modelClients[canonicalModel, default: []].insert(client)

            agentTotals[client, default: ModelAgg()].add(rawRow, cacheEstimate: cacheEstimate)
            agentModels[client, default: [:]][canonicalModel, default: ModelAgg()]
                .add(rawRow, cacheEstimate: cacheEstimate)

            if let source = subscriptionSource {
                let subAcc = subscriptions[source] ?? SubscriptionAccumulator()
                subAcc.add(client: client, row: rawRow, cacheEstimate: cacheEstimate)
                subscriptions[source] = subAcc
            }
        }

        func finalize() -> PeriodSnapshot {
            let modelList = modelTotals
                .sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { $0.value.segment(name: $0.key) }
            let modelOrder = modelList.map(\.model)

            let agentList = agentTotals
                .sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { $0.value.segment(name: $0.key) }
            let agentOrder = agentList.map(\.model)

            let modelBars = slotKeys.map { slot -> DayContribution in
                let byModel = slotModels[slot] ?? [:]
                let segments = modelOrder.compactMap { model -> ModelSegment? in
                    byModel[model]?.segment(name: model)
                }
                return DayContribution(
                    date: slot,
                    segments: segments,
                    totalTokens: SafeNumerics.sumSaturating(segments.map(\.tokens))
                )
            }

            let agentBars = slotKeys.map { slot -> DayContribution in
                let byAgent = slotAgents[slot] ?? [:]
                let segments = agentOrder.compactMap { agent -> ModelSegment? in
                    byAgent[agent]?.segment(name: agent)
                }
                return DayContribution(
                    date: slot,
                    segments: segments,
                    totalTokens: SafeNumerics.sumSaturating(segments.map(\.tokens))
                )
            }

            let modelsByAgent = agentModels.mapValues { dict in
                dict.sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }
                .map { $0.value.segment(name: $0.key) }
            }

            var agentModelBars: [String: [DayContribution]] = [:]
            for (client, rankedModels) in modelsByAgent {
                let order = rankedModels.map(\.model)
                let bySlot = slotAgentModels[client] ?? [:]
                agentModelBars[client] = slotKeys.map { slot -> DayContribution in
                    let byModel = bySlot[slot] ?? [:]
                    let segments = order.compactMap { model -> ModelSegment? in
                        byModel[model]?.segment(name: model)
                    }
                    return DayContribution(
                        date: slot,
                        segments: segments,
                        totalTokens: SafeNumerics.sumSaturating(segments.map(\.tokens))
                    )
                }
            }

            var finalSubs: [String: SubscriptionSourceUsage] = [:]
            for (providerKey, acc) in subscriptions {
                finalSubs[providerKey] = acc.finalize(providerKey)
            }

            return PeriodSnapshot(
                period: period,
                offset: offset,
                granularity: granularity,
                startKey: startKey,
                endKey: endKey,
                calendarStartDate: calendarStartDate,
                calendarEndDate: calendarEndDate,
                spanDays: spanDays,
                activeDays: activeDaySet.count,
                bucket: bucket,
                previousTokens: previousTokens,
                previousStartKey: prevStartKey,
                previousEndKey: prevEndKey,
                modelBars: modelBars,
                agentBars: agentBars,
                agentModelBars: agentModelBars,
                modelTotals: modelList,
                modelClients: modelClients.mapValues { $0.sorted() },
                agentTotals: agentList,
                modelsByAgent: modelsByAgent,
                subscriptionUsage: finalSubs
            )
        }
    }

    private static func makePeriodAccumulator(
        _ target: TimePeriod,
        offset: Int,
        now: Date,
        calendar: Calendar,
        formatter: DateFormatter,
        startOfToday: Date,
        weekCalendar: Calendar,
        weekStartDate: Date
    ) -> PeriodAccumulator {
        let clampedOffset = min(0, offset)
        switch target {
        case .day:
            let targetDate = calendar.date(byAdding: .day, value: clampedOffset, to: startOfToday)!
            let targetKey = formatter.string(from: targetDate)
            let prevKey = formatter.string(from: calendar.date(byAdding: .day, value: -1, to: targetDate)!)
            return PeriodAccumulator(
                period: .day, offset: clampedOffset, granularity: .singleDay,
                startKey: targetKey, endKey: targetKey,
                calendarStartDate: targetDate, calendarEndDate: targetDate,
                spanDays: 1, slotKeys: [targetKey],
                prevStartKey: prevKey, prevEndKey: prevKey,
                matcher: { $0 == targetKey }
            )
        case .week:
            let pWeekStart = weekCalendar.date(byAdding: .day, value: clampedOffset * 7, to: weekStartDate)!
            let pWeekEnd = weekCalendar.date(byAdding: .day, value: 6, to: pWeekStart)!
            let pStartKey = formatter.string(from: pWeekStart)
            let pEndKey = formatter.string(from: pWeekEnd)
            let pSlotKeys = (0 ..< 7).map {
                formatter.string(from: weekCalendar.date(byAdding: .day, value: $0, to: pWeekStart)!)
            }
            let effectiveEndDate = (clampedOffset == 0) ? startOfToday : pWeekEnd
            let effectiveEndKey = formatter.string(from: effectiveEndDate)
            let spanDays = (clampedOffset == 0)
                ? max(1, (weekCalendar.dateComponents([.day], from: pWeekStart, to: startOfToday).day ?? 0) + 1)
                : 7
            let prevStart = weekCalendar.date(byAdding: .day, value: -7, to: pWeekStart)!
            let prevEnd = (clampedOffset == 0)
                ? weekCalendar.date(byAdding: .day, value: -7, to: startOfToday)!
                : weekCalendar.date(byAdding: .day, value: -1, to: pWeekStart)!
            return PeriodAccumulator(
                period: .week, offset: clampedOffset, granularity: .daily,
                startKey: pStartKey, endKey: pEndKey,
                calendarStartDate: pWeekStart, calendarEndDate: pWeekEnd,
                spanDays: spanDays, slotKeys: pSlotKeys,
                prevStartKey: formatter.string(from: prevStart),
                prevEndKey: formatter.string(from: prevEnd),
                matcher: { $0 >= pStartKey && $0 <= effectiveEndKey }
            )
        case .month:
            let currentMonthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: startOfToday))!
            let pMonthStart = calendar.date(byAdding: .month, value: clampedOffset, to: currentMonthStart)!
            let pMonthDays = calendar.range(of: .day, in: .month, for: pMonthStart)?.count ?? 30
            let pMonthEnd = calendar.date(byAdding: .day, value: pMonthDays - 1, to: pMonthStart)!
            let pStartKey = formatter.string(from: pMonthStart)
            let pMonthKey = String(pStartKey.prefix(7))
            let dayOfMonth = max(1, calendar.component(.day, from: now))
            let effectiveSpan = (clampedOffset == 0) ? min(dayOfMonth, pMonthDays) : pMonthDays
            let pSlotKeys = (1 ... effectiveSpan).map { String(format: "%@-%02d", pMonthKey, $0) }
            let effectiveEndDate = (clampedOffset == 0) ? startOfToday : pMonthEnd
            let effectiveEndKey = formatter.string(from: effectiveEndDate)
            let prevMonthStart = calendar.date(byAdding: .month, value: -1, to: pMonthStart)!
            let prevMonthDays = calendar.range(of: .day, in: .month, for: prevMonthStart)?.count ?? 30
            let prevEndDays = (clampedOffset == 0) ? min(dayOfMonth, prevMonthDays) : prevMonthDays
            let prevMonthEnd = calendar.date(byAdding: .day, value: prevEndDays - 1, to: prevMonthStart)!
            return PeriodAccumulator(
                period: .month, offset: clampedOffset, granularity: .daily,
                startKey: pStartKey, endKey: effectiveEndKey,
                calendarStartDate: pMonthStart, calendarEndDate: pMonthEnd,
                spanDays: effectiveSpan, slotKeys: pSlotKeys,
                prevStartKey: formatter.string(from: prevMonthStart),
                prevEndKey: formatter.string(from: prevMonthEnd),
                matcher: { $0 >= pStartKey && $0 <= effectiveEndKey }
            )
        case .year:
            let currentYear = calendar.component(.year, from: startOfToday)
            let targetYear = currentYear + clampedOffset
            let pYearStart = calendar.date(from: DateComponents(year: targetYear, month: 1, day: 1))!
            let pYearDays = calendar.range(of: .day, in: .year, for: pYearStart)?.count ?? 365
            let pYearEnd = calendar.date(byAdding: .day, value: pYearDays - 1, to: pYearStart)!
            let pStartKey = formatter.string(from: pYearStart)
            let dayOfYear = max(1, calendar.ordinality(of: .day, in: .year, for: startOfToday) ?? 1)
            let effectiveSpan = (clampedOffset == 0) ? min(dayOfYear, pYearDays) : pYearDays
            let pSlotKeys = (0 ..< effectiveSpan).map {
                formatter.string(from: calendar.date(byAdding: .day, value: $0, to: pYearStart)!)
            }
            let effectiveEndDate = (clampedOffset == 0) ? startOfToday : pYearEnd
            let effectiveEndKey = formatter.string(from: effectiveEndDate)
            let prevYearStart = calendar.date(from: DateComponents(year: targetYear - 1, month: 1, day: 1))!
            let prevYearDays = calendar.range(of: .day, in: .year, for: prevYearStart)?.count ?? 365
            let prevEndDays = (clampedOffset == 0) ? min(dayOfYear, prevYearDays) : prevYearDays
            let prevYearEnd = calendar.date(byAdding: .day, value: prevEndDays - 1, to: prevYearStart)!
            return PeriodAccumulator(
                period: .year, offset: clampedOffset, granularity: .daily,
                startKey: pStartKey, endKey: effectiveEndKey,
                calendarStartDate: pYearStart, calendarEndDate: pYearEnd,
                spanDays: effectiveSpan, slotKeys: pSlotKeys,
                prevStartKey: formatter.string(from: prevYearStart),
                prevEndKey: formatter.string(from: prevYearEnd),
                matcher: { $0 >= pStartKey && $0 <= effectiveEndKey }
            )
        }
    }

    private struct CalendarContext {
        let formatter: DateFormatter
        let startOfToday: Date
        let weekCalendar: Calendar
        let weekStartDate: Date
    }

    private static func makeCalendarContext(now: Date, calendar: Calendar) -> CalendarContext {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone

        let startOfToday = calendar.startOfDay(for: now)
        var weekCalendar = calendar
        weekCalendar.firstWeekday = 2 // Monday
        let weekInterval = weekCalendar.dateInterval(of: .weekOfYear, for: startOfToday)
        let weekStartDate = weekInterval?.start
            ?? weekCalendar.date(byAdding: .day, value: -6, to: startOfToday)
            ?? startOfToday

        return CalendarContext(
            formatter: formatter,
            startOfToday: startOfToday,
            weekCalendar: weekCalendar,
            weekStartDate: weekStartDate
        )
    }

    public static func build(from json: GraphJSON, autoclaw: AutoClawSummary? = nil,
                             deveco: DevecoSummary? = nil, t3: T3Summary? = nil,
                             antigravity: AntigravitySummary? = nil,
                             projectUsage: ProjectUsageSummary? = nil,
                             now: Date = Date(),
                             calendar: Calendar = .current,
                             pricingResolver: LocalPricingResolver? = nil) -> UsageSnapshot
    {
        var json = json
        var indexByDate: [String: Int] = [:]
        indexByDate.reserveCapacity(json.contributions.count)
        for (index, contribution) in json.contributions.enumerated() {
            indexByDate[contribution.date] = index
        }
        if let autoclaw { mergeDayTable(autoclaw.daily, client: autoclawID, indexByDate: &indexByDate, into: &json) }
        if let deveco { mergeDayTable(deveco.daily, client: devecoID, indexByDate: &indexByDate, into: &json) }
        if let t3 { mergeDayTable(t3.daily, client: t3ID, indexByDate: &indexByDate, into: &json) }
        if let antigravity {
            mergeDayTable(antigravity.daily, client: antigravityID,
                          providerId: "google-antigravity",
                          indexByDate: &indexByDate, into: &json)
        }
        let calendarContext = makeCalendarContext(now: now, calendar: calendar)
        let formatter = calendarContext.formatter
        let startOfToday = calendarContext.startOfToday
        let weekCalendar = calendarContext.weekCalendar
        let weekStartDate = calendarContext.weekStartDate
        let todayKey = formatter.string(from: startOfToday)
        let weekStartKey = formatter.string(from: weekStartDate)

        let recentStartDate = calendar.date(byAdding: .day, value: -(recentDaysCount - 1), to: startOfToday)!
        let recentStartKey = formatter.string(from: recentStartDate)
        let monthKey = String(todayKey.prefix(7))

        final class AgentAccumulator {
            let todayKey: String
            let weekStartKey: String
            let monthKey: String
            var today = Bucket()
            var week = Bucket()
            var month = Bucket()
            var all = Bucket()
            var models: [String: AgentModelRow] = [:]

            init(todayKey: String, weekStartKey: String, monthKey: String) {
                self.todayKey = todayKey
                self.weekStartKey = weekStartKey
                self.monthKey = monthKey
            }

            private func recordTodayModel(
                _ row: GraphJSON.ClientRow,
                tokens: Int,
                rowCost: Double,
                rowPriced: Int
            ) {
                let existing = models[row.modelId]
                models[row.modelId] = AgentModelRow(
                    model: row.modelId,
                    tokens: (existing?.tokens ?? 0).addingSaturating(tokens),
                    input: (existing?.input ?? 0).addingSaturating(row.tokens.input),
                    output: (existing?.output ?? 0).addingSaturating(row.tokens.output),
                    cacheRead: (existing?.cacheRead ?? 0).addingSaturating(row.tokens.cacheRead),
                    cacheWrite: (existing?.cacheWrite ?? 0).addingSaturating(row.tokens.cacheWrite),
                    estimatedCostUSD: (existing?.estimatedCostUSD ?? 0) + rowCost,
                    pricedTokens: (existing?.pricedTokens ?? 0).addingSaturating(rowPriced)
                )
            }

            func add(_ row: GraphJSON.ClientRow, cacheEstimate: PromptCacheSavingsEstimate?, on date: String) {
                let tokens = row.tokens.total
                let validCost = row.validCostUSD
                let rowCost = validCost ?? 0
                let rowPriced = validCost != nil ? tokens : 0
                let rowSavings = cacheEstimate?.savingsUSD ?? 0
                let rowPricedCache = cacheEstimate?.pricedCacheTokens ?? 0
                if date == todayKey {
                    today.add(tokens: tokens, input: row.tokens.input,
                              output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                              cacheWrite: row.tokens.cacheWrite, reasoning: row.tokens.reasoning,
                              estimatedCostUSD: rowCost, pricedTokens: rowPriced,
                              estimatedCacheSavingsUSD: rowSavings, pricedCacheTokens: rowPricedCache)
                    recordTodayModel(row, tokens: tokens, rowCost: rowCost, rowPriced: rowPriced)
                }
                if date >= weekStartKey, date <= todayKey {
                    week.add(tokens: tokens, input: row.tokens.input,
                             output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                             cacheWrite: row.tokens.cacheWrite, reasoning: row.tokens.reasoning,
                             estimatedCostUSD: rowCost, pricedTokens: rowPriced,
                             estimatedCacheSavingsUSD: rowSavings, pricedCacheTokens: rowPricedCache)
                }
                if date.hasPrefix(monthKey) {
                    month.add(tokens: tokens, input: row.tokens.input,
                              output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                              cacheWrite: row.tokens.cacheWrite, reasoning: row.tokens.reasoning,
                              estimatedCostUSD: rowCost, pricedTokens: rowPriced,
                              estimatedCacheSavingsUSD: rowSavings, pricedCacheTokens: rowPricedCache)
                }
                all.add(tokens: tokens, input: row.tokens.input,
                        output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                        cacheWrite: row.tokens.cacheWrite, reasoning: row.tokens.reasoning,
                        estimatedCostUSD: rowCost, pricedTokens: rowPriced,
                        estimatedCacheSavingsUSD: rowSavings, pricedCacheTokens: rowPricedCache)
            }
        }

        let periodAccumulators: [PeriodAccumulator] = TimePeriod.allCases.map {
            makePeriodAccumulator(
                $0,
                offset: 0,
                now: now,
                calendar: calendar,
                formatter: formatter,
                startOfToday: startOfToday,
                weekCalendar: weekCalendar,
                weekStartDate: weekStartDate
            )
        }

        var agents: [String: AgentAccumulator] = [:]
        var today = Bucket()
        var week = Bucket()
        var month = Bucket()
        var all = Bucket()
        all.tokens = json.summary.totalTokens

        // per-day × per-model aggregation over the recent window
        var dayModels: [String: [String: ModelAgg]] = [:]
        var dayAgents: [String: [String: ModelAgg]] = [:]
        var modelClients: [String: Set<String>] = [:]
        var maxDay: MaxDayInfo?

        // calendar-month rollups over the whole history; AutoClaw folds in after the loop
        var monthAgents: [String: [String: MonthlyAgentAcc]] = [:]
        var monthMessages: [String: Int] = [:]

        func accumulateMonth(_ row: GraphJSON.ClientRow, client: String, date: String, monthKey: String?) {
            guard let monthKey else { return }
            var agent = monthAgents[monthKey, default: [:]][client] ?? MonthlyAgentAcc()
            agent.tokens = agent.tokens.addingSaturating(row.tokens.total)
            agent.input = agent.input.addingSaturating(row.tokens.input)
            agent.output = agent.output.addingSaturating(row.tokens.output)
            agent.cacheRead = agent.cacheRead.addingSaturating(row.tokens.cacheRead)
            agent.cacheWrite = agent.cacheWrite.addingSaturating(row.tokens.cacheWrite)
            agent.reasoning = agent.reasoning.addingSaturating(row.tokens.reasoning)
            agent.dayTokens[date] = (agent.dayTokens[date] ?? 0).addingSaturating(row.tokens.total)
            var model = agent.models[row.modelId] ?? MonthlyModelAcc()
            model.tokens = model.tokens.addingSaturating(row.tokens.total)
            model.input = model.input.addingSaturating(row.tokens.input)
            model.output = model.output.addingSaturating(row.tokens.output)
            model.cacheRead = model.cacheRead.addingSaturating(row.tokens.cacheRead)
            model.cacheWrite = model.cacheWrite.addingSaturating(row.tokens.cacheWrite)
            model.reasoning = model.reasoning.addingSaturating(row.tokens.reasoning)
            model.days.insert(date)
            agent.models[row.modelId] = model
            monthAgents[monthKey, default: [:]][client] = agent
        }

        func add(_ totals: GraphJSON.Totals, to bucket: inout Bucket) {
            bucket.tokens = bucket.tokens.addingSaturating(totals.tokens)
            bucket.messages = bucket.messages.addingSaturating(totals.messages)
        }

        var dailyContributions: [NormalizedDay] = []
        dailyContributions.reserveCapacity(json.contributions.count)
        var canonicalModelCache: [String: String] = [:]
        var pricingRatioCache: [String: PromptCachePricingRatio?] = [:]

        for contribution in json.contributions.sorted(by: { $0.date < $1.date }) {
            let date = contribution.date
            all.messages = all.messages.addingSaturating(contribution.totals.messages)
            if date == todayKey {
                today.messages = today.messages.addingSaturating(contribution.totals.messages)
            }
            let validMonthKey = isValidCalendarDateKey(date, calendar: calendar) ? String(date.prefix(7)) : nil
            if let validMonthKey {
                monthMessages[validMonthKey] = (monthMessages[validMonthKey] ?? 0)
                    .addingSaturating(contribution.totals.messages)
            }
            let matchingPeriods = periodAccumulators.filter { $0.includes(date) }
            var normalizedRows: [NormalizedClientRow] = []
            normalizedRows.reserveCapacity(contribution.clients.count)
            var dayHadRowCost = false

            for rawRow in contribution.clients {
                let client = rawRow.client
                if agents[client] == nil {
                    agents[client] = AgentAccumulator(
                        todayKey: todayKey, weekStartKey: weekStartKey, monthKey: monthKey
                    )
                }
                // aggregate under the canonical name so provider variants
                // (z-ai/glm-5.3-flash, gemini-3.8-flash-tiered, …) merge
                let canonicalModel: String
                if let cached = canonicalModelCache[rawRow.modelId] {
                    canonicalModel = cached
                } else {
                    let computed = ModelName.canonical(rawRow.modelId)
                    canonicalModelCache[rawRow.modelId] = computed
                    canonicalModel = computed
                }
                var row = rawRow
                if let pricingResolver {
                    row.cost = pricingResolver.resolveCostUSD(
                        for: rawRow,
                        canonicalModel: canonicalModel
                    )
                }
                let validCost = row.validCostUSD
                let rowCost = validCost ?? 0
                let rowPriced = validCost != nil ? row.tokens.total : 0
                if validCost != nil {
                    dayHadRowCost = true
                }
                var namedRow = row
                namedRow.modelId = canonicalModel
                let subscriptionSource: String? = row.tokens.total > 0
                    ? SubscriptionAttribution.classify(
                        client: client,
                        rawModelId: row.modelId,
                        canonicalModelId: canonicalModel,
                        providerId: row.providerId
                    )
                    : nil
                normalizedRows.append(NormalizedClientRow(
                    client: client,
                    canonicalModel: canonicalModel,
                    rawModelId: row.modelId,
                    providerId: row.providerId,
                    tokens: row.tokens,
                    subscriptionSource: subscriptionSource,
                    cost: row.cost
                ))
                // all.tokens is overwritten from json.summary below; the
                // in/out/cacheRead breakdown accumulates here per row and
                // sums to summary.totalTokens exactly (verified against the
                // live payload), so the three subtotals decompose the
                // displayed total. AutoClaw folds in via absorb() further down.
                let cacheEstimate = cachedEstimateSavings(
                    modelKey: canonicalModel,
                    normalized: true,
                    tokens: row.tokens,
                    validCost: validCost,
                    cache: &pricingRatioCache
                )
                let rowSavings = cacheEstimate?.savingsUSD ?? 0
                let rowPricedCache = cacheEstimate?.pricedCacheTokens ?? 0
                all.input = all.input.addingSaturating(row.tokens.input)
                all.output = all.output.addingSaturating(row.tokens.output)
                all.cacheRead = all.cacheRead.addingSaturating(row.tokens.cacheRead)
                all.cacheWrite = all.cacheWrite.addingSaturating(row.tokens.cacheWrite)
                all.reasoning = all.reasoning.addingSaturating(row.tokens.reasoning)
                all.estimatedCostUSD += rowCost
                all.pricedTokens = all.pricedTokens.addingSaturating(rowPriced)
                all.estimatedCacheSavingsUSD += rowSavings
                all.pricedCacheTokens = all.pricedCacheTokens.addingSaturating(rowPricedCache)
                agents[client]?.add(namedRow, cacheEstimate: cacheEstimate, on: date)
                accumulateMonth(namedRow, client: client, date: date, monthKey: validMonthKey)
                for pAcc in matchingPeriods {
                    pAcc.addRow(
                        row,
                        canonicalModel: canonicalModel,
                        subscriptionSource: subscriptionSource,
                        cacheEstimate: cacheEstimate,
                        on: date
                    )
                }
                if date == todayKey {
                    today.add(tokens: row.tokens.total, input: row.tokens.input,
                              output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                              cacheWrite: row.tokens.cacheWrite, reasoning: row.tokens.reasoning,
                              estimatedCostUSD: rowCost, pricedTokens: rowPriced,
                              estimatedCacheSavingsUSD: rowSavings, pricedCacheTokens: rowPricedCache)
                }
                // week/month kind subtotals accumulate per row: the day
                // `Totals` add below carries only tokens/messages, so
                // without this the footer's in/out/cache/reasoning would
                // count AutoClaw alone
                if date >= weekStartKey, date <= todayKey {
                    week.addBreakdown(input: row.tokens.input, output: row.tokens.output,
                                      cacheRead: row.tokens.cacheRead, cacheWrite: row.tokens.cacheWrite,
                                      reasoning: row.tokens.reasoning,
                                      estimatedCostUSD: rowCost, pricedTokens: rowPriced,
                                      estimatedCacheSavingsUSD: rowSavings, pricedCacheTokens: rowPricedCache)
                }
                if date.hasPrefix(monthKey), date <= todayKey {
                    month.addBreakdown(input: row.tokens.input, output: row.tokens.output,
                                       cacheRead: row.tokens.cacheRead, cacheWrite: row.tokens.cacheWrite,
                                       reasoning: row.tokens.reasoning,
                                       estimatedCostUSD: rowCost, pricedTokens: rowPriced,
                                       estimatedCacheSavingsUSD: rowSavings, pricedCacheTokens: rowPricedCache)
                }
                if date >= recentStartKey, date <= todayKey {
                    dayModels[date, default: [:]][namedRow.modelId, default: ModelAgg()]
                        .add(namedRow, cacheEstimate: cacheEstimate)
                    modelClients[namedRow.modelId, default: []].insert(client)
                    dayAgents[date, default: [:]][client, default: ModelAgg()]
                        .add(namedRow, cacheEstimate: cacheEstimate)
                }
            }

            if !dayHadRowCost, let dayCost = contribution.totals.cost, dayCost.isFinite, dayCost > 0 {
                all.estimatedCostUSD += dayCost
                all.pricedTokens = all.pricedTokens.addingSaturating(contribution.totals.tokens)
                if date == todayKey {
                    today.estimatedCostUSD += dayCost
                    today.pricedTokens = today.pricedTokens.addingSaturating(contribution.totals.tokens)
                }
                if date >= weekStartKey, date <= todayKey {
                    week.estimatedCostUSD += dayCost
                    week.pricedTokens = week.pricedTokens.addingSaturating(contribution.totals.tokens)
                }
                if date.hasPrefix(monthKey), date <= todayKey {
                    month.estimatedCostUSD += dayCost
                    month.pricedTokens = month.pricedTokens.addingSaturating(contribution.totals.tokens)
                }
            }

            if date >= weekStartKey, date <= todayKey { add(contribution.totals, to: &week) }
            if date.hasPrefix(monthKey), date <= todayKey { add(contribution.totals, to: &month) }
            for pAcc in matchingPeriods {
                pAcc.addDayTotals(contribution.totals, on: date, hadRowCost: dayHadRowCost)
            }
            for pAcc in periodAccumulators where pAcc.includesPrevious(date) {
                pAcc.addPreviousDayTotals(contribution.totals)
            }

            if maxDay == nil || contribution.totals.tokens > maxDay!.tokens {
                maxDay = MaxDayInfo(
                    date: date,
                    tokens: contribution.totals.tokens
                )
            }
            dailyContributions.append(NormalizedDay(
                date: date,
                totals: contribution.totals,
                rows: normalizedRows
            ))
        }

        // AutoClaw / DevEco / Antigravity per-day message counts exist only in
        // their own summaries — mergeDayTable folds tokens into the
        // contributions but the graph row shape has no messages field, so the
        // monthly agent table would otherwise show "—" for sources that know
        for (clientID, daily) in [
            (autoclawID, autoclaw?.daily),
            (devecoID, deveco?.daily),
            (antigravityID, antigravity?.daily)
        ] {
            guard let daily else { continue }
            for (date, models) in daily {
                let messages = SafeNumerics.sumSaturating(models.values.map(\.messages))
                guard messages > 0 else { continue }
                let monthKey = String(date.prefix(7))
                guard var agent = monthAgents[monthKey]?[clientID] else { continue }
                agent.messages = agent.messages.addingSaturating(messages)
                agent.hasMessages = true
                monthAgents[monthKey]?[clientID] = agent
            }
        }

        if !all.hasEstimatedCost, let summaryCost = json.summary.totalCost, summaryCost.isFinite, summaryCost > 0 {
            all.estimatedCostUSD = summaryCost
            all.pricedTokens = all.tokens
        }

        // global model ranking over the recent window fixes the stacking order
        var modelTotalsDict: [String: ModelAgg] = [:]
        for (_, models) in dayModels {
            for (model, agg) in models {
                var total = modelTotalsDict[model] ?? ModelAgg()
                total.add(agg)
                modelTotalsDict[model] = total
            }
        }
        let modelOrder = modelTotalsDict.sorted { $0.value.tokens > $1.value.tokens }.map(\.key)

        let recentDays = dayModels.keys.sorted().map { date -> DayContribution in
            let byModel = dayModels[date] ?? [:]
            let segments = modelOrder.compactMap { model -> ModelSegment? in
                byModel[model]?.segment(name: model)
            }
            return DayContribution(
                date: date,
                segments: segments,
                totalTokens: SafeNumerics.sumSaturating(segments.map(\.tokens))
            )
        }

        let modelTotals = modelOrder.map { model -> ModelSegment in
            (modelTotalsDict[model] ?? ModelAgg()).segment(name: model)
        }
        let modelClientList = modelClients.mapValues { $0.sorted() }

        // same window stacked by agent; agent order by 30-day tokens
        var agentTotalsDict: [String: ModelAgg] = [:]
        for (_, byClient) in dayAgents {
            for (client, agg) in byClient {
                var total = agentTotalsDict[client] ?? ModelAgg()
                total.add(agg)
                agentTotalsDict[client] = total
            }
        }
        let agentOrder = agentTotalsDict.sorted { $0.value.tokens > $1.value.tokens }.map(\.key)
        let agentRecentDays = dayAgents.keys.sorted().map { date -> DayContribution in
            let byClient = dayAgents[date] ?? [:]
            let segments = agentOrder.compactMap { client -> ModelSegment? in
                byClient[client]?.segment(name: client)
            }
            return DayContribution(
                date: date,
                segments: segments,
                totalTokens: SafeNumerics.sumSaturating(segments.map(\.tokens))
            )
        }
        let agentTotals = agentOrder.map { client -> ModelSegment in
            (agentTotalsDict[client] ?? ModelAgg()).segment(name: client)
        }

        let usage = agents.compactMap { id, acc -> AgentUsage? in
            guard acc.all.tokens > 0 else { return nil }
            return AgentUsage(
                id: id,
                today: acc.today,
                week: acc.week,
                month: acc.month,
                all: acc.all,
                models: acc.models.values.sorted { $0.tokens > $1.tokens }
            )
        }
        .sorted {
            if $0.today.tokens != $1.today.tokens { return $0.today.tokens > $1.today.tokens }
            return $0.all.tokens > $1.all.tokens
        }

        var months = MonthlyBuilder.finalize(monthAgents, monthMessages: monthMessages)
        let years = YearlyBuilder.finalize(from: months)
        // a month card tints agents by its year's rank, so an agent keeps
        // one color across the monthly and yearly cards
        let yearOrder = Dictionary(uniqueKeysWithValues: years.map { ($0.key, $0.agents.map(\.id)) })
        for i in months.indices {
            months[i].colorOrder = yearOrder[String(months[i].key.prefix(4))] ?? []
        }
        let weekClientMessages: [(clientID: String, daily: [String: [String: Int]]?)] = [
            (autoclawID, autoclaw?.daily.mapValues { $0.mapValues(\.messages) }),
            (devecoID, deveco?.daily.mapValues { $0.mapValues(\.messages) }),
            (antigravityID, antigravity?.daily.mapValues { $0.mapValues(\.messages) })
        ]
        let weeks = WeeklyBuilder.buildFromNormalizedDays(
            dailyContributions,
            clientMessages: weekClientMessages,
            yearOrder: yearOrder,
            calendar: calendar
        )
        let mergedProjectUsage: ProjectUsageSummary? = if let t3Projects = t3?.projectUsage, !t3Projects.isEmpty {
            (projectUsage ?? ProjectUsageSummary()).merging(t3Projects)
        } else {
            projectUsage
        }
        let finalizedPeriods = periodAccumulators.map { ($0, $0.finalize()) }
        let projectWindows = finalizedPeriods.map { acc, finalized in
            ProjectPeriodAggregator.PeriodWindow(
                period: acc.period,
                bucket: finalized.bucket,
                includesDate: { acc.includes($0) }
            )
        }
        let projectsByPeriod = ProjectPeriodAggregator.aggregate(
            projectUsage: mergedProjectUsage,
            days: dailyContributions,
            windows: projectWindows
        )
        let periods = Dictionary(uniqueKeysWithValues: finalizedPeriods.map { acc, finalized in
            (acc.period, finalized.withProjectTotals(projectsByPeriod[acc.period] ?? []))
        })
        let agentByID = Dictionary(uniqueKeysWithValues: usage.map { ($0.id, $0) })
        return UsageSnapshot(
            generatedAt: now,
            calendar: calendar,
            agents: usage,
            agentByID: agentByID,
            recentDays: recentDays,
            modelTotals: modelTotals,
            modelClients: modelClientList,
            agentRecentDays: agentRecentDays,
            agentTotals: agentTotals,
            activeDays: json.contributions.count,
            maxDay: maxDay,
            today: today,
            week: week,
            month: month,
            all: all,
            periods: periods,
            dailyContributions: dailyContributions,
            weeks: weeks,
            months: months,
            years: years,
            projectUsage: mergedProjectUsage
        )
    }

    /// Computes a `PeriodSnapshot` for any `(period, offset)` from normalized daily contributions.
    public static func buildPeriodSnapshot(
        period: TimePeriod,
        offset: Int,
        days: [NormalizedDay],
        projectUsage: ProjectUsageSummary? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> PeriodSnapshot {
        let calendarContext = makeCalendarContext(now: now, calendar: calendar)

        let accumulator = makePeriodAccumulator(
            period,
            offset: offset,
            now: now,
            calendar: calendar,
            formatter: calendarContext.formatter,
            startOfToday: calendarContext.startOfToday,
            weekCalendar: calendarContext.weekCalendar,
            weekStartDate: calendarContext.weekStartDate
        )

        var pricingRatioCache: [String: PromptCachePricingRatio?] = [:]

        for day in days {
            let date = day.date
            if accumulator.includesPrevious(date) {
                accumulator.addPreviousDayTotals(day.totals)
            }
            guard accumulator.includes(date) else { continue }
            var dayHadRowCost = false
            for row in day.rows {
                let rawRow = row.asClientRow
                let validCost = rawRow.validCostUSD
                if validCost != nil {
                    dayHadRowCost = true
                }
                let cacheEstimate = cachedEstimateSavings(
                    modelKey: row.canonicalModel,
                    normalized: false,
                    tokens: rawRow.tokens,
                    validCost: validCost,
                    cache: &pricingRatioCache
                )
                accumulator.addRow(
                    rawRow,
                    canonicalModel: row.canonicalModel,
                    subscriptionSource: row.subscriptionSource,
                    cacheEstimate: cacheEstimate,
                    on: date
                )
            }
            accumulator.addDayTotals(day.totals, on: date, hadRowCost: dayHadRowCost)
        }

        let finalized = accumulator.finalize()
        let projects = ProjectPeriodAggregator.aggregate(
            projectUsage: projectUsage,
            days: days,
            periodBucket: finalized.bucket,
            includesDate: { accumulator.includes($0) }
        )
        return finalized.withProjectTotals(projects)
    }

    /// Day × model tables (DevEco's session store, T3's provider turns for
    /// the providers tokscale cannot see, Antigravity Desktop transcripts)
    /// fold into the contributions as regular client rows, so every
    /// downstream aggregation (buckets, agent stack, model ranking) treats
    /// them exactly like a tokscale-reported client.
    private static func mergeDayTable(_ daily: [String: [String: DayModelUsage]],
                                      client: String,
                                      providerId: String? = nil,
                                      indexByDate: inout [String: Int],
                                      into json: inout GraphJSON)
    {
        var totalTokens = 0
        for (date, models) in daily.sorted(by: { $0.key < $1.key }) {
            var rows: [GraphJSON.ClientRow] = []
            var dayTokens = 0
            for (model, usage) in models.sorted(by: { $0.key < $1.key }) {
                // bookkeeping-only rows (e.g. a probe message with zero
                // tokens) would otherwise trail the model rankings forever
                guard usage.tokens > 0 else { continue }
                rows.append(GraphJSON.ClientRow(
                    client: client,
                    modelId: model,
                    providerId: providerId,
                    tokens: GraphJSON.TokenBreakdown(
                        input: usage.input,
                        output: usage.output,
                        cacheRead: usage.cacheRead,
                        cacheWrite: usage.cacheWrite,
                        reasoning: usage.reasoning
                    )
                ))
                dayTokens = dayTokens.addingSaturating(usage.tokens)
            }
            guard dayTokens > 0 else { continue }
            let totals = GraphJSON.Totals(
                tokens: dayTokens,
                messages: SafeNumerics.sumSaturating(models.values.map(\.messages))
            )
            totalTokens = totalTokens.addingSaturating(dayTokens)
            if let index = indexByDate[date] {
                json.contributions[index].clients.append(contentsOf: rows)
                json.contributions[index].totals.tokens =
                    json.contributions[index].totals.tokens.addingSaturating(totals.tokens)
                json.contributions[index].totals.messages =
                    json.contributions[index].totals.messages.addingSaturating(totals.messages)
            } else {
                indexByDate[date] = json.contributions.count
                json.contributions.append(
                    GraphJSON.Contribution(date: date, totals: totals, clients: rows)
                )
            }
        }
        json.summary.totalTokens = json.summary.totalTokens.addingSaturating(totalTokens)
    }

    private static func cachedEstimateSavings(
        modelKey: String,
        normalized: Bool,
        tokens: GraphJSON.TokenBreakdown,
        validCost: Double?,
        cache: inout [String: PromptCachePricingRatio?]
    ) -> PromptCacheSavingsEstimate? {
        guard let validCost, tokens.cacheRead > 0 else { return nil }
        let pricingRatio: PromptCachePricingRatio?
        if let cachedRatio = cache[modelKey] {
            pricingRatio = cachedRatio
        } else {
            let computed = normalized
                ? PromptCacheMetrics.pricingRatio(forNormalizedModel: modelKey)
                : PromptCacheMetrics.pricingRatio(forCanonicalModel: modelKey)
            cache.updateValue(computed, forKey: modelKey)
            pricingRatio = computed
        }
        return PromptCacheMetrics.estimateSavings(
            pricingRatio: pricingRatio,
            tokens: tokens,
            costUSD: validCost
        )
    }

    static func isValidCalendarDateKey(_ key: String, calendar: Calendar = .current) -> Bool {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else { return false }
        let isDigits: (Substring) -> Bool = { $0.unicodeScalars.allSatisfy { (48 ... 57).contains($0.value) } }
        guard parts.allSatisfy(isDigits) else { return false }
        return SubscriptionFmt.date(from: key, calendar: calendar) != nil
    }
}
