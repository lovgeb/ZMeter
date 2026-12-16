import Foundation

// Shapes for `tokscale usage --json` output (subscription quota).

struct UsageMetric: Decodable {
    let label: String
    let remaining_percent: Double?
    let remaining_label: String?
    let resets_at: String?
}

struct UsageEntry: Decodable {
    let provider: String
    let plan: String?
    let metrics: [UsageMetric]
}

struct QuotaMetricItem: Equatable {
    let label: String
    let remainingPercent: Double?
    let remainingLabel: String?
    let resetsAt: Date?
}

struct ProviderQuota: Identifiable, Equatable {
    var id: String { canonicalKey }
    let canonicalKey: String
    let provider: String
    let plan: String
    let sessionRemainingPercent: Double?
    let sessionResetsAt: Date?
    let weeklyRemainingPercent: Double?
    let weeklyResetsAt: Date?
    let metrics: [QuotaMetricItem]

    init(
        provider: String,
        canonicalKey: String? = nil,
        plan: String,
        sessionRemainingPercent: Double?,
        sessionResetsAt: Date?,
        weeklyRemainingPercent: Double?,
        weeklyResetsAt: Date?,
        metrics: [QuotaMetricItem]
    ) {
        self.canonicalKey = canonicalKey ?? QuotaParser.canonicalKey(for: provider)
        self.provider = provider
        self.plan = plan
        self.sessionRemainingPercent = sessionRemainingPercent
        self.sessionResetsAt = sessionResetsAt
        self.weeklyRemainingPercent = weeklyRemainingPercent
        self.weeklyResetsAt = weeklyResetsAt
        self.metrics = metrics
    }

    var hasWindowQuota: Bool {
        sessionRemainingPercent != nil || weeklyRemainingPercent != nil
    }
}

enum QuotaParser {
    private struct DateParsers {
        let isoFrac: ISO8601DateFormatter
        let iso: ISO8601DateFormatter
        let day: DateFormatter

        init() {
            isoFrac = ISO8601DateFormatter()
            isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            day = DateFormatter()
            day.dateFormat = "yyyy-MM-dd"
        }

        func parse(_ string: String?) -> Date? {
            guard let string else { return nil }
            if let date = isoFrac.date(from: string) { return date }
            if let date = iso.date(from: string) { return date }
            return day.date(from: string)
        }
    }

    static func canonicalKey(for raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.isEmpty { return "" }
        if key == "z.ai" || key == "zai" || key == "bigmodel"
            || key.hasPrefix("zhipu") || key.contains("z.ai") || key.contains("zhipu") {
            return "z.ai"
        }
        if key == "google-one" || key == "google_one" || key == "google one"
            || key == "google-antigravity" || key == "google_antigravity"
            || key == "google-ai-ultra" || key == "google_ai_ultra"
            || key == "antigravity"
            || key.hasPrefix("google-one") || key.hasPrefix("google_one")
            || key.hasPrefix("google-antigravity") || key.hasPrefix("google-ai-") {
            return "google-one"
        }
        if key == "anthropic" || key == "claude" {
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
        return key
    }

    static func displayName(forProvider raw: String) -> String {
        switch canonicalKey(for: raw) {
        case "z.ai": return "Z.ai"
        case "google-one": return "Google One"
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "copilot": return "Copilot"
        case "kimi": return "Kimi"
        case "minimax": return "MiniMax"
        case "opencode-go": return "OpenCode Go"
        case "cursor": return "Cursor"
        case "grok": return "Grok"
        case "amp": return "Amp"
        case "sakana": return "Sakana"
        default:
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? raw : trimmed
        }
    }

    static func build(from entries: [UsageEntry]) -> ProviderQuota? {
        buildAll(from: entries).first { $0.canonicalKey == "z.ai" }
    }

    static func buildAll(from entries: [UsageEntry]) -> [ProviderQuota] {
        let parsers = DateParsers()

        let mapped = entries.compactMap { entry -> ProviderQuota? in
            guard !entry.metrics.isEmpty else { return nil }
            func metric(_ labels: [String]) -> UsageMetric? {
                entry.metrics.first { m in
                    labels.contains { m.label.caseInsensitiveCompare($0) == .orderedSame }
                }
            }
            let items = entry.metrics.map { m in
                QuotaMetricItem(
                    label: m.label,
                    remainingPercent: m.remaining_percent,
                    remainingLabel: m.remaining_label,
                    resetsAt: parsers.parse(m.resets_at)
                )
            }
            let session = metric(["Session", "5h", "5-hour", "5 hour"])
            let weekly = metric(["Weekly", "7d", "7-day", "Week"])
            return ProviderQuota(
                provider: entry.provider,
                plan: entry.plan ?? "",
                sessionRemainingPercent: session?.remaining_percent,
                sessionResetsAt: parsers.parse(session?.resets_at),
                weeklyRemainingPercent: weekly?.remaining_percent,
                weeklyResetsAt: parsers.parse(weekly?.resets_at),
                metrics: items
            )
        }
        return sortQuotas(mapped)
    }

    /// Merges live quotas from `agy`, `tokscale`, and `omp` by canonical provider key.
    /// Official first-party `agy` takes precedence over `tokscale` and `omp` on key collision,
    /// while still allowing a later source carrying 5h/weekly window metrics to replace one without.
    static func merge(
        tokscale: [ProviderQuota],
        omp: [ProviderQuota],
        agy: [ProviderQuota] = []
    ) -> [ProviderQuota] {
        var byKey: [String: ProviderQuota] = [:]
        var keyOrder: [String] = []

        for source in [agy, tokscale, omp] {
            for item in source {
                let key = item.canonicalKey
                if let existing = byKey[key] {
                    if !existing.hasWindowQuota && item.hasWindowQuota {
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
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func sortPriority(_ quota: ProviderQuota) -> Int {
        if quota.canonicalKey == "z.ai" { return 0 }
        if quota.canonicalKey == "google-one" { return 1 }
        if quota.hasWindowQuota { return 2 }
        return 3
    }

    static func parseDate(_ string: String?) -> Date? {
        DateParsers().parse(string)
    }
}

// Shapes and parser for `omp usage --json` live quota output.

enum OmpUsageParser {
    private struct FlexibleDateValue: Decodable {
        let date: Date?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let ts = try? container.decode(Double.self), ts.isFinite, ts > 0 {
                // omp timestamps are epoch ms (13 digits), accept seconds too
                let seconds = ts > 100_000_000_000 ? ts / 1000.0 : ts
                date = Date(timeIntervalSince1970: seconds)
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

    struct ParsedResult: Equatable {
        let quotas: [ProviderQuota]
        /// Canonical display names for OAuth accounts without live usage data (zero PII).
        let unavailableProviders: [String]
    }

    private enum WindowKind {
        case session
        case weekly
    }

    private struct LimitCandidate {
        let metric: QuotaMetricItem
        let kind: WindowKind?
        let primaryScore: Int
        let dedupKey: String
    }

    static func parse(data: Data) throws -> ParsedResult {
        let output = try JSONDecoder().decode(UsageOutput.self, from: data)
        var quotas: [ProviderQuota] = []
        var liveKeys = Set<String>()

        for report in output.reports ?? [] {
            guard let quota = convert(report) else { continue }
            quotas.append(quota)
            liveKeys.insert(quota.canonicalKey)
        }

        var unavailable: [String] = []
        var seenUnavailable = Set<String>()
        for account in output.accountsWithoutUsage ?? [] {
            let key = QuotaParser.canonicalKey(for: account.provider)
            guard !key.isEmpty, !liveKeys.contains(key), seenUnavailable.insert(key).inserted else {
                continue
            }
            unavailable.append(QuotaParser.displayName(forProvider: account.provider))
        }

        return ParsedResult(quotas: quotas, unavailableProviders: unavailable)
    }

    private static func convert(_ report: UsageReport) -> ProviderQuota? {
        guard let limits = report.limits, !limits.isEmpty else { return nil }

        var candidates: [LimitCandidate] = []
        var seenKeys = Set<String>()

        for limit in limits {
            let pct = remainingPercent(for: limit)
            let remLabel = remainingLabel(for: limit)
            guard pct != nil || remLabel != nil else { continue }

            let kind = classifyWindow(limit)
            let displayLabel = metricDisplayLabel(for: limit, kind: kind)
            let resetsAt = limit.window?.resetsAt?.date
            let windowTag = (limit.window?.label ?? limit.scope?.windowId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let dedupKey = "\(displayLabel.lowercased())|\(windowTag)"
            guard seenKeys.insert(dedupKey).inserted else { continue }

            let item = QuotaMetricItem(
                label: displayLabel,
                remainingPercent: pct,
                remainingLabel: remLabel,
                resetsAt: resetsAt
            )
            candidates.append(LimitCandidate(
                metric: item,
                kind: kind,
                primaryScore: primaryScore(for: limit, kind: kind),
                dedupKey: dedupKey
            ))
        }

        guard !candidates.isEmpty else { return nil }

        let session = candidates
            .filter { $0.kind == .session && $0.metric.remainingPercent != nil }
            .max { $0.primaryScore < $1.primaryScore }
        let weekly = candidates
            .filter { $0.kind == .weekly && $0.metric.remainingPercent != nil }
            .max { $0.primaryScore < $1.primaryScore }

        let canonical = QuotaParser.canonicalKey(for: report.provider)
        let planText = report.plan
            ?? report.tier
            ?? report.metadata?["planType"]?.stringValue
            ?? report.metadata?["tier"]?.stringValue
            ?? ""

        return ProviderQuota(
            provider: QuotaParser.displayName(forProvider: report.provider),
            canonicalKey: canonical,
            plan: planText,
            sessionRemainingPercent: session?.metric.remainingPercent,
            sessionResetsAt: session?.metric.resetsAt,
            weeklyRemainingPercent: weekly?.metric.remainingPercent,
            weeklyResetsAt: weekly?.metric.resetsAt,
            metrics: candidates.map(\.metric)
        )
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
              unit.lowercased() != "unknown" else {
            return nil
        }
        if let rem = amount.remaining, let total = amount.limit, total > 0 {
            return "\(Int(rem.rounded()))/\(Int(total.rounded())) \(unit)"
        }
        if let rem = amount.remaining {
            return "\(Int(rem.rounded())) \(unit)"
        }
        return nil
    }

    private static func classifyWindow(_ limit: UsageLimit) -> WindowKind? {
        let tokens = [
            limit.window?.id,
            limit.window?.label,
            limit.scope?.windowId,
            limit.id,
            limit.label,
        ]
        .compactMap { $0?.lowercased() }

        for text in tokens {
            if text.contains("5h") || text.contains("5-hour") || text.contains("5 hour") || text.contains("session") {
                return .session
            }
            if text.contains("7d") || text.contains("7-day") || text.contains("7 day") || text.contains("weekly") || text.contains("week") {
                return .weekly
            }
        }
        if let duration = limit.window?.durationMs {
            if duration >= 14_400_000 && duration <= 21_600_000 { return .session }
            if duration >= 518_400_000 && duration <= 691_200_000 { return .weekly }
        }
        return nil
    }

    private static func primaryScore(for limit: UsageLimit, kind: WindowKind?) -> Int {
        var score = 100
        let id = (limit.id ?? "").lowercased()
        let label = (limit.label ?? "").lowercased()
        let family = (limit.scope?.modelFamily ?? "").lowercased()

        if label == "gemini" || id.contains("gemini-5h") || id.contains("gemini-weekly") || family == "gemini" {
            score += 40
        }
        if id.contains(":default:") { score += 15 }
        for secondary in ["argon", "3p", "shared", "claude", "gpt", "openai", "anthropic"] {
            if id.contains(secondary) || label.contains(secondary) {
                score -= 50
            }
        }
        if kind != nil { score += 10 }
        return score
    }

    private static func metricDisplayLabel(for limit: UsageLimit, kind: WindowKind?) -> String {
        let rawLabel = (limit.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let windowLabel = (limit.window?.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerLabel = rawLabel.lowercased()
        let lowerId = (limit.id ?? "").lowercased()

        // Shorten multi-bucket labels cleanly while distinguishing 5h vs Weekly
        if lowerLabel == "gemini" || lowerId.contains("gemini-5h") || lowerId.contains("gemini-weekly") {
            if kind == .session { return "5h" }
            if kind == .weekly { return "Weekly" }
        }
        if !rawLabel.isEmpty && !windowLabel.isEmpty && lowerLabel != windowLabel.lowercased() {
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

enum AgyUsageParser {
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

    private enum WindowKind: Int {
        case session = 0
        case weekly = 1
        case other = 2
    }

    private struct Candidate {
        let metric: QuotaMetricItem
        let kind: WindowKind
        let primaryScore: Int
    }

    private static let secondaryKeywords = [
        "3p", "claude", "gpt", "openai", "anthropic", "argon", "shared"
    ]

    static func parse(data: Data) throws -> ProviderQuota? {
        let output = try JSONDecoder().decode(UsageOutput.self, from: data)
        if let status = output.status, status.caseInsensitiveCompare("SUCCESS") != .orderedSame {
            return nil
        }
        guard let groups = output.command?.data?.groups, !groups.isEmpty else {
            return nil
        }

        var rawCandidates: [Candidate] = []
        for group in groups {
            let groupName = (group.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            for bucket in group.buckets ?? [] {
                guard let frac = bucket.remaining_fraction, frac.isFinite else { continue }
                let percent = min(max(frac * 100.0, 0), 100)
                let resetsAt = QuotaParser.parseDate(bucket.reset_time)
                let kind = classifyWindow(bucket)
                let score = primaryScore(groupName: groupName, bucket: bucket, kind: kind)
                let label = displayLabel(groupName: groupName, bucket: bucket, kind: kind)
                guard !label.isEmpty else { continue }
                let item = QuotaMetricItem(
                    label: label,
                    remainingPercent: percent,
                    remainingLabel: nil,
                    resetsAt: resetsAt
                )
                rawCandidates.append(Candidate(metric: item, kind: kind, primaryScore: score))
            }
        }

        guard !rawCandidates.isEmpty else { return nil }

        let ordered = rawCandidates.sorted { lhs, rhs in
            if lhs.primaryScore != rhs.primaryScore {
                return lhs.primaryScore > rhs.primaryScore
            }
            return lhs.kind.rawValue < rhs.kind.rawValue
        }

        var seenLabels = Set<String>()
        var deduped: [Candidate] = []
        for candidate in ordered {
            let key = candidate.metric.label.lowercased()
            if seenLabels.insert(key).inserted {
                deduped.append(candidate)
            }
        }

        let session = deduped
            .filter { $0.kind == .session }
            .max { $0.primaryScore < $1.primaryScore }
        let weekly = deduped
            .filter { $0.kind == .weekly }
            .max { $0.primaryScore < $1.primaryScore }

        let planText = (output.command?.data?.plan ?? output.command?.data?.tier ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ProviderQuota(
            provider: "Google One",
            canonicalKey: "google-one",
            plan: planText,
            sessionRemainingPercent: session?.metric.remainingPercent,
            sessionResetsAt: session?.metric.resetsAt,
            weeklyRemainingPercent: weekly?.metric.remainingPercent,
            weeklyResetsAt: weekly?.metric.resetsAt,
            metrics: deduped.map(\.metric)
        )
    }

    private static func classifyWindow(_ bucket: Bucket) -> WindowKind {
        let tokens = [bucket.window, bucket.id, bucket.name].compactMap { $0?.lowercased() }
        for text in tokens {
            if text.contains("5h") || text.contains("5-hour") || text.contains("5 hour")
                || text.contains("five hour") || text.contains("session") {
                return .session
            }
            if text.contains("weekly") || text.contains("week") || text.contains("7d") || text.contains("7-day") {
                return .weekly
            }
        }
        return .other
    }

    private static func primaryScore(groupName: String, bucket: Bucket, kind: WindowKind) -> Int {
        var score = 100
        let id = (bucket.id ?? "").lowercased()
        let group = groupName.lowercased()
        if id.contains("gemini") || group.contains("gemini") {
            score += 40
        }
        if secondaryKeywords.contains(where: { id.contains($0) || group.contains($0) }) {
            score -= 50
        }
        if kind != .other {
            score += 10
        }
        return score
    }

    private static func displayLabel(groupName: String, bucket: Bucket, kind: WindowKind) -> String {
        let lowerId = (bucket.id ?? "").lowercased()
        let lowerGroup = groupName.lowercased()
        let bucketName = (bucket.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isSecondary = secondaryKeywords.contains { lowerId.contains($0) || lowerGroup.contains($0) }

        if (lowerId.contains("gemini") || lowerGroup.contains("gemini")) && !isSecondary {
            if kind == .session { return "5h" }
            if kind == .weekly { return "Weekly" }
            return !bucketName.isEmpty ? bucketName : groupName
        }

        if lowerId.contains("3p") || lowerGroup.contains("claude") || lowerGroup.contains("gpt") {
            switch kind {
            case .session: return "Claude & GPT · 5h"
            case .weekly: return "Claude & GPT · Weekly"
            case .other: return "Claude & GPT"
            }
        }

        let windowText: String
        switch kind {
        case .session: windowText = "5h"
        case .weekly: windowText = "Weekly"
        case .other: windowText = bucketName
        }

        if !groupName.isEmpty && !windowText.isEmpty {
            return "\(groupName) · \(windowText)"
        }
        return !groupName.isEmpty ? groupName : windowText
    }
}

// Shapes for `tokscale hourly --today --json` (current-hour activity).

struct HourlyJSON: Decodable {
    struct Entry: Decodable {
        let hour: String
        let clients: [String]
        let models: [String]?
        let input: Int
        let output: Int
        let cacheRead: Int
        let cacheWrite: Int
        let messageCount: Int?

        var tokens: Int { input + output + cacheRead + cacheWrite }
    }

    let entries: [Entry]
}

// Shapes for `tokscale graph --no-spinner` JSON output (all clients).

struct GraphJSON: Decodable {
    // fields are var so SnapshotBuilder can fold merged-in clients
    // (AutoClaw, DevEco, T3, Antigravity) into the decoded payload
    struct Summary: Decodable {
        var totalTokens: Int
        var totalCost: Double? = nil
    }

    struct TokenBreakdown: Decodable {
        var input: Int
        var output: Int
        var cacheRead: Int
        var cacheWrite: Int
        var reasoning: Int

        var total: Int { input + output + cacheRead + cacheWrite + reasoning }
    }

    struct Totals: Decodable {
        var tokens: Int
        var messages: Int
        var cost: Double? = nil
    }

    struct ClientRow: Decodable {
        var client: String
        var modelId: String
        var providerId: String? = nil
        var tokens: TokenBreakdown
        var cost: Double? = nil

        init(client: String, modelId: String, providerId: String? = nil, tokens: TokenBreakdown, cost: Double? = nil) {
            self.client = client
            self.modelId = modelId
            self.providerId = providerId
            self.tokens = tokens
            self.cost = cost
        }

        /// Finite, non-negative USD cost reported by tokscale, or `nil` when unpriced.
        var validCostUSD: Double? {
            guard let cost, cost.isFinite, cost > 0 else { return nil }
            return cost
        }
    }

    struct Contribution: Decodable {
        let date: String
        var totals: Totals
        var clients: [ClientRow]
    }

    var summary: Summary
    var contributions: [Contribution]
}

struct Bucket {
    var tokens = 0
    var messages = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var reasoning = 0
    var estimatedCostUSD: Double = 0
    var pricedTokens = 0

    var unpricedTokens: Int { max(0, tokens - pricedTokens) }
    var hasEstimatedCost: Bool { estimatedCostUSD > 0.0001 }
    var hasPartialCostCoverage: Bool { hasEstimatedCost && pricedTokens < tokens }

    mutating func add(tokens: Int, input: Int, output: Int,
                      cacheRead: Int, reasoning: Int = 0,
                      estimatedCostUSD: Double = 0, pricedTokens: Int = 0) {
        self.tokens += tokens
        self.input += input
        self.output += output
        self.cacheRead += cacheRead
        self.reasoning += reasoning
        self.estimatedCostUSD += estimatedCostUSD
        self.pricedTokens += pricedTokens
    }

    /// Kind subtotals without tokens/messages — the day `Totals` add
    /// covers those, so the two together decompose a bucket exactly.
    mutating func addBreakdown(input: Int, output: Int, cacheRead: Int, reasoning: Int,
                               estimatedCostUSD: Double = 0, pricedTokens: Int = 0) {
        self.input += input
        self.output += output
        self.cacheRead += cacheRead
        self.reasoning += reasoning
        self.estimatedCostUSD += estimatedCostUSD
        self.pricedTokens += pricedTokens
    }
}

struct AgentModelRow: Identifiable {
    var id: String { model }
    let model: String
    let tokens: Int
    let input: Int
    let output: Int
    let cacheRead: Int
    let estimatedCostUSD: Double
    let pricedTokens: Int

    init(
        model: String,
        tokens: Int,
        input: Int,
        output: Int,
        cacheRead: Int,
        estimatedCostUSD: Double = 0,
        pricedTokens: Int = 0
    ) {
        self.model = model
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.estimatedCostUSD = estimatedCostUSD
        self.pricedTokens = pricedTokens
    }
}

struct AgentUsage: Identifiable {
    let id: String
    let today: Bucket
    let week: Bucket
    let month: Bucket
    let all: Bucket
    let models: [AgentModelRow]

    var isActiveToday: Bool { today.tokens > 0 }
}

/// One day's usage split by model, stacked in a fixed model order.
struct ModelSegment: Identifiable {
    var id: String { model }
    let model: String
    let tokens: Int
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let reasoning: Int
    let estimatedCostUSD: Double
    let pricedTokens: Int

    var hasEstimatedCost: Bool { estimatedCostUSD > 0.0001 }
    var hasPartialCostCoverage: Bool { hasEstimatedCost && pricedTokens < tokens }

    init(
        model: String,
        tokens: Int,
        input: Int,
        output: Int,
        cacheRead: Int,
        cacheWrite: Int,
        reasoning: Int,
        estimatedCostUSD: Double = 0,
        pricedTokens: Int = 0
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

    mutating func add(_ row: GraphJSON.ClientRow) {
        tokens += row.tokens.total
        input += row.tokens.input
        output += row.tokens.output
        cacheRead += row.tokens.cacheRead
        cacheWrite += row.tokens.cacheWrite
        reasoning += row.tokens.reasoning
        if let cost = row.validCostUSD {
            estimatedCostUSD += cost
            pricedTokens += row.tokens.total
        }
    }

    mutating func add(_ other: ModelAgg) {
        tokens += other.tokens
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
        reasoning += other.reasoning
        estimatedCostUSD += other.estimatedCostUSD
        pricedTokens += other.pricedTokens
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
            pricedTokens: pricedTokens
        )
    }
}

/// Time windows supported by the main dashboard cards.
enum TimePeriod: String, CaseIterable, Identifiable, Equatable {
    case day
    case week
    case month
    case year

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .day: return L("Day")
        case .week: return L("Week (tab)")
        case .month: return L("Month (tab)")
        case .year: return L("Year")
        }
    }

    var displayTitle: String {
        switch self {
        case .day: return L("Today")
        case .week: return L("This Week")
        case .month: return L("This Month")
        case .year: return L("This Year")
        }
    }

    var next: TimePeriod {
        switch self {
        case .day: return .week
        case .week: return .month
        case .month: return .year
        case .year: return .day
        }
    }

    static func fromEnv(_ raw: String?) -> TimePeriod {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "day", "today": return .day
        case "week": return .week
        case "month", "30d", "last30days", "recent": return .month
        case "year": return .year
        default: return .month
        }
    }
}

enum PeriodChartGranularity: Equatable {
    case singleDay
    case daily
}

/// Precomputed usage snapshot for a single `TimePeriod`.
struct PeriodSnapshot {
    let period: TimePeriod
    let offset: Int
    let granularity: PeriodChartGranularity
    let startKey: String
    let endKey: String
    let calendarStartDate: Date
    let calendarEndDate: Date
    let spanDays: Int
    let activeDays: Int
    let bucket: Bucket
    let previousTokens: Int
    let previousStartKey: String
    let previousEndKey: String
    let modelBars: [DayContribution]
    let agentBars: [DayContribution]
    let agentModelBars: [String: [DayContribution]]
    let modelTotals: [ModelSegment]
    let modelClients: [String: [String]]
    let agentTotals: [ModelSegment]
    let modelsByAgent: [String: [ModelSegment]]
    let subscriptionUsage: [SubscriptionSource: SubscriptionSourceUsage]
    let trackedSubscriptionTokens: Int

    init(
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
        subscriptionUsage: [SubscriptionSource: SubscriptionSourceUsage],
        trackedSubscriptionTokens: Int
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
        self.trackedSubscriptionTokens = trackedSubscriptionTokens
    }

    func subscription(_ source: SubscriptionSource) -> SubscriptionSourceUsage {
        subscriptionUsage[source] ?? SubscriptionSourceUsage.empty(source)
    }

    func modelBars(forAgent agentID: String) -> [DayContribution] {
        agentModelBars[agentID] ?? []
    }

    var deltaPercent: Double? {
        guard previousTokens > 0 else { return nil }
        return Double(bucket.tokens - previousTokens) / Double(previousTokens) * 100.0
    }

    var formattedDeltaPercent: String? {
        guard let pct = deltaPercent else { return nil }
        if bucket.tokens == previousTokens { return "0%" }
        let mag = abs(pct) < 1 ? "<1" : "\(Int(abs(pct).rounded()))"
        return "\(pct >= 0 ? "+" : "−")\(mag)%"
    }
}

extension PeriodSnapshot {
    var cacheWriteTokens: Int {
        modelTotals.reduce(0) { $0 + $1.cacheWrite }
    }

    var dailyAverageTokens: Int {
        guard activeDays > 0 else { return 0 }
        return bucket.tokens / activeDays
    }

    /// Highest positive-token day inside this period; ties favor the latest date.
    var peakDay: MaxDayInfo? {
        var best: MaxDayInfo?
        for day in modelBars where day.totalTokens > 0 {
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
        var best: MaxDayInfo?
        for day in modelBars(forAgent: agentID) where day.totalTokens > 0 {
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

    var estimatedCostUSD: Double { bucket.estimatedCostUSD }
    var pricedTokens: Int { bucket.pricedTokens }
    var unpricedTokens: Int { bucket.unpricedTokens }
    var hasEstimatedCost: Bool { bucket.hasEstimatedCost }
    var hasPartialCostCoverage: Bool { bucket.hasPartialCostCoverage }

    /// Count of active agents in this period whose tokens lack tokscale API pricing.
    var unpricedAgentCount: Int {
        agentTotals.filter { $0.tokens > 0 && $0.pricedTokens == 0 }.count
    }

    func estimatedCostUSD(forAgent agentID: String) -> Double {
        agentSegment(for: agentID)?.estimatedCostUSD ?? 0
    }
}

struct DayContribution: Identifiable {
    var id: String { date }
    let date: String
    let segments: [ModelSegment]
    let totalTokens: Int
}

struct MaxDayInfo: Equatable {
    let date: String
    let tokens: Int
}

struct NormalizedClientRow {
    let client: String
    let canonicalModel: String
    let rawModelId: String
    let providerId: String?
    let tokens: GraphJSON.TokenBreakdown
    let cost: Double?

    init(
        client: String,
        canonicalModel: String,
        rawModelId: String,
        providerId: String?,
        tokens: GraphJSON.TokenBreakdown,
        cost: Double? = nil
    ) {
        self.client = client
        self.canonicalModel = canonicalModel
        self.rawModelId = rawModelId
        self.providerId = providerId
        self.tokens = tokens
        self.cost = cost
    }

    var asClientRow: GraphJSON.ClientRow {
        GraphJSON.ClientRow(
            client: client,
            modelId: rawModelId,
            providerId: providerId,
            tokens: tokens,
            cost: cost
        )
    }
}

struct NormalizedDay {
    let date: String
    let totals: GraphJSON.Totals
    let rows: [NormalizedClientRow]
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

struct UsageSnapshot {
    let generatedAt: Date
    let calendar: Calendar
    let agents: [AgentUsage]
    let agentByID: [String: AgentUsage]
    let recentDays: [DayContribution]
    let modelTotals: [ModelSegment]
    let modelClients: [String: [String]]
    let agentRecentDays: [DayContribution]
    let agentTotals: [ModelSegment]
    let activeDays: Int
    let maxDay: MaxDayInfo?
    let today: Bucket
    let week: Bucket
    let month: Bucket
    let all: Bucket
    /// Precomputed multi-period breakdowns (day, natural week/month/year at offset 0).
    let periods: [TimePeriod: PeriodSnapshot]
    /// Normalized daily contributions powering arbitrary historical period queries.
    let dailyContributions: [NormalizedDay]
    /// calendar-month rollups over the full history, newest first
    /// (monthly export)
    let months: [MonthReport]
    /// same months rolled up per calendar year, newest first (yearly export)
    let years: [YearReport]
    private let historicalPeriodCache = HistoricalPeriodCache()

    var recent30DailyAverageTokens: Int {
        let active = recentDays.filter { $0.totalTokens > 0 }
        guard !active.isEmpty else { return 0 }
        return active.reduce(0) { $0 + $1.totalTokens } / active.count
    }

    var recent30PeakDay: MaxDayInfo? {
        var best: MaxDayInfo?
        for day in recentDays where day.totalTokens > 0 {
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

    func period(_ target: TimePeriod, offset: Int = 0) -> PeriodSnapshot {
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
            now: generatedAt,
            calendar: calendar
        )
        historicalPeriodCache.set(built, period: target, offset: clamped)
        return built
    }
}

enum SnapshotBuilder {
    static let recentDaysCount = 30
    static let autoclawID = "autoclaw"
    static let devecoID = "deveco"
    static let t3ID = "t3"
    static let antigravityID = AntigravityReader.clientID

    static func build(from json: GraphJSON, autoclaw: AutoClawSummary? = nil,
                      deveco: DevecoSummary? = nil, t3: T3Summary? = nil,
                      antigravity: AntigravitySummary? = nil,
                      now: Date = Date(),
                      calendar: Calendar = .current) -> UsageSnapshot {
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
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone

        let startOfToday = calendar.startOfDay(for: now)
        let todayKey = formatter.string(from: startOfToday)
        var weekCalendar = calendar
        weekCalendar.firstWeekday = 2 // Monday
        let weekInterval = weekCalendar.dateInterval(of: .weekOfYear, for: startOfToday)
        let weekStartDate = weekInterval?.start ?? weekCalendar.date(byAdding: .day, value: -6, to: startOfToday)!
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

            func add(_ row: GraphJSON.ClientRow, on date: String) {
                let tokens = row.tokens.total
                let rowCost = row.validCostUSD ?? 0
                let rowPriced = rowCost > 0 ? tokens : 0
                if date == todayKey {
                    today.add(tokens: tokens, input: row.tokens.input,
                              output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                              reasoning: row.tokens.reasoning,
                              estimatedCostUSD: rowCost, pricedTokens: rowPriced)
                    if let existing = models[row.modelId] {
                        models[row.modelId] = AgentModelRow(
                            model: existing.model,
                            tokens: existing.tokens + tokens,
                            input: existing.input + row.tokens.input,
                            output: existing.output + row.tokens.output,
                            cacheRead: existing.cacheRead + row.tokens.cacheRead,
                            estimatedCostUSD: existing.estimatedCostUSD + rowCost,
                            pricedTokens: existing.pricedTokens + rowPriced
                        )
                    } else {
                        models[row.modelId] = AgentModelRow(
                            model: row.modelId,
                            tokens: tokens,
                            input: row.tokens.input,
                            output: row.tokens.output,
                            cacheRead: row.tokens.cacheRead,
                            estimatedCostUSD: rowCost,
                            pricedTokens: rowPriced
                        )
                    }
                }
                if date >= weekStartKey && date <= todayKey {
                    week.add(tokens: tokens, input: row.tokens.input,
                             output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                             reasoning: row.tokens.reasoning,
                             estimatedCostUSD: rowCost, pricedTokens: rowPriced)
                }
                if date.hasPrefix(monthKey) {
                    month.add(tokens: tokens, input: row.tokens.input,
                              output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                              reasoning: row.tokens.reasoning,
                              estimatedCostUSD: rowCost, pricedTokens: rowPriced)
                }
                all.add(tokens: tokens, input: row.tokens.input,
                        output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                        reasoning: row.tokens.reasoning,
                        estimatedCostUSD: rowCost, pricedTokens: rowPriced)
            }
        }

        final class SubscriptionAccumulator {
            var bucket = Bucket()
            var agents: [String: ModelAgg] = [:]
            var models: [String: ModelAgg] = [:]
            var agentModels: [String: [String: Int]] = [:]

            func add(client: String, model: String, row: GraphJSON.ClientRow) {
                let rowCost = row.validCostUSD ?? 0
                let rowPriced = rowCost > 0 ? row.tokens.total : 0
                bucket.add(
                    tokens: row.tokens.total,
                    input: row.tokens.input,
                    output: row.tokens.output,
                    cacheRead: row.tokens.cacheRead,
                    reasoning: row.tokens.reasoning,
                    estimatedCostUSD: rowCost,
                    pricedTokens: rowPriced
                )
                agents[client, default: ModelAgg()].add(row)
                models[model, default: ModelAgg()].add(row)
                agentModels[client, default: [:]][model, default: 0] += row.tokens.total
            }

            func finalize(_ source: SubscriptionSource) -> SubscriptionSourceUsage {
                let agentList = agents
                    .sorted {
                        if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                        return $0.key < $1.key
                    }
                    .map { $0.value.segment(name: $0.key) }
                let modelList = models
                    .sorted {
                        if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                        return $0.key < $1.key
                    }
                    .map { $0.value.segment(name: $0.key) }
                let mappedAgentModels = agentModels.mapValues { modelMap in
                    modelMap
                        .sorted {
                            if $0.value != $1.value { return $0.value > $1.value }
                            return $0.key < $1.key
                        }
                        .map(\.key)
                }
                return SubscriptionSourceUsage(
                    source: source,
                    bucket: bucket,
                    agents: agentList,
                    models: modelList,
                    agentModels: mappedAgentModels
                )
            }
        }

        final class PeriodAccumulator {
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
            var subscriptions: [SubscriptionSource: SubscriptionAccumulator] = [:]

            init(period: TimePeriod, offset: Int, granularity: PeriodChartGranularity,
                 startKey: String, endKey: String,
                 calendarStartDate: Date, calendarEndDate: Date,
                 spanDays: Int, slotKeys: [String], prevStartKey: String, prevEndKey: String,
                 matcher: @escaping (String) -> Bool) {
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
                previousTokens += totals.tokens
            }

            func addDayTotals(_ totals: GraphJSON.Totals, on date: String, hadRowCost: Bool) {
                bucket.tokens += totals.tokens
                bucket.messages += totals.messages
                if !hadRowCost, let dayCost = totals.cost, dayCost.isFinite, dayCost > 0 {
                    bucket.estimatedCostUSD += dayCost
                    bucket.pricedTokens += totals.tokens
                }
                if totals.tokens > 0 {
                    activeDaySet.insert(date)
                }
            }

            func addRow(_ rawRow: GraphJSON.ClientRow, canonicalModel: String, on date: String) {
                let rowCost = rawRow.validCostUSD ?? 0
                let rowPriced = rowCost > 0 ? rawRow.tokens.total : 0
                bucket.addBreakdown(
                    input: rawRow.tokens.input,
                    output: rawRow.tokens.output,
                    cacheRead: rawRow.tokens.cacheRead,
                    reasoning: rawRow.tokens.reasoning,
                    estimatedCostUSD: rowCost,
                    pricedTokens: rowPriced
                )
                guard rawRow.tokens.total > 0 else { return }

                let slot = date
                let client = rawRow.client

                slotModels[slot, default: [:]][canonicalModel, default: ModelAgg()].add(rawRow)
                slotAgents[slot, default: [:]][client, default: ModelAgg()].add(rawRow)
                slotAgentModels[client, default: [:]][slot, default: [:]][canonicalModel, default: ModelAgg()].add(rawRow)

                modelTotals[canonicalModel, default: ModelAgg()].add(rawRow)
                modelClients[canonicalModel, default: []].insert(client)

                agentTotals[client, default: ModelAgg()].add(rawRow)
                agentModels[client, default: [:]][canonicalModel, default: ModelAgg()].add(rawRow)

                if let source = SubscriptionSource.classify(
                    client: client,
                    rawModelId: rawRow.modelId,
                    canonicalModelId: canonicalModel,
                    providerId: rawRow.providerId
                ) {
                    let subAcc = subscriptions[source] ?? SubscriptionAccumulator()
                    subAcc.add(client: client, model: canonicalModel, row: rawRow)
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
                        totalTokens: segments.reduce(0) { $0 + $1.tokens }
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
                        totalTokens: segments.reduce(0) { $0 + $1.tokens }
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
                            totalTokens: segments.reduce(0) { $0 + $1.tokens }
                        )
                    }
                }

                var finalSubs: [SubscriptionSource: SubscriptionSourceUsage] = [:]
                var trackedTokens = 0
                for source in SubscriptionSource.allCases {
                    let usage = subscriptions[source]?.finalize(source) ?? SubscriptionSourceUsage.empty(source)
                    finalSubs[source] = usage
                    trackedTokens += usage.bucket.tokens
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
                    subscriptionUsage: finalSubs,
                    trackedSubscriptionTokens: trackedTokens
                )
            }
        }

        func makePeriodAccumulator(_ target: TimePeriod, offset: Int) -> PeriodAccumulator {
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
                let pSlotKeys = (0..<7).map {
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
                let pSlotKeys = (1...effectiveSpan).map { String(format: "%@-%02d", pMonthKey, $0) }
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
                let pSlotKeys = (0..<effectiveSpan).map {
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

        let periodAccumulators: [PeriodAccumulator] = TimePeriod.allCases.map {
            makePeriodAccumulator($0, offset: 0)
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

        func accumulateMonth(_ row: GraphJSON.ClientRow, client: String, date: String) {
            let monthKey = String(date.prefix(7))
            var agent = monthAgents[monthKey, default: [:]][client] ?? MonthlyAgentAcc()
            agent.tokens += row.tokens.total
            agent.input += row.tokens.input
            agent.output += row.tokens.output
            agent.cacheRead += row.tokens.cacheRead
            agent.reasoning += row.tokens.reasoning
            agent.dayTokens[date, default: 0] += row.tokens.total
            var model = agent.models[row.modelId] ?? MonthlyModelAcc()
            model.tokens += row.tokens.total
            model.input += row.tokens.input
            model.output += row.tokens.output
            model.cacheRead += row.tokens.cacheRead
            model.cacheWrite += row.tokens.cacheWrite
            model.reasoning += row.tokens.reasoning
            model.days.insert(date)
            agent.models[row.modelId] = model
            monthAgents[monthKey, default: [:]][client] = agent
        }

        func add(_ totals: GraphJSON.Totals, to bucket: inout Bucket) {
            bucket.tokens += totals.tokens
            bucket.messages += totals.messages
        }

        var dailyContributions: [NormalizedDay] = []
        dailyContributions.reserveCapacity(json.contributions.count)

        for contribution in json.contributions.sorted(by: { $0.date < $1.date }) {
            let date = contribution.date
            all.messages += contribution.totals.messages
            if date == todayKey { today.messages += contribution.totals.messages }
            monthMessages[String(date.prefix(7)), default: 0] += contribution.totals.messages
            let matchingPeriods = periodAccumulators.filter { $0.includes(date) }
            var normalizedRows: [NormalizedClientRow] = []
            normalizedRows.reserveCapacity(contribution.clients.count)
            var dayHadRowCost = false

            for row in contribution.clients {
                let client = row.client
                let rowCost = row.validCostUSD ?? 0
                let rowPriced = rowCost > 0 ? row.tokens.total : 0
                if rowCost > 0 {
                    dayHadRowCost = true
                }
                if agents[client] == nil {
                    agents[client] = AgentAccumulator(
                        todayKey: todayKey, weekStartKey: weekStartKey, monthKey: monthKey
                    )
                }
                // aggregate under the canonical name so provider variants
                // (z-ai/glm-5.3-flash, gemini-3.8-flash-tiered, …) merge
                var namedRow = row
                namedRow.modelId = ModelName.canonical(row.modelId)
                normalizedRows.append(NormalizedClientRow(
                    client: client,
                    canonicalModel: namedRow.modelId,
                    rawModelId: row.modelId,
                    providerId: row.providerId,
                    tokens: row.tokens,
                    cost: row.cost
                ))
                // all.tokens is overwritten from json.summary below; the
                // in/out/cacheRead breakdown accumulates here per row and
                // sums to summary.totalTokens exactly (verified against the
                // live payload), so the three subtotals decompose the
                // displayed total. AutoClaw folds in via absorb() further down.
                all.input += row.tokens.input
                all.output += row.tokens.output
                all.cacheRead += row.tokens.cacheRead
                all.reasoning += row.tokens.reasoning
                all.estimatedCostUSD += rowCost
                all.pricedTokens += rowPriced
                agents[client]?.add(namedRow, on: date)
                accumulateMonth(namedRow, client: client, date: date)
                for pAcc in matchingPeriods {
                    pAcc.addRow(row, canonicalModel: namedRow.modelId, on: date)
                }
                if date == todayKey {
                    today.add(tokens: row.tokens.total, input: row.tokens.input,
                              output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                              reasoning: row.tokens.reasoning,
                              estimatedCostUSD: rowCost, pricedTokens: rowPriced)
                }
                // week/month kind subtotals accumulate per row: the day
                // `Totals` add below carries only tokens/messages, so
                // without this the footer's in/out/cache/reasoning would
                // count AutoClaw alone
                if date >= weekStartKey && date <= todayKey {
                    week.addBreakdown(input: row.tokens.input, output: row.tokens.output,
                                      cacheRead: row.tokens.cacheRead, reasoning: row.tokens.reasoning,
                                      estimatedCostUSD: rowCost, pricedTokens: rowPriced)
                }
                if date.hasPrefix(monthKey) && date <= todayKey {
                    month.addBreakdown(input: row.tokens.input, output: row.tokens.output,
                                       cacheRead: row.tokens.cacheRead, reasoning: row.tokens.reasoning,
                                       estimatedCostUSD: rowCost, pricedTokens: rowPriced)
                }
                if date >= recentStartKey && date <= todayKey {
                    dayModels[date, default: [:]][namedRow.modelId, default: ModelAgg()].add(namedRow)
                    modelClients[namedRow.modelId, default: []].insert(client)
                    dayAgents[date, default: [:]][client, default: ModelAgg()].add(namedRow)
                }
            }

            if !dayHadRowCost, let dayCost = contribution.totals.cost, dayCost.isFinite, dayCost > 0 {
                all.estimatedCostUSD += dayCost
                all.pricedTokens += contribution.totals.tokens
                if date == todayKey {
                    today.estimatedCostUSD += dayCost
                    today.pricedTokens += contribution.totals.tokens
                }
                if date >= weekStartKey && date <= todayKey {
                    week.estimatedCostUSD += dayCost
                    week.pricedTokens += contribution.totals.tokens
                }
                if date.hasPrefix(monthKey) && date <= todayKey {
                    month.estimatedCostUSD += dayCost
                    month.pricedTokens += contribution.totals.tokens
                }
            }

            if date >= weekStartKey && date <= todayKey { add(contribution.totals, to: &week) }
            if date.hasPrefix(monthKey) && date <= todayKey { add(contribution.totals, to: &month) }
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
            (antigravityID, antigravity?.daily),
        ] {
            guard let daily else { continue }
            for (date, models) in daily {
                let messages = models.values.reduce(0) { $0 + $1.messages }
                guard messages > 0 else { continue }
                let monthKey = String(date.prefix(7))
                guard var agent = monthAgents[monthKey]?[clientID] else { continue }
                agent.messages += messages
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
                totalTokens: segments.reduce(0) { $0 + $1.tokens }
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
                totalTokens: segments.reduce(0) { $0 + $1.tokens }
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
        let periods = Dictionary(uniqueKeysWithValues: periodAccumulators.map { ($0.period, $0.finalize()) })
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
            months: months,
            years: years
        )
    }

    /// Computes a `PeriodSnapshot` for any `(period, offset)` from normalized daily contributions.
    static func buildPeriodSnapshot(
        period: TimePeriod,
        offset: Int,
        days: [NormalizedDay],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> PeriodSnapshot {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone

        let startOfToday = calendar.startOfDay(for: now)
        var weekCalendar = calendar
        weekCalendar.firstWeekday = 2
        let weekInterval = weekCalendar.dateInterval(of: .weekOfYear, for: startOfToday)
        let currentWeekStart = weekInterval?.start ?? weekCalendar.date(byAdding: .day, value: -6, to: startOfToday)!
        let clampedOffset = min(0, offset)

        let granularity: PeriodChartGranularity
        let startKey: String
        let endKey: String
        let calendarStartDate: Date
        let calendarEndDate: Date
        let spanDays: Int
        let slotKeys: [String]
        let prevStartKey: String
        let prevEndKey: String
        let effectiveEndKey: String

        switch period {
        case .day:
            let targetDate = calendar.date(byAdding: .day, value: clampedOffset, to: startOfToday)!
            let targetKey = formatter.string(from: targetDate)
            let prevKey = formatter.string(from: calendar.date(byAdding: .day, value: -1, to: targetDate)!)
            granularity = .singleDay
            startKey = targetKey
            endKey = targetKey
            calendarStartDate = targetDate
            calendarEndDate = targetDate
            spanDays = 1
            slotKeys = [targetKey]
            prevStartKey = prevKey
            prevEndKey = prevKey
            effectiveEndKey = targetKey
        case .week:
            let pWeekStart = weekCalendar.date(byAdding: .day, value: clampedOffset * 7, to: currentWeekStart)!
            let pWeekEnd = weekCalendar.date(byAdding: .day, value: 6, to: pWeekStart)!
            granularity = .daily
            startKey = formatter.string(from: pWeekStart)
            endKey = formatter.string(from: pWeekEnd)
            calendarStartDate = pWeekStart
            calendarEndDate = pWeekEnd
            slotKeys = (0..<7).map {
                formatter.string(from: weekCalendar.date(byAdding: .day, value: $0, to: pWeekStart)!)
            }
            let effectiveEndDate = (clampedOffset == 0) ? startOfToday : pWeekEnd
            effectiveEndKey = formatter.string(from: effectiveEndDate)
            spanDays = (clampedOffset == 0)
                ? max(1, (weekCalendar.dateComponents([.day], from: pWeekStart, to: startOfToday).day ?? 0) + 1)
                : 7
            let prevStart = weekCalendar.date(byAdding: .day, value: -7, to: pWeekStart)!
            let prevEnd = (clampedOffset == 0)
                ? weekCalendar.date(byAdding: .day, value: -7, to: startOfToday)!
                : weekCalendar.date(byAdding: .day, value: -1, to: pWeekStart)!
            prevStartKey = formatter.string(from: prevStart)
            prevEndKey = formatter.string(from: prevEnd)
        case .month:
            let currentMonthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: startOfToday))!
            let pMonthStart = calendar.date(byAdding: .month, value: clampedOffset, to: currentMonthStart)!
            let pMonthDays = calendar.range(of: .day, in: .month, for: pMonthStart)?.count ?? 30
            let pMonthEnd = calendar.date(byAdding: .day, value: pMonthDays - 1, to: pMonthStart)!
            let pStartKey = formatter.string(from: pMonthStart)
            let pMonthKey = String(pStartKey.prefix(7))
            let dayOfMonth = max(1, calendar.component(.day, from: now))
            let effectiveSpan = (clampedOffset == 0) ? min(dayOfMonth, pMonthDays) : pMonthDays
            let effectiveEndDate = (clampedOffset == 0) ? startOfToday : pMonthEnd
            let effEndKey = formatter.string(from: effectiveEndDate)
            let prevMonthStart = calendar.date(byAdding: .month, value: -1, to: pMonthStart)!
            let prevMonthDays = calendar.range(of: .day, in: .month, for: prevMonthStart)?.count ?? 30
            let prevEndDays = (clampedOffset == 0) ? min(dayOfMonth, prevMonthDays) : prevMonthDays
            let prevMonthEnd = calendar.date(byAdding: .day, value: prevEndDays - 1, to: prevMonthStart)!
            granularity = .daily
            startKey = pStartKey
            endKey = effEndKey
            calendarStartDate = pMonthStart
            calendarEndDate = pMonthEnd
            spanDays = effectiveSpan
            slotKeys = (1...effectiveSpan).map { String(format: "%@-%02d", pMonthKey, $0) }
            prevStartKey = formatter.string(from: prevMonthStart)
            prevEndKey = formatter.string(from: prevMonthEnd)
            effectiveEndKey = effEndKey
        case .year:
            let currentYear = calendar.component(.year, from: startOfToday)
            let targetYear = currentYear + clampedOffset
            let pYearStart = calendar.date(from: DateComponents(year: targetYear, month: 1, day: 1))!
            let pYearDays = calendar.range(of: .day, in: .year, for: pYearStart)?.count ?? 365
            let pYearEnd = calendar.date(byAdding: .day, value: pYearDays - 1, to: pYearStart)!
            let dayOfYear = max(1, calendar.ordinality(of: .day, in: .year, for: startOfToday) ?? 1)
            let effectiveSpan = (clampedOffset == 0) ? min(dayOfYear, pYearDays) : pYearDays
            let effectiveEndDate = (clampedOffset == 0) ? startOfToday : pYearEnd
            let effEndKey = formatter.string(from: effectiveEndDate)
            let prevYearStart = calendar.date(from: DateComponents(year: targetYear - 1, month: 1, day: 1))!
            let prevYearDays = calendar.range(of: .day, in: .year, for: prevYearStart)?.count ?? 365
            let prevEndDays = (clampedOffset == 0) ? min(dayOfYear, prevYearDays) : prevYearDays
            let prevYearEnd = calendar.date(byAdding: .day, value: prevEndDays - 1, to: prevYearStart)!
            granularity = .daily
            startKey = formatter.string(from: pYearStart)
            endKey = effEndKey
            calendarStartDate = pYearStart
            calendarEndDate = pYearEnd
            spanDays = effectiveSpan
            slotKeys = (0..<effectiveSpan).map {
                formatter.string(from: calendar.date(byAdding: .day, value: $0, to: pYearStart)!)
            }
            prevStartKey = formatter.string(from: prevYearStart)
            prevEndKey = formatter.string(from: prevYearEnd)
            effectiveEndKey = effEndKey
        }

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
        var subBuckets: [SubscriptionSource: Bucket] = [:]
        var subAgents: [SubscriptionSource: [String: ModelAgg]] = [:]
        var subModels: [SubscriptionSource: [String: ModelAgg]] = [:]
        var subAgentModels: [SubscriptionSource: [String: [String: Int]]] = [:]

        for day in days {
            let date = day.date
            if date >= prevStartKey && date <= prevEndKey {
                previousTokens += day.totals.tokens
            }
            guard date >= startKey && date <= effectiveEndKey else { continue }
            bucket.tokens += day.totals.tokens
            bucket.messages += day.totals.messages
            if day.totals.tokens > 0 {
                activeDaySet.insert(date)
            }
            var dayHadRowCost = false
            for row in day.rows {
                let rawRow = row.asClientRow
                let rowCost = rawRow.validCostUSD ?? 0
                let rowPriced = rowCost > 0 ? rawRow.tokens.total : 0
                if rowCost > 0 {
                    dayHadRowCost = true
                }
                bucket.addBreakdown(
                    input: rawRow.tokens.input,
                    output: rawRow.tokens.output,
                    cacheRead: rawRow.tokens.cacheRead,
                    reasoning: rawRow.tokens.reasoning,
                    estimatedCostUSD: rowCost,
                    pricedTokens: rowPriced
                )
                guard rawRow.tokens.total > 0 else { continue }
                let client = row.client
                let canonicalModel = row.canonicalModel
                slotModels[date, default: [:]][canonicalModel, default: ModelAgg()].add(rawRow)
                slotAgents[date, default: [:]][client, default: ModelAgg()].add(rawRow)
                slotAgentModels[client, default: [:]][date, default: [:]][canonicalModel, default: ModelAgg()].add(rawRow)
                modelTotals[canonicalModel, default: ModelAgg()].add(rawRow)
                modelClients[canonicalModel, default: []].insert(client)
                agentTotals[client, default: ModelAgg()].add(rawRow)
                agentModels[client, default: [:]][canonicalModel, default: ModelAgg()].add(rawRow)

                if let source = SubscriptionSource.classify(
                    client: client,
                    rawModelId: row.rawModelId,
                    canonicalModelId: canonicalModel,
                    providerId: row.providerId
                ) {
                    subBuckets[source, default: Bucket()].add(
                        tokens: rawRow.tokens.total,
                        input: rawRow.tokens.input,
                        output: rawRow.tokens.output,
                        cacheRead: rawRow.tokens.cacheRead,
                        reasoning: rawRow.tokens.reasoning,
                        estimatedCostUSD: rowCost,
                        pricedTokens: rowPriced
                    )
                    subAgents[source, default: [:]][client, default: ModelAgg()].add(rawRow)
                    subModels[source, default: [:]][canonicalModel, default: ModelAgg()].add(rawRow)
                    subAgentModels[source, default: [:]][client, default: [:]][canonicalModel, default: 0] += rawRow.tokens.total
                }
            }
            if !dayHadRowCost, let dayCost = day.totals.cost, dayCost.isFinite, dayCost > 0 {
                bucket.estimatedCostUSD += dayCost
                bucket.pricedTokens += day.totals.tokens
            }
        }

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
            let segments = modelOrder.compactMap { byModel[$0]?.segment(name: $0) }
            return DayContribution(
                date: slot,
                segments: segments,
                totalTokens: segments.reduce(0) { $0 + $1.tokens }
            )
        }

        let agentBars = slotKeys.map { slot -> DayContribution in
            let byAgent = slotAgents[slot] ?? [:]
            let segments = agentOrder.compactMap { byAgent[$0]?.segment(name: $0) }
            return DayContribution(
                date: slot,
                segments: segments,
                totalTokens: segments.reduce(0) { $0 + $1.tokens }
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
                let segments = order.compactMap { byModel[$0]?.segment(name: $0) }
                return DayContribution(
                    date: slot,
                    segments: segments,
                    totalTokens: segments.reduce(0) { $0 + $1.tokens }
                )
            }
        }

        var finalSubs: [SubscriptionSource: SubscriptionSourceUsage] = [:]
        var trackedTokens = 0
        for source in SubscriptionSource.allCases {
            if let b = subBuckets[source] {
                let sAgents = (subAgents[source] ?? [:]).sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }.map { $0.value.segment(name: $0.key) }
                let sModels = (subModels[source] ?? [:]).sorted {
                    if $0.value.tokens != $1.value.tokens { return $0.value.tokens > $1.value.tokens }
                    return $0.key < $1.key
                }.map { $0.value.segment(name: $0.key) }
                let sAgentModels = (subAgentModels[source] ?? [:]).mapValues { modelMap in
                    modelMap.sorted {
                        if $0.value != $1.value { return $0.value > $1.value }
                        return $0.key < $1.key
                    }.map(\.key)
                }
                let usage = SubscriptionSourceUsage(
                    source: source,
                    bucket: b,
                    agents: sAgents,
                    models: sModels,
                    agentModels: sAgentModels
                )
                finalSubs[source] = usage
                trackedTokens += usage.bucket.tokens
            } else {
                finalSubs[source] = SubscriptionSourceUsage.empty(source)
            }
        }

        return PeriodSnapshot(
            period: period,
            offset: clampedOffset,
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
            subscriptionUsage: finalSubs,
            trackedSubscriptionTokens: trackedTokens
        )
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
                                      into json: inout GraphJSON) {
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
                dayTokens += usage.tokens
            }
            guard dayTokens > 0 else { continue }
            let totals = GraphJSON.Totals(
                tokens: dayTokens,
                messages: models.values.reduce(0) { $0 + $1.messages }
            )
            totalTokens += dayTokens
            if let index = indexByDate[date] {
                json.contributions[index].clients.append(contentsOf: rows)
                json.contributions[index].totals.tokens += totals.tokens
                json.contributions[index].totals.messages += totals.messages
            } else {
                indexByDate[date] = json.contributions.count
                json.contributions.append(
                    GraphJSON.Contribution(date: date, totals: totals, clients: rows)
                )
            }
        }
        json.summary.totalTokens += totalTokens
    }
}
