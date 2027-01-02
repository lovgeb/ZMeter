import SwiftUI
import ZMeterCore

/// Individual row inside `AccountProfilesSectionView` with rename, folder/key
/// credential editing, live connection test, pause/resume, and delete controls.
struct AccountProfileRowView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var settingsStore: SettingsStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let profile: AccountProfile
    let isPendingDelete: Bool
    let onArmDelete: () -> Void
    let onConfirmDelete: () -> Void
    let onCancelDelete: () -> Void

    @State private var isRenaming = false
    @State private var renameDraft = ""
    @State private var isEditingKey = false
    @State private var profileKeyDraft = ""

    var body: some View {
        let isTesting = store.testingProfileID == profile.id
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let criticalColor = ZColor.critical(for: colorScheme)

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                if isPendingDelete {
                    profileIdentity
                    Spacer(minLength: 4)
                    InlineDestructiveConfirmationRow(
                        style: .compactSolid,
                        confirmTitle: L("Delete"),
                        onCancel: onCancelDelete,
                        onConfirm: onConfirmDelete
                    )
                } else if isRenaming {
                    renameEditor(shape: shape)
                } else {
                    profileIdentity
                    Spacer(minLength: 4)
                    profileControls(isTesting: isTesting)
                }
            }

            if isEditingKey, !isPendingDelete, !store.isKeychainAccessDisabled {
                profileKeyEditor
            }

            if let notice = store.profileStatusNotices[profile.id], !isPendingDelete {
                profileNoticeView(notice)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .background(
            isPendingDelete
                ? criticalColor.opacity(colorScheme == .dark ? 0.14 : 0.08)
                : Color.clear,
            in: shape
        )
        .overlay {
            if isPendingDelete {
                shape.strokeBorder(
                    criticalColor.opacity(colorScheme == .dark ? 0.34 : 0.24),
                    lineWidth: 0.5
                )
            }
        }
        .hoverRowHighlight()
        .onChange(of: isPendingDelete) { pending in
            if pending {
                isRenaming = false
                isEditingKey = false
                profileKeyDraft = ""
            }
        }
        .onChange(of: store.isKeychainAccessDisabled) { disabled in
            if disabled, isEditingKey {
                cancelKeyEdit()
            }
        }
    }

    private var profileIdentity: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(
                    PersonalInfoRedaction.displayTitle(
                        for: profile,
                        in: store.accountProfiles,
                        hidePersonalInfo: store.quotaSettings.hidePersonalInfo
                    )
                )
                .font(ZType.rowTitleBold)
                .foregroundStyle(profile.isPaused ? .secondary : .primary)
                .lineLimit(1)
                if profile.isPaused {
                    Text(L("Paused"))
                        .font(ZType.microMedium)
                        .foregroundStyle(ZColor.warning(for: colorScheme))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            ZColor.warning(for: colorScheme).opacity(0.14),
                            in: Capsule()
                        )
                }
            }
            Text(credentialSubtitle)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if isPendingDelete, isKeychainSlotProfile, store.isKeychainAccessDisabled {
                Text(L("Keychain access is disabled — removing this profile cannot clear its saved Keychain key."))
                    .font(ZType.micro)
                    .foregroundStyle(ZColor.warning(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
            } else if isPendingDelete, store.hasKeychainAPIKey(forProfile: profile) {
                Text(L("Deletes profile and Keychain key"))
                    .font(ZType.micro)
                    .foregroundStyle(ZColor.critical(for: colorScheme))
                    .lineLimit(1)
            }
        }
    }

    private func profileControls(isTesting: Bool) -> some View {
        HStack(spacing: 3) {
            renameButton
            credentialActionButton
            testButton(isTesting: isTesting)
            pauseButton
            deleteButton
        }
    }

    private var renameButton: some View {
        Button {
            renameDraft = profile.label
            isRenaming = true
        } label: {
            Image(systemName: "pencil")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(
            HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.05)
        )
        .accessibleIconButton(L("Rename"))
    }

    @ViewBuilder
    private var credentialActionButton: some View {
        if AccountProfile.supportsConfigDirectory(for: profile.providerKey) {
            Button {
                store.chooseDirectoryForAccountProfile(id: profile.id)
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.05)
            )
            .accessibleIconButton(L("Choose Folder…"))
        } else if AccountProfile.supportsKeychainSlot(for: profile.providerKey) {
            let isDisabled = store.isKeychainAccessDisabled
            Button {
                guard !isDisabled else { return }
                withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                    isEditingKey.toggle()
                    profileKeyDraft = ""
                }
            } label: {
                Image(systemName: "key")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isDisabled ? Color.secondary.opacity(0.4) : Color.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.05)
            )
            .disabled(isDisabled)
            .accessibleIconButton(isDisabled ? L("Keychain access disabled") : L("Edit API Key"))
        }
    }

    private func testButton(isTesting: Bool) -> some View {
        let isKeychainDisabled = isKeychainProfileDisabled
        return Button {
            store.testAccountProfile(id: profile.id)
        } label: {
            if isTesting {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.65)
            } else {
                Text(L("Test"))
                    .font(ZType.microMedium)
                    .foregroundStyle(isKeychainDisabled ? Color.secondary.opacity(0.5) : Color.accentColor)
            }
        }
        .buttonStyle(
            HoverPillButtonStyle(horizontalPadding: 5, verticalPadding: 2.5, cornerRadius: 4, baseOpacity: 0.07)
        )
        .disabled(isTesting || isKeychainDisabled)
        .help(isKeychainDisabled ? L("Keychain access disabled") : L("Test"))
    }

    private var pauseButton: some View {
        Button {
            store.setAccountProfilePaused(!profile.isPaused, id: profile.id)
        } label: {
            Image(systemName: profile.isPaused ? "play.fill" : "pause.fill")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(profile.isPaused ? Color.accentColor : .secondary)
        }
        .buttonStyle(
            HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.05)
        )
        .accessibleIconButton(profile.isPaused ? L("Resume") : L("Pause"))
    }

    private var deleteButton: some View {
        Button {
            onArmDelete()
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(ZColor.critical(for: colorScheme).opacity(0.85))
        }
        .buttonStyle(
            HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.05)
        )
        .accessibleIconButton(L("Delete"))
    }
}

extension AccountProfileRowView {
    static func cancelKeyEdit(draft: inout String, isEditing: inout Bool) {
        draft = ""
        isEditing = false
    }

    static func keychainSubtitle(
        hasSavedKey: Bool,
        isKeychainAccessDisabled: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        if isKeychainAccessDisabled { return L("Keychain access disabled", chinese: chinese) }
        return hasSavedKey ? L("Saved in Keychain", chinese: chinese) : L("No key saved", chinese: chinese)
    }
}

private extension AccountProfileRowView {
    @ViewBuilder
    func renameEditor(shape: RoundedRectangle) -> some View {
        TextField(L("Profile label"), text: $renameDraft)
            .textFieldStyle(.plain)
            .font(ZType.captionMedium)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.05),
                in: shape
            )
            .onSubmit {
                commitRename()
            }
        Button {
            commitRename()
        } label: {
            Text(L("Save"))
                .font(ZType.microSemibold)
                .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.plain)
        Button {
            isRenaming = false
        } label: {
            Text(L("Cancel"))
                .font(ZType.micro)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    var isKeychainSlotProfile: Bool { profile.credentialSource.keychainAccount != nil }

    var isKeychainProfileDisabled: Bool { isKeychainSlotProfile && store.isKeychainAccessDisabled }

    var profileKeyEditor: some View {
        let trimmed = profileKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSaving = store.savingProfileKeyIDs.contains(profile.id)
        let isKeychainDisabled = store.isKeychainAccessDisabled
        let canSave = !trimmed.isEmpty && !isSaving && !isKeychainDisabled
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return HStack(spacing: 6) {
            SecureField(L("Enter replacement API key"), text: $profileKeyDraft)
                .textFieldStyle(.plain)
                .font(ZType.micro)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045), in: shape)
                .disabled(isKeychainDisabled)
                .onSubmit {
                    saveProfileKey()
                }
            Button {
                cancelKeyEdit()
            } label: {
                Text(L("Cancel"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 6, verticalPadding: 3.5, cornerRadius: 6, baseOpacity: 0.07)
            )
            .disabled(isSaving)
            Button {
                saveProfileKey()
            } label: {
                Text(L("Save Key"))
                    .font(ZType.microSemibold)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.accentColor.opacity(canSave ? 0.92 : 0.42), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
        }
    }

    func profileNoticeView(_ notice: Store.QuotaStatusNotice) -> some View {
        let tint: Color = switch notice.kind {
        case .success: ZColor.positive(for: colorScheme)
        case .info, .warning: ZColor.warning(for: colorScheme)
        case .error: ZColor.critical(for: colorScheme)
        }
        return Text(notice.message)
            .font(ZType.micro)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
    }

    var credentialSubtitle: String {
        switch profile.credentialSource {
        case .defaultEnvironment:
            return L("Default environment")
        case let .configDirectoryPath(path):
            let folderLabel = AccountProfile.configFolderLabel(for: profile.providerKey)
            let displayPath = PersonalInfoRedaction.configFolderDisplayPath(
                path,
                abbreviate: AccountProfilesSectionView.abbreviateHomePath,
                hidePersonalInfo: store.quotaSettings.hidePersonalInfo
            )
            return "\(folderLabel): \(displayPath)"
        case .keychainSlot:
            return Self.keychainSubtitle(
                hasSavedKey: store.hasKeychainAPIKey(forProfile: profile),
                isKeychainAccessDisabled: store.isKeychainAccessDisabled
            )
        }
    }

    func commitRename() {
        store.renameAccountProfile(id: profile.id, label: renameDraft)
        isRenaming = false
        renameDraft = ""
    }

    func cancelKeyEdit() {
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            Self.cancelKeyEdit(draft: &profileKeyDraft, isEditing: &isEditingKey)
        }
    }

    func saveProfileKey() {
        guard !store.isKeychainAccessDisabled, !store.savingProfileKeyIDs.contains(profile.id) else { return }
        let key = profileKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let profileID = profile.id
        Task {
            if await store.saveAccountProfileAPIKey(key, forProfileID: profileID) {
                profileKeyDraft = ""
                isEditingKey = false
            }
        }
    }
}
