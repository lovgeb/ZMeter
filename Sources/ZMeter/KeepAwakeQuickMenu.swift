import SwiftUI
import ZMeterCore

/// Crimson-tinted alert strip surfaced when macOS declines power assertion creation.
struct KeepAwakeAssertionFailureStrip: View {
    @Environment(\.colorScheme) private var colorScheme
    var compact: Bool = false
    let onRetry: () -> Void

    var body: some View {
        let critical = ZColor.critical(for: colorScheme)
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Circle()
                    .fill(critical)
                    .frame(width: 6, height: 6)
                Text(
                    compact
                        ? L("macOS declined sleep prevention")
                        : L("Assertion Failed — macOS declined sleep prevention")
                )
                .font(compact ? ZType.micro : ZType.caption)
                .foregroundStyle(critical)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(L("Retry"), action: onRetry)
                .buttonStyle(.plain)
                .font(ZType.microSemibold)
                .foregroundStyle(critical)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    critical.opacity(colorScheme == .dark ? 0.22 : 0.14),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(critical.opacity(0.35), lineWidth: 0.5)
                }
        }
        .padding(.horizontal, compact ? 8 : 10)
        .padding(.vertical, compact ? 6 : 7)
        .background(
            critical.opacity(colorScheme == .dark ? 0.14 : 0.085),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(critical.opacity(0.30), lineWidth: 0.5)
        }
    }
}

private struct KeepAwakeDockButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(ZChromeInteraction.effectiveOpacity(isEnabled: isEnabled, isPressed: configuration.isPressed))
            .frame(width: ZMetrics.iconButtonSize, height: ZMetrics.iconButtonSize)
            .chromeFocusBorder(in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
    }
}

/// Compact cup button embedded in `BottomDockBarView` that opens a non-destructive 3-mode popover.
struct KeepAwakeDockButton: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var liveActivityStore: LiveActivityStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var isMenuPresented = false

    var body: some View {
        let mode = quotaStore.quotaSettings.keepAwakeMode
        let status = liveActivityStore.keepAwakeStatus
        let visual = KeepAwakePresentation.visualState(mode: mode, status: status)
        let accent = KeepAwakePresentation.accentColor(mode: mode, status: status, colorScheme: colorScheme)
        let label = KeepAwakePresentation.dockAccessibilityLabel(mode: mode, status: status)
        let tooltip = KeepAwakePresentation.dockTooltip(mode: mode, status: status)

        Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                isMenuPresented.toggle()
            }
        } label: {
            dockIcon(visual: visual, accent: accent)
        }
        .buttonStyle(KeepAwakeDockButtonStyle())
        .onHover { inside in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                hovering = inside
            }
        }
        .popover(isPresented: $isMenuPresented, arrowEdge: .top) {
            KeepAwakeQuickMenuPopover(isPresented: $isMenuPresented)
                .environmentObjects(from: store)
        }
        .help(tooltip)
        .accessibilityLabel(label)
    }

    private func dockIcon(visual: KeepAwakeVisualState, accent: Color) -> some View {
        let isFilled = visual == .activeAutomatic || visual == .activeManual || visual == .cooldownAutomatic
        let iconColor: Color = switch visual {
        case .activeAutomatic, .activeManual, .cooldownAutomatic, .assertionFailed:
            accent
        case .standbyAutomatic:
            accent.opacity(hovering || isMenuPresented ? 0.95 : 0.80)
        case .off:
            hovering || isMenuPresented ? Color.primary : Color.secondary
        }

        return Image(systemName: isFilled ? "cup.and.saucer.fill" : "cup.and.saucer")
            .font(.system(size: ZMetrics.dockIconFontSize, weight: .medium))
            .foregroundStyle(iconColor)
            .frame(width: ZMetrics.iconButtonSize, height: ZMetrics.iconButtonSize)
            .background {
                dockBackground(visual: visual, accent: accent)
            }
            .overlay(alignment: .topTrailing) {
                if visual == .assertionFailed {
                    Circle()
                        .fill(accent)
                        .frame(width: 5, height: 5)
                        .offset(x: -1, y: 1)
                }
            }
    }

    @ViewBuilder
    private func dockBackground(visual: KeepAwakeVisualState, accent: Color) -> some View {
        switch visual {
        case .activeAutomatic, .activeManual, .cooldownAutomatic, .assertionFailed:
            Circle()
                .fill(accent.opacity(hovering || isMenuPresented ? 0.24 : 0.16))
                .overlay {
                    Circle().strokeBorder(accent.opacity(0.35), lineWidth: 0.5)
                }
        case .standbyAutomatic:
            Circle()
                .fill(accent.opacity(hovering || isMenuPresented ? 0.12 : 0.04))
                .overlay {
                    Circle().strokeBorder(accent.opacity(hovering || isMenuPresented ? 0.55 : 0.40), lineWidth: 1)
                }
        case .off:
            EmptyView()
        }
    }
}

/// Compact 3-mode quick switcher popover anchored to `KeepAwakeDockButton`.
private struct KeepAwakeQuickMenuPopover: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var liveActivityStore: LiveActivityStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    @Binding var isPresented: Bool
    @State private var hoveredMode: KeepAwakeMode?
    @State private var hoveringSettings = false

    var body: some View {
        let mode = quotaStore.quotaSettings.keepAwakeMode
        let status = liveActivityStore.keepAwakeStatus
        let accent = KeepAwakePresentation.accentColor(mode: mode, status: status, colorScheme: colorScheme)
        let title = KeepAwakePresentation.statusSummaryTitle(mode: mode, status: status)
        let subtitle = KeepAwakePresentation.statusSubtitle(mode: mode, status: status)

        VStack(alignment: .leading, spacing: 6) {
            statusHeader(title: title, subtitle: subtitle, accent: accent)

            if status.isAssertionFailed {
                KeepAwakeAssertionFailureStrip(compact: true) {
                    store.retryKeepAwake()
                }
            }

            CardHairline()

            VStack(alignment: .leading, spacing: 2) {
                ForEach(KeepAwakeMode.allCases) { option in
                    modeRow(option: option, isSelected: option == mode, accent: accent)
                }
            }

            CardHairline()

            preventDisplaySleepRow(isOff: mode == .off)

            CardHairline()

            settingsButton
        }
        .padding(10)
        .frame(width: 236)
    }

    private func statusHeader(title: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center, spacing: 6) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                Text(title)
                    .font(ZType.rowTitleBold.monospacedDigit())
                    .foregroundStyle(.primary)
            }
            Text(subtitle)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .padding(.leading, 13)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }

    private func modeRow(option: KeepAwakeMode, isSelected: Bool, accent: Color) -> some View {
        let isHovered = hoveredMode == option
        let rowFill: Color = if isSelected {
            Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08)
        } else if isHovered {
            Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.045)
        } else {
            .clear
        }

        return Button {
            store.setKeepAwakeMode(option)
            isPresented = false
        } label: {
            HStack(alignment: .center, spacing: 6) {
                Text(option.displayTitle())
                    .font(ZType.rowTitle)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(option == .off ? Color.secondary : accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(rowFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredMode = inside ? option : (hoveredMode == option ? nil : hoveredMode)
        }
    }

    private func preventDisplaySleepRow(isOff: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("Prevent display sleep"))
                .font(ZType.rowTitle)
                .foregroundStyle(isOff ? .secondary : .primary)
            Spacer(minLength: 6)
            Toggle("", isOn: Binding(
                get: { store.quotaSettings.keepAwakePreventDisplaySleep },
                set: { store.setKeepAwakePreventDisplaySleep($0) }
            ))
            .labelsHidden()
            .toggleStyle(ZSwitchStyle())
            .fixedSize()
            .disabled(isOff)
            .opacity(isOff ? 0.45 : 1.0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var settingsButton: some View {
        Button {
            let targetStore = store
            isPresented = false
            Task { @MainActor in
                targetStore.openSettings(tab: .general, section: .keepAwake)
            }
        } label: {
            HStack(alignment: .center, spacing: 6) {
                Text(L("Keep Awake Settings…"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                hoveringSettings
                    ? Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hoveringSettings = $0 }
    }
}
