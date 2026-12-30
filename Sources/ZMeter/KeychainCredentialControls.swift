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

struct KeychainSecretFieldView: View {
    @Environment(\.colorScheme) private var colorScheme
    let placeholder: String
    @Binding var text: String
    let onSubmit: () -> Void

    var body: some View {
        let inputShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(alignment: .center, spacing: 6) {
            SecureField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(ZType.caption)
                .foregroundStyle(.primary)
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
        let noticeColor: Color = switch notice.kind {
        case .success: ZColor.positive(for: colorScheme)
        case .warning: ZColor.warning(for: colorScheme)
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
