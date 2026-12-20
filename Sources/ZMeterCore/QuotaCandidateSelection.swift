import Foundation

/// Normalized quota window category shared across usage parsers.
enum QuotaWindowKind: Int, Equatable, Sendable {
    case session = 0
    case weekly = 1
    case other = 2
}

/// Normalized text inputs used to compute a quota candidate's primary ranking score.
struct QuotaScoringInput: Equatable, Sendable {
    let id: String
    let labelOrGroup: String
    let modelFamily: String

    init(id: String = "", labelOrGroup: String = "", modelFamily: String = "") {
        self.id = id
        self.labelOrGroup = labelOrGroup
        self.modelFamily = modelFamily
    }
}

/// Scored quota metric candidate produced by a usage parser before deduplication and selection.
struct QuotaCandidate: Equatable, Sendable {
    let metric: QuotaMetricItem
    let kind: QuotaWindowKind
    let primaryScore: Int
    let dedupKey: String
}

/// Parser-specific configuration for window classification, scoring, and deduplication.
struct QuotaParsingPolicy: Equatable, Sendable {
    enum GeminiMatchRule: Equatable, Sendable {
        /// Matches exact `label == "gemini"`, exact `modelFamily == "gemini"`,
        /// or `id` containing `"gemini-5h"` or `"gemini-weekly"`.
        case exactLabelOrWindowID
        /// Matches `"gemini"` as a substring in `id` or `groupName`.
        case substringInIDOrGroup
    }

    enum SecondaryPenaltyMode: Equatable, Sendable {
        /// Subtracts 50 for every matching secondary keyword.
        case stacking
        /// Subtracts 50 at most once if any secondary keyword matches.
        case single
    }

    enum DeduplicationStrategy: Equatable, Sendable {
        /// Preserves input order and deduplicates by each candidate's `dedupKey`.
        case inputOrderByDedupKey
        /// Sorts by `primaryScore` descending then `QuotaWindowKind.rawValue` ascending,
        /// then deduplicates by lowercased metric label.
        case scoreDescendingThenKindByLabel
    }

    let sessionKeywords: [String]
    let weeklyKeywords: [String]
    let useDurationFallback: Bool
    let geminiMatchRule: GeminiMatchRule
    let applyDefaultIDBonus: Bool
    let secondaryKeywords: [String]
    let secondaryPenaltyMode: SecondaryPenaltyMode
    let deduplicationStrategy: DeduplicationStrategy

    static let omp = QuotaParsingPolicy(
        sessionKeywords: ["5h", "5-hour", "5 hour", "session"],
        weeklyKeywords: ["7d", "7-day", "7 day", "weekly", "week"],
        useDurationFallback: true,
        geminiMatchRule: .exactLabelOrWindowID,
        applyDefaultIDBonus: true,
        secondaryKeywords: QuotaCandidateEngine.secondaryKeywords,
        secondaryPenaltyMode: .stacking,
        deduplicationStrategy: .inputOrderByDedupKey
    )

    static let agy = QuotaParsingPolicy(
        sessionKeywords: ["5h", "5-hour", "5 hour", "five hour", "session"],
        weeklyKeywords: ["weekly", "week", "7d", "7-day"],
        useDurationFallback: false,
        geminiMatchRule: .substringInIDOrGroup,
        applyDefaultIDBonus: false,
        secondaryKeywords: QuotaCandidateEngine.secondaryKeywords,
        secondaryPenaltyMode: .single,
        deduplicationStrategy: .scoreDescendingThenKindByLabel
    )
}

/// Shared internal engine for quota window classification, scoring, deduplication, and assembly.
enum QuotaCandidateEngine {
    static let secondaryKeywords: [String] = [
        "argon", "3p", "shared", "claude", "gpt", "openai", "anthropic"
    ]

    private static let sessionDurationMinMs: Double = 14_400_000
    private static let sessionDurationMaxMs: Double = 21_600_000
    private static let weeklyDurationMinMs: Double = 518_400_000
    private static let weeklyDurationMaxMs: Double = 691_200_000

    static func classifyWindow(
        tokens: [String?],
        durationMs: Double? = nil,
        policy: QuotaParsingPolicy
    ) -> QuotaWindowKind {
        let loweredTokens = tokens.compactMap { $0?.lowercased() }
        for text in loweredTokens {
            if policy.sessionKeywords.contains(where: { text.contains($0) }) {
                return .session
            }
            if policy.weeklyKeywords.contains(where: { text.contains($0) }) {
                return .weekly
            }
        }
        if policy.useDurationFallback, let duration = durationMs {
            if duration >= sessionDurationMinMs, duration <= sessionDurationMaxMs {
                return .session
            }
            if duration >= weeklyDurationMinMs, duration <= weeklyDurationMaxMs {
                return .weekly
            }
        }
        return .other
    }

    static func resolveWindowDuration(durationMs: Double? = nil, kind: QuotaWindowKind) -> TimeInterval? {
        let rawDuration = durationMs.map { $0 / 1000.0 }
        if let sanitized = QuotaWindowDuration.sanitized(rawDuration) {
            return sanitized
        }
        switch kind {
        case .session:
            return QuotaWindowDuration.session
        case .weekly:
            return QuotaWindowDuration.weekly
        case .other:
            return nil
        }
    }

    static func primaryScore(
        input: QuotaScoringInput,
        kind: QuotaWindowKind,
        policy: QuotaParsingPolicy
    ) -> Int {
        var score = 100
        let id = input.id.lowercased()
        let labelOrGroup = input.labelOrGroup.lowercased()
        let family = input.modelFamily.lowercased()

        if matchesGemini(id: id, labelOrGroup: labelOrGroup, family: family, rule: policy.geminiMatchRule) {
            score += 40
        }
        if policy.applyDefaultIDBonus, id.contains(":default:") {
            score += 15
        }
        score -= secondaryPenalty(id: id, labelOrGroup: labelOrGroup, policy: policy)
        if kind != .other {
            score += 10
        }
        return score
    }

    private static func matchesGemini(
        id: String,
        labelOrGroup: String,
        family: String,
        rule: QuotaParsingPolicy.GeminiMatchRule
    ) -> Bool {
        switch rule {
        case .exactLabelOrWindowID:
            labelOrGroup == "gemini"
                || id.contains("gemini-5h")
                || id.contains("gemini-weekly")
                || family == "gemini"
        case .substringInIDOrGroup:
            id.contains("gemini") || labelOrGroup.contains("gemini")
        }
    }

    private static func secondaryPenalty(
        id: String,
        labelOrGroup: String,
        policy: QuotaParsingPolicy
    ) -> Int {
        switch policy.secondaryPenaltyMode {
        case .stacking:
            return policy.secondaryKeywords.reduce(0) { total, keyword in
                id.contains(keyword) || labelOrGroup.contains(keyword) ? total + 50 : total
            }
        case .single:
            let hasSecondary = policy.secondaryKeywords.contains { keyword in
                id.contains(keyword) || labelOrGroup.contains(keyword)
            }
            return hasSecondary ? 50 : 0
        }
    }

    static func deduplicate(_ candidates: [QuotaCandidate], policy: QuotaParsingPolicy) -> [QuotaCandidate] {
        switch policy.deduplicationStrategy {
        case .inputOrderByDedupKey:
            var seenKeys = Set<String>()
            var deduped: [QuotaCandidate] = []
            for candidate in candidates {
                if seenKeys.insert(candidate.dedupKey).inserted {
                    deduped.append(candidate)
                }
            }
            return deduped

        case .scoreDescendingThenKindByLabel:
            let ordered = candidates.sorted { lhs, rhs in
                if lhs.primaryScore != rhs.primaryScore {
                    return lhs.primaryScore > rhs.primaryScore
                }
                return lhs.kind.rawValue < rhs.kind.rawValue
            }
            var seenLabels = Set<String>()
            var deduped: [QuotaCandidate] = []
            for candidate in ordered {
                let key = candidate.metric.label.lowercased()
                if seenLabels.insert(key).inserted {
                    deduped.append(candidate)
                }
            }
            return deduped
        }
    }

    static func assembleQuota(
        provider: String,
        canonicalKey: String,
        plan: String,
        candidates: [QuotaCandidate],
        policy: QuotaParsingPolicy
    ) -> ProviderQuota? {
        let deduped = deduplicate(candidates, policy: policy)
        guard !deduped.isEmpty else { return nil }

        let session = deduped
            .filter { $0.kind == .session && $0.metric.remainingPercent != nil }
            .max { $0.primaryScore < $1.primaryScore }
        let weekly = deduped
            .filter { $0.kind == .weekly && $0.metric.remainingPercent != nil }
            .max { $0.primaryScore < $1.primaryScore }

        return ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            plan: plan,
            sessionRemainingPercent: session?.metric.remainingPercent,
            sessionResetsAt: session?.metric.resetsAt,
            sessionWindowDuration: session?.metric.windowDuration,
            weeklyRemainingPercent: weekly?.metric.remainingPercent,
            weeklyResetsAt: weekly?.metric.resetsAt,
            weeklyWindowDuration: weekly?.metric.windowDuration,
            metrics: deduped.map(\.metric)
        )
    }
}
