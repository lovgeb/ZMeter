import Foundation
import ZMeterShared
#if canImport(WidgetKit)
    import WidgetKit
#endif

/// Coalesces rapid snapshot writes (e.g. concurrent reader arrivals during a refresh wave)
/// and throttles routine timeline reloads to stay within the macOS WidgetKit daily reload budget,
/// while allowing user-initiated display changes and API key tests to bypass the throttle.
@MainActor
final class DebouncedWidgetReloader {
    static let widgetKind = ZMeterWidgetKind.quota
    static let widgetKinds = ZMeterWidgetKind.allKinds
    static let defaultDebounceInterval: TimeInterval = 0.5
    static let defaultMinimumReloadInterval: TimeInterval = 15 * 60

    private let debounceInterval: TimeInterval
    private let minimumReloadInterval: TimeInterval
    private let now: () -> Date
    private let reloadHandler: @MainActor () -> Void
    private var pendingWorkItem: DispatchWorkItem?
    private var lastReloadAt: Date?

    init(
        debounceInterval: TimeInterval = DebouncedWidgetReloader.defaultDebounceInterval,
        minimumReloadInterval: TimeInterval = DebouncedWidgetReloader.defaultMinimumReloadInterval,
        now: @escaping () -> Date = Date.init,
        reloadHandler: @escaping @MainActor () -> Void = DebouncedWidgetReloader.defaultReloadHandler
    ) {
        self.debounceInterval = max(0, debounceInterval)
        self.minimumReloadInterval = max(0, minimumReloadInterval)
        self.now = now
        self.reloadHandler = reloadHandler
    }

    deinit {
        pendingWorkItem?.cancel()
    }

    func scheduleReload(immediate: Bool = false) {
        pendingWorkItem?.cancel()
        if immediate {
            fireReload()
            return
        }

        let currentTime = now()
        let throttleRemaining: TimeInterval
        if let lastReloadAt, minimumReloadInterval > 0 {
            let elapsed = max(0, currentTime.timeIntervalSince(lastReloadAt))
            throttleRemaining = max(0, minimumReloadInterval - elapsed)
        } else {
            throttleRemaining = 0
        }

        let delay = max(debounceInterval, throttleRemaining)
        if delay <= 0 {
            fireReload()
            return
        }

        let item = DispatchWorkItem { [weak self] in
            self?.fireReload()
        }
        pendingWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancel() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
    }

    private func fireReload() {
        pendingWorkItem = nil
        lastReloadAt = now()
        reloadHandler()
    }

    private static func defaultReloadHandler() {
        #if canImport(WidgetKit)
            for kind in widgetKinds {
                WidgetCenter.shared.reloadTimelines(ofKind: kind)
            }
        #endif
    }
}
