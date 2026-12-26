import Foundation
import Security
import XCTest
@testable import ZMeterCore

private final class BlockingKeychainBackend: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]
    private var lastAsyncRead: String?
    var onCopyMatchingBeforeReturn: ((String) -> Void)?

    func set(_ value: String, for account: String) {
        lock.withLock { storage[account] = Data(value.utf8) }
    }

    func recordAsyncRead(_ value: String?) {
        lock.withLock { lastAsyncRead = value }
    }

    func asyncReadResult() -> String? {
        lock.withLock { lastAsyncRead }
    }

    func makeOperations() -> KeychainStore.Operations {
        KeychainStore.Operations(
            copyMatching: { [self] query in
                let account = query[kSecAttrAccount as String] as? String ?? ""
                let snapshot: Data? = lock.withLock { storage[account] }
                onCopyMatchingBeforeReturn?(account)
                if let snapshot {
                    return (errSecSuccess, snapshot as CFData)
                }
                return (errSecItemNotFound, nil)
            },
            update: { [self] query, attributes in
                let account = query[kSecAttrAccount as String] as? String ?? ""
                let data = attributes[kSecValueData as String] as? Data
                return lock.withLock {
                    guard storage[account] != nil, let data else { return errSecItemNotFound }
                    storage[account] = data
                    return errSecSuccess
                }
            },
            add: { [self] query in
                let account = query[kSecAttrAccount as String] as? String ?? ""
                let data = query[kSecValueData as String] as? Data
                return lock.withLock {
                    guard let data else { return errSecParam }
                    storage[account] = data
                    return errSecSuccess
                }
            },
            delete: { [self] query in
                let account = query[kSecAttrAccount as String] as? String ?? ""
                return lock.withLock {
                    storage.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
                }
            }
        )
    }
}

final class KeychainCacheRaceTests: XCTestCase {
    private let testService = "com.zmeter.tests.keychain-cache-race"

    func testConcurrentReadMissDoesNotOverwriteNewerSave() {
        let backend = BlockingKeychainBackend()
        let account = KeychainStore.providerAccount(for: "codex")
        backend.set("old-key", for: account)

        let enteredRead = expectation(description: "read entered keychain IPC")
        let releaseRead = DispatchSemaphore(value: 0)
        backend.onCopyMatchingBeforeReturn = { _ in
            backend.onCopyMatchingBeforeReturn = nil
            enteredRead.fulfill()
            releaseRead.wait()
        }

        let store = KeychainStore(
            service: testService,
            operations: backend.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )

        let readDone = expectation(description: "stale read completed")
        DispatchQueue.global(qos: .userInitiated).async {
            backend.recordAsyncRead(store.readKey(account: account))
            readDone.fulfill()
        }

        wait(for: [enteredRead], timeout: 5)
        XCTAssertTrue(store.saveKey("new-key", account: account))
        releaseRead.signal()
        wait(for: [readDone], timeout: 5)

        XCTAssertEqual(backend.asyncReadResult(), "old-key")
        XCTAssertEqual(store.readKey(account: account), "new-key")
    }

    func testConcurrentReadMissDoesNotOverwriteNewerDelete() {
        let backend = BlockingKeychainBackend()
        let account = KeychainStore.providerAccount(for: "codex")
        backend.set("existing-key", for: account)

        let enteredRead = expectation(description: "read entered keychain IPC")
        let releaseRead = DispatchSemaphore(value: 0)
        backend.onCopyMatchingBeforeReturn = { _ in
            backend.onCopyMatchingBeforeReturn = nil
            enteredRead.fulfill()
            releaseRead.wait()
        }

        let store = KeychainStore(
            service: testService,
            operations: backend.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )

        let readDone = expectation(description: "stale read completed")
        DispatchQueue.global(qos: .userInitiated).async {
            backend.recordAsyncRead(store.readKey(account: account))
            readDone.fulfill()
        }

        wait(for: [enteredRead], timeout: 5)
        XCTAssertTrue(store.deleteKey(account: account))
        releaseRead.signal()
        wait(for: [readDone], timeout: 5)

        XCTAssertEqual(backend.asyncReadResult(), "existing-key")
        XCTAssertNil(store.readKey(account: account))
    }

    func testDiscoverExtensionsInvalidatesWhenNestedExecutableCreatedOrSymlinked() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-ext-exec-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let extDir = rootDir.appending(component: "nested-ext", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let manifest = """
        {"schemaVersion":1,"id":"nested-ext","name":"Nested Ext","command":["bin/probe.sh"]}
        """
        try manifest.write(
            to: extDir.appending(component: "manifest.json"),
            atomically: true,
            encoding: .utf8
        )

        let suiteName = "ZMeterExtNested.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let host = LocalExtensionHost(extensionsDirectoryURL: rootDir, userDefaults: defaults)
        XCTAssertEqual(host.discoverExtensions().first?.isValid, false)

        let binDir = extDir.appending(component: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let scriptURL = binDir.appending(component: "probe.sh")
        try "#!/bin/sh\necho '[]'\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        let scriptPath = scriptURL.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: scriptPath)
        XCTAssertEqual(host.discoverExtensions().first?.isValid, false)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
        XCTAssertEqual(host.discoverExtensions().first?.isValid, true)

        let outsideScript = rootDir.appending(component: "outside.sh")
        try "#!/bin/sh\necho '[]'\n".write(to: outsideScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: outsideScript.path(percentEncoded: false)
        )
        try FileManager.default.removeItem(at: scriptURL)
        try FileManager.default.createSymbolicLink(at: scriptURL, withDestinationURL: outsideScript)
        XCTAssertEqual(host.discoverExtensions().first?.isValid, false)
    }
}
