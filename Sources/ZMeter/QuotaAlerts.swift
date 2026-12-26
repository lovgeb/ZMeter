import Foundation
import ZMeterCore
import ZMeterShared

enum QuotaAlertWindow: String, CaseIterable, Equatable, Hashable, Sendable {
    case session
    case weekly

    func localizedLabel(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .session:
            L("5h", chinese: chinese)
        case .weekly:
            L("weekly", chinese: chinese)
        }
    }
}

struct QuotaAlertEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case low(remainingPercent: Double, thresholdPercent: Int, resetsAt: Date?)
        case pace(
            remainingPercent: Double,
            projectedDepletionDate: Date,
            shortfallBeforeReset: TimeInterval,
            resetsAt: Date?
        )
        case reset(remainingPercent: Double, resetsAt: Date?)
        case authExpired(source: QuotaSource, reauthCommand: String?)
    }

    let providerKey: String
    let accountKey: String
    let providerName: String
    let accountLabel: String?
    let window: QuotaAlertWindow
    let kind: Kind

    init(
        providerKey: String,
        accountKey: String? = nil,
        providerName: String,
        accountLabel: String? = nil,
        window: QuotaAlertWindow,
        kind: Kind
    ) {
        self.providerKey = providerKey
        self.accountKey = accountKey ?? providerKey
        self.providerName = providerName
        let trimmed = accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accountLabel = (trimmed?.isEmpty == false) ? trimmed : nil
        self.window = window
        self.kind = kind
    }

    var displayName: String {
        if let accountLabel, !accountLabel.isEmpty {
            return "\(providerName) (\(accountLabel))"
        }
        return providerName
    }
}

enum QuotaNotificationAuthStatus: Equatable {
    case notDetermined
    case authorized
    case denied
    case unavailable
}

/// Evaluates quota poll snapshots to detect multi-tier threshold crossings,
/// burn-rate pace warnings, and window resets with per-tier hysteresis and per-cycle deduplication.
struct QuotaAlertEvaluator {
    struct WindowKey: Hashable {
        let accountKey: String
        let window: QuotaAlertWindow
    }

    private struct WindowState: Equatable {
        var lastRemainingPercent: Double
        var lastResetsAt: Date?
        var alertedThresholds: Set<Int>
        var isPaceAlerted: Bool

        var hasActiveAlert: Bool {
            !alertedThresholds.isEmpty || isPaceAlerted
        }
    }

    private struct SourceAuthState: Equatable {
        var hasBeenHealthy: Bool
        var isAuthExpiredAlerted: Bool
    }

    private struct WindowSample {
        let window: QuotaAlertWindow
        let remaining: Double
        let resetsAt: Date?
    }

    private struct EvalContext {
        let thresholds: [Int]
        let thresholdSet: Set<Int>
        let paceAlertsEnabled: Bool
        let paceSchedule: QuotaPaceSchedule
        let notifyOnReset: Bool
        let now: Date
        let calendar: Calendar
        let isActive: Bool
    }

    /// Percentage points above a threshold required before that threshold
    /// can re-arm without an explicit window reset.
    static let hysteresisMargin: Double = 5.0
    /// Minimum advance in `resetsAt` treated as a new reset cycle (ignores API jitter).
    static let resetTimeAdvanceTolerance: TimeInterval = 60
    /// Minimum upward recovery jump treated as a reset when `resetsAt` is absent or unchanged.
    static let resetJumpThreshold: Double = 25.0

    private var states: [WindowKey: WindowState] = [:]
    private var authStates: [QuotaSource: SourceAuthState] = [:]

    /// Evaluates active provider quotas against alert settings.
    /// The first observation for each provider window is recorded as a baseline
    /// so cold launches never emit historical alert storms.
    mutating func evaluate(
        quotas: [ProviderQuota],
        settings: QuotaDisplaySettings,
        configuredWebhookIDs: Set<UUID> = [],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [QuotaAlertEvent] {
        let sanitizedThresholds = QuotaDisplaySettings.sanitizeThresholds(settings.alertThresholds)
        let hasActiveWebhook = settings.webhookDestinations.contains { destination in
            destination.isEnabled && configuredWebhookIDs.contains(destination.id)
        }
        let ctx = EvalContext(
            thresholds: sanitizedThresholds,
            thresholdSet: Set(sanitizedThresholds),
            paceAlertsEnabled: settings.paceAlertsEnabled,
            paceSchedule: settings.paceSchedule,
            notifyOnReset: settings.notifyOnReset,
            now: now,
            calendar: calendar,
            isActive: settings.alertsEnabled || hasActiveWebhook
        )
        var events: [QuotaAlertEvent] = []

        for quota in quotas {
            let samples: [WindowSample] = [
                quota.sessionRemainingPercent.flatMap {
                    $0.isFinite ? WindowSample(window: .session, remaining: $0, resetsAt: quota.sessionResetsAt) : nil
                },
                quota.weeklyRemainingPercent.flatMap {
                    $0.isFinite ? WindowSample(window: .weekly, remaining: $0, resetsAt: quota.weeklyResetsAt) : nil
                }
            ].compactMap { $0 }

            for sample in samples {
                events.append(contentsOf: evaluateSample(sample, quota: quota, ctx: ctx))
            }
        }

        return events
    }

    /// Evaluates per-source health snapshots to detect expired credentials.
    /// Cold-launch failures for sources that have never succeeded in the current
    /// session are suppressed. Once alerted, duplicate `.authExpired` polls are
    /// suppressed until the source completes a `.healthy` refresh.
    mutating func evaluateSourceHealth(
        _ sources: [SourceHealth],
        settings: QuotaDisplaySettings
    ) -> [QuotaAlertEvent] {
        var events: [QuotaAlertEvent] = []

        for entry in sources {
            switch entry.status {
            case .healthy:
                authStates[entry.source] = SourceAuthState(
                    hasBeenHealthy: true,
                    isAuthExpiredAlerted: false
                )

            case .failed where entry.errorCategory == .authExpired:
                guard let previous = authStates[entry.source], previous.hasBeenHealthy else {
                    authStates[entry.source] = SourceAuthState(
                        hasBeenHealthy: false,
                        isAuthExpiredAlerted: false
                    )
                    continue
                }
                guard settings.alertsEnabled, settings.notifyOnAuthExpired else {
                    authStates[entry.source] = SourceAuthState(
                        hasBeenHealthy: true,
                        isAuthExpiredAlerted: true
                    )
                    continue
                }
                guard !previous.isAuthExpiredAlerted else { continue }
                authStates[entry.source] = SourceAuthState(
                    hasBeenHealthy: true,
                    isAuthExpiredAlerted: true
                )
                events.append(
                    QuotaAlertEvent(
                        providerKey: entry.source.rawValue,
                        providerName: entry.source.displayName(chinese: false),
                        window: .session,
                        kind: .authExpired(
                            source: entry.source,
                            reauthCommand: entry.source.reauthCommand
                        )
                    )
                )

            case .failed, .notInstalled:
                break
            }
        }

        return events
    }

    /// Removes any tracked hysteresis state for a paused or deleted account.
    mutating func clearAccount(_ accountKey: String) {
        let normalized = QuotaParser.accountKey(for: accountKey)
        guard !normalized.isEmpty else { return }
        states = states.filter { $0.key.accountKey != normalized }
    }
}

extension QuotaAlertEvaluator {
    private mutating func evaluateSample(
        _ sample: WindowSample,
        quota: ProviderQuota,
        ctx: EvalContext
    ) -> [QuotaAlertEvent] {
        let key = WindowKey(accountKey: quota.accountKey, window: sample.window)
        let pace = ctx.paceAlertsEnabled
            ? Self.paceAssessment(
                for: sample.window,
                quota: quota,
                now: ctx.now,
                schedule: ctx.paceSchedule,
                calendar: ctx.calendar
            )
            : nil

        guard let previous = states[key], ctx.isActive else {
            states[key] = Self.baselineState(sample: sample, thresholds: ctx.thresholds, pace: pace)
            return []
        }

        if Self.isResetTransition(previous: previous, sample: sample, ctx: ctx) {
            states[key] = Self.baselineState(sample: sample, thresholds: ctx.thresholds, pace: pace)
            guard previous.hasActiveAlert, ctx.notifyOnReset else { return [] }
            return [
                Self.makeEvent(
                    quota: quota,
                    window: sample.window,
                    kind: .reset(remainingPercent: sample.remaining, resetsAt: sample.resetsAt)
                )
            ]
        }

        var events: [QuotaAlertEvent] = []
        let nextAlerted = Self.evaluateThresholds(
            previousAlerted: previous.alertedThresholds,
            sample: sample,
            quota: quota,
            ctx: ctx,
            events: &events
        )
        let paceResult = Self.evaluatePace(
            previousAlerted: previous.isPaceAlerted,
            assessment: pace,
            sample: sample,
            quota: quota,
            enabled: ctx.paceAlertsEnabled
        )
        if let paceEvent = paceResult.event {
            events.append(paceEvent)
        }
        states[key] = WindowState(
            lastRemainingPercent: sample.remaining,
            lastResetsAt: sample.resetsAt,
            alertedThresholds: nextAlerted,
            isPaceAlerted: paceResult.isAlerted
        )
        return events
    }

    private struct PaceEvalResult {
        let isAlerted: Bool
        let event: QuotaAlertEvent?
    }

    private static func baselineState(
        sample: WindowSample,
        thresholds: [Int],
        pace: QuotaPaceAssessment?
    ) -> WindowState {
        WindowState(
            lastRemainingPercent: sample.remaining,
            lastResetsAt: sample.resetsAt,
            alertedThresholds: crossedThresholds(remaining: sample.remaining, thresholds: thresholds),
            isPaceAlerted: isRunningHotWithShortfall(pace)
        )
    }

    private static func evaluateThresholds(
        previousAlerted: Set<Int>,
        sample: WindowSample,
        quota: ProviderQuota,
        ctx: EvalContext,
        events: inout [QuotaAlertEvent]
    ) -> Set<Int> {
        var nextAlerted = previousAlerted.filter { threshold in
            ctx.thresholdSet.contains(threshold) && sample.remaining < Double(threshold) + hysteresisMargin
        }

        for threshold in ctx.thresholds where sample.remaining <= Double(threshold) {
            guard !nextAlerted.contains(threshold) else { continue }
            nextAlerted.insert(threshold)
            events.append(
                makeEvent(
                    quota: quota,
                    window: sample.window,
                    kind: .low(
                        remainingPercent: sample.remaining,
                        thresholdPercent: threshold,
                        resetsAt: sample.resetsAt
                    )
                )
            )
        }
        return nextAlerted
    }

    private static func evaluatePace(
        previousAlerted: Bool,
        assessment: QuotaPaceAssessment?,
        sample: WindowSample,
        quota: ProviderQuota,
        enabled: Bool
    ) -> PaceEvalResult {
        let noEvent = PaceEvalResult(isAlerted: false, event: nil)
        guard enabled else { return noEvent }

        if previousAlerted {
            let rearmed = assessment?.tier == .onTrack || assessment?.tier == .roomToSpare
            return PaceEvalResult(isAlerted: !rearmed, event: nil)
        }

        guard let assessment, assessment.tier == .runningHot, let shortfall = assessment.shortfallBeforeReset,
              let depletionDate = assessment.projectedDepletionDate else { return noEvent }

        let event = makeEvent(
            quota: quota,
            window: sample.window,
            kind: .pace(
                remainingPercent: sample.remaining,
                projectedDepletionDate: depletionDate,
                shortfallBeforeReset: shortfall,
                resetsAt: sample.resetsAt
            )
        )
        return PaceEvalResult(isAlerted: true, event: event)
    }

    private static func paceAssessment(
        for window: QuotaAlertWindow,
        quota: ProviderQuota,
        now: Date,
        schedule: QuotaPaceSchedule,
        calendar: Calendar
    ) -> QuotaPaceAssessment? {
        switch window {
        case .session:
            QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: schedule, calendar: calendar)
        case .weekly:
            QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: schedule, calendar: calendar)
        }
    }

    private static func isRunningHotWithShortfall(_ assessment: QuotaPaceAssessment?) -> Bool {
        guard let assessment else { return false }
        return assessment.tier == .runningHot && assessment.shortfallBeforeReset != nil
    }

    private static func crossedThresholds(remaining: Double, thresholds: [Int]) -> Set<Int> {
        Set(thresholds.filter { remaining <= Double($0) })
    }

    private static func makeEvent(
        quota: ProviderQuota,
        window: QuotaAlertWindow,
        kind: QuotaAlertEvent.Kind
    ) -> QuotaAlertEvent {
        QuotaAlertEvent(
            providerKey: quota.canonicalKey,
            accountKey: quota.accountKey,
            providerName: quota.provider,
            accountLabel: quota.accountLabel,
            window: window,
            kind: kind
        )
    }

    private static func isResetTransition(
        previous: WindowState,
        sample: WindowSample,
        ctx: EvalContext
    ) -> Bool {
        if let highestThreshold = ctx.thresholds.first {
            guard sample.remaining > Double(highestThreshold) else { return false }
        }

        if let prevReset = previous.lastResetsAt,
           let nextReset = sample.resetsAt,
           nextReset.timeIntervalSince(prevReset) > resetTimeAdvanceTolerance
        {
            return true
        }

        if let prevReset = previous.lastResetsAt,
           ctx.now >= prevReset,
           sample.remaining > previous.lastRemainingPercent
        {
            return true
        }

        if previous.hasActiveAlert {
            let rearmFloor = previous.alertedThresholds.max().map { Double($0) + hysteresisMargin } ?? 0
            let recoveredEnough = sample.remaining >= rearmFloor
            let jumpedEnough = sample.remaining - previous.lastRemainingPercent >= resetJumpThreshold
                || sample.remaining >= 80.0
            if recoveredEnough, jumpedEnough {
                return true
            }
        }

        return false
    }
}
