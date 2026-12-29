import Foundation
import Security
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class FailingKeychainMock: @unchecked Sendable {
    private let lock = NSLock()
    var storage: [String: Data] = [:]
    var forcedReadStatus: OSStatus? = errSecInteractionNotAllowed
    var mainThreadCalls = 0
    var totalReadCalls = 0

    func makeOperations() -> KeychainStore.Operations {
        KeychainStore.Operations(
            copyMatching: { [self] query in
                lock.withLock {
                    if Thread.isMainThread { mainThreadCalls += 1 }
                    totalReadCalls += 1
                    if let forcedReadStatus {
                        return (forcedReadStatus, nil)
                    }
                    let account = query[kSecAttrAccount as String] as? String
                    guard let account, let data = storage[account] else {
                        return (errSecItemNotFound, nil)
                    }
                    return (errSecSuccess, data)
                }
            },
            update: { _, _ in errSecItemNotFound },
            add: { _ in errSecSuccess },
            delete: { _ in errSecSuccess }
        )
    }

    func unlock(account: String, value: String) {
        lock.withLock {
            forcedReadStatus = nil
            storage[account] = Data(value.utf8)
        }
    }

    func counts() -> (mainThread: Int, totalReads: Int) {
        lock.withLock { (mainThreadCalls, totalReadCalls) }
    }
}

final class AsyncDiscoveryAndKeychainOffloadTests: XCTestCase {
    @MainActor
    func testStoreExtensionDiscoveryAndToggleRunOffMainThread() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-async-ext-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let extDir = rootDir.appending(component: "async-ext", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let scriptURL = extDir.appending(component: "probe.sh")
        try "#!/bin/sh\necho '[]'\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: scriptURL.path(percentEncoded: false)
        )
        let manifest = """
        {"schemaVersion":1,"id":"async-ext","name":"Async Ext","command":["./probe.sh"]}
        """
        try manifest.write(to: extDir.appending(component: "manifest.json"), atomically: true, encoding: .utf8)

        let suite = "ZMeterTests.AsyncDiscovery.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let service = TokscaleService(
            keychain: InMemoryProfileKeyStore(),
            extensionsDirectoryURL: rootDir,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )

        let store = Store(service: service, defaults: defaults)
        XCTAssertTrue(store.discoveredExtensions.isEmpty)
        try await waitUntil { store.discoveredExtensions.first?.id == "async-ext" }
        XCTAssertEqual(store.discoveredExtensions.first?.isEnabled, false)

        store.setExtensionEnabled(true, extensionID: "async-ext")
        XCTAssertEqual(store.discoveredExtensions.first?.isEnabled, true)

        store.reloadExtensions()
        try await waitUntil { store.discoveredExtensions.first?.isEnabled == true }
    }

    @MainActor
    func testRepeatedHasKeychainAPIKeyWithLockedKeychainPerformsZeroMainThreadReads() async throws {
        let suite = "ZMeterTests.LockedKeychain.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let slot = KeychainStore.glmAccount(forProfileID: "locked")
        let profile = AccountProfile(
            id: "locked",
            providerKey: "z.ai",
            label: "Locked",
            credentialSource: .keychainSlot(slot)
        )
        AccountProfilePersistence.save([profile], to: defaults)

        let mock = FailingKeychainMock()
        let keychain = KeychainStore(
            service: "com.zmeter.tests.locked-profile",
            operations: mock.makeOperations(),
            cacheTTL: 900
        )
        let service = TokscaleService(
            keychain: keychain,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )

        let store = Store(service: service, defaults: defaults)
        for _ in 0 ..< 10 {
            XCTAssertFalse(store.hasKeychainAPIKey(forProfile: profile))
        }
        XCTAssertEqual(mock.counts().mainThread, 0)

        mock.unlock(account: slot, value: "unlocked-key")
        store.refreshAccountProfileKeyStates()
        try await waitUntil { store.hasKeychainAPIKey(forProfile: profile) }
        XCTAssertEqual(mock.counts().mainThread, 0)
    }

    @MainActor
    func testAccountProfileKeychainActionsNeverRunOnMainThread() async throws {
        let suite = "ZMeterTests.OffMainThread.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = OffMainThreadKeyStore()
        let existingSlot = KeychainStore.glmAccount(forProfileID: "existing")
        keychain.seed("existing-secret", for: existingSlot)
        let existingProfile = AccountProfile(
            id: "existing",
            providerKey: "z.ai",
            label: "Existing",
            credentialSource: .keychainSlot(existingSlot)
        )
        AccountProfilePersistence.save([existingProfile], to: defaults)

        let service = makeService(keychain: keychain, defaults: defaults)
        let store = Store(service: service, defaults: defaults)
        _ = store.hasKeychainAPIKey(forProfile: existingProfile)
        try await waitUntil { store.hasKeychainAPIKey(forProfile: existingProfile) }

        let added = await store.addAccountProfile(
            providerKey: "z.ai",
            label: "New",
            apiKey: "new-secret",
            profileID: "new-one"
        )
        let created = try XCTUnwrap(added)
        XCTAssertTrue(store.hasKeychainAPIKey(forProfile: created))
        let rotated = await store.saveAccountProfileAPIKey("rotated-secret", forProfileID: created.id)
        XCTAssertTrue(rotated)

        store.deleteAccountProfile(id: created.id)
        XCTAssertFalse(store.hasKeychainAPIKey(forProfile: created))
        let createdSlot = KeychainStore.glmAccount(forProfileID: "new-one")
        try await waitUntil { keychain.storedValue(for: createdSlot) == nil }
        XCTAssertEqual(keychain.mainThreadViolations(), 0)
    }

    @MainActor
    func testHasKeychainAPIKeyAcrossTwentyProfilesIsInstantAndOffMainThread() throws {
        let suite = "ZMeterTests.TwentyProfiles.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let keychain = OffMainThreadKeyStore(readDelayNanoseconds: 10_000_000)
        var profiles: [AccountProfile] = []
        for idx in 0 ..< 20 {
            let slot = KeychainStore.glmAccount(forProfileID: "p\(idx)")
            keychain.seed("secret-\(idx)", for: slot)
            profiles.append(AccountProfile(
                id: "p\(idx)",
                providerKey: "z.ai",
                label: "Profile \(idx)",
                credentialSource: .keychainSlot(slot)
            ))
        }
        AccountProfilePersistence.save(profiles, to: defaults)

        let service = makeService(keychain: keychain, defaults: defaults)
        let store = Store(service: service, defaults: defaults)
        let start = Date()
        for profile in profiles {
            _ = store.hasKeychainAPIKey(forProfile: profile)
        }
        let elapsedMs = Date().timeIntervalSince(start) * 1000
        XCTAssertLessThan(elapsedMs, 50)
        XCTAssertEqual(keychain.mainThreadViolations(), 0)
    }

    private func makeService(keychain: APIKeyStoring, defaults: UserDefaults) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )
    }

    @MainActor
    private func waitUntil(
        timeoutSeconds: TimeInterval = 5,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition())
    }
}

private final class OffMainThreadKeyStore: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    private var violations = 0
    private let readDelayNanoseconds: UInt64

    init(readDelayNanoseconds: UInt64 = 0) {
        self.readDelayNanoseconds = readDelayNanoseconds
    }

    func seed(_ value: String, for account: String) {
        lock.withLock { storage[account] = value }
    }

    func storedValue(for account: String) -> String? {
        lock.withLock { storage[account] }
    }

    func mainThreadViolations() -> Int {
        lock.withLock { violations }
    }

    func readKey(account: String) -> String? {
        if Thread.isMainThread {
            lock.withLock { violations += 1 }
        }
        if readDelayNanoseconds > 0 {
            usleep(useconds_t(readDelayNanoseconds / 1000))
        }
        return lock.withLock { storage[account] }
    }

    func saveKey(_ key: String, account: String) -> Bool {
        if Thread.isMainThread {
            lock.withLock { violations += 1 }
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        lock.withLock { storage[account] = trimmed }
        return true
    }

    func deleteKey(account: String) -> Bool {
        if Thread.isMainThread {
            lock.withLock { violations += 1 }
        }
        lock.withLock { storage.removeValue(forKey: account) }
        return true
    }

    func hasKey(account: String) -> Bool {
        readKey(account: account) != nil
    }
}
