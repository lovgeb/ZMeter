import Foundation
import Security
import XCTest
@testable import ZMeterCore

private final class LockedKeychainMock {
    private let lock = NSLock()
    var storage: [String: Data] = [:]
    var copyMatchingCount = 0
    var forcedReadStatus: OSStatus?

    func makeOperations() -> KeychainStore.Operations {
        KeychainStore.Operations(
            copyMatching: { [self] query in
                lock.lock()
                defer { lock.unlock() }
                copyMatchingCount += 1
                if let forcedReadStatus {
                    return (forcedReadStatus, nil)
                }
                if query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
                    guard !storage.isEmpty else { return (errSecItemNotFound, nil) }
                    let items: [[String: Any]] = storage.map {
                        [kSecAttrAccount as String: $0.key, kSecValueData as String: $0.value]
                    }
                    return (errSecSuccess, items)
                }
                let account = query[kSecAttrAccount as String] as? String
                guard let account, let data = storage[account] else {
                    return (errSecItemNotFound, nil)
                }
                return (errSecSuccess, data)
            },
            update: { [self] query, attributes in
                lock.lock()
                defer { lock.unlock() }
                guard let account = query[kSecAttrAccount as String] as? String else { return errSecParam }
                guard storage[account] != nil else { return errSecItemNotFound }
                guard let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
                storage[account] = data
                return errSecSuccess
            },
            add: { [self] query in
                lock.lock()
                defer { lock.unlock() }
                let account = query[kSecAttrAccount as String] as? String
                let data = query[kSecValueData as String] as? Data
                guard let account, let data else {
                    return errSecParam
                }
                storage[account] = data
                return errSecSuccess
            },
            delete: { [self] query in
                lock.lock()
                defer { lock.unlock() }
                guard let account = query[kSecAttrAccount as String] as? String else { return errSecParam }
                let existed = storage.removeValue(forKey: account) != nil
                return existed ? errSecSuccess : errSecItemNotFound
            }
        )
    }

    func resetReadCount() {
        lock.lock()
        copyMatchingCount = 0
        lock.unlock()
    }

    func readCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return copyMatchingCount
    }
}

final class KeychainStoreCacheTests: XCTestCase {
    private let testService = "com.zmeter.tests.keychain.cache"

    func testReadKeyCachesPresentValueAndItemNotFoundWithinTTL() {
        var currentTime = Date(timeIntervalSince1970: 1_750_000_000)
        let mock = LockedKeychainMock()
        mock.storage["provider.kimi.api-key"] = Data("kimi-secret".utf8)
        let store = KeychainStore(
            service: testService,
            operations: mock.makeOperations(),
            cacheTTL: 900,
            now: { currentTime }
        )

        XCTAssertEqual(store.readKey(account: "provider.kimi.api-key"), "kimi-secret")
        XCTAssertEqual(store.readKey(account: "provider.kimi.api-key"), "kimi-secret")
        XCTAssertEqual(mock.readCount(), 1)

        XCTAssertNil(store.readKey(account: "provider.claude.api-key"))
        XCTAssertNil(store.readKey(account: "provider.claude.api-key"))
        XCTAssertEqual(mock.readCount(), 2)

        currentTime = currentTime.addingTimeInterval(901)
        XCTAssertEqual(store.readKey(account: "provider.kimi.api-key"), "kimi-secret")
        XCTAssertNil(store.readKey(account: "provider.claude.api-key"))
        XCTAssertEqual(mock.readCount(), 4)
    }

    func testReadKeyDoesNotCacheTransientKeychainErrors() {
        let mock = LockedKeychainMock()
        mock.forcedReadStatus = errSecInteractionNotAllowed
        let store = KeychainStore(
            service: testService,
            operations: mock.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )

        XCTAssertNil(store.readKey(account: KeychainStore.glmAccount))
        XCTAssertEqual(mock.readCount(), 1)

        mock.forcedReadStatus = nil
        mock.storage[KeychainStore.glmAccount] = Data("unlocked-secret".utf8)
        XCTAssertEqual(store.readKey(account: KeychainStore.glmAccount), "unlocked-secret")
        XCTAssertEqual(mock.readCount(), 2)
    }

    func testSaveDeleteAndInvalidateCacheImmediatelyUpdateCachedState() {
        let mock = LockedKeychainMock()
        let store = KeychainStore(
            service: testService,
            operations: mock.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )
        let account = KeychainStore.providerAccount(for: "codex")

        XCTAssertNil(store.readKey(account: account))
        XCTAssertEqual(mock.readCount(), 1)

        XCTAssertTrue(store.saveKey("codex-v1", account: account))
        XCTAssertEqual(store.readKey(account: account), "codex-v1")
        XCTAssertEqual(mock.readCount(), 1)

        XCTAssertTrue(store.deleteKey(account: account))
        XCTAssertNil(store.readKey(account: account))
        XCTAssertEqual(mock.readCount(), 1)

        mock.storage[account] = Data("external-update".utf8)
        XCTAssertNil(store.readKey(account: account))
        store.invalidateCache(account: account)
        XCTAssertEqual(store.readKey(account: account), "external-update")
        XCTAssertEqual(mock.readCount(), 2)
    }
}

final class LocalExtensionHostCacheTests: XCTestCase {
    func testDiscoverExtensionsReusesCacheAndInvalidatesOnToggleForceRefreshOrManifestEdit() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-ext-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let extDir = rootDir.appending(component: "demo-ext", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let scriptURL = extDir.appending(component: "probe.sh")
        try "#!/bin/sh\necho '[]'\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: scriptURL.path(percentEncoded: false)
        )

        let manifestURL = extDir.appending(component: "manifest.json")
        try makeManifestJSON(name: "Demo v1").write(to: manifestURL, atomically: true, encoding: .utf8)

        let suiteName = "ZMeterExtCache.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var manifestReads = 0
        let host = LocalExtensionHost(
            extensionsDirectoryURL: rootDir,
            userDefaults: defaults,
            readManifestData: { url, maxBytes in
                manifestReads += 1
                return BoundedFileReader.readData(at: url, maxBytes: maxBytes, followSymlinks: false)
            }
        )

        let first = host.discoverExtensions()
        XCTAssertEqual(first.first?.manifest?.name, "Demo v1")
        XCTAssertEqual(first.first?.isEnabled, false)
        XCTAssertEqual(manifestReads, 1)

        let second = host.discoverExtensions()
        XCTAssertEqual(second.first?.manifest?.name, "Demo v1")
        XCTAssertEqual(second.first?.isEnabled, false)
        XCTAssertEqual(manifestReads, 1)

        host.setExtensionEnabled(true, extensionID: "demo-ext")
        let enabled = host.discoverExtensions()
        XCTAssertEqual(enabled.first?.isEnabled, true)
        XCTAssertEqual(manifestReads, 1)

        host.setExtensionEnabled(false, extensionID: "demo-ext")
        let disabled = host.discoverExtensions()
        XCTAssertEqual(disabled.first?.isEnabled, false)
        XCTAssertEqual(manifestReads, 1)

        _ = host.discoverExtensions(forceRefresh: true)
        XCTAssertEqual(manifestReads, 2)

        try makeManifestJSON(name: "Demo v2 Updated").write(to: manifestURL, atomically: true, encoding: .utf8)
        let edited = host.discoverExtensions()
        XCTAssertEqual(edited.first?.manifest?.name, "Demo v2 Updated")
        XCTAssertEqual(manifestReads, 3)
    }

    func testDiscoverExtensionsInvalidatesCacheWhenManifestBecomesSymlink() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-ext-symlink-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let extDir = rootDir.appending(component: "demo-ext", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let scriptURL = extDir.appending(component: "probe.sh")
        try "#!/bin/sh\necho '[]'\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: scriptURL.path(percentEncoded: false)
        )
        let manifestURL = extDir.appending(component: "manifest.json")
        try makeManifestJSON(name: "Demo v1").write(to: manifestURL, atomically: true, encoding: .utf8)

        let suiteName = "ZMeterExtSymlink.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let host = LocalExtensionHost(extensionsDirectoryURL: rootDir, userDefaults: defaults)
        XCTAssertEqual(host.discoverExtensions().first?.isValid, true)

        let externalManifest = rootDir.appending(component: "outside-manifest.json")
        try makeManifestJSON(name: "Symlinked").write(to: externalManifest, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: manifestURL)
        try FileManager.default.createSymbolicLink(at: manifestURL, withDestinationURL: externalManifest)

        let symlinked = host.discoverExtensions()
        XCTAssertEqual(symlinked.first?.isValid, false)
        XCTAssertEqual(symlinked.first?.isEnabled, false)
    }

    func testDiscoverExtensionsSinglePassOnColdStartForceRefreshAndInvalidCacheReuse() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-ext-single-pass-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let brokenDir = rootDir.appending(component: "broken-ext", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)
        let brokenManifest = """
        {"schemaVersion":1,"id":"broken-ext","name":"Broken","command":["./missing.sh"]}
        """
        try brokenManifest.write(
            to: brokenDir.appending(component: "manifest.json"),
            atomically: true,
            encoding: .utf8
        )

        let suiteName = "ZMeterExtSinglePass.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var directoryWalks = 0
        var manifestReads = 0
        let host = LocalExtensionHost(
            extensionsDirectoryURL: rootDir,
            userDefaults: defaults,
            readManifestData: { url, maxBytes in
                manifestReads += 1
                return BoundedFileReader.readData(at: url, maxBytes: maxBytes, followSymlinks: false)
            },
            enumerateDirectory: { url in
                directoryWalks += 1
                return LocalExtensionHost.defaultEnumerateDirectory(url)
            }
        )

        let cold = host.discoverExtensions()
        XCTAssertEqual(cold.count, 1)
        XCTAssertEqual(cold.first?.isValid, false)
        XCTAssertEqual(directoryWalks, 1)
        XCTAssertEqual(manifestReads, 1)

        let cached = host.discoverExtensions()
        XCTAssertEqual(cached.first?.isValid, false)
        XCTAssertEqual(directoryWalks, 2)
        XCTAssertEqual(manifestReads, 1)

        _ = host.discoverExtensions(forceRefresh: true)
        XCTAssertEqual(directoryWalks, 3)
        XCTAssertEqual(manifestReads, 2)
    }

    func testFetchQuotaReducesRepeatedKeychainLookupsToZeroOnSecondPoll() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-poll-cache-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let scriptURL = try writeTwoSecretsExtension(in: rootDir)
        let suiteName = "ZMeterPollCache.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = LockedKeychainMock()
        let keychain = KeychainStore(
            service: "com.zmeter.tests.poll.cache",
            operations: mock.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )
        let service = makePollCacheService(
            rootDir: rootDir,
            scriptPath: scriptURL.path(percentEncoded: false),
            keychain: keychain,
            defaults: defaults
        )
        service.setExtensionEnabled(true, extensionID: "ext-two-secrets")

        let firstPoll = expectation(description: "first quota poll completes")
        service.fetchQuota { _ in firstPoll.fulfill() }
        wait(for: [firstPoll], timeout: 5)
        XCTAssertEqual(mock.readCount(), 1)

        mock.resetReadCount()
        let secondPoll = expectation(description: "second quota poll completes")
        service.fetchQuota { _ in secondPoll.fulfill() }
        wait(for: [secondPoll], timeout: 5)
        XCTAssertEqual(mock.readCount(), 0)
    }

    private func writeTwoSecretsExtension(in rootDir: URL) throws -> URL {
        let extDir = rootDir.appending(component: "ext-two-secrets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let scriptURL = extDir.appending(component: "probe.sh")
        try "#!/bin/sh\necho '[]'\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: scriptURL.path(percentEncoded: false)
        )
        let manifest = """
        {
          "schemaVersion": 1,
          "id": "ext-two-secrets",
          "name": "Two Secrets Ext",
          "command": ["./probe.sh"],
          "secrets": [
            {"id": "api_key", "label": "API Key", "required": false},
            {"id": "org_token", "label": "Org Token", "required": false}
          ]
        }
        """
        try manifest.write(to: extDir.appending(component: "manifest.json"), atomically: true, encoding: .utf8)
        return scriptURL
    }

    private func makePollCacheService(
        rootDir: URL,
        scriptPath: String,
        keychain: KeychainStore,
        defaults: UserDefaults
    ) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            localConfigURL: rootDir.appending(component: "missing.json"),
            extensionsDirectoryURL: rootDir,
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/fake/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/fake/tokscale" || $0 == scriptPath },
            commandRunner: { args, _, _, _ in
                if args.first == "/fake/tokscale" { return Data("[]".utf8) }
                return Data("[{\"provider\":\"Two Secrets\",\"plan\":\"Pro\",\"metrics\":[]}]".utf8)
            }
        )
    }

    private func makeManifestJSON(name: String) -> String {
        """
        {
          "schemaVersion": 1,
          "id": "demo-ext",
          "name": "\(name)",
          "command": ["./probe.sh"]
        }
        """
    }
}
