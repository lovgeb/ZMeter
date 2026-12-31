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

        // Empty store falls back to built-in catalog links with supportsLivePolling == false (no gray dots).
        let fallbackItems = store.providerStatusItems(chinese: false)
        XCTAssertFalse(fallbackItems.isEmpty)
        XCTAssertTrue(fallbackItems.allSatisfy { !$0.supportsLivePolling && $0.status == nil })
        XCTAssertTrue(fallbackItems.contains { $0.providerKey == "claude" && !$0.supportsLivePolling })
        XCTAssertTrue(fallbackItems.contains { $0.providerKey == "z.ai" && !$0.supportsLivePolling })

        let fallbackRoot = AppDelegate.makeProviderStatusMenuItem(
            items: fallbackItems,
            checksEnabled: true,
            chinese: false
        )
        let fallbackSubmenu = try XCTUnwrap(fallbackRoot.submenu)
        let fallbackProviderItems = fallbackSubmenu.items.filter { $0.representedObject is String }
        XCTAssertEqual(fallbackProviderItems.count, fallbackItems.count)
        XCTAssertTrue(fallbackProviderItems.allSatisfy { $0.image == nil })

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
        XCTAssertTrue(items.first { $0.providerKey == "claude" }?.supportsLivePolling == true)
        XCTAssertTrue(items.first { $0.providerKey == "cursor" }?.supportsLivePolling == true)
        XCTAssertTrue(items.first { $0.providerKey == "openrouter" }?.supportsLivePolling == false)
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

        let claudeItem = try XCTUnwrap(submenu.items.first { ($0.representedObject as? String) == "claude" })
        XCTAssertTrue(claudeItem.isEnabled)
        XCTAssertNotNil(claudeItem.image)
        XCTAssertEqual(claudeItem.action, #selector(AppDelegate.openProviderStatusFromMenu(_:)))

        let openRouterItem = try XCTUnwrap(submenu.items.first { ($0.representedObject as? String) == "openrouter" })
        XCTAssertTrue(openRouterItem.isEnabled)
        XCTAssertNil(openRouterItem.image)
        XCTAssertEqual(openRouterItem.action, #selector(AppDelegate.openProviderStatusFromMenu(_:)))

        let checkNowItem = try XCTUnwrap(
            submenu.items.first { $0.action == #selector(AppDelegate.checkProviderStatusesFromMenu) }
        )
        XCTAssertTrue(checkNowItem.isEnabled)
        XCTAssertEqual(checkNowItem.title, L("Check Now"))

        // Verify explicit English and Chinese submenu formatting and Check Now visibility.
        let itemsEN = store.providerStatusItems(chinese: false)
        let enRoot = AppDelegate.makeProviderStatusMenuItem(items: itemsEN, checksEnabled: true, chinese: false)
        XCTAssertEqual(enRoot.title, "Provider Status")
        let enSubmenu = try XCTUnwrap(enRoot.submenu)
        XCTAssertEqual(enSubmenu.items.first?.title, "Claude · Degraded")
        XCTAssertEqual(enSubmenu.items.last?.title, "Check Now")

        let disabledRoot = AppDelegate.makeProviderStatusMenuItem(items: itemsEN, checksEnabled: false, chinese: false)
        let disabledSubmenu = try XCTUnwrap(disabledRoot.submenu)
        XCTAssertEqual(disabledSubmenu.items.first?.title, "Claude")
        XCTAssertEqual(disabledSubmenu.items.first?.isEnabled, true)
        XCTAssertFalse(disabledSubmenu.items.contains { $0.title == "Check Now" })

        let itemsZH = store.providerStatusItems(chinese: true)
        let zhRoot = AppDelegate.makeProviderStatusMenuItem(items: itemsZH, checksEnabled: true, chinese: true)
        XCTAssertEqual(zhRoot.title, "服务商状态")
        let zhSubmenu = try XCTUnwrap(zhRoot.submenu)
        XCTAssertEqual(zhSubmenu.items.first?.title, "Claude · 性能下降")
        XCTAssertEqual(zhSubmenu.items.last?.title, "立即检查")
    }

    func testHealthDotTooltipsCoverDisabledUnfetchedUnavailableOperationalAndIncidentStates() throws {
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
        XCTAssertEqual(tip("Claude", outage, false, false, false), "Claude · Status checks disabled")
        XCTAssertEqual(tip("Claude", nil, true, false, false), "Claude · Status not checked yet")
        XCTAssertEqual(tip("Claude", nil, true, true, false), "Claude · Status check unavailable")
        XCTAssertEqual(tip("Claude", operational, true, false, false), "Claude · Operational")
        XCTAssertEqual(tip("Claude", outage, true, false, false), "Claude · Major outage — API down")
        XCTAssertEqual(tip("Claude", nil, true, false, true), "Claude · 尚未检查状态")
        XCTAssertEqual(tip("Claude", nil, true, true, true), "Claude · 状态检查不可用")
        XCTAssertEqual(tip("Claude", outage, false, false, true), "Claude · 状态检查已关闭")

        let failedSummary = ProviderStatusSummaryItem(
            providerKey: "claude",
            displayName: "Claude",
            status: nil,
            statusPageURL: url,
            supportsLivePolling: true,
            checkFailed: true
        )
        XCTAssertEqual(
            ProviderStatusPresentation.menuItemTooltip(for: failedSummary, checksEnabled: true, chinese: false),
            "Claude · Status check unavailable (status.claude.com)"
        )
    }
}
