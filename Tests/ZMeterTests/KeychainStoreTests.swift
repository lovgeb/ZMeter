import Foundation
import Security
import XCTest
@testable import ZMeterCore

final class KeychainStoreTests: XCTestCase {
    private let testService = "com.zmeter.tests.keychain"
    private let testAccount = "z.ai-glm-api-key"

    func testQueryBuildersUseDeviceOnlyAccessibility() {
        let store = KeychainStore(service: testService)
        let expectedData = Data("secret-key".utf8)
        let expectedAccessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

        XCTAssertEqual(KeychainStore.itemAccessibility as String, expectedAccessibility)

        let updateAttrs = store.updateAttributes(data: expectedData)
        XCTAssertEqual(updateAttrs[kSecValueData as String] as? Data, expectedData)
        XCTAssertEqual(updateAttrs[kSecAttrAccessible as String] as? String, expectedAccessibility)

        let addQuery = store.addQuery(account: testAccount, data: expectedData)
        XCTAssertEqual(addQuery[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(addQuery[kSecAttrService as String] as? String, testService)
        XCTAssertEqual(addQuery[kSecAttrAccount as String] as? String, testAccount)
        XCTAssertEqual(addQuery[kSecValueData as String] as? Data, expectedData)
        XCTAssertEqual(addQuery[kSecAttrAccessible as String] as? String, expectedAccessibility)
    }

    func testSaveKeySetsDeviceOnlyAccessibilityOnUpdate() {
        var capturedMatch: [String: Any]?
        var capturedUpdate: [String: Any]?
        var addCalls = 0
        var deleteCalls = 0

        let operations = KeychainStore.Operations(
            copyMatching: { _ in (errSecItemNotFound, nil) },
            update: { match, attributes in
                capturedMatch = match
                capturedUpdate = attributes
                return errSecSuccess
            },
            add: { _ in
                addCalls += 1
                return errSecSuccess
            },
            delete: { _ in
                deleteCalls += 1
                return errSecSuccess
            }
        )

        let store = KeychainStore(service: testService, operations: operations)
        XCTAssertTrue(store.saveKey("  updated-key  ", account: testAccount))
        XCTAssertEqual(addCalls, 0)
        XCTAssertEqual(deleteCalls, 0)
        XCTAssertEqual(capturedMatch?[kSecAttrService as String] as? String, testService)
        XCTAssertEqual(capturedMatch?[kSecAttrAccount as String] as? String, testAccount)
        XCTAssertEqual(capturedUpdate?[kSecValueData as String] as? Data, Data("updated-key".utf8))
        XCTAssertEqual(
            capturedUpdate?[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
    }

    func testSaveKeySetsDeviceOnlyAccessibilityOnAddWhenItemNotFound() {
        var capturedAdd: [String: Any]?
        var deleteCalls = 0

        let operations = KeychainStore.Operations(
            copyMatching: { _ in (errSecItemNotFound, nil) },
            update: { _, _ in errSecItemNotFound },
            add: { query in
                capturedAdd = query
                return errSecSuccess
            },
            delete: { _ in
                deleteCalls += 1
                return errSecSuccess
            }
        )

        let store = KeychainStore(service: testService, operations: operations)
        XCTAssertTrue(store.saveKey("brand-new-key", account: testAccount))
        XCTAssertEqual(deleteCalls, 0)
        XCTAssertEqual(capturedAdd?[kSecAttrService as String] as? String, testService)
        XCTAssertEqual(capturedAdd?[kSecAttrAccount as String] as? String, testAccount)
        XCTAssertEqual(capturedAdd?[kSecValueData as String] as? Data, Data("brand-new-key".utf8))
        XCTAssertEqual(
            capturedAdd?[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
    }

    func testSaveKeyFallsBackToDeleteAndAddOnAttributeUpdateError() {
        var callOrder: [String] = []
        var addedQueries: [[String: Any]] = []

        let operations = KeychainStore.Operations(
            copyMatching: { _ in
                callOrder.append("copyMatching")
                return (errSecSuccess, Data("legacy-key".utf8))
            },
            update: { _, _ in
                callOrder.append("update")
                return errSecReadOnlyAttr
            },
            add: { query in
                callOrder.append("add")
                addedQueries.append(query)
                return errSecSuccess
            },
            delete: { _ in
                callOrder.append("delete")
                return errSecSuccess
            }
        )

        let store = KeychainStore(service: testService, operations: operations)
        XCTAssertTrue(store.saveKey("tightened-key", account: testAccount))
        XCTAssertEqual(callOrder, ["update", "copyMatching", "delete", "add"])
        XCTAssertEqual(addedQueries.count, 1)
        XCTAssertEqual(addedQueries.first?[kSecValueData as String] as? Data, Data("tightened-key".utf8))
        XCTAssertEqual(
            addedQueries.first?[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
    }

    func testSaveKeyRestoresPreviousKeyIfFallbackAddFails() {
        var addedQueries: [[String: Any]] = []

        let operations = KeychainStore.Operations(
            copyMatching: { _ in (errSecSuccess, Data("existing-key".utf8)) },
            update: { _, _ in errSecParam },
            add: { query in
                addedQueries.append(query)
                return addedQueries.count == 1 ? errSecParam : errSecSuccess
            },
            delete: { _ in errSecSuccess }
        )

        let store = KeychainStore(service: testService, operations: operations)
        XCTAssertFalse(store.saveKey("new-key", account: testAccount))
        XCTAssertEqual(addedQueries.count, 2)
        XCTAssertEqual(addedQueries[0][kSecValueData as String] as? Data, Data("new-key".utf8))
        XCTAssertEqual(
            addedQueries[0][kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )
        XCTAssertEqual(addedQueries[1][kSecValueData as String] as? Data, Data("existing-key".utf8))
        XCTAssertNil(addedQueries[1][kSecAttrAccessible as String])
    }

    func testSaveKeyDoesNotDeleteOnNonAttributeUpdateError() {
        var deleteCalls = 0
        var addCalls = 0

        let operations = KeychainStore.Operations(
            copyMatching: { _ in (errSecSuccess, Data("existing-key".utf8)) },
            update: { _, _ in errSecAuthFailed },
            add: { _ in
                addCalls += 1
                return errSecSuccess
            },
            delete: { _ in
                deleteCalls += 1
                return errSecSuccess
            }
        )

        let store = KeychainStore(service: testService, operations: operations)
        XCTAssertFalse(store.saveKey("new-key", account: testAccount))
        XCTAssertEqual(deleteCalls, 0)
        XCTAssertEqual(addCalls, 0)
    }

    func testSaveKeyRejectsBlankValuesWithoutTouchingKeychain() {
        var anyCall = false

        let operations = KeychainStore.Operations(
            copyMatching: { _ in
                anyCall = true
                return (errSecItemNotFound, nil)
            },
            update: { _, _ in
                anyCall = true
                return errSecSuccess
            },
            add: { _ in
                anyCall = true
                return errSecSuccess
            },
            delete: { _ in
                anyCall = true
                return errSecSuccess
            }
        )

        let store = KeychainStore(service: testService, operations: operations)
        XCTAssertFalse(store.saveKey("   \n\t  ", account: testAccount))
        XCTAssertFalse(anyCall)
    }
}
