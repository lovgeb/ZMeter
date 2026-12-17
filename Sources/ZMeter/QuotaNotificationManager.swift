import AppKit
import Foundation
import UserNotifications
import ZMeterCore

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
            UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound]
            ) { [weak self] granted, _ in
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
            URL(string: "x-apple.systempreferences:com.apple.preference.notifications")
        ].compactMap { $0 }
        for url in urls where NSWorkspace.shared.open(url) {
            return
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
