import UserNotifications

extension AppDelegate: UNUserNotificationCenterDelegate {
    func configureSpendBudgetNotifications() {
        if SystemSpendBudgetNotificationCenter.isSupportedBundle {
            UNUserNotificationCenter.current().delegate = self
        }
    }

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
            self?.store.closeSettings()
            self?.presentInteractivePopover()
            completionHandler()
        }
    }
}
