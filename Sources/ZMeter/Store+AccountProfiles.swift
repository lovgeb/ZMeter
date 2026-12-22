import AppKit
import Foundation
import ZMeterCore

extension Store {
    @discardableResult
    func addAccountProfile(
        providerKey: String,
        label: String,
        configDirectoryPath: String? = nil,
        apiKey: String? = nil,
        profileID: String? = nil
    ) -> AccountProfile? {
        let canonical = QuotaParser.canonicalKey(for: providerKey)
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !canonical.isEmpty, !trimmedLabel.isEmpty else { return nil }

        let resolvedID = profileID.map(AccountProfile.sanitizedProfileID)
            ?? UUID().uuidString.lowercased()
        let credentialSource: AccountProfileCredentialSource
        if AccountProfile.supportsKeychainSlot(for: canonical) {
            let slot = KeychainStore.glmAccount(forProfileID: resolvedID)
            if let rawKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !rawKey.isEmpty {
                guard service.saveAPIKeyToKeychain(rawKey, account: slot) else {
                    profileStatusNotices[resolvedID] = QuotaStatusNotice(
                        kind: .error,
                        message: L("Failed to save API key to Keychain")
                    )
                    return nil
                }
            }
            credentialSource = .keychainSlot(slot)
        } else if AccountProfile.supportsConfigDirectory(for: canonical) {
            let path = (configDirectoryPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            credentialSource = .configDirectoryPath(path)
        } else {
            credentialSource = .defaultEnvironment
        }

        let profile = AccountProfile(
            id: resolvedID,
            providerKey: canonical,
            label: trimmedLabel,
            isPaused: false,
            credentialSource: credentialSource
        )
        accountProfiles = AccountProfilePersistence.sanitize(accountProfiles + [profile])
        AccountProfilePersistence.save(accountProfiles, to: defaults)
        maybeFetchQuota(force: true)
        onUpdate?()
        return profile
    }

    func renameAccountProfile(id: String, label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = accountProfiles.firstIndex(where: { $0.id == id }) else
        {
            return
        }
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
        guard !trimmed.isEmpty,
              let index = accountProfiles.firstIndex(where: { $0.id == id }),
              AccountProfile.supportsConfigDirectory(for: accountProfiles[index].providerKey) else
        {
            return
        }
        accountProfiles[index].credentialSource = .configDirectoryPath(trimmed)
        AccountProfilePersistence.save(accountProfiles, to: defaults)
        profileStatusNotices.removeValue(forKey: id)
        if !accountProfiles[index].isPaused {
            maybeFetchQuota(force: true)
        }
        onUpdate?()
    }

    @discardableResult
    func saveAccountProfileAPIKey(_ rawKey: String, forProfileID id: String) -> Bool {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = accountProfiles.firstIndex(where: { $0.id == id }),
              AccountProfile.supportsKeychainSlot(for: accountProfiles[index].providerKey) else
        {
            return false
        }
        let slot = accountProfiles[index].credentialSource.keychainAccount
            ?? KeychainStore.glmAccount(forProfileID: id)
        guard service.saveAPIKeyToKeychain(trimmed, account: slot) else {
            profileStatusNotices[id] = QuotaStatusNotice(
                kind: .error,
                message: L("Failed to save API key to Keychain")
            )
            return false
        }
        accountProfiles[index].credentialSource = .keychainSlot(slot)
        AccountProfilePersistence.save(accountProfiles, to: defaults)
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
        return service.hasKeychainAPIKey(account: slot)
    }

    func setAccountProfilePaused(_ paused: Bool, id: String) {
        guard let index = accountProfiles.firstIndex(where: { $0.id == id }),
              accountProfiles[index].isPaused != paused else { return }
        accountProfiles[index].isPaused = paused
        let profile = accountProfiles[index]
        AccountProfilePersistence.save(accountProfiles, to: defaults)

        if paused {
            quotas.removeAll { $0.accountKey == profile.accountKey }
            alertEvaluator.clearAccount(profile.accountKey)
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
            service.deleteAPIKeyFromKeychain(account: slot)
        }

        var nextSettings = quotaSettings
        nextSettings.removeAccount(removed.accountKey)
        applyQuotaSettings(nextSettings)

        quotas.removeAll { $0.accountKey == removed.accountKey }
        alertEvaluator.clearAccount(removed.accountKey)
        profileStatusNotices.removeValue(forKey: id)
        persistSnapshotCache()
        syncWidgetSnapshot()
        onUpdate?()
    }

    func testAccountProfile(id: String) {
        guard let profile = accountProfiles.first(where: { $0.id == id }) else { return }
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
                            self.evaluateAndDeliverAlerts(now: self.now())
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
                    self.profileStatusNotices[id] = QuotaStatusNotice(
                        kind: .error,
                        message: Self.conciseQuotaErrorMessage(from: error, apiKeySource: .keychain)
                    )
                }
                self.persistSnapshotCache()
                self.syncWidgetSnapshot()
                self.onUpdate?()
            }
        }
    }

    func chooseAccountProfileDirectory(initialPath: String? = nil) -> String? {
        let panel = NSOpenPanel()
        panel.title = L("Choose Account Config Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        let fm = FileManager.default
        if let initialPath, !initialPath.isEmpty, fm.fileExists(atPath: initialPath) {
            panel.directoryURL = URL(filePath: initialPath, directoryHint: .isDirectory)
        } else {
            panel.directoryURL = fm.homeDirectoryForCurrentUser
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path(percentEncoded: false)
    }

    func chooseDirectoryForAccountProfile(id: String) {
        let existingPath = accountProfiles.first(where: { $0.id == id })?.credentialSource.configDirectoryPath
        guard let selected = chooseAccountProfileDirectory(initialPath: existingPath) else { return }
        updateAccountProfileDirectory(id: id, path: selected)
    }
}
