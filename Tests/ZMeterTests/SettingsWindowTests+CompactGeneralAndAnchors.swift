import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SettingsWindowAnchorTests: XCTestCase {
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
        let name = "com.zmeter.tests.settings.anchors.\(UUID().uuidString)"
        suiteName = name
        let defaults = UserDefaults(suiteName: name) ?? UserDefaults()
        return Store(defaults: defaults)
    }

    @MainActor
    func testOpenSettingsSectionAnchorDeepLinksAndResetsCleanly() {
        let store = makeIsolatedStore()

        store.openSettings(tab: .general, section: .keepAwake)
        XCTAssertTrue(store.isShowingSettings)
        XCTAssertEqual(store.selectedSettingsTab, .general)
        XCTAssertEqual(store.pendingSettingsSectionAnchor, .keepAwake)
        XCTAssertEqual(
            DashboardView.resolveSettingsScrollTarget(
                isShowingSettings: store.isShowingSettings,
                pendingAnchor: store.pendingSettingsSectionAnchor
            ),
            .section(.keepAwake)
        )

        XCTAssertEqual(store.consumePendingSettingsSectionAnchor(), .keepAwake)
        XCTAssertNil(store.consumePendingSettingsSectionAnchor())
        XCTAssertEqual(
            DashboardView.resolveSettingsScrollTarget(
                isShowingSettings: store.isShowingSettings,
                pendingAnchor: store.pendingSettingsSectionAnchor
            ),
            .top
        )

        store.openSettings(tab: .providers)
        XCTAssertEqual(store.selectedSettingsTab, .providers)
        XCTAssertNil(store.pendingSettingsSectionAnchor)

        store.openSettings(section: .keepAwake)
        XCTAssertEqual(store.selectedSettingsTab, .general)
        XCTAssertEqual(store.pendingSettingsSectionAnchor, .keepAwake)

        store.openSettings(section: .localRuntimes)
        XCTAssertEqual(store.selectedSettingsTab, .providers)
        XCTAssertEqual(store.pendingSettingsSectionAnchor, .localRuntimes)
        XCTAssertEqual(
            DashboardView.resolveSettingsScrollTarget(
                isShowingSettings: store.isShowingSettings,
                pendingAnchor: store.pendingSettingsSectionAnchor
            ),
            .section(.localRuntimes)
        )

        store.closeSettings()
        XCTAssertFalse(store.isShowingSettings)
        XCTAssertNil(store.pendingSettingsSectionAnchor)
        XCTAssertEqual(
            DashboardView.resolveSettingsScrollTarget(
                isShowingSettings: false,
                pendingAnchor: .keepAwake
            ),
            .top
        )
    }

    @MainActor
    func testAppDelegateOpenKeepAwakeSettingsTargetsKeepAwakeAnchor() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})

        delegate.openSettings(tab: .providers)
        XCTAssertEqual(store.selectedSettingsTab, .providers)
        XCTAssertNil(store.pendingSettingsSectionAnchor)

        delegate.openKeepAwakeSettings()
        XCTAssertTrue(store.isShowingSettings)
        XCTAssertEqual(store.selectedSettingsTab, .general)
        XCTAssertEqual(store.pendingSettingsSectionAnchor, .keepAwake)

        delegate.openSettings(tab: .menuBar)
        XCTAssertEqual(store.selectedSettingsTab, .menuBar)
        XCTAssertNil(store.pendingSettingsSectionAnchor)
    }

    @MainActor
    func testLocalAPISettingsSectionCollapsesWhenDisabled() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()

        store.quotaSettings.localAPIEnabled = false
        let collapsedHost = NSHostingView(
            rootView: LocalAPISettingsSection()
                .environmentObjects(from: store)
                .frame(width: ZMetrics.popoverWidth)
        )
        collapsedHost.layoutSubtreeIfNeeded()
        let collapsedHeight = collapsedHost.fittingSize.height

        store.quotaSettings.localAPIEnabled = true
        let expandedHost = NSHostingView(
            rootView: LocalAPISettingsSection()
                .environmentObjects(from: store)
                .frame(width: ZMetrics.popoverWidth)
        )
        expandedHost.layoutSubtreeIfNeeded()
        let expandedHeight = expandedHost.fittingSize.height

        XCTAssertGreaterThan(collapsedHeight, 0)
        XCTAssertLessThan(
            collapsedHeight,
            expandedHeight,
            "Disabled LocalAPISettingsSection should collapse below its expanded height"
        )
    }

    @MainActor
    func testDiagnosticsFooterRendersInProvidersTabInsteadOfGeneral() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()

        func measureHeight(tab: SettingsTab) -> CGFloat {
            let host = NSHostingView(
                rootView: QuotaSettingsView(selectedTab: tab)
                    .environmentObjects(from: store)
                    .frame(width: ZMetrics.popoverWidth)
            )
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }

        let cleanGeneralHeight = measureHeight(tab: .general)
        let cleanProvidersHeight = measureHeight(tab: .providers)

        let failure = SourceHealth(
            source: .tokscale,
            status: .failed,
            timestamp: Date(),
            errorCategory: .timeout,
            exitCode: -1,
            message: "timed out"
        )
        store.quotaHealth = QuotaHealthState(sources: [failure], isStale: true, isDismissed: false)
        store.unavailableQuotaProviders = ["Kimi", "MiniMax"]

        let degradedGeneralHeight = measureHeight(tab: .general)
        let degradedProvidersHeight = measureHeight(tab: .providers)

        XCTAssertEqual(
            cleanGeneralHeight,
            degradedGeneralHeight,
            accuracy: 1,
            "General tab height should not grow when provider diagnostics are present"
        )
        XCTAssertGreaterThan(
            degradedProvidersHeight,
            cleanProvidersHeight,
            "Providers tab should display quota health failures and unavailable CLI diagnostics"
        )
    }

    @MainActor
    func testAdvancedTabCollapsibleCardsCompactByDefaultAndExpandOnActiveState() {
        _ = NSApplication.shared
        let store = makeIsolatedStore()

        XCTAssertEqual(LocalExtensionsSectionView.collapsedSummaryTitle(count: 0, chinese: false), "0 extensions")
        XCTAssertEqual(LocalExtensionsSectionView.collapsedSummaryTitle(count: 1, chinese: false), "1 extension")
        XCTAssertEqual(LocalExtensionsSectionView.collapsedSummaryTitle(count: 2, chinese: false), "2 extensions")
        XCTAssertEqual(LocalExtensionsSectionView.collapsedSummaryTitle(count: 0, chinese: true), "0 个扩展")

        XCTAssertEqual(
            CustomPricingSectionView.collapsedSummaryTitle(for: .missing, chinese: false),
            "Default pricing"
        )
        XCTAssertEqual(
            CustomPricingSectionView.collapsedSummaryTitle(for: .missing, chinese: true),
            "默认定价"
        )
        XCTAssertEqual(
            CustomPricingSectionView.collapsedSummaryTitle(for: .loaded(count: 2, skippedCount: 0), chinese: false),
            "2 overrides"
        )
        XCTAssertEqual(
            CustomPricingSectionView.collapsedSummaryTitle(for: .invalid("bad json"), chinese: false),
            "Fallback"
        )

        func measureAdvancedHeight() -> CGFloat {
            let host = NSHostingView(
                rootView: QuotaSettingsView(selectedTab: .advanced)
                    .environmentObjects(from: store)
                    .frame(width: ZMetrics.popoverWidth)
            )
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }

        let collapsedAdvancedHeight = measureAdvancedHeight()
        XCTAssertGreaterThan(collapsedAdvancedHeight, 0)

        store.quotaSettings.localAPIEnabled = true
        let activeLocalAPIHeight = measureAdvancedHeight()
        XCTAssertGreaterThan(
            activeLocalAPIHeight,
            collapsedAdvancedHeight,
            "Enabling Local API should auto-expand its card in Advanced"
        )

        store.quotaSettings.localAPIEnabled = false
        store.setExtensionSecretDraft("draft-secret", extensionID: "acme", secretID: "token")
        let draftExtensionHeight = measureAdvancedHeight()
        XCTAssertGreaterThan(
            draftExtensionHeight,
            collapsedAdvancedHeight,
            "Unsaved extension secret draft should auto-expand Local Extensions in Advanced"
        )
    }
}
