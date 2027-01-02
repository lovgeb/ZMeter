import SwiftUI
import ZMeterCore

struct KeychainActionRowView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmationGuard = KeychainActionConfirmationGuard()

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
    var secondaryActionTitle: String?
    var canRunSecondaryAction: Bool = false
    var isRunningSecondaryAction: Bool = false
    var onSecondaryAction: (() -> Void)?
    var testTitle: String = L("Test")
    var canTest: Bool = false
    var isTestingConnection: Bool = false
    var testHelpText: String?
    var onTest: (() -> Void)?
    var removeConfirmationPrompt: String?
    var onRemove: (() -> Void)?

    private var isBusy: Bool {
        isTesting || isTestingConnection
    }

    private var resolvedRemoveConfirmationPrompt: String {
        if let removeConfirmationPrompt, !removeConfirmationPrompt.isEmpty {
            return removeConfirmationPrompt
        }
        return hasSavedKey ? L("Remove provider and saved key?") : L("Remove provider?")
    }

    var body: some View {
        Group {
            if confirmationGuard.pendingAction == .removeSavedKey, hasSavedKey, let onRemoveSavedKey {
                InlineDestructiveConfirmationRow(
                    style: .promptedTinted(prompt: L("Remove saved key?")),
                    confirmTitle: L("Remove"),
                    isConfirmDisabled: !canRemoveSavedKey,
                    onCancel: { cancelConfirmation() },
                    onConfirm: {
                        if confirmAction(.removeSavedKey) {
                            onRemoveSavedKey()
                        }
                    }
                )
            } else if confirmationGuard.pendingAction == .removeProvider, let onRemove {
                InlineDestructiveConfirmationRow(
                    style: .promptedTinted(prompt: resolvedRemoveConfirmationPrompt),
                    confirmTitle: L("Remove"),
                    isConfirmDisabled: isBusy,
                    onCancel: { cancelConfirmation() },
                    onConfirm: {
                        if confirmAction(.removeProvider) {
                            onRemove()
                        }
                    }
                )
            } else {
                standardActionRow
            }
        }
        .onChange(of: hasSavedKey) { saved in
            confirmationGuard.sync(hasSavedKey: saved, isBusy: isBusy)
        }
        .onChange(of: isTesting) { active in
            confirmationGuard.sync(hasSavedKey: hasSavedKey, isBusy: active || isTestingConnection)
        }
        .onChange(of: isTestingConnection) { active in
            confirmationGuard.sync(hasSavedKey: hasSavedKey, isBusy: isTesting || active)
        }
    }

    private var standardActionRow: some View {
        HStack(alignment: .center, spacing: 5) {
            saveButton

            if let secondaryActionTitle, let onSecondaryAction {
                secondaryActionButton(title: secondaryActionTitle, action: onSecondaryAction)
            }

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

            if onRemove != nil {
                InlineRemoveButton(iconOnly: hasSavedKey && onRemoveSavedKey != nil) {
                    requestProviderRemovalConfirmation()
                }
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
            requestKeyRemovalConfirmation()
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

    private func secondaryActionButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isRunningSecondaryAction {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.65)
                }
                Text(title)
                    .font(ZType.microMedium)
                    .foregroundStyle(
                        canRunSecondaryAction || isRunningSecondaryAction
                            ? Color.primary
                            : Color.secondary.opacity(0.6)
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
        .disabled(!canRunSecondaryAction || isRunningSecondaryAction)
    }

    @ViewBuilder
    private func testConnectionButton(action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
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

        if let testHelpText, !testHelpText.isEmpty {
            button.help(testHelpText)
        } else {
            button
        }
    }

    private func requestKeyRemovalConfirmation() {
        applyMotion {
            confirmationGuard.requestKeyRemoval(
                hasSavedKey: hasSavedKey,
                canRemoveSavedKey: canRemoveSavedKey,
                isBusy: isBusy
            )
        }
    }

    private func requestProviderRemovalConfirmation() {
        applyMotion {
            confirmationGuard.requestProviderRemoval(isBusy: isBusy)
        }
    }

    private func cancelConfirmation() {
        applyMotion {
            confirmationGuard.cancel()
        }
    }

    private func confirmAction(_ action: KeychainActionConfirmationGuard.PendingAction) -> Bool {
        var confirmed = false
        applyMotion {
            confirmed = confirmationGuard.confirm(action)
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
