import AppKit
import Foundation
import UserNotifications

enum QuotaAlertWindow: String, CaseIterable, Equatable, Hashable {
    case session
    case weekly

    func localizedLabel(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .session:
            return L("5h", chinese: chinese)
        case .weekly:
            return L("weekly", chinese: chinese)
        }
    }
}

struct QuotaAlertEvent: Equatable {
    enum Kind: Equatable {
        case low(remainingPercent: Double, thresholdPercent: Int, resetsAt: Date?)
        case reset(remainingPercent: Double, resetsAt: Date?)
    }

    let providerKey: String
    let providerName: String
    let window: QuotaAlertWindow
    let kind: Kind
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
        let providerKey: String
        let window: QuotaAlertWindow
    }

    private struct WindowState: Equatable {
        var lastRemainingPercent: Double
        var lastResetsAt: Date?
        var isLowAlerted: Bool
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
        let threshold = Double(QuotaDisplaySettings.sanitizeThreshold(settings.lowThresholdPercent))
        let rearmLevel = threshold + Self.hysteresisMargin
        var events: [QuotaAlertEvent] = []

        for quota in quotas {
            let windows: [(QuotaAlertWindow, Double?, Date?)] = [
                (.session, quota.sessionRemainingPercent, quota.sessionResetsAt),
                (.weekly, quota.weeklyRemainingPercent, quota.weeklyResetsAt),
            ]

            for (window, remainingOpt, resetsAt) in windows {
                guard let remaining = remainingOpt, remaining.isFinite else { continue }
                let key = WindowKey(providerKey: quota.canonicalKey, window: window)

                guard let previous = states[key] else {
                    states[key] = WindowState(
                        lastRemainingPercent: remaining,
                        lastResetsAt: resetsAt,
                        isLowAlerted: remaining <= threshold
                    )
                    continue
                }

                if !settings.alertsEnabled {
                    states[key] = WindowState(
                        lastRemainingPercent: remaining,
                        lastResetsAt: resetsAt,
                        isLowAlerted: remaining <= threshold
                    )
                    continue
                }

                let resetDetected = Self.isResetTransition(
                    previous: previous,
                    remaining: remaining,
                    resetsAt: resetsAt,
                    threshold: threshold,
                    rearmLevel: rearmLevel,
                    now: now
                )

                if resetDetected {
                    if previous.isLowAlerted && settings.notifyOnReset {
                        events.append(QuotaAlertEvent(
                            providerKey: quota.canonicalKey,
                            providerName: quota.provider,
                            window: window,
                            kind: .reset(remainingPercent: remaining, resetsAt: resetsAt)
                        ))
                    }
                    states[key] = WindowState(
                        lastRemainingPercent: remaining,
                        lastResetsAt: resetsAt,
                        isLowAlerted: remaining <= threshold
                    )
                    continue
                }

                var nextLowAlerted = previous.isLowAlerted
                if previous.isLowAlerted {
                    if remaining >= rearmLevel {
                        nextLowAlerted = false
                    }
                } else if remaining <= threshold {
                    events.append(QuotaAlertEvent(
                        providerKey: quota.canonicalKey,
                        providerName: quota.provider,
                        window: window,
                        kind: .low(
                            remainingPercent: remaining,
                            thresholdPercent: QuotaDisplaySettings.sanitizeThreshold(settings.lowThresholdPercent),
                            resetsAt: resetsAt
                        )
                    ))
                    nextLowAlerted = true
                }

                states[key] = WindowState(
                    lastRemainingPercent: remaining,
                    lastResetsAt: resetsAt,
                    isLowAlerted: nextLowAlerted
                )
            }
        }

        return events
    }

    private static func isResetTransition(
        previous: WindowState,
        remaining: Double,
        resetsAt: Date?,
        threshold: Double,
        rearmLevel: Double,
        now: Date
    ) -> Bool {
        guard remaining > threshold else { return false }

        if let prevReset = previous.lastResetsAt,
           let nextReset = resetsAt,
           nextReset.timeIntervalSince(prevReset) > resetTimeAdvanceTolerance {
            return true
        }

        if let prevReset = previous.lastResetsAt,
           now >= prevReset,
           remaining > previous.lastRemainingPercent {
            return true
        }

        if previous.isLowAlerted,
           remaining >= rearmLevel,
           (remaining - previous.lastRemainingPercent >= resetJumpThreshold || remaining >= 80.0) {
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

    static func formatResetStamp(_ date: Date, chinese: Bool = prefersChinese, calendar: Calendar = .current) -> String {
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
        case .low(let remainingPercent, _, let resetsAt):
            let pct = max(0, Int(remainingPercent.rounded()))
            let title = chinese
                ? "\(event.providerName) \(windowLabel)配额偏低（剩 \(pct)%）"
                : "\(event.providerName) \(windowLabel) quota low (\(pct)% left)"
            if let resetsAt {
                let stamp = formatResetStamp(resetsAt, chinese: chinese, calendar: calendar)
                let body = chinese
                    ? "\(stamp) \(L("resets", chinese: true)) · \(clickHint)"
                    : "\(L("Resets at", chinese: false)) \(stamp) · \(clickHint)"
                return (title, body)
            }
            return (title, clickHint)

        case .reset(let remainingPercent, let resetsAt):
            let pct = max(0, Int(remainingPercent.rounded()))
            let title = chinese
                ? "\(event.providerName) \(windowLabel)配额已重置（剩 \(pct)%）"
                : "\(event.providerName) \(windowLabel) quota reset (\(pct)% left)"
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

/// Manages macOS `UNUserNotificationCenter` authorization, delegate registration,
/// and delivery of quota alert banners.
@MainActor
final class QuotaNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    private(set) var authStatus: QuotaNotificationAuthStatus
    var onAuthStatusChange: ((QuotaNotificationAuthStatus) -> Void)?
    var onNotificationClick: (() -> Void)?

    private var isDelegateInstalled = false

    static var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    override init() {
        self.authStatus = Self.isRunningInAppBundle ? .notDetermined : .unavailable
        super.init()
    }

    /// Registers as `UNUserNotificationCenter.current().delegate` without prompting
    /// the user for notification permission.
    func registerDelegate() {
        guard Self.isRunningInAppBundle, !isDelegateInstalled else { return }
        UNUserNotificationCenter.current().delegate = self
        isDelegateInstalled = true
        refreshAuthorizationStatus()
    }

    /// Checks current macOS notification authorization status without prompting.
    func refreshAuthorizationStatus(completion: ((QuotaNotificationAuthStatus) -> Void)? = nil) {
        guard Self.isRunningInAppBundle else {
            updateStatus(.unavailable)
            completion?(.unavailable)
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let mapped = Self.mapStatus(settings.authorizationStatus)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateStatus(mapped)
                completion?(mapped)
            }
        }
    }

    /// Lazily requests notification authorization when status is `.notDetermined`.
    func requestAuthorizationIfNeeded(completion: ((QuotaNotificationAuthStatus) -> Void)? = nil) {
        guard Self.isRunningInAppBundle else {
            updateStatus(.unavailable)
            completion?(.unavailable)
            return
        }
        if !isDelegateInstalled {
            UNUserNotificationCenter.current().delegate = self
            isDelegateInstalled = true
        }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let current = Self.mapStatus(settings.authorizationStatus)
            if current != .notDetermined {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.updateStatus(current)
                    completion?(current)
                }
                return
            }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
                let resolved: QuotaNotificationAuthStatus = granted ? .authorized : .denied
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.updateStatus(resolved)
                    completion?(resolved)
                }
            }
        }
    }

    func deliver(_ event: QuotaAlertEvent) {
        guard Self.isRunningInAppBundle else { return }
        let copy = QuotaNotificationContentBuilder.content(for: event)
        let kindTag: String
        switch event.kind {
        case .low: kindTag = "low"
        case .reset: kindTag = "reset"
        }
        let identifier = "zmeter.quota.\(event.providerKey).\(event.window.rawValue).\(kindTag)"
        postNotification(identifier: identifier, title: copy.title, body: copy.body)
    }

    func sendTestNotification(thresholdPercent: Int) {
        requestAuthorizationIfNeeded { [weak self] status in
            guard let self, status == .authorized else { return }
            let copy = QuotaNotificationContentBuilder.testContent(thresholdPercent: thresholdPercent)
            self.postNotification(
                identifier: "zmeter.quota.test.\(UUID().uuidString)",
                title: copy.title,
                body: copy.body
            )
        }
    }

    func openSystemNotificationSettings() {
        let urls = [
            URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"),
            URL(string: "x-apple.systempreferences:com.apple.preference.notifications"),
        ].compactMap { $0 }
        for url in urls {
            if NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    private func postNotification(identifier: String, title: String, body: String) {
        guard Self.isRunningInAppBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error, ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                print("[ZMeter] notification delivery failed: \(error.localizedDescription)")
            }
        }
    }

    private func updateStatus(_ status: QuotaNotificationAuthStatus) {
        guard authStatus != status else { return }
        authStatus = status
        onAuthStatusChange?(status)
    }

    private nonisolated static func mapStatus(_ status: UNAuthorizationStatus) -> QuotaNotificationAuthStatus {
        switch status {
        case .authorized, .provisional:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor [weak self] in
            self?.onNotificationClick?()
        }
        completionHandler()
    }
}
