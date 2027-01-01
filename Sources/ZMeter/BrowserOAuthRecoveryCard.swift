import SwiftUI
import ZMeterCore

struct BrowserOAuthSignOutGuardState: Equatable {
    private(set) var isConfirmingSignOut = false

    mutating func requestSignOut(isSignedIn: Bool, isAwaitingCallback: Bool, isBusy: Bool) {
        guard isSignedIn, !isAwaitingCallback, !isBusy else {
            isConfirmingSignOut = false
            return
        }
        isConfirmingSignOut = true
    }

    mutating func cancel() {
        isConfirmingSignOut = false
    }

    mutating func confirm() -> Bool {
        guard isConfirmingSignOut else { return false }
        isConfirmingSignOut = false
        return true
    }

    mutating func reset() {
        isConfirmingSignOut = false
    }

    mutating func sync(isSignedIn: Bool, isAwaitingCallback: Bool, isBusy: Bool) {
        if !isSignedIn || isAwaitingCallback || isBusy {
            isConfirmingSignOut = false
        }
    }
}

struct BrowserOAuthManualRecoverySection: View {
    private static let copyFeedbackDuration: TimeInterval = 1.5

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var didCopyAuthorizeURL = false
    @State private var copyResetWorkItem: DispatchWorkItem?

    let authorizeURL: URL?
    let browserLaunchFailed: Bool
    let isBusy: Bool
    @Binding var callbackURLText: String
    let onReopenBrowser: (() -> Void)?
    let onCopyAuthorizeURL: ((URL) -> Void)?
    let onSubmitCallback: () -> Void

    var body: some View {
        Group {
            if isExpanded {
                recoveryCard
            } else {
                disclosureToggleButton(expanded: false)
            }
        }
        .onAppear {
            if browserLaunchFailed {
                isExpanded = true
            }
        }
        .onChange(of: browserLaunchFailed) { failed in
            if failed {
                setExpanded(true)
            }
        }
        .onChange(of: authorizeURL) { _ in
            resetCopyFeedback()
        }
        .onDisappear {
            cancelPendingCopyReset()
        }
    }

    private func disclosureToggleButton(expanded: Bool) -> some View {
        Button {
            setExpanded(!expanded)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(L("Having trouble? Paste sign-in link"))
                    .font(expanded ? ZType.microSemibold : ZType.microMedium)
                    .foregroundStyle(expanded ? Color.primary : Color.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var recoveryCard: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let warningColor = ZColor.warning(for: colorScheme)
        let fillColor: Color = browserLaunchFailed
            ? warningColor.opacity(colorScheme == .dark ? 0.11 : 0.08)
            : Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.03)
        let borderColor: Color = browserLaunchFailed
            ? warningColor.opacity(colorScheme == .dark ? 0.30 : 0.24)
            : Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09)

        return VStack(alignment: .leading, spacing: 6) {
            disclosureToggleButton(expanded: true)

            if browserLaunchFailed {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(L("Could not open browser automatically."))
                        .font(ZType.micro)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(warningColor)
            }

            if let authorizeURL {
                linkActionRow(authorizeURL: authorizeURL)
            }

            callbackPasteField
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(fillColor, in: shape)
        .overlay {
            shape.strokeBorder(borderColor, lineWidth: 0.5)
        }
    }

    private func linkActionRow(authorizeURL: URL) -> some View {
        HStack(spacing: 6) {
            if let onReopenBrowser {
                Button(action: onReopenBrowser) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(L("Open Again"))
                            .font(ZType.microMedium)
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 8,
                    verticalPadding: 4,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                ))
                .disabled(isBusy)
            }

            if onCopyAuthorizeURL != nil {
                Button {
                    copyAuthorizeURL(authorizeURL)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: didCopyAuthorizeURL ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(didCopyAuthorizeURL ? L("Copied") : L("Copy Sign-In Link"))
                            .font(ZType.microMedium)
                            .lineLimit(1)
                    }
                    .foregroundStyle(didCopyAuthorizeURL ? ZColor.positive(for: colorScheme) : Color.primary)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 8,
                    verticalPadding: 4,
                    cornerRadius: 999,
                    baseOpacity: 0.10
                ))
                .disabled(isBusy)
            }

            Spacer(minLength: 0)
        }
    }

    private var callbackPasteField: some View {
        let canComplete = !callbackURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isBusy
        let inputShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 6) {
            TextField(L("Paste the final browser address"), text: $callbackURLText)
                .textFieldStyle(.plain)
                .font(ZType.caption)
                .foregroundStyle(.primary)
                .onSubmit {
                    guard canComplete else { return }
                    onSubmitCallback()
                }
            Button(action: onSubmitCallback) {
                Text(L("Complete"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(canComplete ? Color.accentColor : Color.secondary.opacity(0.6))
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .disabled(!canComplete)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045), in: inputShape)
        .overlay {
            inputShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09), lineWidth: 0.5)
        }
    }

    private func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded else { return }
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim) { isExpanded = expanded }
        } else {
            isExpanded = expanded
        }
    }

    private func copyAuthorizeURL(_ url: URL) {
        onCopyAuthorizeURL?(url)
        didCopyAuthorizeURL = true
        cancelPendingCopyReset()
        let workItem = DispatchWorkItem {
            didCopyAuthorizeURL = false
            copyResetWorkItem = nil
        }
        copyResetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.copyFeedbackDuration, execute: workItem)
    }

    private func resetCopyFeedback() {
        cancelPendingCopyReset()
        didCopyAuthorizeURL = false
    }

    private func cancelPendingCopyReset() {
        copyResetWorkItem?.cancel()
        copyResetWorkItem = nil
    }
}
