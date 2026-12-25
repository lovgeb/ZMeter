import AppKit
import Foundation
import ZMeterCore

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

    /// Returns true when any attached display reports a physical camera housing notch.
    static func hasPhysicalNotch(in screens: [NotchScreenDescriptor]) -> Bool {
        screens.contains(where: \.hasPhysicalNotch)
    }

    /// Selects the display that should host the notch HUD according to `displayTarget`:
    /// - `.builtInNotch`: prefers the primary display if it has a physical notch, otherwise
    ///   any notched display; returns `nil` on non-notched Macs.
    /// - `.primaryDisplay`: pins to the primary display (`screens.first`) so background
    ///   telemetry refreshes never jump monitors.
    /// - `.activeDisplay`: follows the display hosting the active window (`mainScreen`).
    static func targetDescriptor(
        from screens: [NotchScreenDescriptor],
        mainScreen: NotchScreenDescriptor?,
        displayTarget: NotchHUDDisplayTarget
    ) -> NotchScreenDescriptor? {
        switch displayTarget {
        case .builtInNotch:
            if let primary = screens.first, primary.hasPhysicalNotch {
                return primary
            }
            return screens.first(where: \.hasPhysicalNotch)
        case .primaryDisplay:
            return screens.first ?? mainScreen
        case .activeDisplay:
            return mainScreen ?? screens.first
        }
    }

    /// Backwards-compatible overload mapping the legacy boolean external-display toggle
    /// to `.primaryDisplay` (pinned) or `.builtInNotch`.
    static func targetDescriptor(
        from screens: [NotchScreenDescriptor],
        mainScreen: NotchScreenDescriptor?,
        showOnExternalDisplays: Bool
    ) -> NotchScreenDescriptor? {
        targetDescriptor(
            from: screens,
            mainScreen: mainScreen,
            displayTarget: showOnExternalDisplays ? .primaryDisplay : .builtInNotch
        )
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
