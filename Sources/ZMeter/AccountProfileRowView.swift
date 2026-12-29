import SwiftUI
import ZMeterCore

/// Individual row inside `AccountProfilesSectionView` with rename, folder/key
/// credential editing, live connection test, pause/resume, and delete controls.
struct AccountProfileRowView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme

    let profile: AccountProfile

    @State private var isRenaming = false
    @State private var renameDraft = ""
    @State private var isEditingKey = false
    @State private var profileKeyDraft = ""

    var body: some View {
        let isTesting = store.testingProfileID == profile.id
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                if isRenaming {
                    renameEditor(shape: shape)
                } else {
                    profileIdentity
                    Spacer(minLength: 4)
                    profileControls(isTesting: isTesting)
                }
            }

            if isEditingKey {
                profileKeyEditor
            }

            if let notice = store.profileStatusNotices[profile.id] {
                profileNoticeView(notice)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .hoverRowHighlight()
    }

    private var profileIdentity: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(profile.displayTitle)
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
        }
    }

    @ViewBuilder
    private func renameEditor(shape: RoundedRectangle) -> some View {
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
            Button {
                isEditingKey.toggle()
                profileKeyDraft = ""
            } label: {
                Image(systemName: "key")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(horizontalPadding: 4, verticalPadding: 3, cornerRadius: 4, baseOpacity: 0.05)
            )
            .accessibleIconButton(L("Save Key"))
        }
    }

    private func testButton(isTesting: Bool) -> some View {
        Button {
            store.testAccountProfile(id: profile.id)
        } label: {
            if isTesting {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.65)
            } else {
                Text(L("Test"))
                    .font(ZType.microMedium)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .buttonStyle(
            HoverPillButtonStyle(horizontalPadding: 5, verticalPadding: 2.5, cornerRadius: 4, baseOpacity: 0.07)
        )
        .disabled(isTesting)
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
            store.deleteAccountProfile(id: profile.id)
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

    private var profileKeyEditor: some View {
        let trimmed = profileKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSaving = store.savingProfileKeyIDs.contains(profile.id)
        let canSave = !trimmed.isEmpty && !isSaving
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return HStack(spacing: 6) {
            SecureField(L("Enter replacement API key"), text: $profileKeyDraft)
                .textFieldStyle(.plain)
                .font(ZType.micro)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045), in: shape)
                .onSubmit {
                    saveProfileKey()
                }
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
}

private extension AccountProfileRowView {
    func profileNoticeView(_ notice: Store.QuotaStatusNotice) -> some View {
        let tint: Color = switch notice.kind {
        case .success: ZColor.positive(for: colorScheme)
        case .warning: ZColor.warning(for: colorScheme)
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
            let envVar = AccountProfile.configEnvironmentVariable(for: profile.providerKey) ?? ""
            let displayPath = path.isEmpty
                ? L("No folder selected")
                : AccountProfilesSectionView.abbreviateHomePath(path)
            return envVar.isEmpty ? displayPath : "\(envVar): \(displayPath)"
        case .keychainSlot:
            return store.hasKeychainAPIKey(forProfile: profile)
                ? L("Saved in Keychain")
                : L("No key saved")
        }
    }

    func commitRename() {
        store.renameAccountProfile(id: profile.id, label: renameDraft)
        isRenaming = false
        renameDraft = ""
    }

    func saveProfileKey() {
        guard !store.savingProfileKeyIDs.contains(profile.id) else { return }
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
