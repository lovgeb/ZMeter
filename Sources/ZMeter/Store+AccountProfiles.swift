import AppKit
import Foundation
import ZMeterCore

enum AccountProfileCreationError: Error, Equatable, Sendable {
    case invalidInput
    case keychainAccessDisabled
    case keychainSaveFailed

    func localizedDescription(chinese: Bool) -> String {
        switch self {
        case .invalidInput:
            L("Enter a profile label and valid credentials.", chinese: chinese)
        case .keychainAccessDisabled:
            L(
                "Keychain access is disabled. Enable Keychain access to save API keys.",
                chinese: chinese
            )
        case .keychainSaveFailed:
            L(
                "Failed to save API key to Keychain. Check macOS Keychain access and try again.",
                chinese: chinese
            )
        }
    }
}

extension AccountProfileCreationError: LocalizedError {
    var errorDescription: String? {
        localizedDescription(chinese: prefersChinese)
    }
}

private struct ResolvedProfileCredential {
    let source: AccountProfileCredentialSource
    let savedKeychainSlot: String?
}

extension Store {
    static func conciseExecutionFailedMessage(
        code: Int32,
        rawMessage: String,
        apiKeySource: APIKeySource,
        credentialSource: AccountProfileCredentialSource?,
        chinese: Bool
    ) -> String {
        let lower = rawMessage.lowercased()
        let isConfigDirectory = if case .configDirectoryPath = credentialSource {
            true
        } else {
            false
        }
        let authKeywords = [
            "401", "403", "unauthorized", "forbidden",
            "invalid api key", "invalid_api_key", "invalid key",
            "authentication", "auth failed", "invalid token",
            "token expired", "api key"
        ]
        if authKeywords.contains(where: { lower.contains($0) }) {
            if isConfigDirectory {
                return L("Quota authentication failed — check your config folder", chinese: chinese)
            }
            return L("Quota authentication failed — check your API key", chinese: chinese)
        }
        if code == -1 || lower.contains("timed out") {
            return L("Quota request timed out", chinese: chinese)
        }
        if isConfigDirectory {
            return L("Quota check failed — check your config folder", chinese: chinese)
        }
        if apiKeySource != .none {
            return L("Quota check failed — verify your API key", chinese: chinese)
        }
        return L("Quota check failed", chinese: chinese)
    }

    func refreshAccountProfileKeyStates() {
        let accounts = accountProfiles.compactMap(\.credentialSource.keychainAccount)
        guard !accounts.isEmpty else {
            if !accountProfileKeychainPresence.isEmpty {
                accountProfileKeychainPresence = [:]
            }
            return
        }
        let revision = accountProfileKeyStateRevision
        service.loadAccountProfileKeychainPresence(accounts: accounts) { [weak self] presence in
            DispatchQueue.main.async {
                guard let self, revision == self.accountProfileKeyStateRevision else { return }
                if self.accountProfileKeychainPresence != presence {
                    self.accountProfileKeychainPresence = presence
                }
            }
        }
    }

    @discardableResult
    func addAccountProfile(
        providerKey: String,
        label: String,
        configDirectoryPath: String? = nil,
        apiKey: String? = nil,
        profileID: String? = nil
    ) async -> Result<AccountProfile, AccountProfileCreationError> {
        let canonical = QuotaParser.canonicalKey(for: providerKey)
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !canonical.isEmpty, !trimmedLabel.isEmpty else {
            return .failure(.invalidInput)
        }

        let resolvedID = profileID.map(AccountProfile.sanitizedProfileID)
            ?? UUID().uuidString.lowercased()
        let credentialResult = await resolveCredentialSourceForNewProfile(
            canonicalProviderKey: canonical,
            profileID: resolvedID,
            configDirectoryPath: configDirectoryPath,
            apiKey: apiKey
        )
        let resolvedCredential: ResolvedProfileCredential
        switch credentialResult {
        case let .success(resolved):
            resolvedCredential = resolved
        case let .failure(error):
            return .failure(error)
        }

        let profile = AccountProfile(
            id: resolvedID,
            providerKey: canonical,
            label: trimmedLabel,
            isPaused: false,
            credentialSource: resolvedCredential.source
        )
        accountProfiles = AccountProfilePersistence.sanitize(accountProfiles + [profile])
        AccountProfilePersistence.save(accountProfiles, to: defaults)
        if let savedSlot = resolvedCredential.savedKeychainSlot {
            accountProfileKeyStateRevision &+= 1
            accountProfileKeychainPresence[savedSlot] = true
        }
        maybeFetchQuota(force: true)
        onUpdate?()
        return .success(profile)
    }

    private func resolveCredentialSourceForNewProfile(
        canonicalProviderKey: String,
        profileID: String,
        configDirectoryPath: String?,
        apiKey: String?
    ) async -> Result<ResolvedProfileCredential, AccountProfileCreationError> {
        if AccountProfile.supportsKeychainSlot(for: canonicalProviderKey) {
            guard !isKeychainAccessDisabled else {
                return .failure(.keychainAccessDisabled)
            }
            let slot = KeychainStore.glmAccount(forProfileID: profileID)
            var savedSlot: String?
            if let rawKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !rawKey.isEmpty {
                isAddingAccountProfile = true
                defer { isAddingAccountProfile = false }
                accountProfileKeyStateRevision &+= 1
                let saved = await withCheckedContinuation { continuation in
                    service.saveAPIKeyToKeychain(rawKey, account: slot) { saved in
                        continuation.resume(returning: saved)
                    }
                }
                guard saved else {
                    return .failure(.keychainSaveFailed)
                }
                savedSlot = slot
            }
            return .success(ResolvedProfileCredential(source: .keychainSlot(slot), savedKeychainSlot: savedSlot))
        }
        if AccountProfile.supportsConfigDirectory(for: canonicalProviderKey) {
            let path = (configDirectoryPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return .success(ResolvedProfileCredential(source: .configDirectoryPath(path), savedKeychainSlot: nil))
        }
        return .success(ResolvedProfileCredential(source: .defaultEnvironment, savedKeychainSlot: nil))
    }

    func renameAccountProfile(id: String, label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = accountProfiles.firstIndex(where: { $0.id == id }) else { return }
        accountProfiles[index].label = trimmed
        let updated = accountProfiles[index]
        AccountProfilePersistence.save(accountProfiles, to: defaults)
        quotas = quotas.map { quota in
            guard quota.accountKey == updated.accountKey else { return quota }
            return quota.withAccount(profile: updated)
        }
        persistSnapshotCache()
        syncWidgetSnapshot()
        onUpdate?()
    }

    func updateAccountProfileDirectory(id: String, path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = accountProfiles.firstIndex(where: { $0.id == id }),
              AccountProfile.supportsConfigDirectory(for: accountProfiles[index].providerKey) else { return }
        accountProfiles[index].credentialSource = .configDirectoryPath(trimmed)
        AccountProfilePersistence.save(accountProfiles, to: defaults)
        profileStatusNotices.removeValue(forKey: id)
        if !accountProfiles[index].isPaused {
            maybeFetchQuota(force: true)
        }
        onUpdate?()
    }

    @discardableResult
    func saveAccountProfileAPIKey(_ rawKey: String, forProfileID id: String) async -> Bool {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let initialIndex = accountProfiles.firstIndex(where: { $0.id == id }),
              AccountProfile.supportsKeychainSlot(for: accountProfiles[initialIndex].providerKey) else { return false }
        guard !isKeychainAccessDisabled else {
            profileStatusNotices[id] = QuotaStatusNotice(
                kind: .error,
                message: L("Keychain access is disabled. Enable Keychain access to save API keys.")
            )
            return false
        }
        let slot = accountProfiles[initialIndex].credentialSource.keychainAccount
            ?? KeychainStore.glmAccount(forProfileID: id)
        savingProfileKeyIDs.insert(id)
        defer { savingProfileKeyIDs.remove(id) }
        accountProfileKeyStateRevision &+= 1
        let saved = await withCheckedContinuation { continuation in
            service.saveAPIKeyToKeychain(trimmed, account: slot) { saved in
                continuation.resume(returning: saved)
            }
        }
        guard saved else {
            profileStatusNotices[id] = QuotaStatusNotice(
                kind: .error,
                message: L("Failed to save API key to Keychain")
            )
            return false
        }
        guard let index = accountProfiles.firstIndex(where: { $0.id == id }) else { return false }
        accountProfiles[index].credentialSource = .keychainSlot(slot)
        AccountProfilePersistence.save(accountProfiles, to: defaults)
        accountProfileKeyStateRevision &+= 1
        accountProfileKeychainPresence[slot] = true
        profileStatusNotices[id] = QuotaStatusNotice(
            kind: .success,
            message: L("Saved in Keychain")
        )
        if !accountProfiles[index].isPaused {
            maybeFetchQuota(force: true)
        }
        onUpdate?()
        return true
    }

    func hasKeychainAPIKey(forProfile profile: AccountProfile) -> Bool {
        guard let slot = profile.credentialSource.keychainAccount else { return false }
        return accountProfileKeychainPresence[slot] ?? false
    }

    func setAccountProfilePaused(_ paused: Bool, id: String) {
        guard let index = accountProfiles.firstIndex(where: { $0.id == id }),
              accountProfiles[index].isPaused != paused else { return }
        accountProfiles[index].isPaused = paused
        let profile = accountProfiles[index]
        AccountProfilePersistence.save(accountProfiles, to: defaults)

        if paused {
            quotas.removeAll { $0.accountKey == profile.accountKey }
            profileStatusNotices.removeValue(forKey: id)
        } else {
            maybeFetchQuota(force: true)
        }
        persistSnapshotCache()
        syncWidgetSnapshot()
        onUpdate?()
    }

    func deleteAccountProfile(id: String) {
        guard let index = accountProfiles.firstIndex(where: { $0.id == id }) else { return }
        let removed = accountProfiles.remove(at: index)
        AccountProfilePersistence.save(accountProfiles, to: defaults)

        if let slot = removed.credentialSource.keychainAccount {
            accountProfileKeyStateRevision &+= 1
            accountProfileKeychainPresence.removeValue(forKey: slot)
            service.deleteAPIKeyFromKeychain(account: slot) { _ in }
        }

        var nextSettings = quotaSettings
        nextSettings.removeAccount(removed.accountKey)
        applyQuotaSettings(nextSettings)

        quotas.removeAll { $0.accountKey == removed.accountKey }
        profileStatusNotices.removeValue(forKey: id)
        persistSnapshotCache()
        syncWidgetSnapshot()
        onUpdate?()
    }

    func testAccountProfile(id: String) {
        guard let profile = accountProfiles.first(where: { $0.id == id }) else { return }
        if profile.credentialSource.keychainAccount != nil, isKeychainAccessDisabled {
            profileStatusNotices[id] = QuotaStatusNotice(
                kind: .error,
                message: L("Keychain access is disabled. Enable Keychain access to test this profile.")
            )
            return
        }
        testingProfileID = id
        profileStatusNotices.removeValue(forKey: id)

        service.testProfileQuota(profile) { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.testingProfileID == id {
                    self.testingProfileID = nil
                }
                switch result {
                case let .success(matched):
                    if !matched.isEmpty {
                        if !profile.isPaused {
                            let newKeys = Set(matched.map(\.accountKey))
                            let remaining = self.quotas.filter { !newKeys.contains($0.accountKey) }
                            self.quotas = QuotaParser.merge(tokscale: matched + remaining, omp: [])
                        }
                        self.profileStatusNotices[id] = QuotaStatusNotice(
                            kind: .success,
                            message: L("Connected — live quota updated")
                        )
                    } else {
                        self.profileStatusNotices[id] = QuotaStatusNotice(
                            kind: .warning,
                            message: L("No quota returned for this profile")
                        )
                    }
                case let .failure(error):
                    let keySource: APIKeySource = profile.credentialSource.keychainAccount != nil ? .keychain : .none
                    self.profileStatusNotices[id] = QuotaStatusNotice(
                        kind: .error,
                        message: Self.conciseQuotaErrorMessage(
                            from: error,
                            apiKeySource: keySource,
                            credentialSource: profile.credentialSource
                        )
                    )
                }
                self.persistSnapshotCache()
                self.syncWidgetSnapshot()
                self.onUpdate?()
            }
        }
    }

    func chooseAccountProfileDirectory(initialPath: String? = nil) -> String? {
        ModalPanelCoordinator.runModal {
            let panel = NSOpenPanel()
            panel.title = L("Choose Account Config Folder")
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.showsHiddenFiles = true
            let fileManager = FileManager.default
            if let initialPath, !initialPath.isEmpty, fileManager.fileExists(atPath: initialPath) {
                panel.directoryURL = URL(filePath: initialPath, directoryHint: .isDirectory)
            } else {
                panel.directoryURL = fileManager.homeDirectoryForCurrentUser
            }
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            return url.path(percentEncoded: false)
        }
    }

    func chooseDirectoryForAccountProfile(id: String) {
        let existingPath = accountProfiles.first(where: { $0.id == id })?.credentialSource.configDirectoryPath
        guard let selected = chooseAccountProfileDirectory(initialPath: existingPath) else { return }
        updateAccountProfileDirectory(id: id, path: selected)
    }
}
