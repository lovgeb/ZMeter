import SwiftUI
import ZMeterCore

/// Install command, terminal installer, binary picker, and re-check controls
/// displayed inside `SetupCardView` when `tokscale` and `npx` are unavailable.
struct TokscaleInstallControlsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let warningColor: Color
    let positiveColor: Color

    @State private var copiedInstallCommand = false
    @State private var copyResetWorkItem: DispatchWorkItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            installCommandWell
            actionButtonsRow
            if let notice = store.setupNotice, !notice.isEmpty {
                setupNoticeRow(notice)
                    .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
            }
        }
        .onDisappear {
            copyResetWorkItem?.cancel()
            copyResetWorkItem = nil
        }
    }

    private var installCommandWell: some View {
        MetricWell(horizontalPadding: 8, verticalPadding: 5, cornerRadius: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text(Store.tokscaleInstallCommand)
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button {
                    copyInstallCommand()
                } label: {
                    Text(copiedInstallCommand ? L("Copied") : L("Copy"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(copiedInstallCommand ? positiveColor : Color.primary)
                        .lineLimit(1)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 2.5,
                    cornerRadius: 5,
                    baseOpacity: 0.11
                ))
                .fixedSize()
            }
        }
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

    private func copyInstallCommand() {
        store.copyTokscaleInstallCommand()
        copyResetWorkItem?.cancel()
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            copiedInstallCommand = true
        }
        let item = DispatchWorkItem {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                copiedInstallCommand = false
            }
        }
        copyResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }
}

/// Detected local coding agents list and CLI sign-in hint shown inside `SetupCardView`.
struct OnboardingDetectedAgentsSectionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let items: [OnboardingDetectedProviderItem]
    let warningColor: Color
    let positiveColor: Color

    @State private var copiedLoginCommand = false
    @State private var loginCopyResetWorkItem: DispatchWorkItem?

    var body: some View {
        let visibleItems = Array(items.prefix(SetupCardView.maxVisibleDetectedAgents))
        let hasOverflow = items.count > SetupCardView.maxVisibleDetectedAgents

        VStack(alignment: .leading, spacing: 7) {
            sectionHeader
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
            cliLoginStrip
        }
        .onDisappear {
            loginCopyResetWorkItem?.cancel()
            loginCopyResetWorkItem = nil
        }
    }

    private var sectionHeader: some View {
        HStack(alignment: .center, spacing: 5) {
            Text(L("DETECTED AGENTS"))
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if !items.isEmpty {
                Text("\(items.count)")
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
        HStack(alignment: .center, spacing: 8) {
            AgentIconView(
                clientID: item.iconClientID,
                size: 16,
                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
            )
            Text(item.displayName)
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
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
                Button {
                    store.openProviderSetup(forProvider: item.key)
                } label: {
                    Text(L("Set up"))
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
        .padding(.vertical, 3)
    }

    private var cliLoginStrip: some View {
        MetricWell(horizontalPadding: 8, verticalPadding: 5, cornerRadius: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text("$ \(Store.tokscaleLoginCommand)")
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button {
                    copyLoginCommand()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copiedLoginCommand ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9, weight: .semibold))
                        Text(copiedLoginCommand ? L("Copied") : L("Copy"))
                            .font(ZType.microSemibold)
                            .lineLimit(1)
                    }
                    .foregroundStyle(copiedLoginCommand ? positiveColor : Color.primary)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 2.5,
                    cornerRadius: 999,
                    baseOpacity: 0.11
                ))
                .fixedSize()
            }
        }
    }

    private func copyLoginCommand() {
        store.copyTokscaleLoginCommand()
        loginCopyResetWorkItem?.cancel()
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            copiedLoginCommand = true
        }
        let item = DispatchWorkItem {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                copiedLoginCommand = false
            }
        }
        loginCopyResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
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
