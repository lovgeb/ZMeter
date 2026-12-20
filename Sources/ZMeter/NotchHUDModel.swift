import Foundation
import ZMeterCore

/// Prioritized compact display state for the Notch Live Activity HUD.
enum NotchHUDPriorityState: Equatable, Sendable {
    case quotaLow(providerName: String, displayedPercent: Int, isCritical: Bool)
    case agentsWorking(count: Int)
    case quotaGlance(providerName: String, displayedPercent: Int)
    case idle
}

struct NotchHUDAgentRow: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let topModel: String?
    let tokenSummary: String
}

struct NotchHUDQuotaRow: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let remainingPercent: Double
    let displayedPercent: Int
    let percentCaption: String
    let isLow: Bool
    let isCritical: Bool
    let accentIndex: Int
}

/// Immutable telemetry snapshot rendered by the Notch Live Activity HUD.
struct NotchHUDSnapshot: Equatable, Sendable {
    static let maxAgents = 3
    static let maxQuotas = 3
    static let criticalThresholdPercent: Double = 5.0

    let priorityState: NotchHUDPriorityState
    let activeAgentCount: Int
    let agents: [NotchHUDAgentRow]
    let quotas: [NotchHUDQuotaRow]
    let primaryQuotaRemainingPercent: Double?
    let primaryQuotaDisplayedPercent: Int?
    let primaryQuotaIsLow: Bool
    let primaryQuotaIsCritical: Bool
    let isQuotaStale: Bool
    let shouldAutoHide: Bool
    let quotaOrientation: StatusBarQuotaOrientation

    static let empty = NotchHUDSnapshot(
        priorityState: .idle,
        activeAgentCount: 0,
        agents: [],
        quotas: [],
        primaryQuotaRemainingPercent: nil,
        primaryQuotaDisplayedPercent: nil,
        primaryQuotaIsLow: false,
        primaryQuotaIsCritical: false,
        isQuotaStale: false,
        shouldAutoHide: false,
        quotaOrientation: .remaining
    )

    static func build(
        liveAgents: [LiveAgent],
        statusBarQuotas: [ProviderQuota],
        activeQuotas: [ProviderQuota]? = nil,
        settings: QuotaDisplaySettings,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        chinese: Bool = prefersChinese
    ) -> NotchHUDSnapshot {
        let trackedQuotas = activeQuotas ?? statusBarQuotas
        let threshold = Double(QuotaDisplaySettings.sanitizeThreshold(settings.lowThresholdPercent))
        let orientation = settings.quotaOrientation
        let agentRows = buildAgentRows(from: liveAgents, chinese: chinese)
        let quotaRows = buildQuotaRows(
            from: trackedQuotas,
            threshold: threshold,
            orientation: orientation,
            chinese: chinese
        )

        let lowestCandidate = lowestQuotaWindow(in: trackedQuotas)
        let primaryWindow = primaryQuotaWindow(in: statusBarQuotas.isEmpty ? trackedQuotas : statusBarQuotas)
        let priorityState = resolvePriorityState(
            liveAgentCount: liveAgents.count,
            lowestCandidate: lowestCandidate,
            primaryWindow: primaryWindow,
            threshold: threshold,
            orientation: orientation
        )

        let wingWindow: QuotaWindowCandidate? = if case .quotaLow = priorityState, let lowest = lowestCandidate {
            lowest
        } else {
            primaryWindow
        }
        let primaryRemaining = wingWindow?.remaining
        let primaryDisplayed = orientation
            .displayedPercent(fromRemaining: primaryRemaining)
            .flatMap(SafeNumerics.clampedRoundedPercent)

        return NotchHUDSnapshot(
            priorityState: priorityState,
            activeAgentCount: liveAgents.count,
            agents: agentRows,
            quotas: quotaRows,
            primaryQuotaRemainingPercent: primaryRemaining,
            primaryQuotaDisplayedPercent: primaryDisplayed,
            primaryQuotaIsLow: primaryRemaining.map { $0 < threshold } ?? false,
            primaryQuotaIsCritical: primaryRemaining.map { $0 <= criticalThresholdPercent } ?? false,
            isQuotaStale: quotaHealth.isDegraded,
            shouldAutoHide: settings.notchHUDAutoHideWhenIdle && isEffectivelyIdle(priorityState),
            quotaOrientation: orientation
        )
    }

    private struct QuotaWindowCandidate {
        let providerName: String
        let remaining: Double
    }

    private struct RawQuotaEntry {
        let id: String
        let label: String
        let remaining: Double
    }

    private static func buildAgentRows(from liveAgents: [LiveAgent], chinese: Bool) -> [NotchHUDAgentRow] {
        liveAgents.prefix(maxAgents).map { agent in
            let tokenSummary = if let hour = agent.hour, hour.tokens > 0 {
                "\(Fmt.tokens(hour.tokens)) \(L("this hour", chinese: chinese))"
            } else {
                "\(Fmt.tokens(agent.today.tokens)) \(L("today", chinese: chinese))"
            }
            return NotchHUDAgentRow(
                id: agent.id,
                displayName: AgentStyle.displayName(for: agent.id),
                topModel: agent.models.first,
                tokenSummary: tokenSummary
            )
        }
    }

    private static func resolvePriorityState(
        liveAgentCount: Int,
        lowestCandidate: QuotaWindowCandidate?,
        primaryWindow: QuotaWindowCandidate?,
        threshold: Double,
        orientation: StatusBarQuotaOrientation
    ) -> NotchHUDPriorityState {
        if let lowest = lowestCandidate, lowest.remaining < threshold {
            let displayed = orientation
                .displayedPercent(fromRemaining: lowest.remaining)
                .flatMap(SafeNumerics.clampedRoundedPercent) ?? 0
            return .quotaLow(
                providerName: lowest.providerName,
                displayedPercent: displayed,
                isCritical: lowest.remaining <= criticalThresholdPercent
            )
        }
        if liveAgentCount > 0 {
            return .agentsWorking(count: liveAgentCount)
        }
        if let primary = primaryWindow {
            let displayed = orientation
                .displayedPercent(fromRemaining: primary.remaining)
                .flatMap(SafeNumerics.clampedRoundedPercent)
            if let displayed {
                return .quotaGlance(providerName: primary.providerName, displayedPercent: displayed)
            }
        }
        return .idle
    }

    private static func isEffectivelyIdle(_ state: NotchHUDPriorityState) -> Bool {
        switch state {
        case .quotaLow, .agentsWorking: false
        case .quotaGlance, .idle: true
        }
    }

    private static func lowestQuotaWindow(in quotas: [ProviderQuota]) -> QuotaWindowCandidate? {
        var best: QuotaWindowCandidate?
        for quota in quotas {
            let values = [quota.sessionRemainingPercent, quota.weeklyRemainingPercent]
                .compactMap { $0 }
                .filter(\.isFinite)
            for value in values {
                let clamped = min(max(value, 0), 100)
                if best == nil || clamped < (best?.remaining ?? .infinity) {
                    best = QuotaWindowCandidate(providerName: quota.provider, remaining: clamped)
                }
            }
        }
        return best
    }

    private static func primaryQuotaWindow(in quotas: [ProviderQuota]) -> QuotaWindowCandidate? {
        for quota in quotas {
            if let session = quota.sessionRemainingPercent, session.isFinite {
                return QuotaWindowCandidate(providerName: quota.provider, remaining: min(max(session, 0), 100))
            }
            if let weekly = quota.weeklyRemainingPercent, weekly.isFinite {
                return QuotaWindowCandidate(providerName: quota.provider, remaining: min(max(weekly, 0), 100))
            }
        }
        return nil
    }

    private static func buildQuotaRows(
        from quotas: [ProviderQuota],
        threshold: Double,
        orientation: StatusBarQuotaOrientation,
        chinese: Bool
    ) -> [NotchHUDQuotaRow] {
        let selected = selectQuotaEntries(from: quotas, chinese: chinese)
        return selected.enumerated().map { index, entry in
            makeQuotaRow(entry: entry, index: index, threshold: threshold, orientation: orientation, chinese: chinese)
        }
    }

    private static func selectQuotaEntries(from quotas: [ProviderQuota], chinese: Bool) -> [RawQuotaEntry] {
        let grouped = quotas.compactMap { quota -> [RawQuotaEntry]? in
            let entries = rawEntries(for: quota, chinese: chinese)
            return entries.isEmpty ? nil : entries
        }
        if grouped.count >= maxQuotas {
            return grouped.prefix(maxQuotas).compactMap(\.first)
        }
        return Array(grouped.joined().prefix(maxQuotas))
    }

    private static func rawEntries(for quota: ProviderQuota, chinese: Bool) -> [RawQuotaEntry] {
        var entries: [RawQuotaEntry] = []
        if let session = quota.sessionRemainingPercent, session.isFinite {
            entries.append(RawQuotaEntry(
                id: "\(quota.canonicalKey)-5h",
                label: "\(quota.provider) \(L("5h", chinese: chinese))",
                remaining: min(max(session, 0), 100)
            ))
        }
        if let weekly = quota.weeklyRemainingPercent, weekly.isFinite {
            entries.append(RawQuotaEntry(
                id: "\(quota.canonicalKey)-weekly",
                label: "\(quota.provider) \(L("weekly", chinese: chinese))",
                remaining: min(max(weekly, 0), 100)
            ))
        }
        return entries
    }

    private static func makeQuotaRow(
        entry: RawQuotaEntry,
        index: Int,
        threshold: Double,
        orientation: StatusBarQuotaOrientation,
        chinese: Bool
    ) -> NotchHUDQuotaRow {
        let displayed = orientation
            .displayedPercent(fromRemaining: entry.remaining)
            .flatMap(SafeNumerics.clampedRoundedPercent) ?? 0
        let caption: String = switch orientation {
        case .remaining:
            chinese ? "剩 \(displayed)%" : "\(displayed)% \(L("left", chinese: chinese))"
        case .used:
            chinese ? "已用 \(displayed)%" : "\(displayed)% \(L("Used", chinese: chinese).lowercased())"
        }
        return NotchHUDQuotaRow(
            id: entry.id,
            label: entry.label,
            remainingPercent: entry.remaining,
            displayedPercent: displayed,
            percentCaption: caption,
            isLow: entry.remaining < threshold,
            isCritical: entry.remaining <= criticalThresholdPercent,
            accentIndex: index
        )
    }
}
