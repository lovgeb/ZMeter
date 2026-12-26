import AppKit
import Foundation
import UserNotifications
import ZMeterCore

/// Manages macOS `UNUserNotificationCenter` authorization, delegate registration,
/// and delivery of quota alert banners.
@MainActor
final class QuotaNotificationManager: NSObject {
    typealias AuthStatusFetcher = (@escaping @Sendable (QuotaNotificationAuthStatus) -> Void) -> Void
    typealias AuthRequester = @Sendable (@escaping @Sendable (Bool, Error?) -> Void) -> Void
    typealias RequestEnqueuer = (UNNotificationRequest, @escaping @Sendable (Error?) -> Void) -> Void
    typealias DelegateRegistrar = (UNUserNotificationCenterDelegate) -> Void

    private(set) var authStatus: QuotaNotificationAuthStatus
    var onAuthStatusChange: ((QuotaNotificationAuthStatus) -> Void)?
    var onNotificationClick: (() -> Void)?
    var onSessionNotificationClick: ((TerminalContext) -> Void)?
    var onDeliverEvent: ((QuotaAlertEvent) -> Void)?
    var onDeliverSessionEvent: ((ClaudeCodeSessionNotificationEvent) -> Void)?
    var onRequestAuthorization: (() -> Void)?

    private var isDelegateInstalled = false
    private let isAppBundle: () -> Bool
    private let logger: ZMeterLogger
    private let fetchAuthStatus: AuthStatusFetcher
    private let requestAuthorization: AuthRequester
    private let enqueueRequest: RequestEnqueuer
    private let registerSystemDelegate: DelegateRegistrar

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
        requestAuthorization: @escaping AuthRequester = { completion in
            UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound],
                completionHandler: completion
            )
        },
        enqueueRequest: @escaping RequestEnqueuer = { request, completion in
            UNUserNotificationCenter.current().add(request, withCompletionHandler: completion)
        },
        registerSystemDelegate: @escaping DelegateRegistrar = { delegate in
            UNUserNotificationCenter.current().delegate = delegate
        }
    ) {
        self.isAppBundle = isAppBundle
        self.logger = logger
        self.fetchAuthStatus = fetchAuthStatus
        self.requestAuthorization = requestAuthorization
        self.enqueueRequest = enqueueRequest
        self.registerSystemDelegate = registerSystemDelegate
        authStatus = initialAuthStatus ?? (isAppBundle() ? .notDetermined : .unavailable)
        super.init()
    }

    /// Registers as `UNUserNotificationCenter.current().delegate` without prompting
    /// the user for notification permission.
    func registerDelegate() {
        guard isAppBundle(), !isDelegateInstalled else { return }
        registerSystemDelegate(self)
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
        onRequestAuthorization?()
        guard isAppBundle() else {
            updateStatus(.unavailable)
            completion?(.unavailable)
            return
        }
        if !isDelegateInstalled {
            registerSystemDelegate(self)
            isDelegateInstalled = true
        }
        let requestAuthorization = requestAuthorization
        fetchAuthStatus { [weak self] current in
            if current != .notDetermined {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    updateStatus(current)
                    completion?(current)
                }
                return
            }
            requestAuthorization { [weak self] granted, _ in
                let resolved: QuotaNotificationAuthStatus = granted ? .authorized : .denied
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    updateStatus(resolved)
                    completion?(resolved)
                }
            }
        }
    }

    nonisolated static func notificationIdentifier(for event: QuotaAlertEvent) -> String {
        switch event.kind {
        case let .low(_, thresholdPercent, _):
            let threshold = QuotaDisplaySettings.sanitizeThreshold(thresholdPercent)
            return "zmeter.quota.\(event.accountKey).\(event.window.rawValue).low.\(threshold)"
        case .pace:
            return "zmeter.quota.\(event.accountKey).\(event.window.rawValue).pace"
        case .reset:
            return "zmeter.quota.\(event.accountKey).\(event.window.rawValue).reset"
        case let .authExpired(source, _):
            return "zmeter.quota.auth.\(source.rawValue)"
        }
    }

    func deliver(_ event: QuotaAlertEvent) {
        onDeliverEvent?(event)
        guard isAppBundle(), authStatus == .authorized else { return }
        let copy = QuotaNotificationContentBuilder.content(for: event)
        let identifier = Self.notificationIdentifier(for: event)
        postNotification(identifier: identifier, title: copy.title, body: copy.body)
    }

    func sendTestNotification(
        thresholdPercent: Int,
        completion: (@MainActor @Sendable (String?) -> Void)? = nil
    ) {
        sendTestNotification(
            thresholds: [QuotaDisplaySettings.sanitizeThreshold(thresholdPercent)],
            paceAlertsEnabled: false,
            completion: completion
        )
    }

    func sendTestNotification(
        thresholds: [Int],
        paceAlertsEnabled: Bool = false,
        completion: (@MainActor @Sendable (String?) -> Void)? = nil
    ) {
        requestAuthorizationIfNeeded { [weak self] status in
            guard let self else { return }
            switch status {
            case .authorized:
                let copy = QuotaNotificationContentBuilder.testContent(
                    thresholds: thresholds,
                    paceAlertsEnabled: paceAlertsEnabled
                )
                postNotification(
                    identifier: "zmeter.quota.test.\(UUID().uuidString)",
                    title: copy.title,
                    body: copy.body
                ) { error in
                    completion?(error.map { ZMeterLogger.redact($0.localizedDescription) })
                }
            case .denied:
                completion?(L("Notifications blocked"))
            case .unavailable:
                completion?(L("Notifications require app bundle"))
            case .notDetermined:
                completion?(L("Notification permission was not granted"))
            }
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

    func postNotification(
        identifier: String,
        title: String,
        body: String,
        userInfo: [AnyHashable: Any] = [:],
        completion: (@MainActor @Sendable (Error?) -> Void)? = nil
    ) {
        guard isAppBundle() else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if !userInfo.isEmpty {
            content.userInfo = userInfo
        }

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        let logger = logger
        enqueueRequest(request) { error in
            if let error {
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
            if let completion {
                Task { @MainActor in
                    completion(error)
                }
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
}

extension QuotaNotificationManager: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let terminalContext = Self.sessionTerminalContext(from: response.notification.request.content.userInfo)
        Task { @MainActor [weak self] in
            if let terminalContext {
                self?.onSessionNotificationClick?(terminalContext)
            } else {
                self?.onNotificationClick?()
            }
        }
        completionHandler()
    }
}
