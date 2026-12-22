import SwiftUI
import ZMeterCore

/// Cache key for memoized `[TreemapItem]` arrays so hover/pin transitions
/// skip `ModelColor.assign`, `ModelVendor.resolve`, and tooltip formatting.
struct TreemapItemCacheKey: Equatable {
    enum Kind: Equatable {
        case modelUsage
        case agentUsage
    }

    let kind: Kind
    let snapshotGeneratedAt: Date
    let period: TimePeriod
    let offset: Int
    let prefersChinese: Bool
    let activeAgent: String?
    let visibleAgentIDs: [String]
}

/// Memoized `[TreemapItem]` payload paired with a stable revision token for `TreemapCacheKey`.
struct MemoizedTreemapItems {
    let items: [TreemapItem]
    let revision: TreemapItemsRevision
    let totalTokens: Int
}

/// Reference-type cache owned by isolated treemap section views via `@StateObject`.
/// Holds no `@Published` properties so reading/updating during `body` never
/// triggers recursive SwiftUI state-mutation warnings.
final class TreemapItemCache: ObservableObject {
    private let cacheID = UUID()
    private let colorAssigner: ([String]) -> [String: Color]

    private(set) var cachedKey: TreemapItemCacheKey?
    private(set) var cachedResult: MemoizedTreemapItems?
    private(set) var recomputationCount: Int = 0

    init(colorAssigner: @escaping ([String]) -> [String: Color] = ModelColor.assign) {
        self.colorAssigner = colorAssigner
    }

    func modelItems(
        snapshotGeneratedAt: Date,
        period: PeriodSnapshot,
        chinese: Bool = prefersChinese
    ) -> MemoizedTreemapItems {
        let key = TreemapItemCacheKey(
            kind: .modelUsage,
            snapshotGeneratedAt: snapshotGeneratedAt,
            period: period.period,
            offset: period.offset,
            prefersChinese: chinese,
            activeAgent: nil,
            visibleAgentIDs: []
        )
        if cachedKey == key, let cachedResult {
            return cachedResult
        }

        recomputationCount += 1
        let items = buildModelItems(period: period, chinese: chinese)
        let result = MemoizedTreemapItems(
            items: items,
            revision: TreemapItemsRevision(cacheID: cacheID, generation: recomputationCount),
            totalTokens: period.bucket.tokens
        )
        cachedKey = key
        cachedResult = result
        return result
    }

    func agentItems(
        snapshotGeneratedAt: Date,
        period: PeriodSnapshot,
        agentTotals: [ModelSegment],
        activeAgent: String?,
        chinese: Bool = prefersChinese
    ) -> MemoizedTreemapItems {
        let key = TreemapItemCacheKey(
            kind: .agentUsage,
            snapshotGeneratedAt: snapshotGeneratedAt,
            period: period.period,
            offset: period.offset,
            prefersChinese: chinese,
            activeAgent: activeAgent,
            visibleAgentIDs: agentTotals.map(\.model)
        )
        if cachedKey == key, let cachedResult {
            return cachedResult
        }

        recomputationCount += 1
        let items: [TreemapItem]
        let total: Int
        if let agent = activeAgent {
            let models = period.modelsByAgent[agent] ?? period.modelTotals
            let built = buildFilteredAgentItems(agent: agent, models: models, chinese: chinese)
            items = built.items
            total = built.total
        } else {
            let built = buildUnfilteredAgentItems(period: period, agentTotals: agentTotals, chinese: chinese)
            items = built.items
            total = built.total
        }
        let result = MemoizedTreemapItems(
            items: items,
            revision: TreemapItemsRevision(cacheID: cacheID, generation: recomputationCount),
            totalTokens: total
        )
        cachedKey = key
        cachedResult = result
        return result
    }

    private func buildModelItems(period: PeriodSnapshot, chinese: Bool) -> [TreemapItem] {
        let modelColors = colorAssigner(period.modelTotals.map(\.model))
        return period.modelTotals.map { seg in
            TreemapItem(
                id: seg.model,
                label: seg.model,
                tokens: seg.tokens,
                color: modelColors[seg.model] ?? ModelColor.color(for: seg.model),
                iconClientID: ModelColor.iconClientID(for: seg.model),
                detail: DashboardView.modelClientDetail(
                    clients: period.modelClients[seg.model] ?? [],
                    chinese: chinese
                ),
                tooltip: DashboardView.modelTileTooltip(
                    seg,
                    clients: period.modelClients[seg.model] ?? [],
                    totalTokens: period.bucket.tokens,
                    chinese: chinese
                ),
                breakdown: TreemapTokenBreakdown(segment: seg)
            )
        }
    }

    private func buildFilteredAgentItems(
        agent: String,
        models: [ModelSegment],
        chinese: Bool
    ) -> (items: [TreemapItem], total: Int) {
        let modelColors = colorAssigner(models.map(\.model))
        let total = models.reduce(0) { $0 + $1.tokens }
        let items = models.map { seg in
            let detail: String? = if seg.cacheRead > 0 {
                "\(L("cache", chinese: chinese)) \(DashboardView.shareText(seg.cacheRead, of: seg.tokens))"
            } else if seg.output > 0 {
                "\(L("out", chinese: chinese)) \(DashboardView.shareText(seg.output, of: seg.tokens))"
            } else {
                nil
            }
            return TreemapItem(
                id: seg.model,
                label: seg.model,
                tokens: seg.tokens,
                color: modelColors[seg.model] ?? ModelColor.color(for: seg.model),
                iconClientID: ModelColor.iconClientID(for: seg.model),
                detail: detail,
                tooltip: DashboardView.modelTileTooltip(
                    seg,
                    clients: [agent],
                    totalTokens: total,
                    chinese: chinese
                )
            )
        }
        return (items, total)
    }

    private func buildUnfilteredAgentItems(
        period: PeriodSnapshot,
        agentTotals: [ModelSegment],
        chinese: Bool
    ) -> (items: [TreemapItem], total: Int) {
        let total = agentTotals.reduce(0) { $0 + $1.tokens }
        let items = agentTotals.map { seg in
            let topModels = period.modelsByAgent[seg.model] ?? []
            let detail: String? = {
                guard let first = topModels.first else { return nil }
                if topModels.count == 1 { return first.model }
                return "\(first.model) · +\(topModels.count - 1)"
            }()
            return TreemapItem(
                id: seg.model,
                label: AgentStyle.displayName(for: seg.model),
                shortLabel: AgentStyle.shortName(for: seg.model),
                tokens: seg.tokens,
                color: AgentStyle.color(for: seg.model),
                iconClientID: seg.model,
                detail: detail,
                tooltip: DashboardView.agentTileTooltip(
                    seg,
                    topModels: topModels,
                    totalTokens: total,
                    chinese: chinese
                )
            )
        }
        return (items, total)
    }
}
