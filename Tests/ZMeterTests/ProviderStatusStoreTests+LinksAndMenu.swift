import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

@MainActor
extension ProviderStatusStoreTests {
    func testStatusPageURLPrefersCachedValidatedURLAndFallsBackToStaticCatalog() throws {
        let store = try makeStore()
        store.quotas = [makeQuota(provider: "Claude")]

        // Unfetched polled provider falls back to static catalog.
        XCTAssertEqual(
            store.statusPageURL(forProvider: "claude")?.absoluteString,
            "https://status.claude.com"
        )

        // Cached incident URL on the same host overrides static fallback.
        let incidentURL = try XCTUnwrap(URL(string: "https://status.claude.com/incidents/abc123"))
        let outage = ProviderServiceStatus(
            providerKey: "claude",
            severity: .partialOutage,
            incidentID: "abc123",
            summary: "Elevated errors",
            checkedAt: anchorDate,
            statusPageURL: incidentURL
        )
        store.applyProviderStatuses(["claude": outage])
        XCTAssertEqual(store.statusPageURL(forProvider: "claude"), incidentURL)

        // Disabling checks clears cached status but keeps static link available.
        store.setProviderStatusChecksEnabled(false)
        XCTAssertNil(store.providerStatus(forProvider: "claude"))
        XCTAssertEqual(
            store.statusPageURL(forProvider: "claude")?.absoluteString,
            "https://status.claude.com"
        )

        // Link-only providers resolve via static catalog; local-only and custom return nil.
        XCTAssertEqual(
            store.statusPageURL(forProvider: "openrouter")?.absoluteString,
            "https://status.openrouter.ai"
        )
        XCTAssertEqual(
            store.statusPageURL(forProvider: "z.ai")?.absoluteString,
            "https://status.z.ai"
        )
        XCTAssertNil(store.statusPageURL(forProvider: "cline"))
        XCTAssertNil(store.statusPageURL(forProvider: "my-custom-gateway"))
    }

    func testProviderStatusItemsCollectsActiveDetectedAndFallsBackToBuiltIns() throws {
        let store = try makeStore()

        // Empty store falls back to built-in catalog providers with status URLs.
        let fallbackItems = store.providerStatusItems(chinese: false)
        XCTAssertFalse(fallbackItems.isEmpty)
        XCTAssertTrue(fallbackItems.contains { $0.providerKey == "claude" && $0.supportsLivePolling })
        XCTAssertTrue(fallbackItems.contains { $0.providerKey == "z.ai" && !$0.supportsLivePolling })

        // Active quotas, subscriptions, detected agents, and added providers narrow the list.
        store.quotas = [makeQuota(provider: "Claude")]
        store.subscriptions = [
            "cursor": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-01-01")
            ]
        ]
        store.addProviderKey("openrouter")
        store.addProviderKey("cline")
        _ = store.addCustomProvider(displayName: "Local Relay")

        let items = store.providerStatusItems(chinese: false)
        let keys = items.map(\.providerKey)
        XCTAssertEqual(keys, ["claude", "cursor", "openrouter"])
        XCTAssertFalse(keys.contains("cline"))
        XCTAssertFalse(keys.contains("local-relay"))
    }

    func testProviderStatusSubmenuInContextMenuBindsProviderKeysAndLiveHealth() throws {
        let store = try makeStore()
        store.quotas = [makeQuota(provider: "Claude")]
        store.addProviderKey("openrouter")

        let url = try XCTUnwrap(URL(string: "https://status.claude.com"))
        let degraded = ProviderServiceStatus(
            providerKey: "claude",
            severity: .degraded,
            incidentID: "inc-42",
            summary: "Elevated latency",
            checkedAt: anchorDate,
            statusPageURL: url
        )
        store.applyProviderStatuses(["claude": degraded])

        let delegate = AppDelegate(store: store)
        let contextMenu = delegate.makeContextMenu()
        let statusMenuItem = try XCTUnwrap(
            contextMenu.items.first { $0.title == L("Provider Status") }
        )
        XCTAssertTrue(statusMenuItem.isEnabled)
        let submenu = try XCTUnwrap(statusMenuItem.submenu)
        XCTAssertEqual(submenu.items.count, 2)

        let claudeItem = try XCTUnwrap(submenu.items.first { ($0.representedObject as? String) == "claude" })
        XCTAssertTrue(claudeItem.isEnabled)
        XCTAssertNotNil(claudeItem.image)
        XCTAssertEqual(claudeItem.action, #selector(AppDelegate.openProviderStatusFromMenu(_:)))

        let openRouterItem = try XCTUnwrap(submenu.items.first { ($0.representedObject as? String) == "openrouter" })
        XCTAssertTrue(openRouterItem.isEnabled)
        XCTAssertNil(openRouterItem.image)
        XCTAssertEqual(openRouterItem.action, #selector(AppDelegate.openProviderStatusFromMenu(_:)))

        // Verify explicit English and Chinese submenu formatting.
        let itemsEN = store.providerStatusItems(chinese: false)
        let enRoot = AppDelegate.makeProviderStatusMenuItem(items: itemsEN, checksEnabled: true, chinese: false)
        XCTAssertEqual(enRoot.title, "Provider Status")
        let enSubmenu = try XCTUnwrap(enRoot.submenu)
        XCTAssertEqual(enSubmenu.items.first?.title, "Claude · Degraded")

        let disabledRoot = AppDelegate.makeProviderStatusMenuItem(items: itemsEN, checksEnabled: false, chinese: false)
        let disabledSubmenu = try XCTUnwrap(disabledRoot.submenu)
        XCTAssertEqual(disabledSubmenu.items.first?.title, "Claude")
        XCTAssertEqual(disabledSubmenu.items.first?.isEnabled, true)

        let itemsZH = store.providerStatusItems(chinese: true)
        let zhRoot = AppDelegate.makeProviderStatusMenuItem(items: itemsZH, checksEnabled: true, chinese: true)
        XCTAssertEqual(zhRoot.title, "服务商状态")
        let zhSubmenu = try XCTUnwrap(zhRoot.submenu)
        XCTAssertEqual(zhSubmenu.items.first?.title, "Claude · 性能下降")
    }

    func testHealthDotTooltipsCoverDisabledUnfetchedOperationalAndIncidentStates() throws {
        let url = try XCTUnwrap(URL(string: "https://status.claude.com"))
        let operational = ProviderServiceStatus(
            providerKey: "claude",
            severity: .operational,
            incidentID: nil,
            summary: "All Systems Operational",
            checkedAt: anchorDate,
            statusPageURL: url
        )
        let outage = ProviderServiceStatus(
            providerKey: "claude",
            severity: .majorOutage,
            incidentID: "inc-1",
            summary: "API down",
            checkedAt: anchorDate,
            statusPageURL: url
        )

        let tip = ProviderStatusPresentation.healthTooltip
        XCTAssertEqual(tip("Claude", outage, false, false), "Claude · Status checks disabled")
        XCTAssertEqual(tip("Claude", nil, true, false), "Claude · Status not checked yet")
        XCTAssertEqual(tip("Claude", operational, true, false), "Claude · Operational")
        XCTAssertEqual(tip("Claude", outage, true, false), "Claude · Major outage — API down")
        XCTAssertEqual(tip("Claude", nil, true, true), "Claude · 尚未检查状态")
        XCTAssertEqual(tip("Claude", outage, false, true), "Claude · 状态检查已关闭")
    }
}
