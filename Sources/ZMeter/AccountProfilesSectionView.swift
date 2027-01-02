import AppKit
import SwiftUI
import ZMeterCore

/// Settings UI section for managing named multi-account profiles backed by
/// config folders or per-profile Keychain slots.
struct AccountProfilesSectionView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isAdding = false
    @State private var newProviderKey = "claude"
    @State private var newLabel = ""
    @State private var newDirectoryPath = ""
    @State private var newAPIKey = ""
    @State private var addFormErrorMessage: String?
    @State private var pendingDeleteProfileID: String?

    var body: some View {
        SettingsGroupCard(L("ACCOUNT PROFILES")) {
            addProfileButton
        } content: {
            if isAdding {
                addProfileForm
            }

            if store.accountProfiles.isEmpty, !isAdding {
                Text(L("Add another Claude, Codex, or Z.ai account to monitor side by side."))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 4) {
                    ForEach(Array(store.accountProfiles.enumerated()), id: \.element.id) { index, profile in
                        if index > 0 { CardHairline() }
                        AccountProfileRowView(
                            profile: profile,
                            isPendingDelete: pendingDeleteProfileID == profile.id,
                            onArmDelete: { armPendingDelete(profile.id) },
                            onConfirmDelete: { confirmPendingDelete(profile.id) },
                            onCancelDelete: { cancelPendingDelete() }
                        )
                    }
                }
            }
        }
        .onAppear { store.refreshAccountProfileKeyStates() }
        .onChange(of: store.accountProfiles) { profiles in
            store.refreshAccountProfileKeyStates()
            if let pendingID = pendingDeleteProfileID,
               !profiles.contains(where: { $0.id == pendingID })
            {
                pendingDeleteProfileID = nil
            }
        }
    }

    private var addProfileButton: some View {
        Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                if isAdding {
                    resetAddForm()
                } else {
                    pendingDeleteProfileID = nil
                    isAdding = true
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: isAdding ? "xmark" : "plus")
                    .font(.system(size: 8.5, weight: .semibold))
                Text(isAdding ? L("Cancel") : L("Add Profile"))
                    .font(ZType.microSemibold)
            }
            .foregroundStyle(isAdding ? Color.secondary : Color.primary)
        }
        .buttonStyle(
            HoverPillButtonStyle(
                horizontalPadding: 7,
                verticalPadding: 2.5,
                cornerRadius: 999,
                baseOpacity: isAdding ? 0.08 : 0.10
            )
        )
    }

    private var addProfileForm: some View {
        let isKeychainProvider = AccountProfile.supportsKeychainSlot(for: newProviderKey)
        let canCreate = canCreateNewProfile(isKeychainProvider: isKeychainProvider)

        return VStack(alignment: .leading, spacing: 6) {
            providerAndLabelRow
            if isKeychainProvider {
                apiKeyInputRow
            } else {
                folderPickerRow
            }
            if let errorMessage = addFormErrorMessage {
                addFormErrorBanner(errorMessage)
            }
            addFormButtons(canCreate: canCreate)
        }
        .padding(8)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .onChange(of: newProviderKey) { _ in clearAddFormError() }
        .onChange(of: newLabel) { _ in clearAddFormError() }
        .onChange(of: newAPIKey) { _ in clearAddFormError() }
        .onChange(of: newDirectoryPath) { _ in clearAddFormError() }
        .onChange(of: store.isKeychainAccessDisabled) { _ in clearAddFormError() }
    }

    private var providerAndLabelRow: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 6) {
            Picker(L("Provider"), selection: $newProviderKey) {
                ForEach(AccountProfile.supportedProviderKeys, id: \.self) { key in
                    Text(QuotaParser.displayName(forProvider: key)).tag(key)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()

            TextField(L("Profile label (e.g. Work)"), text: $newLabel)
                .textFieldStyle(.plain)
                .font(ZType.caption)
                .padding(.horizontal, 7)
                .padding(.vertical, 4.5)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045),
                    in: shape
                )
                .overlay {
                    shape.strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09),
                        lineWidth: 0.5
                    )
                }
        }
    }

    private var apiKeyInputRow: some View {
        let keychainDisabled = store.isKeychainAccessDisabled
        let hasError = addFormErrorMessage != nil && !keychainDisabled
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return VStack(alignment: .leading, spacing: 5) {
            KeychainSecretFieldView(
                placeholder: L("Enter Z.ai API key"),
                text: $newAPIKey,
                isDisabled: keychainDisabled
            ) {
                if canCreateNewProfile(isKeychainProvider: true) {
                    createNewProfile()
                }
            }
            .overlay {
                if hasError {
                    shape.strokeBorder(
                        ZColor.critical(for: colorScheme).opacity(colorScheme == .dark ? 0.65 : 0.55),
                        lineWidth: 0.75
                    )
                }
            }

            if keychainDisabled {
                Text(Self.keychainDisabledNoticeMessage(hasEnvironmentOverride: store.hasKeychainEnvironmentOverride))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension AccountProfilesSectionView {
    static func keychainDisabledNoticeMessage(
        hasEnvironmentOverride: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        if hasEnvironmentOverride {
            return L(
                "Keychain access is disabled by ZMETER_DISABLE_KEYCHAIN_ACCESS. " +
                    "Unset it to save keys in macOS Keychain.",
                chinese: chinese
            )
        }
        return L("Enable Keychain access above to save keys in macOS Keychain", chinese: chinese)
    }

    static func armPendingDelete(_ profileID: String, pendingID: inout String?) {
        PendingDeleteState.arm(profileID, pendingID: &pendingID)
    }

    static func cancelPendingDelete(pendingID: inout String?) {
        PendingDeleteState.cancel(pendingID: &pendingID)
    }

    @MainActor
    @discardableResult
    static func confirmPendingDelete(
        _ profileID: String,
        pendingID: inout String?,
        in store: Store
    ) -> Bool {
        PendingDeleteState.confirm(profileID, pendingID: &pendingID) {
            store.deleteAccountProfile(id: profileID)
        }
    }

    static func abbreviateHomePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let normalizedHome = home.count > 1 && home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == normalizedHome {
            return "~"
        }
        if path.hasPrefix(normalizedHome + "/") {
            return "~" + path.dropFirst(normalizedHome.count)
        }
        return path
    }
}

private extension AccountProfilesSectionView {
    func addFormErrorBanner(_ message: String) -> some View {
        let criticalColor = ZColor.critical(for: colorScheme)
        let bannerShape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(alignment: .top, spacing: 5) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(criticalColor)
                .padding(.top, 1)
            Text(message)
                .font(ZType.micro)
                .foregroundStyle(criticalColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5.5)
        .background(
            criticalColor.opacity(colorScheme == .dark ? 0.15 : 0.09),
            in: bannerShape
        )
        .overlay {
            bannerShape.strokeBorder(
                criticalColor.opacity(colorScheme == .dark ? 0.38 : 0.28),
                lineWidth: 0.5
            )
        }
    }

    var folderPickerRow: some View {
        let folderLabel = AccountProfile.configFolderLabel(for: newProviderKey)
        let trimmedPath = newDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayPath = PersonalInfoRedaction.configFolderDisplayPath(
            trimmedPath,
            abbreviate: Self.abbreviateHomePath,
            hidePersonalInfo: store.quotaSettings.hidePersonalInfo
        )
        return HStack(spacing: 6) {
            Text(
                trimmedPath.isEmpty
                    ? "\(folderLabel) — \(displayPath)"
                    : "\(folderLabel): \(displayPath)"
            )
            .font(ZType.micro)
            .foregroundStyle(trimmedPath.isEmpty ? .secondary : .primary)
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                if let chosen = store.chooseAccountProfileDirectory(initialPath: trimmedPath) {
                    newDirectoryPath = chosen
                }
            } label: {
                Text(L("Choose Folder…"))
                    .font(ZType.microMedium)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 2.5, cornerRadius: 6, baseOpacity: 0.09)
            )
        }
    }

    func addFormButtons(canCreate: Bool) -> some View {
        let isEnabled = canCreate && !store.isAddingAccountProfile
        return HStack(spacing: 6) {
            Spacer(minLength: 0)
            Button {
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    resetAddForm()
                }
            } label: {
                Text(L("Cancel"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 8, verticalPadding: 4, cornerRadius: 6, baseOpacity: 0.07)
            )

            Button {
                createNewProfile()
            } label: {
                Text(L("Add"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(isEnabled ? 0.92 : 0.42), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
        }
    }

    func canCreateNewProfile(isKeychainProvider: Bool) -> Bool {
        let trimmedLabel = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty else { return false }
        if isKeychainProvider {
            guard !store.isKeychainAccessDisabled else { return false }
            return !newAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !newDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func clearAddFormError() {
        guard addFormErrorMessage != nil else { return }
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            addFormErrorMessage = nil
        }
    }

    func createNewProfile() {
        guard !store.isAddingAccountProfile else { return }
        addFormErrorMessage = nil
        let providerKey = newProviderKey
        let label = newLabel
        let directoryPath = newDirectoryPath
        let apiKey = newAPIKey
        Task {
            let result = await store.addAccountProfile(
                providerKey: providerKey,
                label: label,
                configDirectoryPath: directoryPath,
                apiKey: apiKey
            )
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                switch result {
                case .success:
                    resetAddForm()
                case let .failure(error):
                    addFormErrorMessage = error.localizedDescription
                }
            }
        }
    }

    func resetAddForm() {
        isAdding = false
        newLabel = ""
        newDirectoryPath = ""
        newAPIKey = ""
        addFormErrorMessage = nil
    }

    func armPendingDelete(_ profileID: String) {
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            Self.armPendingDelete(profileID, pendingID: &pendingDeleteProfileID)
        }
    }

    func cancelPendingDelete() {
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            Self.cancelPendingDelete(pendingID: &pendingDeleteProfileID)
        }
    }

    func confirmPendingDelete(_ profileID: String) {
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            _ = Self.confirmPendingDelete(profileID, pendingID: &pendingDeleteProfileID, in: store)
        }
    }
}
