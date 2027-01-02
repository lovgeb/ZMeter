import SwiftUI
import ZMeterCore

/// Shared inline confirmation row placing Cancel on the left and the destructive
/// confirmation button on the right across credential controls and list rows.
struct InlineDestructiveConfirmationRow: View {
    enum Style {
        case promptedTinted(prompt: String)
        case compactSolid
    }

    @Environment(\.colorScheme) private var colorScheme

    let style: Style
    var cancelTitle: String = L("Cancel")
    let confirmTitle: String
    var isConfirmDisabled: Bool = false
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        switch style {
        case let .promptedTinted(prompt):
            promptedTintedRow(prompt: prompt)
        case .compactSolid:
            compactSolidRow
        }
    }

    private func promptedTintedRow(prompt: String) -> some View {
        let criticalColor = ZColor.critical(for: colorScheme)
        let destructiveFill = criticalColor.opacity(colorScheme == .dark ? 0.22 : 0.14)

        return HStack(alignment: .center, spacing: 6) {
            Text(prompt)
                .font(ZType.microMedium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)

            Spacer(minLength: 4)

            Button(action: onCancel) {
                Text(cancelTitle)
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

            Button(action: onConfirm) {
                Text(confirmTitle)
                    .font(ZType.microSemibold)
                    .foregroundStyle(criticalColor)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(destructiveFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isConfirmDisabled)
        }
    }

    private var compactSolidRow: some View {
        let criticalColor = ZColor.critical(for: colorScheme)

        return HStack(spacing: 6) {
            Button(action: onCancel) {
                Text(cancelTitle)
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)

            Button(action: onConfirm) {
                Text(confirmTitle)
                    .font(ZType.microSemibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(criticalColor, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(isConfirmDisabled)
        }
        .layoutPriority(1)
    }
}

/// Shared inline trash-icon Remove button used in credential control rows.
struct InlineRemoveButton: View {
    var iconOnly: Bool = false
    let action: () -> Void

    var body: some View {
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
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: iconOnly ? 5.5 : 7,
                verticalPadding: 4,
                cornerRadius: 6,
                baseOpacity: 0.06
            )
        )
        .help(L("Remove"))
        .accessibilityLabel(L("Remove"))
    }
}

/// Generic two-step pending-delete state transitions shared across list views.
enum PendingDeleteState {
    static func arm<ID: Equatable>(_ itemID: ID, pendingID: inout ID?) {
        pendingID = itemID
    }

    static func cancel(pendingID: inout (some Any)?) {
        pendingID = nil
    }

    @discardableResult
    static func confirm<ID: Equatable>(_ itemID: ID, pendingID: inout ID?, perform: () -> Void) -> Bool {
        guard pendingID == itemID else { return false }
        pendingID = nil
        perform()
        return true
    }
}

/// Mutually exclusive two-step confirmation state for `KeychainActionRowView`
/// protecting both saved Keychain key removal and provider deletion.
struct KeychainActionConfirmationGuard: Equatable, Sendable {
    enum PendingAction: Equatable, Sendable {
        case removeSavedKey
        case removeProvider
    }

    private(set) var pendingAction: PendingAction?

    mutating func requestKeyRemoval(hasSavedKey: Bool, canRemoveSavedKey: Bool, isBusy: Bool) {
        guard hasSavedKey, canRemoveSavedKey, !isBusy else {
            pendingAction = nil
            return
        }
        pendingAction = .removeSavedKey
    }

    mutating func requestProviderRemoval(isBusy: Bool) {
        guard !isBusy else {
            pendingAction = nil
            return
        }
        pendingAction = .removeProvider
    }

    mutating func cancel() {
        pendingAction = nil
    }

    @discardableResult
    mutating func confirm(_ action: PendingAction) -> Bool {
        guard pendingAction == action else { return false }
        pendingAction = nil
        return true
    }

    mutating func sync(hasSavedKey: Bool, isBusy: Bool) {
        if isBusy {
            pendingAction = nil
            return
        }
        if !hasSavedKey, pendingAction == .removeSavedKey {
            pendingAction = nil
        }
    }
}
