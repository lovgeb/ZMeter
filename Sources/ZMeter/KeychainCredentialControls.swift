import SwiftUI
import ZMeterCore

struct KeySourceBadgeView: View {
    @Environment(\.colorScheme) private var colorScheme
    let source: APIKeySource

    var body: some View {
        if source == .none {
            Text(source.displayLabel())
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            let positiveColor = ZColor.positive(for: colorScheme)
            HStack(spacing: 4) {
                Circle()
                    .fill(positiveColor)
                    .frame(width: 5.5, height: 5.5)
                Text(source.displayLabel())
                    .font(ZType.microMedium)
                    .foregroundStyle(positiveColor)
                    .lineLimit(1)
            }
        }
    }
}

struct ProviderAuthModePickerView: View {
    @Environment(\.colorScheme) private var colorScheme
    let modes: [ProviderAuthMode]
    @Binding var selection: ProviderAuthMode

    var body: some View {
        HStack(spacing: 3) {
            ForEach(modes) { mode in
                let isSelected = selection == mode
                Button {
                    selection = mode
                } label: {
                    Text(mode.displayLabel())
                        .font(isSelected ? ZType.microSemibold : ZType.microMedium)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            isSelected
                                ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
                                : Color.clear,
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(2)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035), in: Capsule())
    }
}

struct BrowserOAuthSignInControlsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var signOutGuard = BrowserOAuthSignOutGuardState()

    let providerName: String
    let isSignedIn: Bool
    let isAwaitingCallback: Bool
    var authorizeURL: URL?
    var browserLaunchFailed: Bool = false
    let isBusy: Bool
    var isDisabled: Bool = false
    @Binding var callbackURLText: String
    let onSignIn: () -> Void
    let onCancel: () -> Void
    var onReopenBrowser: (() -> Void)?
    var onCopyAuthorizeURL: ((URL) -> Void)?
    let onSubmitCallback: () -> Void
    let onTest: () -> Void
    let onClear: () -> Void
    var onRemove: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if signOutGuard.isConfirmingSignOut, isSignedIn, !isAwaitingCallback {
                signOutConfirmationRow
            } else {
                actionRow
            }
            if isAwaitingCallback {
                waitingStatusRow
                BrowserOAuthManualRecoverySection(
                    authorizeURL: authorizeURL,
                    browserLaunchFailed: browserLaunchFailed,
                    isBusy: isBusy,
                    callbackURLText: $callbackURLText,
                    onReopenBrowser: onReopenBrowser,
                    onCopyAuthorizeURL: onCopyAuthorizeURL,
                    onSubmitCallback: onSubmitCallback
                )
            }
        }
        .onChange(of: isSignedIn) { _ in
            resetSignOutConfirmation()
        }
        .onChange(of: isAwaitingCallback) { _ in
            resetSignOutConfirmation()
        }
        .onChange(of: isBusy) { _ in
            resetSignOutConfirmation()
        }
        .onChange(of: isDisabled) { disabled in
            if disabled {
                resetSignOutConfirmation()
            }
        }
    }

    private var actionRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: isAwaitingCallback ? onCancel : onSignIn) {
                HStack(spacing: 4) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: isAwaitingCallback ? "xmark" : "safari")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    Text(primaryButtonTitle)
                        .font(ZType.microSemibold)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(Color.accentColor.opacity(isBusy || isDisabled ? 0.42 : 0.92), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isBusy || isDisabled)

            if isSignedIn, !isAwaitingCallback {
                Button(action: onTest) {
                    Text(L("Test"))
                        .font(ZType.microMedium)
                        .foregroundStyle(isBusy || isDisabled ? Color.secondary.opacity(0.6) : Color.accentColor)
                        .lineLimit(1)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 9,
                    verticalPadding: 4.5,
                    cornerRadius: 6,
                    baseOpacity: 0.10
                ))
                .disabled(isBusy || isDisabled)

                Button {
                    requestSignOutConfirmation()
                } label: {
                    Text(L("Sign Out"))
                        .font(ZType.microMedium)
                        .foregroundStyle(isBusy || isDisabled ? Color.secondary.opacity(0.6) : Color.primary)
                        .lineLimit(1)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 9,
                    verticalPadding: 4.5,
                    cornerRadius: 6,
                    baseOpacity: 0.10
                ))
                .disabled(isBusy || isDisabled)
            }

            Spacer(minLength: 0)

            if let onRemove {
                Button(action: onRemove) {
                    HStack(spacing: 3) {
                        Image(systemName: "trash")
                            .font(.system(size: 9.5, weight: .medium))
                        Text(L("Remove"))
                            .font(ZType.microMedium)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 4,
                    cornerRadius: 6,
                    baseOpacity: 0.06
                ))
            }
        }
    }

    private var signOutConfirmationRow: some View {
        let criticalColor = ZColor.critical(for: colorScheme)
        let destructiveFill = criticalColor.opacity(colorScheme == .dark ? 0.22 : 0.14)

        return HStack(alignment: .center, spacing: 6) {
            Text(String(format: L("Sign out of %@?"), providerName))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)

            Spacer(minLength: 4)

            Button {
                resetSignOutConfirmation()
            } label: {
                Text(L("Cancel"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 8,
                verticalPadding: 4,
                cornerRadius: 999,
                baseOpacity: 0.10
            ))

            Button {
                if confirmSignOut() {
                    onClear()
                }
            } label: {
                Text(L("Sign Out"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(criticalColor)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(destructiveFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isBusy || isDisabled)
        }
    }

    private var primaryButtonTitle: String {
        if isBusy {
            return L("Signing In…")
        }
        if isAwaitingCallback {
            return L("Cancel")
        }
        return isSignedIn ? L("Sign In Again") : L("Sign In")
    }

    private var waitingStatusRow: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 6, height: 6)
            Text(L("Finish signing in using your browser."))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func requestSignOutConfirmation() {
        applyMotion {
            signOutGuard.requestSignOut(
                isSignedIn: isSignedIn,
                isAwaitingCallback: isAwaitingCallback,
                isBusy: isBusy
            )
        }
    }

    private func resetSignOutConfirmation() {
        guard signOutGuard.isConfirmingSignOut else { return }
        applyMotion {
            signOutGuard.reset()
        }
    }

    private func confirmSignOut() -> Bool {
        var confirmed = false
        applyMotion {
            confirmed = signOutGuard.confirm()
        }
        return confirmed
    }

    private func applyMotion(_ updates: () -> Void) {
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim, updates)
        } else {
            updates()
        }
    }
}

struct KeychainSecretFieldView: View {
    @Environment(\.colorScheme) private var colorScheme
    let placeholder: String
    @Binding var text: String
    var isDisabled: Bool = false
    let onSubmit: () -> Void

    var body: some View {
        let inputShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(alignment: .center, spacing: 6) {
            SecureField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(ZType.caption)
                .foregroundStyle(.primary)
                .disabled(isDisabled)
                .onSubmit(onSubmit)

            HStack(spacing: 3) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9, weight: .medium))
                Text(L("Keychain"))
                    .font(ZType.micro)
            }
            .foregroundStyle(Color.secondary.opacity(0.85))
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045), in: inputShape)
        .overlay {
            inputShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09), lineWidth: 0.5)
        }
        .opacity(isDisabled ? 0.55 : 1)
    }
}

struct KeychainActionRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isConfirmingKeyRemoval = false

    var saveTitle: String = L("Save & Test")
    let isTesting: Bool
    let canSave: Bool
    var hasDraft: Bool = false
    var canDiscard: Bool = false
    var hasSavedKey: Bool = false
    var canRemoveSavedKey: Bool = false
    let onSave: () -> Void
    var onDiscard: (() -> Void)?
    var onRemoveSavedKey: (() -> Void)?
    var testTitle: String = L("Test")
    var canTest: Bool = false
    var isTestingConnection: Bool = false
    var onTest: (() -> Void)?
    var onRemove: (() -> Void)?

    var body: some View {
        Group {
            if isConfirmingKeyRemoval, hasSavedKey, let onRemoveSavedKey {
                removeKeyConfirmationRow(onConfirm: onRemoveSavedKey)
            } else {
                standardActionRow
            }
        }
        .onChange(of: hasSavedKey) { saved in
            if !saved { isConfirmingKeyRemoval = false }
        }
        .onChange(of: isTesting) { active in
            if active { isConfirmingKeyRemoval = false }
        }
        .onChange(of: isTestingConnection) { active in
            if active { isConfirmingKeyRemoval = false }
        }
    }

    private var standardActionRow: some View {
        HStack(alignment: .center, spacing: 5) {
            saveButton

            if let onTest {
                testConnectionButton(action: onTest)
            }

            if hasDraft, let onDiscard {
                discardButton(action: onDiscard)
            }

            Spacer(minLength: 4)

            if hasSavedKey, onRemoveSavedKey != nil {
                removeSavedKeyButton
            }

            if let onRemove {
                removeProviderButton(action: onRemove, iconOnly: hasSavedKey && onRemoveSavedKey != nil)
            }
        }
    }

    private var saveButton: some View {
        Button(action: onSave) {
            HStack(spacing: 4) {
                if isTesting {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                }
                Text(isTesting ? L("Testing…") : saveTitle)
                    .font(ZType.microSemibold)
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(Color.accentColor.opacity(canSave ? 0.92 : 0.42), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canSave)
    }

    private func discardButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(L("Discard"))
                .font(ZType.microMedium)
                .foregroundStyle(canDiscard ? Color.primary : Color.secondary.opacity(0.6))
                .lineLimit(1)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 8,
            verticalPadding: 4.5,
            cornerRadius: 999,
            baseOpacity: 0.10
        ))
        .disabled(!canDiscard)
    }

    private var removeSavedKeyButton: some View {
        Button {
            setConfirmingKeyRemoval(true)
        } label: {
            Text(L("Remove key"))
                .font(ZType.microMedium)
                .foregroundStyle(canRemoveSavedKey ? Color.secondary : Color.secondary.opacity(0.5))
                .lineLimit(1)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 6,
            verticalPadding: 4,
            cornerRadius: 6,
            baseOpacity: 0.0
        ))
        .disabled(!canRemoveSavedKey)
    }

    private func removeKeyConfirmationRow(onConfirm: @escaping () -> Void) -> some View {
        let criticalColor = ZColor.critical(for: colorScheme)
        let destructiveFill = criticalColor.opacity(colorScheme == .dark ? 0.22 : 0.14)

        return HStack(alignment: .center, spacing: 6) {
            Text(L("Remove saved key?"))
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)

            Spacer(minLength: 4)

            Button {
                setConfirmingKeyRemoval(false)
            } label: {
                Text(L("Cancel"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 8,
                verticalPadding: 4,
                cornerRadius: 999,
                baseOpacity: 0.10
            ))

            Button {
                setConfirmingKeyRemoval(false)
                onConfirm()
            } label: {
                Text(L("Remove"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(criticalColor)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(destructiveFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canRemoveSavedKey)
        }
    }

    private func removeProviderButton(action: @escaping () -> Void, iconOnly: Bool) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "trash")
                    .font(.system(size: 9.5, weight: .medium))
                if !iconOnly {
                    Text(L("Remove"))
                        .font(ZType.microMedium)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: iconOnly ? 5.5 : 7,
            verticalPadding: 4,
            cornerRadius: 6,
            baseOpacity: 0.06
        ))
        .help(L("Remove"))
        .accessibilityLabel(L("Remove"))
    }

    private func testConnectionButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isTestingConnection {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.65)
                }
                Text(isTestingConnection ? L("Testing…") : testTitle)
                    .font(ZType.microMedium)
                    .foregroundStyle(
                        canTest || isTestingConnection ? Color.accentColor : Color.secondary.opacity(0.6)
                    )
                    .lineLimit(1)
            }
        }
        .buttonStyle(HoverPillButtonStyle(
            horizontalPadding: 8,
            verticalPadding: 4.5,
            cornerRadius: 999,
            baseOpacity: 0.10
        ))
        .disabled(!canTest || isTestingConnection)
    }

    private func setConfirmingKeyRemoval(_ confirming: Bool) {
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim) { isConfirmingKeyRemoval = confirming }
        } else {
            isConfirmingKeyRemoval = confirming
        }
    }
}

struct CredentialStatusNoticeView: View {
    @Environment(\.colorScheme) private var colorScheme
    let notice: Store.QuotaStatusNotice

    var body: some View {
        if notice.kind == .info {
            ProviderInfoCalloutView(message: notice.message)
        } else {
            let noticeColor: Color = switch notice.kind {
            case .success: ZColor.positive(for: colorScheme)
            case .info, .warning: ZColor.warning(for: colorScheme)
            case .error: ZColor.critical(for: colorScheme)
            }
            let noticeIcon = notice.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            HStack(alignment: .top, spacing: 4) {
                Image(systemName: noticeIcon)
                    .font(.system(size: 10))
                    .foregroundStyle(noticeColor)
                    .padding(.top, 1)
                Text(notice.message)
                    .font(ZType.micro)
                    .foregroundStyle(noticeColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
