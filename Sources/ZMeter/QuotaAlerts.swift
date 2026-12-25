import Foundation
import ZMeterCore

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

/// Evaluates quota poll snapshots to detect threshold crossings and window resets
/// with hysteresis and per-cycle deduplication.
struct QuotaAlertEvaluator {
    struct WindowKey: Hashable {
        let accountKey: String
        let window: QuotaAlertWindow
    }

    private struct WindowState: Equatable {
        var lastRemainingPercent: Double
        var lastResetsAt: Date?
        var isLowAlerted: Bool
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

    private struct EvalThresholds {
        let threshold: Double
        let sanitizedThreshold: Int
        let rearmLevel: Double
        let now: Date
        let isActive: Bool
    }

    /// Percentage points above the threshold required before a low-quota alert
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
        now: Date = Date()
    ) -> [QuotaAlertEvent] {
        let sanitized = QuotaDisplaySettings.sanitizeThreshold(settings.lowThresholdPercent)
        let threshold = Double(sanitized)
        let hasActiveWebhook = settings.webhookDestinations.contains { destination in
            destination.isEnabled && configuredWebhookIDs.contains(destination.id)
        }
        let ctx = EvalThresholds(
            threshold: threshold,
            sanitizedThreshold: sanitized,
            rearmLevel: threshold + Self.hysteresisMargin,
            now: now,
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
                if let event = evaluateSample(sample, quota: quota, settings: settings, ctx: ctx) {
                    events.append(event)
                }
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

    private mutating func evaluateSample(
        _ sample: WindowSample,
        quota: ProviderQuota,
        settings: QuotaDisplaySettings,
        ctx: EvalThresholds
    ) -> QuotaAlertEvent? {
        let key = WindowKey(accountKey: quota.accountKey, window: sample.window)
        guard let previous = states[key], ctx.isActive else {
            states[key] = WindowState(
                lastRemainingPercent: sample.remaining,
                lastResetsAt: sample.resetsAt,
                isLowAlerted: sample.remaining <= ctx.threshold
            )
            return nil
        }

        if Self.isResetTransition(previous: previous, sample: sample, ctx: ctx) {
            states[key] = WindowState(
                lastRemainingPercent: sample.remaining,
                lastResetsAt: sample.resetsAt,
                isLowAlerted: sample.remaining <= ctx.threshold
            )
            guard previous.isLowAlerted, settings.notifyOnReset else { return nil }
            return Self.makeEvent(
                quota: quota,
                window: sample.window,
                kind: .reset(remainingPercent: sample.remaining, resetsAt: sample.resetsAt)
            )
        }

        var nextLowAlerted = previous.isLowAlerted
        var event: QuotaAlertEvent?
        if previous.isLowAlerted {
            if sample.remaining >= ctx.rearmLevel {
                nextLowAlerted = false
            }
        } else if sample.remaining <= ctx.threshold {
            event = Self.makeEvent(
                quota: quota,
                window: sample.window,
                kind: .low(
                    remainingPercent: sample.remaining,
                    thresholdPercent: ctx.sanitizedThreshold,
                    resetsAt: sample.resetsAt
                )
            )
            nextLowAlerted = true
        }

        states[key] = WindowState(
            lastRemainingPercent: sample.remaining,
            lastResetsAt: sample.resetsAt,
            isLowAlerted: nextLowAlerted
        )
        return event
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
        ctx: EvalThresholds
    ) -> Bool {
        guard sample.remaining > ctx.threshold else { return false }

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

        if previous.isLowAlerted,
           sample.remaining >= ctx.rearmLevel,
           sample.remaining - previous.lastRemainingPercent >= resetJumpThreshold || sample.remaining >= 80.0
        {
            return true
        }

        return false
    }
}

enum QuotaNotificationContentBuilder {
    static func formatResetStamp(
        _ date: Date,
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        now: Date = Date()
    ) -> String {
        SharedDateFormatter.shortResetStamp(
            for: date,
            now: now,
            calendar: calendar,
            locale: locale,
            chinese: chinese
        )
    }

    static func content(
        for event: QuotaAlertEvent,
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current,
        locale: Locale? = nil,
        now: Date = Date()
    ) -> (title: String, body: String) {
        let windowLabel = event.window.localizedLabel(chinese: chinese)
        let clickHint = L("Click to open ZMeter", chinese: chinese)

        switch event.kind {
        case let .low(remainingPercent, _, resetsAt):
            let pct = SafeNumerics.clampedRoundedPercent(remainingPercent) ?? 0
            let title = chinese
                ? "\(event.displayName) \(windowLabel)配额偏低（剩 \(pct)%）"
                : "\(event.displayName) \(windowLabel) quota low (\(pct)% left)"
            if let resetsAt {
                let stamp = formatResetStamp(
                    resetsAt,
                    chinese: chinese,
                    calendar: calendar,
                    locale: locale,
                    now: now
                )
                let body = chinese
                    ? "\(stamp) \(L("resets", chinese: true)) · \(clickHint)"
                    : "\(L("Resets at", chinese: false)) \(stamp) · \(clickHint)"
                return (title, body)
            }
            return (title, clickHint)

        case let .reset(remainingPercent, resetsAt):
            let pct = SafeNumerics.clampedRoundedPercent(remainingPercent) ?? 0
            let title = chinese
                ? "\(event.displayName) \(windowLabel)配额已重置（剩 \(pct)%）"
                : "\(event.displayName) \(windowLabel) quota reset (\(pct)% left)"
            if let resetsAt {
                let stamp = formatResetStamp(
                    resetsAt,
                    chinese: chinese,
                    calendar: calendar,
                    locale: locale,
                    now: now
                )
                let body = chinese
                    ? "\(L("Next reset", chinese: true)) \(stamp) · \(clickHint)"
                    : "\(L("Next reset", chinese: false)) \(stamp) · \(clickHint)"
                return (title, body)
            }
            let available = L("Quota is available again", chinese: chinese)
            return (title, "\(available) · \(clickHint)")

        case let .authExpired(source, reauthCommand):
            return authExpiredContent(
                source: source,
                reauthCommand: reauthCommand,
                clickHint: clickHint,
                chinese: chinese
            )
        }
    }

    private static func authExpiredContent(
        source: QuotaSource,
        reauthCommand: String?,
        clickHint: String,
        chinese: Bool
    ) -> (title: String, body: String) {
        let sourceName = source.displayName(chinese: chinese)
        let title = chinese
            ? "\(sourceName) 凭据已过期"
            : "\(sourceName) credentials expired"
        if let command = reauthCommand, !command.isEmpty {
            let body = chinese
                ? "在终端运行 \(command) · \(clickHint)"
                : "Run \(command) in Terminal · \(clickHint)"
            return (title, body)
        }
        let fallback = L("Sign in again in Providers & Keys", chinese: chinese)
        return (title, "\(fallback) · \(clickHint)")
    }

    static func testContent(
        thresholdPercent: Int,
        chinese: Bool = prefersChinese
    ) -> (title: String, body: String) {
        let threshold = QuotaDisplaySettings.sanitizeThreshold(thresholdPercent)
        let title = L("ZMeter quota alerts active", chinese: chinese)
        let clickHint = L("Click to open ZMeter", chinese: chinese)
        let body = chinese
            ? "剩余配额 ≤ \(threshold)% 时提醒 · \(clickHint)"
            : "Low-quota warning at \(threshold)% · \(clickHint)"
        return (title, body)
    }
}
