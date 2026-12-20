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
        syncAll()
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
        let settings = store.quotaSettings
        guard settings.notchHUDEnabled else {
            isHovered = false
            cancelHoverTasks()
            viewModel.isExpanded = false
            removeScreenObservers()
            closePanel()
            return
        }

        installScreenObserversIfNeeded()

        let snapshot = NotchHUDSnapshot.build(
            liveAgents: store.liveAgents,
            statusBarQuotas: store.statusBarQuotas,
            activeQuotas: store.activeQuotas,
            settings: settings,
            quotaHealth: store.quotaHealth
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
        store.$quotaSettings
            .removeDuplicates()
            .sink { [weak self] _ in self?.syncAll() }
            .store(in: &cancellables)

        store.$liveAgents
            .removeDuplicates()
            .sink { [weak self] _ in self?.syncAll() }
            .store(in: &cancellables)

        store.$quotas
            .removeDuplicates()
            .sink { [weak self] _ in self?.syncAll() }
            .store(in: &cancellables)

        store.$quotaHealth
            .removeDuplicates()
            .sink { [weak self] _ in self?.syncAll() }
            .store(in: &cancellables)

        store.$subscriptions
            .sink { [weak self] _ in self?.syncAll() }
            .store(in: &cancellables)

        store.$snapshot
            .sink { [weak self] _ in self?.syncAll() }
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
