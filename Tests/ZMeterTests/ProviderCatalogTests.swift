import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class ProviderCatalogTests: XCTestCase {
    private var suiteName: String?

    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            self.suiteName = nil
        }
        super.tearDown()
    }

    @MainActor
    private func makeIsolatedStore() -> Store {
        let name = "com.zmeter.tests.catalog.\(UUID().uuidString)"
        suiteName = name
        let defaults = UserDefaults(suiteName: name) ?? UserDefaults()
        return Store(defaults: defaults)
    }

    @MainActor
    func testProviderCatalogSearchCustomCreationAndLocalDetection() {
        XCTAssertTrue(ProviderCatalog.matches(ProviderCatalog.builtInEntries[0], query: "glm"))
        XCTAssertTrue(ProviderCatalog.matches(ProviderCatalog.builtInEntries[0], query: "智谱"))
        XCTAssertTrue(ProviderCatalog.matches(ProviderCatalog.builtInEntries[1], query: "antigravity"))
        XCTAssertFalse(ProviderCatalog.hasExactMatch(query: "My Private Gateway"))

        let asciiSlug = ProviderCatalog.slugKey(for: "My Private Gateway", existingKeys: [])
        XCTAssertEqual(asciiSlug, "my-private-gateway")
        let zhSlug = ProviderCatalog.slugKey(for: "我的中转网关", existingKeys: [])
        XCTAssertTrue(zhSlug.hasPrefix("custom-"))
        let dupSlug = ProviderCatalog.slugKey(for: "claude", existingKeys: ["claude"])
        XCTAssertTrue(dupSlug.hasPrefix("custom-"))

        let store = makeIsolatedStore()
        store.installedAgentInventory = InstalledAgentInventory(
            installedKnownIDs: ["claude", "codex"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: Date()
        )
        let detected = store.detectedCatalogProviderKeys()
        XCTAssertTrue(detected.contains("claude"))
        XCTAssertTrue(detected.contains("codex"))
        XCTAssertFalse(detected.contains("cursor"))

        store.addProviderKey("openrouter")
        XCTAssertTrue(store.quotaSettings.addedProviderKeys.contains("openrouter"))
        let custom = store.addCustomProvider(displayName: "My Private Gateway")
        XCTAssertNotNil(custom)
        XCTAssertEqual(store.providerDisplayName(for: custom?.key ?? ""), "My Private Gateway")

        store.removeAddedProviderKey("openrouter")
        XCTAssertFalse(store.quotaSettings.addedProviderKeys.contains("openrouter"))
        if let customKey = custom?.key {
            store.removeCustomProvider(key: customKey)
            XCTAssertTrue(store.quotaSettings.customProviders.isEmpty)
        }
    }
}
