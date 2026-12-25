import AppKit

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
    var onHoverChanged: (@MainActor (Bool) -> Void)?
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

extension NotchHUDController {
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
}
