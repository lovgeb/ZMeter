import SwiftUI
import ZMeterCore

/// Inline first-run setup checklist card shown inside the popover when `tokscale`
/// and `npx` are unavailable. Replaces the non-actionable 2-line error banner.
struct SetupCardView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var copiedCommand = false
    @State private var copyResetWorkItem: DispatchWorkItem?

    var body: some View {
        let warningColor = ZColor.warning(for: colorScheme)
        let positiveColor = ZColor.positive(for: colorScheme)
        let hasTokscale = store.prerequisites?.hasTokscaleOrNpx == true

        VStack(alignment: .leading, spacing: 10) {
            // Card header
            HStack(alignment: .center, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(warningColor)
                Text(L("SETUP REQUIRED"))
                    .font(ZType.section)
                    .tracking(ZType.sectionTracking)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            // Row 1: tokscale CLI checklist item
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .center, spacing: 6) {
                    Text(L("tokscale CLI"))
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        Circle()
                            .fill(hasTokscale ? positiveColor : warningColor)
                            .frame(width: 5.5, height: 5.5)
                        Text(hasTokscale ? L("Ready") : L("Not found"))
                            .font(ZType.microMedium)
                            .foregroundStyle(hasTokscale ? positiveColor : warningColor)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (hasTokscale ? positiveColor : warningColor)
                            .opacity(colorScheme == .dark ? 0.16 : 0.12),
                        in: Capsule()
                    )
                }

                // Recessed monospace install command + Copy button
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
                            copyCommand()
                        } label: {
                            Text(copiedCommand ? L("Copied") : L("Copy"))
                                .font(ZType.microSemibold)
                                .foregroundStyle(copiedCommand ? positiveColor : Color.primary)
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

                // Action buttons row: Install in Terminal, Choose Binary…, Re-check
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

                if let notice = store.setupNotice, !notice.isEmpty {
                    setupNoticeRow(notice, warningColor: warningColor)
                        .transition(ZMotion.shouldReduce(reduceMotion) ? .identity : .opacity)
                }
            }
            .animation(ZMotion.state(reduceMotion: reduceMotion), value: store.setupNotice)

            CardHairline()

            // Row 2: Provider API Keys status
            HStack(alignment: .center, spacing: 6) {
                Text(L("Provider API Keys"))
                    .font(ZType.rowTitleBold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if store.apiKeySource == .none {
                    Button {
                        withAnimation(ZMotion.state(reduceMotion: reduceMotion)) {
                            store.showQuotaSettings = true
                        }
                    } label: {
                        Text(L("Optional for quota"))
                            .font(ZType.microMedium)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(positiveColor)
                            .frame(width: 5.5, height: 5.5)
                        Text(store.apiKeySource.displayLabel())
                            .font(ZType.microMedium)
                            .foregroundStyle(positiveColor)
                            .lineLimit(1)
                    }
                }
            }
        }
        .cardSurface(.elevated)
        .onDisappear {
            copyResetWorkItem?.cancel()
            copyResetWorkItem = nil
        }
    }

    private func setupNoticeRow(_ notice: String, warningColor: Color) -> some View {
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

    private func copyCommand() {
        store.copyTokscaleInstallCommand()
        copyResetWorkItem?.cancel()
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            copiedCommand = true
        }
        let item = DispatchWorkItem {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                copiedCommand = false
            }
        }
        copyResetWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
    }
}
