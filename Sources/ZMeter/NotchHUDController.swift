import AppKit
import Combine
import SwiftUI
import ZMeterCore

/// Borderless, non-activating floating panel that hosts the Notch Live Activity
/// HUD across Spaces and full-screen apps without ever stealing keyboard focus.
final class NotchHUDPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isReleasedWhenClosed = false
        isMovable = false
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Container view that installs an `.activeAlways` tracking area so hover
/// expansion works even while another full-screen application is active.
final class NotchHoverContainerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with _: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with _: NSEvent) {
        onHoverChanged?(false)
    }
}

/// Owns the Notch Live Activity `NSPanel`, subscribes to `Store` telemetry
/// (adding zero background timers), and repositions cleanly across screen and
/// Space transitions.
@MainActor
final class NotchHUDController {
    private let store: Store
    private let viewModel = NotchHUDViewModel()
    private var panel: NotchHUDPanel?
    private var hostingView: NSHostingView<NotchHUDView>?
    private var cancellables = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var collapseWorkItem: DispatchWorkItem?
    private var shrinkFrameWorkItem: DispatchWorkItem?

    private static let collapseDebounceInterval: TimeInterval = 0.16
    private static let shrinkFrameDelay: TimeInterval = 0.22

    var isPanelVisible: Bool {
        panel?.isVisible ?? false
    }

    var hasActiveScreenObservers: Bool {
        screenObserver != nil || spaceObserver != nil
    }

    init(
        store: Store,
        onOpenPopover: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.store = store
        viewModel.onOpenPopover = onOpenPopover
        viewModel.onOpenSettings = onOpenSettings
        bindStore()
        syncAll()
    }

    func tearDown() {
        cancelHoverWorkItems()
        removeScreenObservers()
        closePanel()
        cancellables.removeAll()
    }

    private func bindStore() {
        store.$quotaSettings
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.syncAll()
            }
            .store(in: &cancellables)

        store.$liveAgents
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.syncAll()
            }
            .store(in: &cancellables)

        store.$quotas
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.syncAll()
            }
            .store(in: &cancellables)

        store.$quotaHealth
            .removeDuplicates()
            .sink { [weak self] _ in
                self?.syncAll()
            }
            .store(in: &cancellables)

        store.$subscriptions
            .sink { [weak self] _ in
                self?.syncAll()
            }
            .store(in: &cancellables)

        store.$snapshot
            .sink { [weak self] _ in
                self?.syncAll()
            }
            .store(in: &cancellables)
    }

    func syncAll() {
        let settings = store.quotaSettings
        guard settings.notchHUDEnabled else {
            cancelHoverWorkItems()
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

        if snapshot.shouldAutoHide, !viewModel.isExpanded {
            panel?.orderOut(nil)
            return
        }

        let descriptors = NSScreen.screens.map(NotchScreenDescriptor.init(screen:))
        let mainDescriptor = NSScreen.main.map(NotchScreenDescriptor.init(screen:))
        guard let target = NotchGeometry.targetDescriptor(
            from: descriptors,
            mainScreen: mainDescriptor,
            showOnExternalDisplays: settings.notchHUDShowOnExternalDisplays
        ) else {
            panel?.orderOut(nil)
            return
        }

        let geometry = NotchGeometry.resolve(for: target)
        viewModel.geometry = geometry
        showAndPositionPanel(geometry: geometry, expanded: viewModel.isExpanded)
    }

    private func ensurePanel(initialFrame: CGRect) -> NotchHUDPanel {
        if let existing = panel {
            return existing
        }
        let created = NotchHUDPanel(contentRect: initialFrame)
        let container = NotchHoverContainerView(frame: NSRect(origin: .zero, size: initialFrame.size))
        container.autoresizingMask = [.width, .height]
        container.onHoverChanged = { [weak self] inside in
            Task { @MainActor [weak self] in
                self?.handleHoverChanged(inside)
            }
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

    private func showAndPositionPanel(geometry: NotchGeometry, expanded: Bool) {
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

    private func measuredExpandedHeight(geometry: NotchGeometry) -> CGFloat {
        let agentRows = max(viewModel.snapshot.agents.count, 1)
        let quotaRows = max(viewModel.snapshot.quotas.count, 1)
        let maxRows = max(agentRows, quotaRows)
        let contentHeight = CGFloat(maxRows) * 34 + 62
        return geometry.compactHeight + contentHeight
    }

    private func handleHoverChanged(_ inside: Bool) {
        guard store.quotaSettings.notchHUDEnabled else { return }
        if inside {
            cancelHoverWorkItems()
            guard !viewModel.isExpanded else { return }
            if let geometry = viewModel.geometry {
                showAndPositionPanel(geometry: geometry, expanded: true)
            }
            viewModel.isExpanded = true
        } else {
            collapseWorkItem?.cancel()
            let collapseItem = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.collapsePanel()
                }
            }
            collapseWorkItem = collapseItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + Self.collapseDebounceInterval,
                execute: collapseItem
            )
        }
    }

    private func collapsePanel() {
        guard viewModel.isExpanded else { return }
        viewModel.isExpanded = false
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let delay = reduceMotion ? 0 : Self.shrinkFrameDelay

        shrinkFrameWorkItem?.cancel()
        let shrinkItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.viewModel.isExpanded else { return }
                if viewModel.snapshot.shouldAutoHide {
                    panel?.orderOut(nil)
                } else if let geometry = viewModel.geometry {
                    showAndPositionPanel(geometry: geometry, expanded: false)
                }
            }
        }
        shrinkFrameWorkItem = shrinkItem
        if delay <= 0 {
            shrinkItem.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: shrinkItem)
        }
    }

    private func closePanel() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        hostingView = nil
    }

    private func cancelHoverWorkItems() {
        collapseWorkItem?.cancel()
        collapseWorkItem = nil
        shrinkFrameWorkItem?.cancel()
        shrinkFrameWorkItem = nil
    }

    private func installScreenObserversIfNeeded() {
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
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
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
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

    private func removeScreenObservers() {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        if let observer = spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            spaceObserver = nil
        }
    }
}
