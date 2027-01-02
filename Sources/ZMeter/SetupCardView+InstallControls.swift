import SwiftUI
import ZMeterCore

/// Install command, terminal installer, binary picker, and re-check controls
/// displayed inside `SetupCardView` when `tokscale` and `npx` are unavailable.
struct TokscaleInstallControlsView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let warningColor: Color
    let positiveColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            installCommandWell
            actionButtonsRow
            if let terminalNotice = store.terminalLaunchNotice {
                TerminalRecoveryNoticeView(
                    notice: terminalNotice,
                    onOpenSettings: { _ = store.openAutomationSettings() },
                    onDismiss: {
                        withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                            store.dismissTerminalLaunchNotice()
                        }
                    }
                )
                .statusColorPreferences(store.quotaSettings.statusColors)
                .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }
            if let notice = store.setupNotice, !notice.isEmpty {
                setupNoticeRow(notice)
                    .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }
        }
    }

    private var installCommandWell: some View {
        SetupCommandStripView(
            displayText: Store.tokscaleInstallCommand,
            copyText: Store.tokscaleInstallCommand,
            textOpacity: 0.88,
            showCopyIcon: false,
            copyButtonCornerRadius: 5,
            onCopy: { store.copyTokscaleInstallCommand() },
            accessory: { EmptyView() }
        )
    }

    private var actionButtonsRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Button {
                store.installTokscaleInTerminal()
            } label: {
                Text(L("Install in Terminal"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.92), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            Button {
                store.chooseTokscaleBinary()
            } label: {
                Text(L("Choose Binary…"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 8,
                verticalPadding: 5,
                cornerRadius: 6,
                baseOpacity: 0.10
            ))
            .fixedSize(horizontal: true, vertical: false)

            recheckButton
        }
    }

    private var recheckButton: some View {
        Button {
            store.recheckPrerequisites()
        } label: {
            HStack(spacing: 4) {
                if store.isCheckingPrerequisites {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                }
                Text(L("Re-check"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 8,
            verticalPadding: 5,
            cornerRadius: 6,
            baseOpacity: 0.10
        ))
        .disabled(store.isCheckingPrerequisites)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func setupNoticeRow(_ notice: String) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 10))
                .foregroundStyle(warningColor)
            Text(notice)
                .font(ZType.micro)
                .foregroundStyle(warningColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                    store.dismissSetupNotice()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(warningColor.opacity(0.85))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 0,
                verticalPadding: 0,
                cornerRadius: 4,
                baseOpacity: 0.08
            ))
            .accessibleIconButton(L("Dismiss"))
        }
    }
}

/// Detected local coding agents list shown inside `SetupCardView`.
struct OnboardingDetectedAgentsSectionView: View {
    @EnvironmentObject var store: Store

    let items: [OnboardingDetectedProviderItem]
    let warningColor: Color
    let positiveColor: Color

    var body: some View {
        let visibleItems = Array(items.prefix(SetupCardView.maxVisibleDetectedAgents))
        let hasOverflow = items.count > SetupCardView.maxVisibleDetectedAgents

        VStack(alignment: .leading, spacing: 7) {
            SetupSectionHeaderView(
                title: L("DETECTED AGENTS"),
                count: items.isEmpty ? nil : items.count
            )
            if visibleItems.isEmpty {
                Text(L("No local coding agents detected yet. Sign in with the CLI or add a key in Providers & Keys."))
                    .font(ZType.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(visibleItems) { item in
                        agentRow(item: item)
                    }
                }
                if hasOverflow {
                    viewAllProvidersLink
                }
            }
        }
    }

    private var viewAllProvidersLink: some View {
        Button {
            store.openSettings(tab: .providers)
        } label: {
            HStack(spacing: 4) {
                Text(L("View all in Providers & Keys"))
                    .font(ZType.microMedium)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .padding(.top, 1)
    }

    private func agentRow(item: OnboardingDetectedProviderItem) -> some View {
        SetupChecklistRowView(iconClientID: item.iconClientID, title: item.displayName) {
            if item.isConfigured {
                Button {
                    store.openProviderSetup(forProvider: item.key)
                } label: {
                    HStack(spacing: 6) {
                        SetupStatusPillView(text: L("Configured"), color: positiveColor, showDot: false)
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(positiveColor)
                    }
                }
                .buttonStyle(.plain)
            } else {
                SetupStatusPillView(text: L("Not set up"), color: warningColor, showDot: false)
                SetupRowActionButton(title: L("Set up")) {
                    store.openProviderSetup(forProvider: item.key)
                }
            }
        }
    }
}

/// Shared uppercase section header with optional count badge for `SetupCardView` subsections.
struct SetupSectionHeaderView: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: String
    let count: Int?

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            Text(title)
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let count {
                Text("\(count)")
                    .font(ZType.microMedium.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                        in: Capsule()
                    )
            }
        }
    }
}

/// Shared checklist row with agent icon, title, and trailing status/action content.
struct SetupChecklistRowView<Trailing: View>: View {
    @Environment(\.colorScheme) private var colorScheme

    let iconClientID: String
    let title: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            AgentIconView(
                clientID: iconClientID,
                size: 16,
                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
            )
            Text(title)
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.vertical, 3)
    }
}

/// Compact capsule action button used at the trailing edge of onboarding checklist rows.
struct SetupRowActionButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ZType.microSemibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 8,
            verticalPadding: 2.5,
            cornerRadius: 999,
            baseOpacity: 0.12
        ))
        .fixedSize()
    }
}

/// Shared copyable command well with optional trailing accessory and timed copy feedback.
struct SetupCommandStripView<Accessory: View>: View {
    let displayText: String
    let copyText: String
    var textOpacity: Double = 0.88
    var showCopyIcon = true
    var copyButtonCornerRadius: CGFloat = 999
    let onCopy: () -> Void
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        MetricWell(horizontalPadding: 8, verticalPadding: 5, cornerRadius: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text(displayText)
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(textOpacity))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                accessory()
                TimedCopyPillButton(
                    text: copyText,
                    resetKey: copyText,
                    showIcon: showCopyIcon,
                    verticalPadding: 2.5,
                    cornerRadius: copyButtonCornerRadius,
                    baseOpacity: 0.11
                ) { _ in
                    onCopy()
                }
                .fixedSize()
            }
        }
    }
}

/// Shared status pill badge used across onboarding checklist rows.
struct SetupStatusPillView: View {
    @Environment(\.colorScheme) private var colorScheme

    let text: String
    let color: Color
    let showDot: Bool

    var body: some View {
        HStack(spacing: 4) {
            if showDot {
                Circle()
                    .fill(color)
                    .frame(width: 5.5, height: 5.5)
            }
            Text(text)
                .font(ZType.microMedium)
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(
            color.opacity(colorScheme == .dark ? 0.16 : 0.12),
            in: Capsule()
        )
    }
}
