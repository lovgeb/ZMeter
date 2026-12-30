import Foundation

/// Display scope matching the subset of providers rendered by each widget family.
public enum WidgetDisplayScope: Equatable, Sendable {
    case small
    case medium
    case large
    case extraLarge
}

/// Bounded provider slice rendered in `.systemLarge` widgets.
public struct WidgetLargeDisplaySlice: Equatable, Sendable {
    public let items: [StatusBarQuotaItem]
    public let overflowCount: Int

    public init(items: [StatusBarQuotaItem], overflowCount: Int) {
        self.items = items
        self.overflowCount = max(0, overflowCount)
    }
}

/// Computes the next WidgetKit timeline reload date around the reset timestamps
/// of a widget's displayed quotas.
public enum WidgetRefreshSchedule {
    public static let defaultRefreshInterval: TimeInterval = 15 * 60
    public static let minimumRefreshInterval: TimeInterval = 60
    public static let resetBufferInterval: TimeInterval = 5

    public static func nextRefreshDate(
        for snapshot: WidgetSnapshot?,
        providerKey: String? = nil,
        scope: WidgetDisplayScope = .medium,
        now: Date = Date()
    ) -> Date {
        let defaultNext = now.addingTimeInterval(defaultRefreshInterval)
        guard let snapshot else { return defaultNext }
        let isUncapped = scope == .large || scope == .extraLarge
        let resolution = snapshot.resolveProvider(forProviderKey: providerKey, uncapped: isUncapped)
        if resolution.isPinnedUnavailable {
            return defaultNext
        }
        let displayed: [ProviderQuota] = switch scope {
        case .small:
            resolution.items.first.map { [$0.quota] } ?? []
        case .medium:
            resolution.items.map(\.quota)
        case .large:
            snapshot.largeWidgetDisplaySlice(forProviderKey: providerKey).items.map(\.quota)
        case .extraLarge:
            snapshot.extraLargeWidgetDisplaySlice(forProviderKey: providerKey).items.map(\.quota)
        }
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
    private final class Registration: @unchecked Sendable {
        private let lock = NSLock()
        private var localToken: NSObjectProtocol?
        private var isDarwinRegistered: Bool

        init(localToken: NSObjectProtocol, isDarwinRegistered: Bool) {
            self.localToken = localToken
            self.isDarwinRegistered = isDarwinRegistered
        }

        func invalidate(observerPointer: UnsafeRawPointer) {
            let (token, shouldRemoveDarwin): (NSObjectProtocol?, Bool) = lock.withLock {
                let currentToken = localToken
                localToken = nil
                let wasRegistered = isDarwinRegistered
                isDarwinRegistered = false
                return (currentToken, wasRegistered)
            }
            if let token {
                NotificationCenter.default.removeObserver(token)
            }
            #if os(macOS)
                if shouldRemoveDarwin {
                    let center = CFNotificationCenterGetDarwinNotifyCenter()
                    CFNotificationCenterRemoveObserver(
                        center,
                        observerPointer,
                        CFNotificationName(WidgetRefreshSignal.darwinNotificationName as CFString),
                        nil
                    )
                }
            #endif
        }
    }

    private let registration: Registration

    public init(onRefreshRequested: @escaping @MainActor @Sendable () -> Void) {
        let localToken = NotificationCenter.default.addObserver(
            forName: WidgetRefreshSignal.localNotificationName,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                onRefreshRequested()
            }
        }

        #if os(macOS)
            let isDarwinRegistered = true
        #else
            let isDarwinRegistered = false
        #endif
        registration = Registration(localToken: localToken, isDarwinRegistered: isDarwinRegistered)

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
        #endif
    }

    public func invalidate() {
        registration.invalidate(observerPointer: Unmanaged.passUnretained(self).toOpaque())
    }

    deinit {
        registration.invalidate(observerPointer: Unmanaged.passUnretained(self).toOpaque())
    }
}
