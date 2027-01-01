import AppKit
import Foundation
import ZMeterCore
import ZMeterShared

struct StatusTooltipScope {
    let statusBarQuotas: [ProviderQuota]
    let activeQuotas: [ProviderQuota]
    let providerStatuses: [String: ProviderServiceStatus]
    let limitingSelection: LimitingQuotaSelection?
}

struct StatusTooltipSnapshotFingerprint: Equatable {
    let generatedAt: Date
    let weekTokens: Int
    let monthTokens: Int
    let allTokens: Int
    let agents: [AgentUsage]

    init(snapshot: UsageSnapshot) {
        generatedAt = snapshot.generatedAt
        weekTokens = snapshot.week.tokens
        monthTokens = snapshot.month.tokens
        allTokens = snapshot.all.tokens
        agents = snapshot.agents
    }
}

struct StatusTooltipFingerprint: Equatable {
    let snapshot: StatusTooltipSnapshotFingerprint?
    let installedInventory: InstalledAgentInventory?
    let statusBarQuotas: [ProviderQuota]
    let activeQuotas: [ProviderQuota]
    let statusBarStyle: StatusBarQuotaStyle
    let ringStyle: StatusBarRingStyle
    let providerStyles: [String: StatusBarProviderStyle]
    let quotaOrientation: StatusBarQuotaOrientation
    let resetTimeDisplayStyle: ResetTimeDisplayStyle
    let paceSchedule: QuotaPaceSchedule
    let lastError: ScanError?
    let errorMessage: String?
    let quotaHealth: QuotaHealthState
    let lastSuccessfulQuotaFetch: Date?
    let providerStatuses: [String: ProviderServiceStatus]
    let limitingSelection: LimitingQuotaSelection?
    let hidePersonalInfo: Bool
    let hiddenMetricLabels: [String: [String]]
    let redactedAccountOrder: [String]
    let chinese: Bool
    let timeZoneIdentifier: String
    let staleAgeMinuteBucket: Int?
    let countdownMinuteBucket: Int?

    static func staleAgeMinuteBucket(
        quotaHealth: QuotaHealthState,
        lastSuccessfulQuotaFetch: Date?,
        now: Date
    ) -> Int? {
        guard quotaHealth.isDegraded, let lastSuccessfulQuotaFetch else { return nil }
        let rawElapsed = floor(now.timeIntervalSince(lastSuccessfulQuotaFetch))
        guard let elapsed = SafeNumerics.safeSaturatingRoundedInt(rawElapsed) else { return nil }
        return elapsed / 60
    }

    static func countdownMinuteBucket(
        resetTimeDisplayStyle: ResetTimeDisplayStyle,
        hasActiveQuotas: Bool,
        now: Date
    ) -> Int? {
        guard resetTimeDisplayStyle.displaysCountdown, hasActiveQuotas else { return nil }
        return SafeNumerics.safeSaturatingRoundedInt(floor(now.timeIntervalSinceReferenceDate / 60))
    }
}

extension AppDelegate {
    static func tooltipUsageHeaderLines(
        snapshot: UsageSnapshot,
        installedInventory: InstalledAgentInventory?,
        chinese: Bool = prefersChinese
    ) -> [String] {
        let activeAgents = snapshot.agents.filter { agent in
            agent.isActiveToday && (installedInventory?.isInstalled(agent.id) ?? true)
        }
        var lines: [String] = activeAgents.isEmpty
            ? [L("No usage today", chinese: chinese)]
            : activeAgents.map { agent in
                "\(AgentStyle.displayName(for: agent.id)): \(Fmt.tokens(agent.today.tokens))"
            }
        lines.append(
            "\(L("Week", chinese: chinese)) \(Fmt.tokens(snapshot.week.tokens)) · "
                + "\(L("Month", chinese: chinese)) \(Fmt.tokens(snapshot.month.tokens)) · "
                + "\(L("all", chinese: chinese)) \(Fmt.tokens(snapshot.all.tokens))"
        )
        return lines
    }

    func makeStatusTooltipFingerprint(
        statusBarQuotas: [ProviderQuota],
        activeQuotas: [ProviderQuota],
        providerStatuses: [String: ProviderServiceStatus],
        limitingSelection: LimitingQuotaSelection?,
        now currentNow: Date
    ) -> StatusTooltipFingerprint {
        let settings = store.quotaSettings
        return StatusTooltipFingerprint(
            snapshot: store.snapshot.map(StatusTooltipSnapshotFingerprint.init),
            installedInventory: store.installedAgentInventory,
            statusBarQuotas: statusBarQuotas,
            activeQuotas: activeQuotas,
            statusBarStyle: settings.statusBarStyle,
            ringStyle: settings.ringStyle,
            providerStyles: settings.providerStyles,
            quotaOrientation: settings.quotaOrientation,
            resetTimeDisplayStyle: settings.resetTimeDisplayStyle,
            paceSchedule: settings.paceSchedule,
            lastError: store.lastError,
            errorMessage: store.errorMessage,
            quotaHealth: store.quotaHealth,
            lastSuccessfulQuotaFetch: store.lastSuccessfulQuotaFetch,
            providerStatuses: providerStatuses,
            limitingSelection: limitingSelection,
            hidePersonalInfo: settings.hidePersonalInfo,
            hiddenMetricLabels: settings.hiddenMetricLabels,
            redactedAccountOrder: settings.hidePersonalInfo
                ? store.quotas.map { "\($0.canonicalKey)|\($0.accountKey)" }
                : [],
            chinese: prefersChinese,
            timeZoneIdentifier: Calendar.current.timeZone.identifier,
            staleAgeMinuteBucket: StatusTooltipFingerprint.staleAgeMinuteBucket(
                quotaHealth: store.quotaHealth,
                lastSuccessfulQuotaFetch: store.lastSuccessfulQuotaFetch,
                now: currentNow
            ),
            countdownMinuteBucket: StatusTooltipFingerprint.countdownMinuteBucket(
                resetTimeDisplayStyle: settings.resetTimeDisplayStyle,
                hasActiveQuotas: !activeQuotas.isEmpty,
                now: currentNow
            )
        )
    }

    func resolveSharedTooltipUsageHeader(
        cache: inout [String]?,
        chinese: Bool = prefersChinese
    ) -> [String]? {
        guard let snapshot = store.snapshot else { return nil }
        if let cache {
            return cache
        }
        tooltipUsageHeaderBuildCount += 1
        let built = Self.tooltipUsageHeaderLines(
            snapshot: snapshot,
            installedInventory: store.installedAgentInventory,
            chinese: chinese
        )
        cache = built
        return built
    }

    func applyStatusTooltip(
        to button: NSStatusBarButton,
        scope: StatusTooltipScope,
        now currentNow: Date,
        lastFingerprint: inout StatusTooltipFingerprint?,
        sharedUsageHeader: inout [String]?
    ) {
        let fingerprint = makeStatusTooltipFingerprint(
            statusBarQuotas: scope.statusBarQuotas,
            activeQuotas: scope.activeQuotas,
            providerStatuses: scope.providerStatuses,
            limitingSelection: scope.limitingSelection,
            now: currentNow
        )
        guard fingerprint != lastFingerprint else { return }
        let usageHeader = resolveSharedTooltipUsageHeader(cache: &sharedUsageHeader)
        statusTooltipBuildCount += 1
        let settings = store.quotaSettings
        let tooltip = Self.statusTooltip(
            snapshot: store.snapshot,
            installedInventory: store.installedAgentInventory,
            statusBarQuotas: scope.statusBarQuotas,
            activeQuotas: scope.activeQuotas,
            statusBarStyle: settings.statusBarStyle,
            ringStyle: settings.ringStyle,
            providerStyles: settings.providerStyles,
            quotaOrientation: settings.quotaOrientation,
            resetTimeDisplayStyle: settings.resetTimeDisplayStyle,
            paceSchedule: settings.paceSchedule,
            lastError: store.lastError,
            errorMessage: store.errorMessage,
            quotaHealth: store.quotaHealth,
            lastSuccessfulQuotaFetch: store.lastSuccessfulQuotaFetch,
            providerStatuses: scope.providerStatuses,
            limitingSelection: scope.limitingSelection,
            usageHeaderLines: usageHeader,
            allQuotas: store.quotas,
            hidePersonalInfo: settings.hidePersonalInfo,
            hiddenMetricLabels: settings.hiddenMetricLabels,
            now: currentNow
        )
        lastFingerprint = fingerprint
        if button.toolTip != tooltip {
            button.toolTip = tooltip
        }
    }
}
