import Foundation
import UserNotifications
import ZMeterCore

enum SpendBudgetNotificationAuthStatus: Equatable, Sendable {
    case notDetermined
    case denied
    case authorized
}

struct SpendBudgetNotificationPayload: Equatable, Sendable {
    let identifier: String
    let title: String
    let body: String
}

protocol SpendBudgetNotificationCentering: Sendable {
    func authorizationStatus() async -> SpendBudgetNotificationAuthStatus
    func requestAuthorization() async -> Bool
    func deliver(_ payload: SpendBudgetNotificationPayload) async throws
}

/// Production `UNUserNotificationCenter` adapter guarded against non-app-bundle test runners.
struct SystemSpendBudgetNotificationCenter: SpendBudgetNotificationCentering {
    static let notificationActionKey = "zmeterAction"
    static let openPopoverActionValue = "openPopover"

    static var isSupportedBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func authorizationStatus() async -> SpendBudgetNotificationAuthStatus {
        guard Self.isSupportedBundle else { return .denied }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            return .notDetermined
        case .authorized, .provisional, .ephemeral:
            return .authorized
        case .denied:
            return .denied
        @unknown default:
            return .denied
        }
    }

    func requestAuthorization() async -> Bool {
        guard Self.isSupportedBundle else { return false }
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    func deliver(_ payload: SpendBudgetNotificationPayload) async throws {
        guard Self.isSupportedBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        content.userInfo = [Self.notificationActionKey: Self.openPopoverActionValue]

        let request = UNNotificationRequest(
            identifier: payload.identifier,
            content: content,
            trigger: nil
        )
        try await UNUserNotificationCenter.current().add(request)
    }
}

/// Coordinates deduplicated macOS local notifications for spend budget threshold crossings.
@MainActor
final class SpendBudgetAlertCoordinator {
    static let notifiedKeysDefaultsKey = "spendBudgetNotifiedAlertKeysV1"
    static let dismissedBannerKeysDefaultsKey = "dismissedSpendBudgetAlertsV1"
    static let notificationsEnabledDefaultsKey = "spendBudgetNotificationsEnabledV1"

    private static let maxStoredKeys = 200

    private let center: any SpendBudgetNotificationCentering
    private let defaults: UserDefaults
    private var notifiedKeys: Set<String>
    private var inFlightKeys: Set<String> = []
    private var isRequestingAuthorization = false

    init(
        center: any SpendBudgetNotificationCentering = SystemSpendBudgetNotificationCenter(),
        defaults: UserDefaults = ZMeterDefaults.shared
    ) {
        self.center = center
        self.defaults = defaults
        notifiedKeys = Set(defaults.stringArray(forKey: Self.notifiedKeysDefaultsKey) ?? [])
    }

    static func loadDismissedBannerKeys(from defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: dismissedBannerKeysDefaultsKey) ?? [])
    }

    static func saveDismissedBannerKeys(_ keys: Set<String>, to defaults: UserDefaults) {
        let trimmed = Array(keys.sorted().suffix(maxStoredKeys))
        defaults.set(trimmed, forKey: dismissedBannerKeysDefaultsKey)
    }

    static func loadNotificationsEnabled(from defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: notificationsEnabledDefaultsKey) != nil else {
            return true
        }
        return defaults.bool(forKey: notificationsEnabledDefaultsKey)
    }

    static func saveNotificationsEnabled(_ enabled: Bool, to defaults: UserDefaults) {
        defaults.set(enabled, forKey: notificationsEnabledDefaultsKey)
    }

    func authorizationStatus() async -> SpendBudgetNotificationAuthStatus {
        await center.authorizationStatus()
    }

    func requestAuthorizationStatusIfNeeded() async -> SpendBudgetNotificationAuthStatus {
        let status = await center.authorizationStatus()
        switch status {
        case .authorized, .denied:
            return status
        case .notDetermined:
            guard !isRequestingAuthorization else { return .notDetermined }
            isRequestingAuthorization = true
            defer { isRequestingAuthorization = false }
            if await center.requestAuthorization() {
                return .authorized
            }
            let refreshed = await center.authorizationStatus()
            return refreshed == .authorized ? .authorized : .denied
        }
    }

    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        await requestAuthorizationStatusIfNeeded() == .authorized
    }

    func evaluateAndNotify(
        snapshot: UsageSnapshot?,
        settings: QuotaDisplaySettings,
        currencyContext: CurrencyDisplayContext,
        notificationsEnabled: Bool,
        agentDisplayName: @escaping (String) -> String = { AgentStyle.displayName(for: $0) },
        chinese: Bool = prefersChinese
    ) {
        guard notificationsEnabled, let snapshot else { return }
        let breaches = SpendBudgetEvaluator.evaluateCurrentBreaches(in: snapshot, settings: settings)
        guard !breaches.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await deliverNewBreaches(
                breaches,
                currencyContext: currencyContext,
                agentDisplayName: agentDisplayName,
                chinese: chinese
            )
        }
    }

    @discardableResult
    func evaluateAndNotifyNow(
        snapshot: UsageSnapshot?,
        settings: QuotaDisplaySettings,
        currencyContext: CurrencyDisplayContext,
        notificationsEnabled: Bool,
        agentDisplayName: (String) -> String = { AgentStyle.displayName(for: $0) },
        chinese: Bool = prefersChinese
    ) async -> [SpendBudgetNotificationPayload] {
        guard notificationsEnabled, let snapshot else { return [] }
        let breaches = SpendBudgetEvaluator.evaluateCurrentBreaches(in: snapshot, settings: settings)
        guard !breaches.isEmpty else { return [] }
        return await deliverNewBreaches(
            breaches,
            currencyContext: currencyContext,
            agentDisplayName: agentDisplayName,
            chinese: chinese
        )
    }

    private func deliverNewBreaches(
        _ breaches: [SpendBudgetBreach],
        currencyContext: CurrencyDisplayContext,
        agentDisplayName: (String) -> String,
        chinese: Bool
    ) async -> [SpendBudgetNotificationPayload] {
        let pending = breaches.filter { breach in
            let id = breach.alertKey.identifier
            return !notifiedKeys.contains(id) && !inFlightKeys.contains(id)
        }
        guard !pending.isEmpty else { return [] }

        let status = await center.authorizationStatus()
        guard status == .authorized else { return [] }

        var delivered: [SpendBudgetNotificationPayload] = []
        for breach in pending {
            let key = breach.alertKey.identifier
            guard !notifiedKeys.contains(key), !inFlightKeys.contains(key) else { continue }
            inFlightKeys.insert(key)
            defer { inFlightKeys.remove(key) }

            let payload = SpendBudgetNotificationPayload(
                identifier: "zmeter.budget.\(key)",
                title: SpendBudgetFormatter.breachTitle(
                    for: breach,
                    agentDisplayName: agentDisplayName,
                    chinese: chinese
                ),
                body: SpendBudgetFormatter.breachDetail(
                    for: breach,
                    currencyContext: currencyContext,
                    chinese: chinese
                )
            )
            do {
                try await center.deliver(payload)
                notifiedKeys.insert(key)
                persistNotifiedKeys()
                delivered.append(payload)
            } catch {
                continue
            }
        }
        return delivered
    }

    private func persistNotifiedKeys() {
        let trimmed = Array(notifiedKeys.sorted().suffix(Self.maxStoredKeys))
        defaults.set(trimmed, forKey: Self.notifiedKeysDefaultsKey)
    }
}
