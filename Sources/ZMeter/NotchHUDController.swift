import AppKit
import Combine
import SwiftUI
import ZMeterCore

/// Owns the Notch Live Activity `NSPanel`, subscribes to `Store` telemetry
/// (adding zero background timers), and repositions cleanly across screen and
/// Space transitions.
@MainActor
final class NotchHUDController {
    struct Dependencies {
        let notificationCenter: NotificationCenter
        let workspaceNotificationCenter: NotificationCenter
        let screenProvider: @MainActor () -> ([NotchScreenDescriptor], NotchScreenDescriptor?)
        let reduceMotionProvider: @MainActor () -> Bool
        let collapseDebounceInterval: TimeInterval
        let shrinkFrameDelay: TimeInterval

        init(
            notificationCenter: NotificationCenter = .default,
            workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
            screenProvider: @escaping @MainActor () -> ([NotchScreenDescriptor], NotchScreenDescriptor?) = {
                (
                    NSScreen.screens.map(NotchScreenDescriptor.init(screen:)),
                    NSScreen.main.map(NotchScreenDescriptor.init(screen:))
                )
            },
            reduceMotionProvider: @escaping @MainActor () -> Bool = {
                NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            },
            collapseDebounceInterval: TimeInterval = NotchHUDController.defaultCollapseDebounceInterval,
            shrinkFrameDelay: TimeInterval = NotchHUDController.defaultShrinkFrameDelay
        ) {
            self.notificationCenter = notificationCenter
            self.workspaceNotificationCenter = workspaceNotificationCenter
            self.screenProvider = screenProvider
            self.reduceMotionProvider = reduceMotionProvider
            self.collapseDebounceInterval = collapseDebounceInterval
            self.shrinkFrameDelay = shrinkFrameDelay
        }
    }

    static let defaultCollapseDebounceInterval: TimeInterval = 0.16
    static let defaultShrinkFrameDelay: TimeInterval = 0.22

    private let store: Store
    private let viewModel = NotchHUDViewModel()
    private let dependencies: Dependencies
    private var panel: NotchHUDPanel?
    private var hostingView: NSHostingView<NotchHUDView>?
    private var cancellables = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var collapseTask: Task<Void, Never>?
    private var shrinkFrameTask: Task<Void, Never>?
    private(set) var isHovered = false
    private(set) var isCollapsing = false

    var isPanelVisible: Bool { panel?.isVisible ?? false }
    var isExpanded: Bool { viewModel.isExpanded }
    var currentPanelFrame: CGRect? { panel?.frame }
    var hasActiveScreenObservers: Bool { screenObserver != nil || spaceObserver != nil }
    var screenObserverForTesting: AnyObject? { screenObserver }
    var spaceObserverForTesting: AnyObject? { spaceObserver }

    private struct StoreState {
        let settings: QuotaDisplaySettings
        let liveAgents: [LiveAgent]
        let quotas: [ProviderQuota]
        let quotaHealth: QuotaHealthState
        let subscriptions: [String: [AgentSubscription]]
        let snapshot: UsageSnapshot?
    }

    init(
        store: Store,
        onOpenPopover: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        dependencies: Dependencies = Dependencies()
    ) {
        self.store = store
        self.dependencies = dependencies
        viewModel.onOpenPopover = onOpenPopover
        viewModel.onOpenSettings = onOpenSettings
        bindStore()
    }

    deinit {
        collapseTask?.cancel()
        shrinkFrameTask?.cancel()
        if let screenObserver {
            dependencies.notificationCenter.removeObserver(screenObserver)
        }
        if let spaceObserver {
            dependencies.workspaceNotificationCenter.removeObserver(spaceObserver)
        }
    }

    func tearDown() {
        isHovered = false
        cancelHoverTasks()
        removeScreenObservers()
        closePanel()
        cancellables.removeAll()
    }

    func syncAll() {
        sync(with: StoreState(
            settings: store.quotaSettings,
            liveAgents: store.liveAgents,
            quotas: store.quotas,
            quotaHealth: store.quotaHealth,
            subscriptions: store.subscriptions,
            snapshot: store.snapshot
        ))
    }

    private func sync(with state: StoreState) {
        let settings = state.settings
        guard settings.notchHUDEnabled else {
            isHovered = false
            cancelHoverTasks()
            viewModel.isExpanded = false
            removeScreenObservers()
            closePanel()
            return
        }

        installScreenObserversIfNeeded()

        let context = Self.quotaDefaultContext(
            subscriptions: state.subscriptions,
            snapshot: state.snapshot
        )
        let resolvedMode = StatusBarQuotaMode.resolve(from: state.quotas, settings: settings, context: context)
        let statusBarQuotas = resolvedMode.displayedQuotas
        let activeQuotas = settings.statusBarSourceMode == .autoLimiting
            ? statusBarQuotas + settings.resolvedTodayCardQuotas(from: state.quotas, context: context)
            : settings.activeTrackedQuotas(from: state.quotas, context: context)
        let snapshot = NotchHUDSnapshot.build(
            liveAgents: state.liveAgents,
            statusBarQuotas: statusBarQuotas,
            activeQuotas: activeQuotas,
            settings: settings,
            quotaHealth: state.quotaHealth
        )
        viewModel.snapshot = snapshot

        if snapshot.shouldAutoHide, !viewModel.isExpanded, !isCollapsing {
            panel?.orderOut(nil)
            return
        }

        let (descriptors, mainDescriptor) = dependencies.screenProvider()
        guard let target = NotchGeometry.targetDescriptor(
            from: descriptors,
            mainScreen: mainDescriptor,
            showOnExternalDisplays: settings.notchHUDShowOnExternalDisplays
        ) else {
            isHovered = false
            cancelHoverTasks()
            viewModel.isExpanded = false
            panel?.orderOut(nil)
            return
        }

        let geometry = NotchGeometry.resolve(for: target)
        viewModel.geometry = geometry
        showAndPositionPanel(geometry: geometry, expanded: viewModel.isExpanded || isCollapsing)
    }

    private static func quotaDefaultContext(
        subscriptions: [String: [AgentSubscription]],
        snapshot: UsageSnapshot?
    ) -> QuotaDefaultContext {
        let subscribedKeys = Set(subscriptions.keys.map { SubscriptionAttribution.canonicalKey(for: $0) })
        let recentPeriod = snapshot?.period(.month) ?? snapshot?.period(.day)
        var usageByProvider: [String: Int] = [:]
        if let recentPeriod {
            for (providerKey, usage) in recentPeriod.subscriptionUsage where usage.bucket.tokens > 0 {
                usageByProvider[providerKey] = usage.bucket.tokens
            }
        }
        return QuotaDefaultContext(
            subscribedProviderKeys: subscribedKeys,
            providerTokenUsage: usageByProvider
        )
    }

    func handleHoverChanged(_ inside: Bool) {
        guard store.quotaSettings.notchHUDEnabled else { return }
        if inside {
            isHovered = true
            cancelHoverTasks()
            guard !viewModel.isExpanded else { return }
            if let geometry = viewModel.geometry {
                showAndPositionPanel(geometry: geometry, expanded: true)
            }
            viewModel.isExpanded = true
        } else {
            isHovered = false
            collapseTask?.cancel()
            let debounceNanos = Self.nanoseconds(for: dependencies.collapseDebounceInterval)
            collapseTask = Task { @MainActor [weak self] in
                if debounceNanos > 0 {
                    try? await Task.sleep(nanoseconds: debounceNanos)
                }
                guard let self, !Task.isCancelled, !isHovered else { return }
                collapseTask = nil
                collapsePanel()
            }
        }
    }

    private func collapsePanel() {
        guard !isHovered, viewModel.isExpanded else { return }
        viewModel.isExpanded = false
        let delay = dependencies.reduceMotionProvider() ? 0 : dependencies.shrinkFrameDelay

        shrinkFrameTask?.cancel()
        shrinkFrameTask = nil

        if delay <= 0 {
            isCollapsing = false
            finishCollapseFrameTransition()
            return
        }

        isCollapsing = true
        let delayNanos = Self.nanoseconds(for: delay)
        shrinkFrameTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanos)
            guard let self, !Task.isCancelled, !isHovered, !viewModel.isExpanded else { return }
            shrinkFrameTask = nil
            isCollapsing = false
            finishCollapseFrameTransition()
        }
    }

    private func finishCollapseFrameTransition() {
        if viewModel.snapshot.shouldAutoHide {
            panel?.orderOut(nil)
        } else if let geometry = viewModel.geometry {
            showAndPositionPanel(geometry: geometry, expanded: false)
        }
    }

    private static func nanoseconds(for interval: TimeInterval) -> UInt64 {
        guard interval > 0 else { return 0 }
        return UInt64(interval * 1_000_000_000)
    }

    private func cancelHoverTasks() {
        collapseTask?.cancel()
        collapseTask = nil
        shrinkFrameTask?.cancel()
        shrinkFrameTask = nil
        isCollapsing = false
    }
}

private extension NotchHUDController {
    func bindStore() {
        let primaryState = Publishers.CombineLatest3(
            store.$quotaSettings.removeDuplicates(),
            store.$liveAgents.removeDuplicates(),
            store.$quotas.removeDuplicates()
        )
        let secondaryState = Publishers.CombineLatest3(
            store.$quotaHealth.removeDuplicates(),
            store.$subscriptions,
            store.$snapshot
        )
        primaryState
            .combineLatest(secondaryState)
            .sink { [weak self] primary, secondary in
                self?.sync(with: StoreState(
                    settings: primary.0,
                    liveAgents: primary.1,
                    quotas: primary.2,
                    quotaHealth: secondary.0,
                    subscriptions: secondary.1,
                    snapshot: secondary.2
                ))
            }
            .store(in: &cancellables)
    }

    func ensurePanel(initialFrame: CGRect) -> NotchHUDPanel {
        if let existing = panel {
            return existing
        }
        let created = NotchHUDPanel(contentRect: initialFrame)
        let container = NotchHoverContainerView(frame: NSRect(origin: .zero, size: initialFrame.size))
        container.autoresizingMask = [.width, .height]
        container.onHoverChanged = { [weak self] inside in
            self?.handleHoverChanged(inside)
        }

        let hosting = NSHostingView(rootView: NotchHUDView(viewModel: viewModel))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)

        created.contentView = container
        panel = created
        hostingView = hosting
        return created
    }

    func showAndPositionPanel(geometry: NotchGeometry, expanded: Bool) {
        let expandedHeight = measuredExpandedHeight(geometry: geometry)
        let frame = geometry.panelFrame(isExpanded: expanded, expandedHeight: expandedHeight)
        let activePanel = ensurePanel(initialFrame: frame)
        if activePanel.frame != frame {
            activePanel.setFrame(frame, display: true, animate: false)
        }
        if !activePanel.isVisible {
            activePanel.orderFrontRegardless()
        }
    }

    func measuredExpandedHeight(geometry: NotchGeometry) -> CGFloat {
        let agentRows = max(viewModel.snapshot.agents.count, 1)
        let quotaRows = max(viewModel.snapshot.quotas.count, 1)
        let maxRows = max(agentRows, quotaRows)
        let contentHeight = CGFloat(maxRows) * 34 + 62
        return geometry.compactHeight + contentHeight
    }

    func closePanel() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        hostingView = nil
    }

    func installScreenObserversIfNeeded() {
        if screenObserver == nil {
            screenObserver = dependencies.notificationCenter.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncAll()
                }
            }
        }
        if spaceObserver == nil {
            spaceObserver = dependencies.workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncAll()
                }
            }
        }
    }

    func removeScreenObservers() {
        if let observer = screenObserver {
            dependencies.notificationCenter.removeObserver(observer)
            screenObserver = nil
        }
        if let observer = spaceObserver {
            dependencies.workspaceNotificationCenter.removeObserver(observer)
            spaceObserver = nil
        }
    }
}
