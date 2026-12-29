import SwiftUI

/// Shared interaction state tokens and formatting helpers for dock, Settings, and chrome controls.
enum ZChromeInteraction {
    static let focusBorderWidth: CGFloat = 1
    static let focusBorderOpacity: Double = 0.65
    static let pressedOpacity: Double = 0.65
    static let disabledOpacity: Double = 0.28
    static let unselectedTabHoverFillOpacity: Double = 0.05
    static let unselectedTabHoverLabelOpacity: Double = 0.84

    static var focusBorderColor: Color {
        Color.accentColor.opacity(focusBorderOpacity)
    }

    static func effectiveOpacity(isEnabled: Bool, isPressed: Bool) -> Double {
        guard isEnabled else { return disabledOpacity }
        return isPressed ? pressedOpacity : 1.0
    }

    static func effectiveHovering(_ hovering: Bool, isEnabled: Bool, isSelected: Bool = false) -> Bool {
        isEnabled && !isSelected && hovering
    }

    static func showsFocusRing(isFocused: Bool, isEnabled: Bool = true) -> Bool {
        isEnabled && isFocused
    }

    static func shortcutTooltip(_ title: String, shortcut: String) -> String {
        "\(title) (\(shortcut))"
    }
}

/// Draws a 1pt accent focus border when a control is keyboard-focused and enabled,
/// matching `FilterPillButtonStyle`.
struct ChromeFocusBorderModifier<BorderShape: InsettableShape>: ViewModifier {
    let shape: BorderShape
    var externalFocus: Bool?
    @FocusState private var internalFocus: Bool
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        let isFocused = externalFocus ?? internalFocus
        if externalFocus == nil {
            content
                .focused($internalFocus)
                .overlay {
                    focusBorderOverlay(isFocused: isFocused)
                }
        } else {
            content
                .overlay {
                    focusBorderOverlay(isFocused: isFocused)
                }
        }
    }

    @ViewBuilder
    private func focusBorderOverlay(isFocused: Bool) -> some View {
        if ZChromeInteraction.showsFocusRing(isFocused: isFocused, isEnabled: isEnabled) {
            shape.strokeBorder(
                ZChromeInteraction.focusBorderColor,
                lineWidth: ZChromeInteraction.focusBorderWidth
            )
        }
    }
}

extension View {
    func chromeFocusBorder(
        in shape: some InsettableShape,
        isFocused: Bool? = nil
    ) -> some View {
        modifier(ChromeFocusBorderModifier(shape: shape, externalFocus: isFocused))
    }
}
