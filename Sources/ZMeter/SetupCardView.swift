import SwiftUI
import ZMeterCore

/// Unified inline onboarding checklist card shown inside the 420pt popover
/// when `tokscale` / `npx` is missing or when no usage snapshot exists yet.
struct SetupCardView: View {
    static let maxVisibleDetectedAgents = 4

    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @EnvironmentObject var usageStore: UsageStore
    @EnvironmentObject var liveActivityStore: LiveActivityStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasTokscale: Bool {
        !store.isBinaryMissing && (store.prerequisites?.hasTokscaleOrNpx ?? true)
    }

    var body: some View {
        let warningColor = ZColor.warning(for: colorScheme)
        let positiveColor = ZColor.positive(for: colorScheme)
        let detectedProviders = store.onboardingDetectedProviders()
        let localRuntimes = store.onboardingLocalRuntimes()

        VStack(alignment: .leading, spacing: 10) {
            headerRow(warningColor: warningColor)
            tokscaleSection(warningColor: warningColor, positiveColor: positiveColor)
            CardHairline()
            OnboardingDetectedAgentsSectionView(
                items: detectedProviders,
                warningColor: warningColor,
                positiveColor: positiveColor
            )
            if !localRuntimes.isEmpty {
                CardHairline()
                OnboardingLocalRuntimesSectionView(
                    items: localRuntimes,
                    warningColor: warningColor,
                    positiveColor: positiveColor
                )
            }
            OnboardingCLILoginStripView(positiveColor: positiveColor)
            CardHairline()
            footerActions
        }
        .cardSurface(.elevated)
        .onAppear {
            store.refreshInstalledAgentsIfNeeded(force: false)
            store.refreshAllProviderKeyStates()
        }
        .onChange(of: store.installedAgentInventory) { _ in
            store.refreshAllProviderKeyStates()
        }
    }

    private func headerRow(warningColor: Color) -> some View {
        HStack(alignment: .center, spacing: 5) {
            if !hasTokscale {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(warningColor)
            }
            Text(hasTokscale ? L("GET STARTED") : L("SETUP REQUIRED"))
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if !store.isOnboardingDismissed {
                Button {
                    withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                        store.dismissOnboarding()
                    }
                } label: {
                    Text(L("Skip for now"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func tokscaleSection(warningColor: Color, positiveColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "terminal")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(L("tokscale CLI"))
                    .font(ZType.rowTitleBold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                SetupStatusPillView(
                    text: hasTokscale ? L("Ready") : L("Not found"),
                    color: hasTokscale ? positiveColor : warningColor,
                    showDot: !hasTokscale
                )
            }

            if !hasTokscale {
                TokscaleInstallControlsView(
                    warningColor: warningColor,
                    positiveColor: positiveColor
                )
            }
        }
        .animation(ZMotion.state(reduceMotion: reduceMotion), value: store.setupNotice)
    }

    private var footerActions: some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                store.refresh(force: true)
            } label: {
                HStack(spacing: 5) {
                    if store.loading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(store.loading ? L("Scanning…") : L("Scan now"))
                        .font(ZType.captionSemibold)
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(store.loading ? 0.65 : 0.92), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.loading)

            Button {
                store.openSettings(tab: .providers)
            } label: {
                Text(L("Providers & Keys"))
                    .font(ZType.captionSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 11,
                verticalPadding: 6,
                cornerRadius: 999,
                baseOpacity: 0.11
            ))
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}
