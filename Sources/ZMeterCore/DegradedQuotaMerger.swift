import Foundation

/// Pure, Foundation-only merger for degraded quota fetches that retains
/// non-overlapping cached quotas whenever one or more quota sources fail.
public struct DegradedQuotaMerger: Sendable {
    public struct MergeResult: Equatable, Sendable {
        public let quotas: [ProviderQuota]
        public let quotaUpdatedAt: Date?
        public let isStale: Bool

        public init(
            quotas: [ProviderQuota],
            quotaUpdatedAt: Date?,
            isStale: Bool
        ) {
            self.quotas = quotas
            self.quotaUpdatedAt = quotaUpdatedAt
            self.isStale = isStale
        }
    }

    public init() {}

    /// Inspects `payload.sourceHealth` for `.failed` entries and merges live
    /// `payload.quotas` with non-overlapping cached quotas by `canonicalKey`.
    /// When a degraded payload has empty quotas, existing cached quotas are
    /// retained rather than overwritten.
    public static func merge(
        payload: QuotaFetchResult,
        cachedQuotas: [ProviderQuota],
        cachedUpdatedAt: Date?,
        now: Date
    ) -> MergeResult {
        let hasFailures = payload.sourceHealth.contains { $0.status == .failed }
        guard hasFailures else {
            return MergeResult(
                quotas: payload.quotas,
                quotaUpdatedAt: now,
                isStale: false
            )
        }

        let mergedQuotas: [ProviderQuota]
        if payload.quotas.isEmpty {
            mergedQuotas = cachedQuotas
        } else {
            let liveKeys = Set(payload.quotas.map(\.canonicalKey))
            let retained = cachedQuotas.filter { !liveKeys.contains($0.canonicalKey) }
            mergedQuotas = payload.quotas + retained
        }

        return MergeResult(
            quotas: mergedQuotas,
            quotaUpdatedAt: cachedUpdatedAt,
            isStale: true
        )
    }
}
