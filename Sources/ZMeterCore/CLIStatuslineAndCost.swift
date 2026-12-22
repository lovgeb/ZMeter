import Foundation

/// Pace tier computed inside `ZMeterCore` for `zmeter statusline` without depending on `ZMeterShared`.
public enum StatuslinePaceTier: String, Equatable, Sendable {
    case runningHot
    case onTrack
    case roomToSpare

    public var label: String {
        switch self {
        case .runningHot: "Hot"
        case .onTrack: "On track"
        case .roomToSpare: "Spare"
        }
    }

    public var urgencyRank: Int {
        switch self {
        case .runningHot: 2
        case .onTrack: 1
        case .roomToSpare: 0
        }
    }
}

public struct CLICostPeriodPayload: Codable, Equatable, Sendable {
    public let estimatedCostUSD: Double
    public let tokens: Int
    public let pricedTokens: Int
    public let unpricedTokens: Int

    public init(from bucket: Bucket) {
        estimatedCostUSD = bucket.estimatedCostUSD
        tokens = bucket.tokens
        pricedTokens = bucket.pricedTokens
        unpricedTokens = bucket.unpricedTokens
    }
}

public struct CLICostModelPayload: Codable, Equatable, Sendable {
    public let agent: String
    public let model: String
    public let estimatedCostUSD: Double
    public let tokens: Int
    public let pricedTokens: Int

    public init(
        agent: String,
        model: String,
        estimatedCostUSD: Double,
        tokens: Int,
        pricedTokens: Int
    ) {
        self.agent = agent
        self.model = model
        self.estimatedCostUSD = estimatedCostUSD
        self.tokens = tokens
        self.pricedTokens = pricedTokens
    }
}

public struct CLICostPayload: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let stale: Bool
    public let ageSeconds: Int
    public let provider: String?
    public let today: CLICostPeriodPayload
    public let week: CLICostPeriodPayload
    public let month: CLICostPeriodPayload
    public let all: CLICostPeriodPayload
    public let models: [CLICostModelPayload]
}

private enum ANSIColor {
    static let reset = "\u{001B}[0m"
    static let red = "\u{001B}[31m"
    static let green = "\u{001B}[32m"
    static let yellow = "\u{001B}[33m"
    static let cyan = "\u{001B}[36m"
    static let dim = "\u{001B}[90m"

    static func wrap(_ text: String, code: String?) -> String {
        guard let code, !code.isEmpty else { return text }
        return "\(code)\(text)\(reset)"
    }
}

public extension CLIFormatter {
    /// Normalizes an optional provider filter string into its canonical provider key.
    static func normalizedProviderFilter(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let key = SubscriptionAttribution.canonicalKey(for: raw)
        return key.isEmpty ? nil : key
    }

    /// Returns a copy of `snapshot` filtered to a single canonical provider when `provider` is non-empty.
    static func filteredSnapshot(_ snapshot: CachedSnapshot, provider: String?) -> CachedSnapshot {
        guard let filterKey = normalizedProviderFilter(provider) else { return snapshot }

        let matchingAgents = snapshot.agents.filter {
            SubscriptionAttribution.canonicalKey(for: $0.id) == filterKey
        }
        let matchingLive = snapshot.liveAgents.filter {
            SubscriptionAttribution.canonicalKey(for: $0.id) == filterKey
        }
        let matchingQuotas = snapshot.quotas.filter { quota in
            SubscriptionAttribution.canonicalKey(for: quota.canonicalKey) == filterKey
                || QuotaParser.canonicalKey(for: quota.provider) == filterKey
        }
        let matchingBarKeys = snapshot.statusBarProviderKeys.filter {
            SubscriptionAttribution.canonicalKey(for: $0) == filterKey
        }

        return CachedSnapshot(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: snapshot.generatedAt,
            quotaUpdatedAt: snapshot.quotaUpdatedAt,
            isQuotaStale: snapshot.isQuotaStale,
            activeDays: snapshot.activeDays,
            today: sumBuckets(matchingAgents.map(\.today)),
            week: sumBuckets(matchingAgents.map(\.week)),
            month: sumBuckets(matchingAgents.map(\.month)),
            all: sumBuckets(matchingAgents.map(\.all)),
            agents: matchingAgents,
            liveAgents: matchingLive,
            quotas: matchingQuotas,
            statusBarProviderKeys: matchingBarKeys
        )
    }

    /// Evaluates the dominant pace tier for a provider quota at `now`.
    static func statuslinePaceTier(for quota: ProviderQuota, now: Date = Date()) -> StatuslinePaceTier? {
        let sessionTier = evaluateWindowPace(
            remainingPercent: quota.sessionRemainingPercent,
            resetsAt: quota.sessionResetsAt,
            windowDuration: quota.sessionWindowDuration ?? QuotaWindowDuration.session,
            now: now
        )
        let weeklyTier = evaluateWindowPace(
            remainingPercent: quota.weeklyRemainingPercent,
            resetsAt: quota.weeklyResetsAt,
            windowDuration: quota.weeklyWindowDuration ?? QuotaWindowDuration.weekly,
            now: now
        )
        return [sessionTier, weeklyTier].compactMap { $0 }.max { $0.urgencyRank < $1.urgencyRank }
    }

    /// Builds a compact block progress bar for a remaining percentage (0...100).
    static func progressBar(remainingPercent: Double, width: Int = 6) -> String {
        guard remainingPercent.isFinite, width > 0 else { return String(repeating: "░", count: max(0, width)) }
        let clamped = min(max(remainingPercent, 0), 100)
        let filled = Int((clamped / 100.0 * Double(width)).rounded())
        let clampedFilled = min(max(filled, 0), width)
        let empty = width - clampedFilled
        return String(repeating: "▓", count: clampedFilled) + String(repeating: "░", count: empty)
    }

    static func renderStatusline(
        _ snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings = .default,
        context: QuotaDefaultContext? = nil,
        config: StatuslineConfig = .default,
        provider: String? = nil,
        maxAge: TimeInterval = ZMeterCLIOptions.defaultStatuslineMaxAge,
        now: Date = Date()
    ) -> String {
        let effectiveFilter = normalizedProviderFilter(provider) ?? config.providerFilter
        let scoped = filteredSnapshot(snapshot, provider: effectiveFilter)
        let activeQuotas: [ProviderQuota] = if effectiveFilter != nil {
            scoped.quotas
        } else {
            orderedActiveQuotas(from: scoped, settings: settings, context: context)
        }

        var parts: [String] = []
        for quota in activeQuotas {
            if let rendered = formatStatuslineQuota(quota, config: config, now: now) {
                parts.append(rendered)
            }
        }
        appendSummaryParts(to: &parts, today: scoped.today, config: config)

        if parts.isEmpty {
            parts.append("ZMeter")
        }

        var line = parts.joined(separator: " | ")
        if snapshot.isStale(maxAge: maxAge, now: now) || snapshot.isQuotaStale {
            let age = SafeNumerics.safeSaturatingRoundedInt(snapshot.ageSeconds(relativeTo: now)) ?? 0
            let suffix = age >= 60 ? "(stale \(formatCompactAge(age)))" : "(stale)"
            let styled = config.ansiMode == .off ? suffix : ANSIColor.wrap(suffix, code: ANSIColor.dim)
            line += " \(styled)"
        }
        return line
    }

    static func formatCostText(
        _ snapshot: CachedSnapshot,
        provider: String? = nil,
        stale: Bool,
        ageSeconds: Int
    ) -> String {
        let filterKey = normalizedProviderFilter(provider)
        let scoped = filteredSnapshot(snapshot, provider: filterKey)
        let freshness = stale ? "stale (\(formatCompactAge(ageSeconds)))" : "fresh (\(formatCompactAge(ageSeconds)))"
        let scopeLabel = filterKey.map { " (\($0))" } ?? ""

        var lines: [String] = []
        lines.append("ZMeter Cost\(scopeLabel) [\(freshness)]")
        lines.append("Today: \(Fmt.usd(scoped.today.estimatedCostUSD)) (\(Fmt.tokens(scoped.today.tokens)) tok)")
        lines.append("Week:  \(Fmt.usd(scoped.week.estimatedCostUSD)) (\(Fmt.tokens(scoped.week.tokens)) tok)")
        lines.append("Month: \(Fmt.usd(scoped.month.estimatedCostUSD)) (\(Fmt.tokens(scoped.month.tokens)) tok)")
        lines.append("All:   \(Fmt.usd(scoped.all.estimatedCostUSD)) (\(Fmt.tokens(scoped.all.tokens)) tok)")

        let models = costModelRows(from: scoped)
        if !models.isEmpty {
            lines.append("")
            lines.append("Models:")
            for row in models.prefix(10) {
                let agentName = AgentNaming.displayName(for: row.agent)
                lines.append(
                    "  \(row.model) (\(agentName)): \(Fmt.usd(row.estimatedCostUSD))"
                        + " · \(Fmt.tokens(row.tokens)) tok"
                )
            }
        }
        return lines.joined(separator: "\n")
    }

    static func formatCostJSON(
        _ snapshot: CachedSnapshot,
        provider: String? = nil,
        stale: Bool,
        ageSeconds: Int
    ) throws -> String {
        let filterKey = normalizedProviderFilter(provider)
        let scoped = filteredSnapshot(snapshot, provider: filterKey)
        let payload = CLICostPayload(
            schemaVersion: scoped.schemaVersion,
            generatedAt: scoped.generatedAt,
            stale: stale,
            ageSeconds: max(0, ageSeconds),
            provider: filterKey,
            today: CLICostPeriodPayload(from: scoped.today),
            week: CLICostPeriodPayload(from: scoped.week),
            month: CLICostPeriodPayload(from: scoped.month),
            all: CLICostPeriodPayload(from: scoped.all),
            models: costModelRows(from: scoped)
        )
        let encoder = SnapshotCache.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    private static func formatStatuslineQuota(
        _ quota: ProviderQuota,
        config: StatuslineConfig,
        now: Date
    ) -> String? {
        let tier = statuslinePaceTier(for: quota, now: now)
        let primaryPercent = quota.sessionRemainingPercent ?? quota.weeklyRemainingPercent
        let colorCode = quotaColorCode(remainingPercent: primaryPercent, tier: tier, mode: config.ansiMode)

        var metricParts: [String] = []
        if config.show5h, let session = quota.sessionRemainingPercent.flatMap(SafeNumerics.clampedRoundedPercent) {
            metricParts.append(ANSIColor.wrap("5h \(session)%", code: colorCode))
        }
        if config.show7d, let weekly = quota.weeklyRemainingPercent.flatMap(SafeNumerics.clampedRoundedPercent) {
            metricParts.append(ANSIColor.wrap("7d \(weekly)%", code: colorCode))
        }
        if config.showProgressBar, let pct = primaryPercent {
            let barText = progressBar(remainingPercent: pct)
            metricParts.append(ANSIColor.wrap(barText, code: colorCode))
        }
        if config.showPace, let tier {
            let paceColor = config.ansiMode == .off ? nil : paceColorCode(for: tier)
            metricParts.append(ANSIColor.wrap(tier.label, code: paceColor))
        }
        if config.showResetCountdown {
            let resetDate = quota.sessionResetsAt ?? quota.weeklyResetsAt
            if let countdown = Fmt.resetCountdown(until: resetDate, now: now) {
                metricParts.append(countdown)
            }
        }

        guard !metricParts.isEmpty else { return nil }
        return "\(quota.provider) \(metricParts.joined(separator: " · "))"
    }

    private static func appendSummaryParts(
        to parts: inout [String],
        today: Bucket,
        config: StatuslineConfig
    ) {
        if config.showTokens {
            let tokenText = "Today \(Fmt.tokens(today.tokens)) tok"
            let code = config.ansiMode == .basic ? ANSIColor.cyan : nil
            parts.append(ANSIColor.wrap(tokenText, code: code))
        }
        if config.showCost {
            let costText = Fmt.usd(today.estimatedCostUSD)
            let code = config.ansiMode == .off ? nil : ANSIColor.yellow
            parts.append(ANSIColor.wrap(costText, code: code))
        }
    }

    private static func quotaColorCode(
        remainingPercent: Double?,
        tier: StatuslinePaceTier?,
        mode: StatuslineANSIMode
    ) -> String? {
        switch mode {
        case .off: nil
        case .basic: thresholdColorCode(for: remainingPercent)
        case .pace: tier.map(paceColorCode(for:)) ?? thresholdColorCode(for: remainingPercent)
        }
    }

    private static func thresholdColorCode(for remainingPercent: Double?) -> String {
        guard let remainingPercent, remainingPercent.isFinite else { return ANSIColor.cyan }
        if remainingPercent <= 15 { return ANSIColor.red }
        if remainingPercent <= 35 { return ANSIColor.yellow }
        return ANSIColor.green
    }

    private static func paceColorCode(for tier: StatuslinePaceTier) -> String {
        switch tier {
        case .runningHot: ANSIColor.red
        case .onTrack: ANSIColor.yellow
        case .roomToSpare: ANSIColor.green
        }
    }

    private static func evaluateWindowPace(
        remainingPercent: Double?,
        resetsAt: Date?,
        windowDuration: TimeInterval,
        now: Date
    ) -> StatuslinePaceTier? {
        guard let remainingPercent, remainingPercent.isFinite, let resetsAt, windowDuration.isFinite,
              windowDuration > 0 else { return nil }
        let timeUntilReset = resetsAt.timeIntervalSince(now)
        guard timeUntilReset > 0 else { return nil }

        let elapsed = max(0, min(windowDuration, windowDuration - timeUntilReset))
        let elapsedFraction = min(max(elapsed / windowDuration, 0), 1)
        let remainingFraction = min(max(remainingPercent / 100.0, 0), 1)
        let usedFraction = 1.0 - remainingFraction
        guard elapsedFraction >= 0.03, usedFraction > 1e-6 else { return nil }

        let paceRatio = usedFraction / elapsedFraction
        if remainingFraction <= 1e-6 || paceRatio > 1.05 { return .runningHot }
        if paceRatio < 0.80 { return .roomToSpare }
        return .onTrack
    }

    private static func sumBuckets(_ buckets: [Bucket]) -> Bucket {
        var total = Bucket()
        for bucket in buckets {
            total.add(
                tokens: bucket.tokens,
                input: bucket.input,
                output: bucket.output,
                cacheRead: bucket.cacheRead,
                reasoning: bucket.reasoning,
                estimatedCostUSD: bucket.estimatedCostUSD,
                pricedTokens: bucket.pricedTokens
            )
            total.messages = total.messages.addingSaturating(bucket.messages)
        }
        return total
    }

    private static func costModelRows(from snapshot: CachedSnapshot) -> [CLICostModelPayload] {
        var rows: [CLICostModelPayload] = []
        for agent in snapshot.agents {
            for model in agent.models {
                rows.append(CLICostModelPayload(
                    agent: agent.id,
                    model: model.model,
                    estimatedCostUSD: model.estimatedCostUSD,
                    tokens: model.tokens,
                    pricedTokens: model.pricedTokens
                ))
            }
        }
        return rows.sorted { lhs, rhs in
            if lhs.estimatedCostUSD != rhs.estimatedCostUSD {
                return lhs.estimatedCostUSD > rhs.estimatedCostUSD
            }
            if lhs.tokens != rhs.tokens {
                return lhs.tokens > rhs.tokens
            }
            return lhs.model < rhs.model
        }
    }
}
