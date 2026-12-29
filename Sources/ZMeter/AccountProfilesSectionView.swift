import AppKit
import SwiftUI
import ZMeterCore

/// Settings UI section for managing named multi-account profiles backed by
/// `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, or per-profile Keychain slots.
struct AccountProfilesSectionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isAdding = false
    @State private var newProviderKey = "claude"
    @State private var newLabel = ""
    @State private var newDirectoryPath = ""
    @State private var newAPIKey = ""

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
                        AccountProfileRowView(profile: profile)
                    }
                }
            }
        }
        .onAppear { store.refreshAccountProfileKeyStates() }
        .onChange(of: store.accountProfiles) { _ in store.refreshAccountProfileKeyStates() }
    }

    private var addProfileButton: some View {
        Button {
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                if isAdding {
                    resetAddForm()
                } else {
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
            addFormButtons(canCreate: canCreate)
        }
        .padding(8)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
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
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return HStack(spacing: 6) {
            SecureField(L("Enter Z.ai API key"), text: $newAPIKey)
                .textFieldStyle(.plain)
                .font(ZType.caption)
            HStack(spacing: 3) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8.5, weight: .medium))
                Text(L("Keychain"))
                    .font(ZType.micro)
            }
            .foregroundStyle(.secondary)
            .fixedSize()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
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

    private var folderPickerRow: some View {
        let envVar = AccountProfile.configEnvironmentVariable(for: newProviderKey) ?? ""
        let trimmedPath = newDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 6) {
            Text(
                trimmedPath.isEmpty
                    ? "\(envVar) — \(L("No folder selected"))"
                    : Self.abbreviateHomePath(trimmedPath)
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
                HoverPillButtonStyle(
                    horizontalPadding: 7,
                    verticalPadding: 2.5,
                    cornerRadius: 6,
                    baseOpacity: 0.09
                )
            )
        }
    }

    private func addFormButtons(canCreate: Bool) -> some View {
        let isEnabled = canCreate && !store.isAddingAccountProfile
        return HStack(spacing: 6) {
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

            Button {
                resetAddForm()
            } label: {
                Text(L("Cancel"))
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(
                HoverPillButtonStyle(
                    horizontalPadding: 8,
                    verticalPadding: 4,
                    cornerRadius: 6,
                    baseOpacity: 0.07
                )
            )
            Spacer(minLength: 0)
        }
    }

    private func canCreateNewProfile(isKeychainProvider: Bool) -> Bool {
        let trimmedLabel = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty else { return false }
        if isKeychainProvider {
            return !newAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !newDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func createNewProfile() {
        guard !store.isAddingAccountProfile else { return }
        let providerKey = newProviderKey
        let label = newLabel
        let directoryPath = newDirectoryPath
        let apiKey = newAPIKey
        Task {
            let created = await store.addAccountProfile(
                providerKey: providerKey,
                label: label,
                configDirectoryPath: directoryPath,
                apiKey: apiKey
            )
            if created != nil {
                resetAddForm()
            }
        }
    }

    private func resetAddForm() {
        isAdding = false
        newLabel = ""
        newDirectoryPath = ""
        newAPIKey = ""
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
