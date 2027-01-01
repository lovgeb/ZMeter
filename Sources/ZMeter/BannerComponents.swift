import AppKit
import SwiftUI
import ZMeterCore

/// Shared icon-only dismiss button used across dashboard and ledger banners.
struct BannerDismissButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 0,
            verticalPadding: 0,
            cornerRadius: 4,
            baseOpacity: 0
        ))
        .accessibleIconButton(L("Dismiss"))
    }
}

/// Shared tinted alert banner card used in the dashboard popover for auth-expired,
/// quota health, and provider outage notices.
struct PopoverAlertBannerCard<Content: View>: View {
    let iconName: String
    let title: String
    let detail: String
    let accentColor: Color
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: iconName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(ZType.captionSemibold.monospacedDigit())
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(detail)
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                BannerDismissButton(action: onDismiss)
            }

            VStack(alignment: .leading, spacing: 7) {
                content()
            }
            .padding(.leading, 19)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            accentColor.opacity(colorScheme == .dark ? 0.11 : 0.09),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(accentColor.opacity(colorScheme == .dark ? 0.30 : 0.24), lineWidth: 0.5)
        }
    }
}

/// Secondary capsule action button used in popover alert banners.
struct BannerSecondaryPillButton: View {
    let title: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ZType.microMedium)
                .foregroundStyle(Color.primary.opacity(0.86))
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10),
                        lineWidth: 0.5
                    )
                }
        }
        .buttonStyle(.plain)
    }
}

/// Shared export confirmation banner rendered in both the dashboard popover and
/// the subscription ledger window.
struct ExportNoticeBanner: View {
    let notice: Store.ExportNotice
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let positiveColor = ZColor.positive(for: colorScheme)
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(positiveColor)
            switch notice.destination {
            case let .file(url):
                Text("\(L("Saved")) \(url.lastPathComponent)")
                    .font(ZType.captionMedium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button(L("Reveal in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .font(ZType.microSemibold)
                .foregroundStyle(Color.accentColor)
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 6,
                    verticalPadding: 2,
                    cornerRadius: 4,
                    baseOpacity: 0.08
                ))
            case let .clipboard(label):
                Text(String(format: L("Copied %@ to clipboard"), label))
                    .font(ZType.captionMedium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
            }
            BannerDismissButton(action: onDismiss)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(positiveColor.opacity(colorScheme == .dark ? 0.12 : 0.09), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(positiveColor.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5)
        }
    }
}

/// Copies text to the general pasteboard after running `ZMeterLogger.redact(_:)`.
enum RedactedPasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ZMeterLogger.redact(text), forType: .string)
    }
}

private struct ErrorLogHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Scrollable monospaced well for displaying technical error logs.
struct ErrorLogWell: View {
    let text: String
    var maxHeight: CGFloat = 160

    @State private var measuredHeight: CGFloat = 0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let resolvedHeight: CGFloat? = measuredHeight > 0 ? min(measuredHeight, maxHeight) : nil
        ScrollView(.vertical, showsIndicators: true) {
            Text(text)
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.88 : 0.84))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(key: ErrorLogHeightKey.self, value: geo.size.height)
                    }
                }
        }
        .frame(height: resolvedHeight)
        .frame(maxHeight: maxHeight)
        .onPreferenceChange(ErrorLogHeightKey.self) { height in
            if abs(measuredHeight - height) > 0.5 {
                measuredHeight = height
            }
        }
        .background(
            colorScheme == .dark ? Color.black.opacity(0.36) : Color.black.opacity(0.045),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                lineWidth: 0.5
            )
        }
    }
}

/// Compact pill button showing Copy / Copied state.
struct CopyPillButton: View {
    let copied: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(copied ? L("Copied") : L("Copy"))
                    .font(ZType.microSemibold)
            }
            .foregroundStyle(copied ? ZColor.positive(for: colorScheme) : Color.primary)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 7,
            verticalPadding: 3,
            cornerRadius: 999,
            baseOpacity: 0.10
        ))
        .accessibilityLabel(copied ? L("Copied") : L("Copy"))
    }
}

/// Copies redacted text, shows copied feedback for 1.5s, cancels stale reset
/// timers on repeated taps, and resets immediately when `resetKey` changes.
struct TimedCopyPillButton<ResetKey: Equatable>: View {
    static var feedbackDuration: TimeInterval { 1.5 }

    let text: String
    let resetKey: ResetKey
    var onCopy: (String) -> Void = RedactedPasteboard.copy

    @State private var copied = false
    @State private var resetWorkItem: DispatchWorkItem?

    var body: some View {
        CopyPillButton(copied: copied) {
            onCopy(text)
            copied = true
            scheduleReset()
        }
        .onChange(of: resetKey) { _ in
            cancelPendingReset()
            copied = false
        }
        .onDisappear {
            cancelPendingReset()
        }
    }

    private func scheduleReset() {
        cancelPendingReset()
        let workItem = DispatchWorkItem {
            copied = false
            resetWorkItem = nil
        }
        resetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.feedbackDuration, execute: workItem)
    }

    private func cancelPendingReset() {
        resetWorkItem?.cancel()
        resetWorkItem = nil
    }
}

/// Compact pill button that launches an allowlisted command in Terminal.
struct RunInTerminalPillButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: "terminal")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(L("Run in Terminal"))
                    .font(ZType.microSemibold)
                    .lineLimit(1)
            }
            .foregroundStyle(Color.primary)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 7,
            verticalPadding: 3,
            cornerRadius: 999,
            baseOpacity: 0.10
        ))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(L("Run in Terminal"))
    }
}

/// Inline amber recovery strip shown when `/usr/bin/osascript` fails to launch Terminal.
struct TerminalRecoveryNoticeView: View {
    let notice: Store.TerminalLaunchNotice
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let warningColor = ZColor.warning(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        HStack(alignment: .center, spacing: 7) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(warningColor)

            Text(notice.message)
                .font(ZType.micro)
                .foregroundStyle(warningColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onOpenSettings) {
                Text(L("Open Automation Settings"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(warningColor)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        warningColor.opacity(colorScheme == .dark ? 0.20 : 0.14),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            warningColor.opacity(colorScheme == .dark ? 0.36 : 0.28),
                            lineWidth: 0.5
                        )
                    }
            }
            .buttonStyle(.plain)
            .fixedSize()

            BannerDismissButton(action: onDismiss)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            warningColor.opacity(colorScheme == .dark ? 0.12 : 0.08),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                warningColor.opacity(colorScheme == .dark ? 0.30 : 0.24),
                lineWidth: 0.5
            )
        }
    }
}

/// Observes `SettingsStore.terminalLaunchNotice` and renders `TerminalRecoveryNoticeView`
/// inline whenever the active failure matches one of `commands`.
struct TerminalRecoveryNoticeSlot: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore

    let commands: [String]

    var body: some View {
        if let notice = settingsStore.terminalLaunchNotice,
           commands.contains(notice.command)
        {
            TerminalRecoveryNoticeView(
                notice: notice,
                onOpenSettings: { _ = store.openAutomationSettings() },
                onDismiss: { store.dismissTerminalLaunchNotice() }
            )
        }
    }
}

/// Shared `ScanError.remediationCommand` renderer with distinct layouts for the
/// initial recovery card (header above block) and cached error banner (inline row).
struct RemediationCommandView: View {
    enum Style {
        case card
        case compact
    }

    let command: String
    let error: ScanError
    let style: Style
    var onRunInTerminal: (() -> Void)?
    var terminalLaunchNotice: Store.TerminalLaunchNotice?
    var onOpenAutomationSettings: (() -> Void)?
    var onDismissTerminalNotice: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch style {
            case .card:
                cardBody
            case .compact:
                compactBody
            }

            if let notice = terminalLaunchNotice,
               notice.command == command,
               let onOpenAutomationSettings,
               let onDismissTerminalNotice
            {
                TerminalRecoveryNoticeView(
                    notice: notice,
                    onOpenSettings: onOpenAutomationSettings,
                    onDismiss: onDismissTerminalNotice
                )
            }
        }
    }

    private var cardBody: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("Install command"))
                    .font(ZType.captionMedium)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let onRunInTerminal {
                    RunInTerminalPillButton(action: onRunInTerminal)
                }
                TimedCopyPillButton(text: command, resetKey: error)
            }

            Text(command)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.92 : 0.88))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    colorScheme == .dark ? Color.black.opacity(0.36) : Color.black.opacity(0.045),
                    in: shape
                )
                .overlay {
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                        lineWidth: 0.5
                    )
                }
        }
    }

    private var compactBody: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return HStack(alignment: .center, spacing: 6) {
            Text(command)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.90 : 0.85))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.045),
                    in: shape
                )
            if let onRunInTerminal {
                RunInTerminalPillButton(action: onRunInTerminal)
            }
            TimedCopyPillButton(text: command, resetKey: error)
        }
    }
}
