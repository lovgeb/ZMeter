import Foundation
import Security
import XCTest
@testable import ZMeterCore

final class BatchKeychainTestBackend: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]
    private var copyMatchingCount = 0
    private var forcedReadStatus: OSStatus?
    var onBatchCopyMatchingBeforeReturn: (() -> Void)?

    func set(_ value: String, for account: String) {
        lock.withLock { storage[account] = Data(value.utf8) }
    }

    func setForcedReadStatus(_ status: OSStatus?) {
        lock.withLock { forcedReadStatus = status }
    }

    func readCount() -> Int {
        lock.withLock { copyMatchingCount }
    }

    func makeOperations() -> KeychainStore.Operations {
        KeychainStore.Operations(
            copyMatching: { [self] query in
                let isBatch = query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String
                let (status, snapshot) = lock.withLock { () -> (OSStatus?, [String: Data]) in
                    copyMatchingCount += 1
                    return (forcedReadStatus, storage)
                }
                if isBatch {
                    onBatchCopyMatchingBeforeReturn?()
                }
                if let status {
                    return (status, nil)
                }
                if isBatch {
                    guard !snapshot.isEmpty else { return (errSecItemNotFound, nil) }
                    let items: [[String: Any]] = snapshot.map {
                        [kSecAttrAccount as String: $0.key, kSecValueData as String: $0.value]
                    }
                    return (errSecSuccess, items)
                }
                guard let account = query[kSecAttrAccount as String] as? String,
                      let data = snapshot[account] else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, data)
            },
            update: { [self] query, attributes in
                lock.withLock {
                    guard let account = query[kSecAttrAccount as String] as? String else { return errSecParam }
                    guard storage[account] != nil else { return errSecItemNotFound }
                    guard let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
                    storage[account] = data
                    return errSecSuccess
                }
            },
            add: { [self] query in
                lock.withLock {
                    guard let account = query[kSecAttrAccount as String] as? String,
                          let data = query[kSecValueData as String] as? Data else { return errSecParam }
                    storage[account] = data
                    return errSecSuccess
                }
            },
            delete: { [self] query in
                lock.withLock {
                    guard let account = query[kSecAttrAccount as String] as? String else { return errSecParam }
                    return storage.removeValue(forKey: account) == nil ? errSecItemNotFound : errSecSuccess
                }
            }
        )
    }
}

final class KeychainBatchPreloadTests: XCTestCase {
    private let testService = "com.zmeter.tests.keychain.batch-preload"

    func testPreloadQueryUsesServiceScopedMatchLimitAll() {
        let store = KeychainStore(service: testService)
        let query = store.preloadQuery()

        XCTAssertEqual(query[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(query[kSecAttrService as String] as? String, testService)
        XCTAssertEqual(query[kSecReturnAttributes as String] as? Bool, true)
        XCTAssertEqual(query[kSecReturnData as String] as? Bool, true)
        XCTAssertEqual(query[kSecMatchLimit as String] as? String, kSecMatchLimitAll as String)
        XCTAssertNil(query[kSecAttrAccount as String])
    }

    func testPreloadCacheHydratesPresentAndMissingAccountsInOneCallWithinTTL() {
        var currentTime = Date(timeIntervalSince1970: 1_750_000_000)
        let backend = BatchKeychainTestBackend()
        let kimiAccount = KeychainStore.providerAccount(for: "kimi")
        let claudeAccount = KeychainStore.providerAccount(for: "claude")
        backend.set("kimi-secret", for: kimiAccount)

        let store = KeychainStore(
            service: testService,
            operations: backend.makeOperations(),
            cacheTTL: 900,
            now: { currentTime }
        )

        store.preloadCache()
        store.preloadCache()
        XCTAssertEqual(store.readKey(account: kimiAccount), "kimi-secret")
        XCTAssertNil(store.readKey(account: claudeAccount))
        XCTAssertNil(store.readKey(account: KeychainStore.glmAccount))
        XCTAssertEqual(backend.readCount(), 1)

        backend.set("claude-external", for: claudeAccount)
        store.invalidateCache(account: claudeAccount)
        XCTAssertEqual(store.readKey(account: claudeAccount), "claude-external")
        XCTAssertEqual(store.readKey(account: kimiAccount), "kimi-secret")
        XCTAssertEqual(backend.readCount(), 2)

        currentTime = currentTime.addingTimeInterval(901)
        store.preloadCache()
        XCTAssertEqual(store.readKey(account: kimiAccount), "kimi-secret")
        XCTAssertEqual(backend.readCount(), 3)
    }

    func testPreloadCacheSkipsWhenCacheTTLIsZeroOrNegative() {
        let backend = BatchKeychainTestBackend()
        let account = KeychainStore.providerAccount(for: "kimi")
        backend.set("kimi-secret", for: account)

        let store = KeychainStore(
            service: testService,
            operations: backend.makeOperations(),
            cacheTTL: 0,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )

        store.preloadCache()
        XCTAssertEqual(backend.readCount(), 0)
        XCTAssertEqual(store.readKey(account: account), "kimi-secret")
        XCTAssertEqual(store.readKey(account: account), "kimi-secret")
        XCTAssertEqual(backend.readCount(), 2)
    }

    func testPreloadCacheTransientErrorDoesNotCacheNegativeMisses() {
        let backend = BatchKeychainTestBackend()
        backend.setForcedReadStatus(errSecInteractionNotAllowed)

        let store = KeychainStore(
            service: testService,
            operations: backend.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )

        store.preloadCache()
        XCTAssertEqual(backend.readCount(), 1)

        backend.setForcedReadStatus(nil)
        backend.set("unlocked-glm", for: KeychainStore.glmAccount)
        XCTAssertEqual(store.readKey(account: KeychainStore.glmAccount), "unlocked-glm")
        XCTAssertEqual(backend.readCount(), 2)
    }

    func testConcurrentSaveAndDeleteWinOverInFlightPreload() {
        let backend = BatchKeychainTestBackend()
        let savedAccount = KeychainStore.providerAccount(for: "codex")
        let deletedAccount = KeychainStore.providerAccount(for: "kimi")
        let untouchedAccount = KeychainStore.providerAccount(for: "minimax")
        backend.set("old-codex", for: savedAccount)
        backend.set("old-kimi", for: deletedAccount)
        backend.set("live-minimax", for: untouchedAccount)

        let enteredPreload = expectation(description: "preload entered keychain IPC")
        let releasePreload = DispatchSemaphore(value: 0)
        backend.onBatchCopyMatchingBeforeReturn = {
            backend.onBatchCopyMatchingBeforeReturn = nil
            enteredPreload.fulfill()
            releasePreload.wait()
        }

        let store = KeychainStore(
            service: testService,
            operations: backend.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )

        let preloadDone = expectation(description: "preload finished")
        DispatchQueue.global(qos: .userInitiated).async {
            store.preloadCache()
            preloadDone.fulfill()
        }

        wait(for: [enteredPreload], timeout: 5)
        XCTAssertTrue(store.saveKey("new-codex", account: savedAccount))
        XCTAssertTrue(store.deleteKey(account: deletedAccount))
        releasePreload.signal()
        wait(for: [preloadDone], timeout: 5)

        XCTAssertEqual(store.readKey(account: savedAccount), "new-codex")
        XCTAssertNil(store.readKey(account: deletedAccount))
        XCTAssertEqual(store.readKey(account: untouchedAccount), "live-minimax")
        XCTAssertEqual(backend.readCount(), 1)
    }

    func testConcurrentGlobalInvalidateDiscardsInFlightPreload() {
        let backend = BatchKeychainTestBackend()
        let account = KeychainStore.providerAccount(for: "codex")
        backend.set("stale-codex", for: account)

        let enteredPreload = expectation(description: "preload entered keychain IPC")
        let releasePreload = DispatchSemaphore(value: 0)
        backend.onBatchCopyMatchingBeforeReturn = {
            backend.onBatchCopyMatchingBeforeReturn = nil
            enteredPreload.fulfill()
            releasePreload.wait()
        }

        let store = KeychainStore(
            service: testService,
            operations: backend.makeOperations(),
            cacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_750_000_000) }
        )

        let preloadDone = expectation(description: "preload finished")
        DispatchQueue.global(qos: .userInitiated).async {
            store.preloadCache()
            preloadDone.fulfill()
        }

        wait(for: [enteredPreload], timeout: 5)
        backend.set("fresh-codex", for: account)
        store.invalidateCache()
        releasePreload.signal()
        wait(for: [preloadDone], timeout: 5)

        XCTAssertEqual(store.readKey(account: account), "fresh-codex")
        XCTAssertEqual(backend.readCount(), 2)
    }
}
