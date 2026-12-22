import AppKit
import Foundation
import UserNotifications
import ZMeterCore

/// Manages macOS `UNUserNotificationCenter` authorization, delegate registration,
/// and delivery of quota alert banners.
@MainActor
final class QuotaNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    typealias AuthStatusFetcher = (@escaping @Sendable (QuotaNotificationAuthStatus) -> Void) -> Void
    typealias RequestEnqueuer = (UNNotificationRequest, @escaping @Sendable (Error?) -> Void) -> Void

    private(set) var authStatus: QuotaNotificationAuthStatus
    var onAuthStatusChange: ((QuotaNotificationAuthStatus) -> Void)?
    var onNotificationClick: (() -> Void)?

    private var isDelegateInstalled = false
    private let isAppBundle: () -> Bool
    private let logger: ZMeterLogger
    private let fetchAuthStatus: AuthStatusFetcher
    private let enqueueRequest: RequestEnqueuer

    nonisolated static var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    override convenience init() {
        self.init(initialAuthStatus: nil)
    }

    init(
        initialAuthStatus: QuotaNotificationAuthStatus?,
        isAppBundle: @escaping () -> Bool = { QuotaNotificationManager.isRunningInAppBundle },
        logger: ZMeterLogger = .shared,
        fetchAuthStatus: @escaping AuthStatusFetcher = { completion in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                completion(QuotaNotificationManager.mapStatus(settings.authorizationStatus))
            }
        },
        enqueueRequest: @escaping RequestEnqueuer = { request, completion in
            UNUserNotificationCenter.current().add(request, withCompletionHandler: completion)
        }
    ) {
        self.isAppBundle = isAppBundle
        self.logger = logger
        self.fetchAuthStatus = fetchAuthStatus
        self.enqueueRequest = enqueueRequest
        authStatus = initialAuthStatus ?? (isAppBundle() ? .notDetermined : .unavailable)
        super.init()
    }

    /// Registers as `UNUserNotificationCenter.current().delegate` without prompting
    /// the user for notification permission.
    func registerDelegate() {
        guard isAppBundle(), !isDelegateInstalled else { return }
        UNUserNotificationCenter.current().delegate = self
        isDelegateInstalled = true
        refreshAuthorizationStatus()
    }

    /// Checks current macOS notification authorization status without prompting.
    func refreshAuthorizationStatus(completion: ((QuotaNotificationAuthStatus) -> Void)? = nil) {
        guard isAppBundle() else {
            updateStatus(.unavailable)
            completion?(.unavailable)
            return
        }
        fetchAuthStatus { [weak self] mapped in
            Task { @MainActor [weak self] in
                guard let self else { return }
                updateStatus(mapped)
                completion?(mapped)
            }
        }
    }

    /// Lazily requests notification authorization when status is `.notDetermined`.
    func requestAuthorizationIfNeeded(completion: ((QuotaNotificationAuthStatus) -> Void)? = nil) {
        guard isAppBundle() else {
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
                    updateStatus(current)
                    completion?(current)
                }
                return
            }
            UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound]
            ) { [weak self] granted, _ in
                let resolved: QuotaNotificationAuthStatus = granted ? .authorized : .denied
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    updateStatus(resolved)
                    completion?(resolved)
                }
            }
        }
    }

    func deliver(_ event: QuotaAlertEvent) {
        guard isAppBundle(), authStatus == .authorized else { return }
        let copy = QuotaNotificationContentBuilder.content(for: event)
        let kindTag = switch event.kind {
        case .low: "low"
        case .reset: "reset"
        }
        let identifier = "zmeter.quota.\(event.providerKey).\(event.window.rawValue).\(kindTag)"
        postNotification(identifier: identifier, title: copy.title, body: copy.body)
    }

    func sendTestNotification(thresholdPercent: Int) {
        requestAuthorizationIfNeeded { [weak self] status in
            guard let self, status == .authorized else { return }
            let copy = QuotaNotificationContentBuilder.testContent(thresholdPercent: thresholdPercent)
            postNotification(
                identifier: "zmeter.quota.test.\(UUID().uuidString)",
                title: copy.title,
                body: copy.body
            )
        }
    }

    func openSystemNotificationSettings() {
        let urls = [
            URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"),
            URL(string: "x-apple.systempreferences:com.apple.preference.notifications")
        ].compactMap { $0 }
        for url in urls where NSWorkspace.shared.open(url) {
            return
        }
    }

    private func postNotification(identifier: String, title: String, body: String) {
        guard isAppBundle() else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        let logger = logger
        enqueueRequest(request) { error in
            guard let error else { return }
            let nsError = error as NSError
            logger.error(
                "Notification delivery failed: \(error.localizedDescription)",
                category: "notifications",
                stage: "deliver",
                code: Int32(clamping: nsError.code),
                metadata: [
                    "identifier": identifier,
                    "domain": nsError.domain
                ]
            )
            if ProcessInfo.processInfo.environment["ZMETER_DEBUG"] == "1" {
                print("[ZMeter] notification delivery failed: \(ZMeterLogger.redact(error.localizedDescription))")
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
            .authorized
        case .denied:
            .denied
        case .notDetermined:
            .notDetermined
        @unknown default:
            .notDetermined
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive _: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor [weak self] in
            self?.onNotificationClick?()
        }
        completionHandler()
    }
}
