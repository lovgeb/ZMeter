import AppKit
import SwiftUI
import ZMeterCore

/// Inline COMMAND LINE section inside `QuotaSettingsView` providing CLI PATH install,
/// live ANSI statusline preview, segment toggle pills, ANSI color mode picker,
/// one-click `~/.claude/settings.json` install/reset, and zsh/tmux snippet copy.
struct StatuslineBuilderSection: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var copiedSnippet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            headerRow()
            cliPathRow()

            if let notice = store.cliInstallNotice {
                noticeText(notice)
            }

            livePreviewBlock()
            segmentsBlock()
            ansiModeRow()
            CardHairline()
            claudeCodeActionBlock()
        }
    }

    private func headerRow() -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("COMMAND LINE"))
                .font(ZType.microSemibold)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                if store.cliInstallPath != nil {
                    Circle()
                        .fill(ZColor.positive(for: colorScheme))
                        .frame(width: 5.5, height: 5.5)
                }
                Text(store.cliInstallPath != nil ? L("Installed") : L("Not installed"))
                    .font(ZType.microMedium)
                    .foregroundStyle(
                        store.cliInstallPath != nil
                            ? ZColor.positive(for: colorScheme)
                            : Color.secondary
                    )
            }
        }
    }

    private func cliPathRow() -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("zmeter CLI"))
                    .font(ZType.rowTitle)
                    .foregroundStyle(.primary)
                Text(store.cliInstallPath ?? L("Symlink zmeter onto PATH for terminal statuslines and scripts."))
                    .font(
                        store.cliInstallPath != nil
                            ? Font.system(size: 10, weight: .regular, design: .monospaced)
                            : ZType.micro
                    )
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Button {
                _ = store.installCLI()
            } label: {
                Text(store.cliInstallPath != nil ? L("Reinstall CLI…") : L("Install CLI…"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 8,
                    verticalPadding: 3,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                )
            )
        }
        .hoverRowHighlight()
    }

    private func livePreviewBlock() -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Live preview"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
            StatuslinePreviewWell(
                config: store.statuslineConfig,
                quota: store.statusBarQuotas.first,
                todayBucket: store.snapshot?.today,
                now: store.statusBarNow
            )
        }
    }

    private func segmentsBlock() -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("Segments"))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
            StatuslineFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                ForEach(StatuslineSegment.allCases) { segment in
                    segmentPill(segment)
                }
            }
        }
    }

    private func segmentPill(_ segment: StatuslineSegment) -> some View {
        let active = store.statuslineConfig.isEnabled(segment)
        let fill: Color = active
            ? Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.15)
            : Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045)
        let border: Color = active
            ? Color.accentColor.opacity(colorScheme == .dark ? 0.45 : 0.35)
            : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09)
        let labelColor: Color = active ? Color.accentColor : Color.secondary

        return Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                store.toggleStatuslineSegment(segment)
            }
        } label: {
            Text(segment.displayTitle())
                .font(active ? ZType.microSemibold : ZType.microMedium)
                .foregroundStyle(labelColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(fill, in: Capsule())
                .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func ansiModeRow() -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(L("ANSI Color"))
                .font(ZType.rowTitle)
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            CapsuleSegmentedPicker(
                options: StatuslineANSIMode.allCases,
                title: { $0.displayTitle() },
                selection: Binding(
                    get: { store.statuslineConfig.ansiMode },
                    set: { store.setStatuslineANSIMode($0) }
                ),
                expandEqually: false
            )
        }
    }

    private func claudeCodeActionBlock() -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                HStack(spacing: 4) {
                    Image(
                        systemName: store.claudeCodeStatus.isConfigured
                            ? "checkmark.circle.fill"
                            : "circle.dashed"
                    )
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        store.claudeCodeStatus.isConfigured
                            ? ZColor.positive(for: colorScheme)
                            : Color.secondary
                    )
                    Text(
                        store.claudeCodeStatus.isConfigured
                            ? L("Claude Code configured")
                            : L("Claude Code not configured")
                    )
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("~/.claude/settings.json")
                    .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(alignment: .center, spacing: 6) {
                Button {
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        _ = store.installClaudeCodeStatusline()
                    }
                } label: {
                    Text(L("Install to Claude Code"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.92), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        _ = store.resetClaudeCodeStatusline()
                    }
                } label: {
                    Text(L("Reset"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(
                    HoverPillButtonStyle(
                        horizontalPadding: 9,
                        verticalPadding: 4.5,
                        cornerRadius: 999,
                        baseOpacity: 0.10
                    )
                )
                .disabled(!store.claudeCodeStatus.isConfigured)
                .opacity(store.claudeCodeStatus.isConfigured ? 1.0 : 0.45)

                Button {
                    store.copyStatuslineSnippet()
                    copiedSnippet = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        copiedSnippet = false
                    }
                } label: {
                    Image(systemName: copiedSnippet ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(
                            copiedSnippet ? ZColor.positive(for: colorScheme) : Color.secondary
                        )
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(
                    HoverPillButtonStyle(
                        horizontalPadding: 6,
                        verticalPadding: 4.5,
                        cornerRadius: 999,
                        baseOpacity: 0.10
                    )
                )
                .help(L("Copy Snippet"))
                .accessibilityLabel(L("Copy Snippet"))
            }

            if let notice = store.claudeCodeNotice {
                noticeText(notice)
            }
        }
    }

    private func noticeText(_ notice: Store.QuotaStatusNotice) -> some View {
        Text(notice.message)
            .font(ZType.micro)
            .foregroundStyle(
                notice.kind == .error
                    ? ZColor.warning(for: colorScheme)
                    : ZColor.positive(for: colorScheme)
            )
            .fixedSize(horizontal: false, vertical: true)
    }
}
