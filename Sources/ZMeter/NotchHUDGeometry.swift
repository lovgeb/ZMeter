import AppKit
import Foundation

/// Pure geometry snapshot of an `NSScreen` so notch detection and frame
/// math stay deterministic and unit-testable without real displays.
struct NotchScreenDescriptor: Equatable, Sendable {
    let frame: CGRect
    let visibleFrame: CGRect
    let safeAreaInsetsTop: CGFloat
    let auxiliaryTopLeftArea: CGRect?
    let auxiliaryTopRightArea: CGRect?

    init(
        frame: CGRect,
        visibleFrame: CGRect? = nil,
        safeAreaInsetsTop: CGFloat,
        auxiliaryTopLeftArea: CGRect? = nil,
        auxiliaryTopRightArea: CGRect? = nil
    ) {
        self.frame = frame
        self.visibleFrame = visibleFrame ?? frame
        self.safeAreaInsetsTop = safeAreaInsetsTop
        self.auxiliaryTopLeftArea = auxiliaryTopLeftArea
        self.auxiliaryTopRightArea = auxiliaryTopRightArea
    }

    @MainActor
    init(screen: NSScreen) {
        frame = screen.frame
        visibleFrame = screen.visibleFrame
        safeAreaInsetsTop = screen.safeAreaInsets.top
        auxiliaryTopLeftArea = screen.auxiliaryTopLeftArea
        auxiliaryTopRightArea = screen.auxiliaryTopRightArea
    }

    /// True when macOS reports a top safe-area inset for the camera housing.
    var hasPhysicalNotch: Bool {
        safeAreaInsetsTop > 0
    }
}

/// Resolved notch placement metrics for a single target display.
struct NotchGeometry: Equatable, Sendable {
    static let defaultPhysicalNotchWidth: CGFloat = 180
    static let physicalWingWidth: CGFloat = 86
    static let virtualCompactWidth: CGFloat = 248
    static let virtualCompactHeight: CGFloat = 28
    static let expandedWidth: CGFloat = 420
    static let expandedMinHeight: CGFloat = 188
    static let expandedMaxHeight: CGFloat = 256
    static let screenHorizontalMargin: CGFloat = 8

    let screenFrame: CGRect
    let hasPhysicalNotch: Bool
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let notchCenterX: CGFloat

    private var maxAvailableWidth: CGFloat {
        max(0, screenFrame.width - Self.screenHorizontalMargin * 2)
    }

    var compactWidth: CGFloat {
        let maxWidth = maxAvailableWidth
        if hasPhysicalNotch {
            let flanked = notchWidth + Self.physicalWingWidth * 2
            return min(max(flanked, Self.virtualCompactWidth), maxWidth)
        }
        return min(Self.virtualCompactWidth, maxWidth)
    }

    var compactHeight: CGFloat {
        hasPhysicalNotch ? max(notchHeight, Self.virtualCompactHeight) : Self.virtualCompactHeight
    }

    var expandedPanelWidth: CGFloat {
        min(Self.expandedWidth, max(compactWidth, maxAvailableWidth))
    }

    static func resolve(for descriptor: NotchScreenDescriptor) -> NotchGeometry {
        guard descriptor.hasPhysicalNotch else {
            return NotchGeometry(
                screenFrame: descriptor.frame,
                hasPhysicalNotch: false,
                notchWidth: 0,
                notchHeight: virtualCompactHeight,
                notchCenterX: descriptor.frame.midX
            )
        }
        let notchHeight = max(descriptor.safeAreaInsetsTop, virtualCompactHeight)
        if let left = descriptor.auxiliaryTopLeftArea, let right = descriptor.auxiliaryTopRightArea {
            if right.minX > left.maxX {
                return NotchGeometry(
                    screenFrame: descriptor.frame,
                    hasPhysicalNotch: true,
                    notchWidth: max(right.minX - left.maxX, 120),
                    notchHeight: notchHeight,
                    notchCenterX: (left.maxX + right.minX) / 2
                )
            }
        }
        return NotchGeometry(
            screenFrame: descriptor.frame,
            hasPhysicalNotch: true,
            notchWidth: defaultPhysicalNotchWidth,
            notchHeight: notchHeight,
            notchCenterX: descriptor.frame.midX
        )
    }

    /// Selects the display that should host the notch HUD:
    /// - Prefers the main display if it has a physical notch, otherwise any notched display.
    /// - Falls back to a non-notched display only when `showOnExternalDisplays` is enabled.
    static func targetDescriptor(
        from screens: [NotchScreenDescriptor],
        mainScreen: NotchScreenDescriptor?,
        showOnExternalDisplays: Bool
    ) -> NotchScreenDescriptor? {
        if showOnExternalDisplays {
            return mainScreen ?? screens.first
        }
        if let mainScreen, mainScreen.hasPhysicalNotch {
            return mainScreen
        }
        return screens.first(where: \.hasPhysicalNotch)
    }

    /// Computes the screen-space `NSWindow` frame pinned to the top edge of
    /// the target display and centered over the physical or virtual notch.
    func panelFrame(isExpanded: Bool, expandedHeight: CGFloat? = nil) -> CGRect {
        let width = isExpanded ? expandedPanelWidth : compactWidth
        let height: CGFloat = if isExpanded {
            min(
                max(expandedHeight ?? Self.expandedMinHeight, compactHeight + 120),
                Self.expandedMaxHeight
            )
        } else {
            compactHeight
        }
        let minXBound = screenFrame.minX + Self.screenHorizontalMargin
        let maxXBound = screenFrame.maxX - width - Self.screenHorizontalMargin
        let idealX = notchCenterX - width / 2
        let clampedX = maxXBound >= minXBound
            ? min(max(idealX, minXBound), maxXBound)
            : screenFrame.minX
        let originY = screenFrame.maxY - height
        return CGRect(x: round(clampedX), y: round(originY), width: round(width), height: round(height))
    }
}
