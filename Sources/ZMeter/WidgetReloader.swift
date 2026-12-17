import Foundation
#if canImport(WidgetKit)
    import WidgetKit
#endif

/// Coalesces rapid snapshot writes (e.g. concurrent reader arrivals during a refresh wave)
/// into a single `WidgetCenter.shared.reloadAllTimelines()` call.
@MainActor
final class DebouncedWidgetReloader {
    private let debounceInterval: TimeInterval
    private let reloadHandler: @MainActor () -> Void
    private var pendingWorkItem: DispatchWorkItem?

    init(
        debounceInterval: TimeInterval = 0.5,
        reloadHandler: @escaping @MainActor () -> Void = DebouncedWidgetReloader.defaultReloadHandler
    ) {
        self.debounceInterval = max(0, debounceInterval)
        self.reloadHandler = reloadHandler
    }

    deinit {
        pendingWorkItem?.cancel()
    }

    func scheduleReload() {
        pendingWorkItem?.cancel()
        if debounceInterval <= 0 {
            pendingWorkItem = nil
            reloadHandler()
            return
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingWorkItem = nil
            reloadHandler()
        }
        pendingWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }

    func cancel() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
    }

    private static func defaultReloadHandler() {
        #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
