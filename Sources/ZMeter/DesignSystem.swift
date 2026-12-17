import AppKit
import SwiftUI

enum ZMetrics {
    static let popoverWidth: CGFloat = 368
    static let ledgerWindowMinWidth: CGFloat = 720
    static let ledgerWindowMinHeight: CGFloat = 520
    static let contentPadding: CGFloat = 14
    static let cardPadding: CGFloat = 12
    static let cardRadius: CGFloat = 13
    static let sectionSpacing: CGFloat = 10
    static let iconButtonSize: CGFloat = 20
    /// Measured scroll-content height is capped so the popover scrolls
    /// instead of growing past the screen; the top period bar and bottom
    /// dock (plus any optional extra top-bar quotas) stay pinned. Tuned so
    /// the default popover cleanly frames BY MODEL + BY AGENT (including
    /// Card 2's footer strip) above the scroll fold without slicing mid-card.
    /// Debug hook: ZMETER_UNCLIPPED=1 drops the cap for full screenshots.
    static let maxScrollHeight: CGFloat =
        ProcessInfo.processInfo.environment["ZMETER_UNCLIPPED"] == "1" ? 10_000 : 544
}

/// Centralized motion tokens following the Animation Systems pattern:
/// restrained ease-out transitions for product UI, zero bounce, and instant
/// resolution when macOS Reduce Motion is active.
enum ZMotion {
    static func shouldReduce(_ reduceMotion: Bool) -> Bool {
        reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func micro(reduceMotion: Bool) -> Animation? {
        shouldReduce(reduceMotion) ? nil : .easeOut(duration: 0.14)
    }

    static func state(reduceMotion: Bool) -> Animation? {
        shouldReduce(reduceMotion) ? nil : .easeOut(duration: 0.22)
    }

    static func spring(reduceMotion: Bool) -> Animation? {
        shouldReduce(reduceMotion) ? nil : .spring(response: 0.26, dampingFraction: 0.86)
    }
}

enum ZType {
    static let title = Font.system(size: 15, weight: .bold, design: .rounded)
    static let cardHero = Font.system(size: 20, weight: .bold, design: .rounded).monospacedDigit()
    static let stat = Font.system(size: 16, weight: .bold, design: .rounded).monospacedDigit()
    static let subStat = Font.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit()
    static let rowMetric = Font.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit()
    static let rowTitle = Font.system(size: 11.5, weight: .medium)
    static let rowTitleBold = Font.system(size: 11.5, weight: .semibold)
    static let section = Font.system(size: 10.5, weight: .bold)
    /// CJK characters have square metrics and look stretched with uppercase tracking.
    static var sectionTracking: CGFloat { prefersChinese ? 0 : 0.7 }
    static let caption = Font.system(size: 10.5, weight: .regular)
    static let captionMedium = Font.system(size: 10.5, weight: .medium)
    static let captionSemibold = Font.system(size: 10.5, weight: .semibold)
    /// macOS HIG minimum readable text size
    static let micro = Font.system(size: 10, weight: .regular)
    static let microMedium = Font.system(size: 10, weight: .medium)
    static let microSemibold = Font.system(size: 10, weight: .semibold)
}

/// Appearance-adaptive semantic status colors with verified Light/Dark legibility.
/// Period declines intentionally use a cool slate tone so they never collide with
/// Cache's amber-orange hue.
enum ZColor {
    static func positive(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.green.opacity(0.95)
            : Color(red: 0.08, green: 0.54, blue: 0.27)
    }

    static func positiveSubtle(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.green.opacity(0.88)
            : Color(red: 0.08, green: 0.54, blue: 0.27)
    }

    static func warning(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.orange
            : Color(red: 0.78, green: 0.40, blue: 0.02)
    }

    static func critical(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 1.0, green: 0.38, blue: 0.34)
            : Color(red: 0.80, green: 0.14, blue: 0.14)
    }

    static func declineForeground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.76)
            : Color.black.opacity(0.62)
    }

    static func declineBackground(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.white.opacity(0.09)
            : Color.black.opacity(0.065)
    }
}

enum CardProminence {
    case quiet
    case standard
    case elevated
}

struct CardSurface: ViewModifier {
    var prominence: CardProminence = .standard
    var verticalPadding: CGFloat? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ZMetrics.cardRadius, style: .continuous)
        let padV = verticalPadding ?? (prominence == .quiet ? 9 : ZMetrics.cardPadding)
        content
            .padding(.horizontal, ZMetrics.cardPadding)
            .padding(.vertical, padV)
            .background(
                shape
                    .fill(surfaceBackground)
                    .modifier(CardElevationShadow(prominence: prominence, colorScheme: colorScheme))
            )
            .overlay(surfaceBorder(shape: shape))
    }

    private var surfaceBackground: LinearGradient {
        if colorScheme == .dark {
            switch prominence {
            case .elevated:
                return LinearGradient(
                    colors: [Color.white.opacity(0.105), Color.white.opacity(0.058)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .standard:
                return LinearGradient(
                    colors: [Color.white.opacity(0.062), Color.white.opacity(0.042)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .quiet:
                return LinearGradient(
                    colors: [Color.white.opacity(0.036), Color.white.opacity(0.030)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        } else {
            switch prominence {
            case .elevated:
                return LinearGradient(
                    colors: [Color.white, Color.white.opacity(0.95)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .standard:
                return LinearGradient(
                    colors: [Color.white.opacity(0.84), Color.white.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .quiet:
                return LinearGradient(
                    colors: [Color.black.opacity(0.032), Color.black.opacity(0.026)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    @ViewBuilder
    private func surfaceBorder(shape: RoundedRectangle) -> some View {
        if contrast == .increased {
            shape.strokeBorder(Color.primary.opacity(0.32), lineWidth: 1)
        } else if colorScheme == .dark {
            let topOpacity: Double = prominence == .elevated ? 0.22 : (prominence == .standard ? 0.13 : 0.08)
            let bottomOpacity: Double = prominence == .elevated ? 0.07 : 0.045
            shape.strokeBorder(
                LinearGradient(
                    colors: [Color.white.opacity(topOpacity), Color.white.opacity(bottomOpacity)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: prominence == .elevated ? 0.75 : 0.55
            )
        } else {
            let strokeColor: Color = prominence == .elevated
                ? Color.black.opacity(0.095)
                : (prominence == .standard ? Color.black.opacity(0.075) : Color.black.opacity(0.055))
            shape.strokeBorder(strokeColor, lineWidth: 0.55)
        }
    }

    /// Multi-layer neutral elevation inspired by Beautiful Shadows.
    private struct CardElevationShadow: ViewModifier {
        let prominence: CardProminence
        let colorScheme: ColorScheme

        func body(content: Content) -> some View {
            if colorScheme == .dark {
                switch prominence {
                case .elevated:
                    content.shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                case .standard:
                    content.shadow(color: .black.opacity(0.12), radius: 4, y: 1.5)
                case .quiet:
                    content
                }
            } else {
                switch prominence {
                case .elevated:
                    content
                        .shadow(color: .black.opacity(0.045), radius: 1, y: 0.5)
                        .shadow(color: .black.opacity(0.05), radius: 5, y: 2.5)
                        .shadow(color: .black.opacity(0.04), radius: 12, y: 6)
                case .standard:
                    content
                        .shadow(color: .black.opacity(0.035), radius: 1, y: 0.5)
                        .shadow(color: .black.opacity(0.035), radius: 4, y: 2)
                case .quiet:
                    content
                }
            }
        }
    }
}

/// Crisp hairline rule that adapts cleanly to light and dark popover materials.
struct CardHairline: View {
    @Environment(\.colorScheme) private var colorScheme
    var leadingInset: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07))
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
    }
}

/// Subtle recessed container for interactive hover readout bars.
struct MetricWell<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var horizontalPadding: CGFloat = 9
    var verticalPadding: CGFloat = 6
    var cornerRadius: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.04),
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.05),
                    lineWidth: 0.5
                )
            )
    }
}

extension View {
    func cardSurface(_ prominence: CardProminence = .standard, verticalPadding: CGFloat? = nil) -> some View {
        modifier(CardSurface(prominence: prominence, verticalPadding: verticalPadding))
    }

    func hoverRowHighlight() -> some View {
        modifier(HoverRowHighlight())
    }

    func accessibleIconButton(_ label: String, hint: String? = nil) -> some View {
        modifier(AccessibleIconButtonModifier(label: label, hint: hint))
    }
}

/// Binds a required localized label to both hover tooltip and VoiceOver label
/// for icon-only buttons so neither assistive metadata nor pointer hints drift.
struct AccessibleIconButtonModifier: ViewModifier {
    let label: String
    let hint: String?

    func body(content: Content) -> some View {
        if let hint, !hint.isEmpty {
            content
                .help(label)
                .accessibilityLabel(label)
                .accessibilityHint(hint)
        } else {
            content
                .help(label)
                .accessibilityLabel(label)
        }
    }
}

private struct ToggleAccessibilityModifier: ViewModifier {
    @Binding var isOn: Bool

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content
                .accessibilityRemoveTraits(.isButton)
                .accessibilityAddTraits(.isToggle)
                .accessibilityValue(ZSwitchStyle.accessibilityValueText(isOn: isOn))
        } else {
            content
                .accessibilityRepresentation {
                    Toggle("", isOn: $isOn)
                        .labelsHidden()
                }
                .accessibilityValue(ZSwitchStyle.accessibilityValueText(isOn: isOn))
        }
    }
}

/// Custom capsule switch that renders unmistakably ON (accent color) even inside
/// non-key accessory popover windows where AppKit's native switch turns gray.
struct ZSwitchStyle: ToggleStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func accessibilityValueText(isOn: Bool, chinese: Bool = prefersChinese) -> String {
        L(isOn ? "On" : "Off", chinese: chinese)
    }

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.label
            Button {
                if let anim = ZMotion.spring(reduceMotion: reduceMotion) {
                    withAnimation(anim) { configuration.isOn.toggle() }
                } else {
                    configuration.isOn.toggle()
                }
            } label: {
                let on = configuration.isOn
                ZStack(alignment: on ? .trailing : .leading) {
                    Capsule()
                        .fill(on
                              ? Color.accentColor
                              : Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.13))
                        .overlay(
                            Capsule().strokeBorder(
                                on
                                    ? Color.accentColor.opacity(0.4)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10),
                                lineWidth: 0.5
                            )
                        )
                    Circle()
                        .fill(Color.white)
                        .frame(width: 11.5, height: 11.5)
                        .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                        .padding(1.75)
                }
                .frame(width: 26, height: 15)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .modifier(ToggleAccessibilityModifier(isOn: configuration.$isOn))
        }
    }
}

/// Provides standard macOS pointer hover & press feedback with a 20×20pt hit region
/// and zero resting or hover background/border fill.
struct ChromeIconButtonStyle: ButtonStyle {
    var isActive: Bool = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isActive ? Color.accentColor : (hovering || configuration.isPressed ? Color.primary : Color.secondary))
            .opacity(configuration.isPressed ? 0.65 : 1.0)
            .frame(width: ZMetrics.iconButtonSize, height: ZMetrics.iconButtonSize)
            .contentShape(Rectangle())
            .onHover { inside in
                if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                    withAnimation(anim) { hovering = inside }
                } else {
                    hovering = inside
                }
            }
    }
}

/// External hover container for SwiftUI `Menu` matching `ChromeIconButtonStyle`.
struct ChromeIconMenuContainer<Content: View>: View {
    @ViewBuilder let content: (_ isHovering: Bool) -> Content
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content(hovering)
            .frame(minWidth: ZMetrics.iconButtonSize, minHeight: ZMetrics.iconButtonSize)
            .contentShape(Rectangle())
            .onHover { inside in
                if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                    withAnimation(anim) { hovering = inside }
                } else {
                    hovering = inside
                }
            }
    }
}

struct HoverPillButtonStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var horizontalPadding: CGFloat = 6
    var verticalPadding: CGFloat = 3
    var cornerRadius: CGFloat = 5
    var baseOpacity: Double = 0.12

    func makeBody(configuration: Configuration) -> some View {
        let restOpacity = colorScheme == .light ? baseOpacity * 0.68 : baseOpacity
        let hoverOpacity = colorScheme == .light ? max(restOpacity + 0.05, 0.11) : max(baseOpacity + 0.05, 0.17)
        let pressOpacity = colorScheme == .light ? max(restOpacity + 0.09, 0.15) : max(baseOpacity + 0.08, 0.20)
        configuration.label
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? pressOpacity : (hovering ? hoverOpacity : restOpacity)))
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .onHover { inside in
                if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                    withAnimation(anim) { hovering = inside }
                } else {
                    hovering = inside
                }
            }
    }
}

struct HoverRowHighlight: ViewModifier {
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 5)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.05 : 0))
            )
            .padding(.horizontal, -5)
            .padding(.vertical, -2.5)
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onHover { inside in
                if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                    withAnimation(anim) { hovering = inside }
                } else {
                    hovering = inside
                }
            }
    }
}

/// Sleek capsule segmented control replacing the heavy macOS bordered Picker.
struct CapsuleSegmentedToggle: View {
    let leftTitle: String
    let rightTitle: String
    @Binding var isRightSelected: Bool

    @Namespace private var thumbSpace
    @State private var hoveredSide: Bool?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            optionButton(title: leftTitle, side: false, active: !isRightSelected) {
                setSelection(false)
            }
            optionButton(title: rightTitle, side: true, active: isRightSelected) {
                setSelection(true)
            }
        }
        .padding(2)
        .background(
            Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.065))
        )
        .overlay(
            Capsule().strokeBorder(
                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                lineWidth: 0.5
            )
        )
    }

    private func setSelection(_ right: Bool) {
        guard isRightSelected != right else { return }
        if let anim = ZMotion.spring(reduceMotion: reduceMotion) {
            withAnimation(anim) { isRightSelected = right }
        } else {
            isRightSelected = right
        }
    }

    @ViewBuilder
    private func optionButton(title: String, side: Bool, active: Bool, action: @escaping () -> Void) -> some View {
        let isHovered = hoveredSide == side && !active
        Button(action: action) {
            ZStack {
                Text(title)
                    .font(ZType.microSemibold)
                    .hidden()
                Text(title)
                    .font(active ? ZType.microSemibold : ZType.microMedium)
                    .foregroundStyle(active ? Color.primary : (isHovered ? Color.primary.opacity(0.82) : Color.secondary))
            }
            .padding(.horizontal, 8)
                .frame(minWidth: 42, minHeight: 18, maxHeight: 18, alignment: .center)
                .background {
                    if active {
                        Capsule()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color.white)
                            .shadow(
                                color: colorScheme == .light ? Color.black.opacity(0.10) : .clear,
                                radius: 1.5, x: 0, y: 0.5
                            )
                            .matchedGeometryEffect(id: "thumb", in: thumbSpace)
                    } else if isHovered {
                        Capsule().fill(Color.primary.opacity(0.05))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                withAnimation(anim) { hoveredSide = inside ? side : (hoveredSide == side ? nil : hoveredSide) }
            } else {
                hoveredSide = inside ? side : (hoveredSide == side ? nil : hoveredSide)
            }
        }
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
    }
}

/// Multi-option capsule segmented picker supporting 3+ compact options.
struct CapsuleSegmentedPicker<Selection: Hashable & Identifiable>: View {
    let options: [Selection]
    let title: (Selection) -> String
    @Binding var selection: Selection
    var expandEqually: Bool = true
    var onSelect: ((Selection) -> Void)? = nil

    @Namespace private var thumbSpace
    @State private var hovered: Selection?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(options) { option in
                optionButton(option, active: selection == option)
            }
        }
        .padding(2)
        .background(
            Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.065))
        )
        .overlay(
            Capsule().strokeBorder(
                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                lineWidth: 0.5
            )
        )
    }

    private func select(_ option: Selection) {
        onSelect?(option)
        guard selection != option else { return }
        if let anim = ZMotion.spring(reduceMotion: reduceMotion) {
            withAnimation(anim) { selection = option }
        } else {
            selection = option
        }
    }

    @ViewBuilder
    private func optionButton(_ option: Selection, active: Bool) -> some View {
        let isHovered = hovered == option && !active
        Button {
            select(option)
        } label: {
            ZStack {
                Text(title(option))
                    .font(ZType.microSemibold)
                    .hidden()
                Text(title(option))
                    .font(active ? ZType.microSemibold : ZType.microMedium)
                    .foregroundStyle(active ? Color.primary : (isHovered ? Color.primary.opacity(0.84) : Color.secondary))
            }
            .lineLimit(1)
            .padding(.horizontal, expandEqually ? 4 : 9)
                .frame(maxWidth: expandEqually ? .infinity : nil, minHeight: 21, maxHeight: 21, alignment: .center)
                .background {
                    if active {
                        Capsule()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.17) : Color.white)
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                                        lineWidth: 0.5
                                    )
                            )
                            .shadow(
                                color: colorScheme == .light ? Color.black.opacity(0.09) : Color.black.opacity(0.18),
                                radius: 1.5, x: 0, y: 0.5
                            )
                            .matchedGeometryEffect(id: "thumb", in: thumbSpace)
                    } else if isHovered {
                        Capsule().fill(Color.primary.opacity(0.05))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                withAnimation(anim) { hovered = inside ? option : (hovered == option ? nil : hovered) }
            } else {
                hovered = inside ? option : (hovered == option ? nil : hovered)
            }
        }
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
    }
}

/// Unified capsule pill button style for horizontal filter rails (All & Agents share identical active treatment).
struct FilterPillButtonStyle: ButtonStyle {
    var isSelected: Bool
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let restFill = colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
        let hoverFill = colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
        let fill: Color = isSelected
            ? Color.accentColor.opacity(configuration.isPressed ? 0.80 : 0.92)
            : (configuration.isPressed ? hoverFill : (hovering ? hoverFill : restFill))
        let border: Color = isSelected
            ? Color.accentColor.opacity(0.55)
            : Color.primary.opacity(hovering ? 0.16 : 0.08)

        configuration.label
            .foregroundStyle(isSelected ? Color.white : (hovering ? Color.primary : Color.secondary))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
            .contentShape(Capsule())
            .onHover { inside in
                if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                    withAnimation(anim) { hovering = inside }
                } else {
                    hovering = inside
                }
            }
    }
}
