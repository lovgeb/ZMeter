import Foundation
import ZMeterCore

enum QuotaAlertWindow: String, CaseIterable, Equatable, Hashable {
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

struct QuotaAlertEvent: Equatable {
    enum Kind: Equatable {
        case low(remainingPercent: Double, thresholdPercent: Int, resetsAt: Date?)
        case reset(remainingPercent: Double, resetsAt: Date?)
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
    }

    /// Percentage points above the threshold required before a low-quota alert
    /// can re-arm without an explicit window reset.
    static let hysteresisMargin: Double = 5.0
    /// Minimum advance in `resetsAt` treated as a new reset cycle (ignores API jitter).
    static let resetTimeAdvanceTolerance: TimeInterval = 60
    /// Minimum upward recovery jump treated as a reset when `resetsAt` is absent or unchanged.
    static let resetJumpThreshold: Double = 25.0

    private var states: [WindowKey: WindowState] = [:]

    /// Evaluates active provider quotas against alert settings.
    /// The first observation for each provider window is recorded as a baseline
    /// so cold launches never emit historical alert storms.
    mutating func evaluate(
        quotas: [ProviderQuota],
        settings: QuotaDisplaySettings,
        now: Date = Date()
    ) -> [QuotaAlertEvent] {
        let sanitized = QuotaDisplaySettings.sanitizeThreshold(settings.lowThresholdPercent)
        let threshold = Double(sanitized)
        let ctx = EvalThresholds(
            threshold: threshold,
            sanitizedThreshold: sanitized,
            rearmLevel: threshold + Self.hysteresisMargin,
            now: now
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

    private mutating func evaluateSample(
        _ sample: WindowSample,
        quota: ProviderQuota,
        settings: QuotaDisplaySettings,
        ctx: EvalThresholds
    ) -> QuotaAlertEvent? {
        let key = WindowKey(accountKey: quota.accountKey, window: sample.window)
        guard let previous = states[key], settings.alertsEnabled else {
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
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let resetDayFormatterEN: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    private static let resetDayFormatterZH: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter
    }()

    static func formatResetStamp(
        _ date: Date,
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current
    ) -> String {
        if calendar.isDateInToday(date) {
            return timeFormatter.string(from: date)
        }
        return (chinese ? resetDayFormatterZH : resetDayFormatterEN).string(from: date)
    }

    static func content(
        for event: QuotaAlertEvent,
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current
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
                let stamp = formatResetStamp(resetsAt, chinese: chinese, calendar: calendar)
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
                let stamp = formatResetStamp(resetsAt, chinese: chinese, calendar: calendar)
                let body = chinese
                    ? "\(L("Next reset", chinese: true)) \(stamp) · \(clickHint)"
                    : "\(L("Next reset", chinese: false)) \(stamp) · \(clickHint)"
                return (title, body)
            }
            let available = L("Quota is available again", chinese: chinese)
            return (title, "\(available) · \(clickHint)")
        }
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
