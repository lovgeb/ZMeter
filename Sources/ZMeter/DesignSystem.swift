import AppKit
import SwiftUI
import ZMeterCore

enum ZMetrics {
    static let popoverWidth: CGFloat = 420
    static let ledgerWindowMinWidth: CGFloat = 720
    static let ledgerWindowMinHeight: CGFloat = 520
    static let contentPadding: CGFloat = 14
    static let cardPadding: CGFloat = 12
    static let cardRadius: CGFloat = 13
    static let sectionSpacing: CGFloat = 10
    static let iconButtonSize: CGFloat = 20
    static let dockIconFontSize: CGFloat = 11.5
    /// Measured scroll-content height is capped so the popover scrolls
    /// instead of growing past the screen; the top period bar and bottom
    /// dock (plus any optional extra top-bar quotas) stay pinned. Tuned so
    /// the default popover cleanly frames BY MODEL + BY AGENT (including
    /// Card 2's footer strip) above the scroll fold without slicing mid-card.
    /// Debug hook: ZMETER_UNCLIPPED=1 drops the cap for full screenshots.
    static let maxScrollHeight: CGFloat =
        ProcessInfo.processInfo.environment["ZMETER_UNCLIPPED"] == "1" ? 10000 : 544
    static let minScrollHeight: CGFloat = 108
    /// Fallback heights used before SwiftUI preference keys report live
    /// measurements so the first popover frame never clamps to 108pt.
    static let defaultScrollContentHeight: CGFloat = 544
    static let defaultHeaderHeight: CGFloat = 44
    static let defaultFooterHeight: CGFloat = 42
    static let minPopoverHeight: CGFloat =
        minScrollHeight
            + ceil(defaultHeaderHeight + 0.5)
            + ceil(defaultFooterHeight + 0.5)
    static let defaultPopoverHeight: CGFloat =
        min(max(defaultScrollContentHeight, minScrollHeight), maxScrollHeight)
            + ceil(defaultHeaderHeight + 0.5)
            + ceil(defaultFooterHeight + 0.5)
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
        SharedQuotaColors.positive(for: colorScheme)
    }

    static func positiveSubtle(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color.green.opacity(0.88)
            : Color(red: 0.08, green: 0.54, blue: 0.27)
    }

    static func warning(for colorScheme: ColorScheme) -> Color {
        SharedQuotaColors.warning(for: colorScheme)
    }

    static func critical(for colorScheme: ColorScheme) -> Color {
        SharedQuotaColors.critical(for: colorScheme)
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
    var verticalPadding: CGFloat?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ZMetrics.cardRadius, style: .continuous)
        let padV = verticalPadding ?? (prominence == .quiet ? 9 : ZMetrics.cardPadding)
        content
            .padding(.horizontal, ZMetrics.cardPadding)
            .padding(.vertical, padV)
            .background {
                shape
                    .fill(surfaceBackground)
                    .modifier(CardElevationShadow(prominence: prominence, colorScheme: colorScheme))
            }
            .overlay { surfaceBorder(shape: shape) }
    }

    private var surfaceBackground: LinearGradient {
        if colorScheme == .dark {
            switch prominence {
            case .elevated:
                LinearGradient(
                    colors: [Color.white.opacity(0.105), Color.white.opacity(0.058)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .standard:
                LinearGradient(
                    colors: [Color.white.opacity(0.062), Color.white.opacity(0.042)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .quiet:
                LinearGradient(
                    colors: [Color.white.opacity(0.036), Color.white.opacity(0.030)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        } else {
            switch prominence {
            case .elevated:
                LinearGradient(
                    colors: [Color.white, Color.white.opacity(0.95)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .standard:
                LinearGradient(
                    colors: [Color.white.opacity(0.84), Color.white.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .quiet:
                LinearGradient(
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
            .overlay {
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.05),
                    lineWidth: 0.5
                )
            }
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
    static func accessibilityValueText(isOn: Bool, chinese: Bool = prefersChinese) -> String {
        L(isOn ? "On" : "Off", chinese: chinese)
    }

    func makeBody(configuration: Configuration) -> some View {
        ZSwitchToggleBody(configuration: configuration)
    }
}

private struct ZSwitchToggleBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            configuration.label
            Button {
                withAnimation(ZMotion.spring(reduceMotion: reduceMotion)) {
                    configuration.isOn.toggle()
                }
            } label: {
                let isOn = configuration.isOn
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn
                            ? Color.accentColor
                            : Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.13))
                        .overlay {
                            Capsule().strokeBorder(
                                isOn
                                    ? Color.accentColor.opacity(0.4)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10),
                                lineWidth: 0.5
                            )
                        }
                    Circle()
                        .fill(Color.white)
                        .frame(width: 11.5, height: 11.5)
                        .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                        .padding(1.75)
                }
                .frame(width: 26, height: 15)
                .chromeFocusBorder(in: Capsule(), isFocused: isFocused)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focused($isFocused)
            .modifier(ToggleAccessibilityModifier(isOn: configuration.$isOn))
        }
    }
}

/// Provides standard macOS pointer hover & press feedback with a 20×20pt hit region
/// and zero resting or hover background/border fill.
struct ChromeIconButtonStyle: ButtonStyle {
    var isActive: Bool = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isHovering = ZChromeInteraction.effectiveHovering(hovering, isEnabled: isEnabled)
        let isPressed = isEnabled && configuration.isPressed
        let foreground = if isActive {
            Color.accentColor
        } else if isHovering || isPressed {
            Color.primary
        } else {
            Color.secondary
        }
        configuration.label
            .foregroundStyle(foreground)
            .opacity(ZChromeInteraction.effectiveOpacity(isEnabled: isEnabled, isPressed: configuration.isPressed))
            .frame(width: ZMetrics.iconButtonSize, height: ZMetrics.iconButtonSize)
            .chromeFocusBorder(in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
            .onHover { inside in
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    hovering = inside
                }
            }
    }
}

/// External hover container for SwiftUI `Menu` matching `ChromeIconButtonStyle`.
struct ChromeIconMenuContainer<Content: View>: View {
    @ViewBuilder let content: (_ isHovering: Bool) -> Content
    @State private var hovering = false
    @GestureState private var pressing = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isHovering = ZChromeInteraction.effectiveHovering(hovering, isEnabled: isEnabled)
        let isPressed = isEnabled && pressing
        content(isHovering || isPressed)
            .opacity(ZChromeInteraction.effectiveOpacity(isEnabled: isEnabled, isPressed: isPressed))
            .frame(minWidth: ZMetrics.iconButtonSize, minHeight: ZMetrics.iconButtonSize)
            .chromeFocusBorder(in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressing) { _, state, _ in
                        state = true
                    },
                including: isEnabled ? .all : .none
            )
            .onHover { inside in
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    hovering = inside
                }
            }
    }
}

struct HoverPillButtonStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var horizontalPadding: CGFloat = 6
    var verticalPadding: CGFloat = 3
    var cornerRadius: CGFloat = 5
    var baseOpacity: Double = 0.12

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isHovering = ZChromeInteraction.effectiveHovering(hovering, isEnabled: isEnabled)
        let isPressed = isEnabled && configuration.isPressed
        let restOpacity = colorScheme == .light ? baseOpacity * 0.68 : baseOpacity
        let hoverOpacity = colorScheme == .light ? max(restOpacity + 0.05, 0.11) : max(baseOpacity + 0.05, 0.17)
        let pressOpacity = colorScheme == .light ? max(restOpacity + 0.09, 0.15) : max(baseOpacity + 0.08, 0.20)
        configuration.label
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                Color.primary.opacity(
                    isPressed ? pressOpacity : (isHovering ? hoverOpacity : restOpacity)
                ),
                in: shape
            )
            .chromeFocusBorder(in: shape)
            .contentShape(shape)
            .onHover { inside in
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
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
                Color.primary.opacity(hovering ? 0.05 : 0),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .padding(.horizontal, -5)
            .padding(.vertical, -2.5)
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onHover { inside in
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    hovering = inside
                }
            }
    }
}

private struct CapsuleSegmentedStyle {
    let height: CGFloat
    let minSegmentWidth: CGFloat?
    let horizontalPadding: CGFloat
    let expandEqually: Bool
    let lineLimit: Int?
    let hoverTextOpacity: Double
    let darkThumbFillOpacity: Double
    let showsThumbBorder: Bool
    let lightShadowOpacity: Double
    let darkShadowOpacity: Double

    static let toggle = CapsuleSegmentedStyle(
        height: 18, minSegmentWidth: 42, horizontalPadding: 8, expandEqually: false, lineLimit: nil,
        hoverTextOpacity: 0.82, darkThumbFillOpacity: 0.16, showsThumbBorder: false,
        lightShadowOpacity: 0.10, darkShadowOpacity: 0
    )

    static func picker(expandEqually: Bool) -> CapsuleSegmentedStyle {
        CapsuleSegmentedStyle(
            height: 21, minSegmentWidth: nil, horizontalPadding: expandEqually ? 4 : 9,
            expandEqually: expandEqually, lineLimit: 1, hoverTextOpacity: 0.84, darkThumbFillOpacity: 0.17,
            showsThumbBorder: true, lightShadowOpacity: 0.09, darkShadowOpacity: 0.18
        )
    }
}

private struct CapsuleSegmentedTrack<Option: Hashable>: View {
    let options: [Option]
    let title: (Option) -> String
    @Binding var selection: Option
    let style: CapsuleSegmentedStyle
    var onSelect: ((Option) -> Void)?

    @Namespace private var thumbSpace
    @State private var hovered: Option?
    @FocusState private var focusedOption: Option?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(options, id: \.self) { option in
                optionButton(option, active: selection == option)
            }
        }
        .padding(2)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.065),
            in: Capsule()
        )
        .overlay {
            Capsule().strokeBorder(
                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                lineWidth: 0.5
            )
        }
    }

    private func select(_ option: Option) {
        onSelect?(option)
        guard selection != option else { return }
        withAnimation(ZMotion.spring(reduceMotion: reduceMotion)) {
            selection = option
        }
    }

    @ViewBuilder
    private func optionButton(_ option: Option, active: Bool) -> some View {
        let isHovered = ZChromeInteraction.effectiveHovering(
            hovered == option,
            isEnabled: isEnabled,
            isSelected: active
        )
        let isFocused = focusedOption == option
        Button {
            select(option)
        } label: {
            ZStack {
                Text(title(option))
                    .font(ZType.microSemibold)
                    .hidden()
                Text(title(option))
                    .font(active ? ZType.microSemibold : ZType.microMedium)
                    .foregroundStyle(active ? Color
                        .primary : (isHovered ? Color.primary.opacity(style.hoverTextOpacity) : Color.secondary))
            }
            .lineLimit(style.lineLimit)
            .padding(.horizontal, style.horizontalPadding)
            .frame(
                minWidth: style.minSegmentWidth,
                maxWidth: style.expandEqually ? .infinity : nil,
                minHeight: style.height,
                maxHeight: style.height,
                alignment: .center
            )
            .background {
                if active {
                    activeThumb()
                } else if isHovered {
                    Capsule().fill(Color.primary.opacity(0.05))
                }
            }
            .chromeFocusBorder(in: Capsule(), isFocused: isFocused)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused($focusedOption, equals: option)
        .onHover { inside in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                hovered = inside ? option : (hovered == option ? nil : hovered)
            }
        }
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
    }

    private func activeThumb() -> some View {
        let shadowOpacity = colorScheme == .light ? style.lightShadowOpacity : style.darkShadowOpacity
        return Capsule()
            .fill(colorScheme == .dark ? Color.white.opacity(style.darkThumbFillOpacity) : Color.white)
            .overlay {
                if style.showsThumbBorder {
                    Capsule()
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                            lineWidth: 0.5
                        )
                }
            }
            .shadow(
                color: shadowOpacity > 0 ? Color.black.opacity(shadowOpacity) : .clear,
                radius: 1.5, x: 0, y: 0.5
            )
            .matchedGeometryEffect(id: "thumb", in: thumbSpace)
    }
}

/// Sleek capsule segmented control replacing the heavy macOS bordered Picker.
struct CapsuleSegmentedToggle: View {
    let leftTitle: String
    let rightTitle: String
    @Binding var isRightSelected: Bool

    var body: some View {
        CapsuleSegmentedTrack(
            options: [false, true],
            title: { $0 ? rightTitle : leftTitle },
            selection: $isRightSelected,
            style: .toggle
        )
    }
}

/// Multi-option capsule segmented picker supporting 3+ compact options.
struct CapsuleSegmentedPicker<Selection: Hashable & Identifiable>: View {
    let options: [Selection]
    let title: (Selection) -> String
    @Binding var selection: Selection
    var expandEqually: Bool = true
    var onSelect: ((Selection) -> Void)?

    var body: some View {
        CapsuleSegmentedTrack(
            options: options,
            title: title,
            selection: $selection,
            style: .picker(expandEqually: expandEqually),
            onSelect: onSelect
        )
    }
}

/// Unified capsule pill button style for horizontal filter rails (All & Agents share identical active treatment).
struct FilterPillButtonStyle: ButtonStyle {
    var isSelected: Bool
    var isFocused: Bool = false
    var horizontalPadding: CGFloat = 8
    var verticalPadding: CGFloat = 3.5
    var clipToCapsule: Bool = false
    var onHoverChanged: ((Bool) -> Void)?
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isHighlighted = hovering || isFocused
        let restFill = colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
        let hoverFill = colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
        let fill: Color = isSelected
            ? Color.accentColor.opacity(configuration.isPressed ? 0.80 : 0.92)
            : (configuration.isPressed ? hoverFill : (isHighlighted ? hoverFill : restFill))
        let border: Color = isSelected
            ? Color.accentColor.opacity(0.55)
            : (isFocused ? Color.accentColor.opacity(0.65) : Color.primary.opacity(hovering ? 0.16 : 0.08))

        let pill = configuration.label
            .foregroundStyle(isSelected ? Color.white : (isHighlighted ? Color.primary : Color.secondary))
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(fill, in: Capsule())
            .overlay { Capsule().strokeBorder(border, lineWidth: isFocused && !isSelected ? 1 : 0.5) }

        Group {
            if clipToCapsule {
                pill.clipShape(Capsule())
            } else {
                pill
            }
        }
        .contentShape(Capsule())
        .onHover { inside in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                hovering = inside
            }
            onHoverChanged?(inside)
        }
    }
}

struct NativeMenuItem {
    let title: String
    let isSelected: Bool
    let image: NSImage?
    let isSeparator: Bool
    let action: () -> Void

    init(
        title: String,
        isSelected: Bool = false,
        image: NSImage? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.isSelected = isSelected
        self.image = image
        isSeparator = false
        self.action = action
    }

    static var separator: NativeMenuItem {
        NativeMenuItem(separator: true)
    }

    private init(separator: Bool) {
        title = ""
        isSelected = false
        image = nil
        isSeparator = separator
        action = {}
    }
}

@MainActor
private final class NativeMenuActionTarget: NSObject {
    private let handler: () -> Void

    init(handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func invoke(_: Any?) {
        handler()
    }
}

@MainActor
final class NativeMenuAnchorBox: ObservableObject {
    weak var view: NSView?
    private var activeTargets: [NativeMenuActionTarget] = []

    func popUp(items: [NativeMenuItem], yOffset: CGFloat = 2) {
        guard let anchor = view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        var targets: [NativeMenuActionTarget] = []

        for entry in items {
            if entry.isSeparator {
                menu.addItem(.separator())
                continue
            }
            let target = NativeMenuActionTarget(handler: entry.action)
            targets.append(target)
            let item = NSMenuItem(
                title: entry.title,
                action: #selector(NativeMenuActionTarget.invoke(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.state = entry.isSelected ? .on : .off
            item.image = entry.image
            item.isEnabled = true
            menu.addItem(item)
        }

        activeTargets = targets
        let anchorPoint = NSPoint(
            x: 0,
            y: anchor.isFlipped ? anchor.bounds.maxY + yOffset : -yOffset
        )
        menu.popUp(positioning: nil, at: anchorPoint, in: anchor)
        activeTargets.removeAll()
    }
}

final class NonHitTestingAnchorView: NSView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

private struct NativeMenuAnchorOverlay: NSViewRepresentable {
    let anchorBox: NativeMenuAnchorBox

    func makeNSView(context _: Context) -> NonHitTestingAnchorView {
        let view = NonHitTestingAnchorView(frame: .zero)
        anchorBox.view = view
        return view
    }

    func updateNSView(_ nsView: NonHitTestingAnchorView, context _: Context) {
        anchorBox.view = nsView
    }
}

private struct OptionalAccessibilityValueModifier: ViewModifier {
    let value: String?

    func body(content: Content) -> some View {
        if let value {
            content.accessibilityValue(value)
        } else {
            content
        }
    }
}

/// Renders a pure-SwiftUI pill label (preserving image sizing & clipping)
/// while opening a native NSMenu anchored via a non-hit-testing AppKit view.
struct NativeMenuPill<Label: View>: View {
    private let itemsProvider: @MainActor () -> [NativeMenuItem]
    private let yOffset: CGFloat
    private let animateHover: Bool
    private let capsuleHitShape: Bool
    private let accessibilityLabel: String
    private let accessibilityValue: String?
    private let accessibilityHint: String
    private let label: (_ isHovering: Bool) -> Label

    @State private var hovering = false
    @StateObject private var anchorBox = NativeMenuAnchorBox()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        items: [NativeMenuItem],
        yOffset: CGFloat = 2,
        animateHover: Bool = false,
        capsuleHitShape: Bool = false,
        accessibilityLabel: String,
        accessibilityValue: String? = nil,
        accessibilityHint: String = L("Opens popup menu"),
        @ViewBuilder label: @escaping (_ isHovering: Bool) -> Label
    ) {
        itemsProvider = { items }
        self.yOffset = yOffset
        self.animateHover = animateHover
        self.capsuleHitShape = capsuleHitShape
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
        self.accessibilityHint = accessibilityHint
        self.label = label
    }

    init(
        items: @escaping @MainActor () -> [NativeMenuItem],
        yOffset: CGFloat = 2,
        animateHover: Bool = false,
        capsuleHitShape: Bool = false,
        accessibilityLabel: String,
        accessibilityValue: String? = nil,
        accessibilityHint: String = L("Opens popup menu"),
        @ViewBuilder label: @escaping (_ isHovering: Bool) -> Label
    ) {
        itemsProvider = items
        self.yOffset = yOffset
        self.animateHover = animateHover
        self.capsuleHitShape = capsuleHitShape
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityValue = accessibilityValue
        self.accessibilityHint = accessibilityHint
        self.label = label
    }

    var body: some View {
        Button {
            anchorBox.popUp(items: itemsProvider(), yOffset: yOffset)
        } label: {
            if capsuleHitShape {
                label(hovering)
                    .contentShape(Capsule())
            } else {
                label(hovering)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .background { NativeMenuAnchorOverlay(anchorBox: anchorBox).allowsHitTesting(false) }
        .onHover { inside in
            if animateHover {
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    hovering = inside
                }
            } else {
                hovering = inside
            }
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
        .modifier(OptionalAccessibilityValueModifier(value: accessibilityValue))
    }
}
