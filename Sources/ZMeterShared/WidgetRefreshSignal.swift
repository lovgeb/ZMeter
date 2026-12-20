import Foundation

/// Computes the next WidgetKit timeline reload date around the reset timestamps
/// of a widget's displayed quotas.
public enum WidgetRefreshSchedule {
    public static let defaultRefreshInterval: TimeInterval = 15 * 60
    public static let minimumRefreshInterval: TimeInterval = 60
    public static let resetBufferInterval: TimeInterval = 5

    public static func nextRefreshDate(
        for snapshot: WidgetSnapshot?,
        providerKey: String? = nil,
        uncapped: Bool = false,
        now: Date = Date()
    ) -> Date {
        let defaultNext = now.addingTimeInterval(defaultRefreshInterval)
        guard let snapshot else { return defaultNext }
        let displayed = snapshot.resolvedQuotas(forProviderKey: providerKey, uncapped: uncapped)
        guard let nextReset = WidgetResetFormatter.nextResetDate(in: displayed, after: now) else {
            return defaultNext
        }
        let resetRefresh = nextReset.addingTimeInterval(resetBufferInterval)
        return min(defaultNext, max(now.addingTimeInterval(minimumRefreshInterval), resetRefresh))
    }
}

/// Cross-process Darwin notification bridge allowing the sandboxed WidgetKit extension
/// to request a silent refresh from the running host ZMeter app without activating it.
public enum WidgetRefreshSignal {
    public static let darwinNotificationName = "com.zmeter.menubar.widget.refreshRequested"
    public static let localNotificationName = Notification.Name("com.zmeter.menubar.widget.refreshRequested.local")

    public static func post() {
        #if os(macOS)
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            CFNotificationCenterPostNotification(
                center,
                CFNotificationName(darwinNotificationName as CFString),
                nil,
                nil,
                true
            )
        #endif
    }
}

/// Observes `WidgetRefreshSignal` Darwin notifications and invokes a `@MainActor` handler.
@MainActor
public final class WidgetRefreshObserver {
    private let localToken: NSObjectProtocol
    private var isDarwinRegistered = false

    public init(onRefreshRequested: @escaping @MainActor () -> Void) {
        localToken = NotificationCenter.default.addObserver(
            forName: WidgetRefreshSignal.localNotificationName,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                onRefreshRequested()
            }
        }

        #if os(macOS)
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            CFNotificationCenterAddObserver(
                center,
                Unmanaged.passUnretained(self).toOpaque(),
                { _, _, _, _, _ in
                    NotificationCenter.default.post(
                        name: WidgetRefreshSignal.localNotificationName,
                        object: nil
                    )
                },
                WidgetRefreshSignal.darwinNotificationName as CFString,
                nil,
                .deliverImmediately
            )
            isDarwinRegistered = true
        #endif
    }

    public func invalidate() {
        NotificationCenter.default.removeObserver(localToken)
        #if os(macOS)
            if isDarwinRegistered {
                let center = CFNotificationCenterGetDarwinNotifyCenter()
                CFNotificationCenterRemoveObserver(
                    center,
                    Unmanaged.passUnretained(self).toOpaque(),
                    CFNotificationName(WidgetRefreshSignal.darwinNotificationName as CFString),
                    nil
                )
                isDarwinRegistered = false
            }
        #endif
    }

    deinit {
        NotificationCenter.default.removeObserver(localToken)
        #if os(macOS)
            if isDarwinRegistered {
                let center = CFNotificationCenterGetDarwinNotifyCenter()
                CFNotificationCenterRemoveObserver(
                    center,
                    Unmanaged.passUnretained(self).toOpaque(),
                    CFNotificationName(WidgetRefreshSignal.darwinNotificationName as CFString),
                    nil
                )
            }
        #endif
    }
}
