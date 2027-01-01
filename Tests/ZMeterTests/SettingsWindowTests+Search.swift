import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

extension SettingsWindowTests {
    func testWidgetDeepLinkAdvancedTabConstructionAndParsing() throws {
        let advancedSettingsURL = try XCTUnwrap(WidgetDeepLink.settingsURL(tab: .advanced))
        XCTAssertEqual(advancedSettingsURL.absoluteString, "zmeter://settings/advanced")
        XCTAssertEqual(WidgetDeepLink.parse(advancedSettingsURL), .settings(tab: .advanced))

        let cases: [(String, WidgetDeepLink?)] = [
            ("zmeter://settings/advanced", .settings(tab: .advanced)),
            ("zmeter://settings?tab=advanced", .settings(tab: .advanced)),
            ("zmeter://settings/developer", .settings(tab: .advanced)),
            ("zmeter://settings?tab=dev", .settings(tab: .advanced))
        ]
        for (raw, expected) in cases {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(WidgetDeepLink.parse(url), expected, "Route mismatch for \(raw)")
        }
    }

    func testSettingsSectionAnchorsCoverAllFourTabs() {
        let generalAnchors = SettingsSectionAnchor.allCases.filter { $0.tab == .general }
        let menuBarAnchors = SettingsSectionAnchor.allCases.filter { $0.tab == .menuBar }
        let providerAnchors = SettingsSectionAnchor.allCases.filter { $0.tab == .providers }
        let advancedAnchors = SettingsSectionAnchor.allCases.filter { $0.tab == .advanced }

        XCTAssertEqual(Set(generalAnchors), [.general, .paceSchedule, .spendBudget, .keepAwake])

        XCTAssertTrue(menuBarAnchors.contains(.menuBar))
        XCTAssertTrue(menuBarAnchors.contains(.popoverHeader))
        XCTAssertTrue(menuBarAnchors.contains(.hiddenProviders))

        XCTAssertEqual(Set(providerAnchors), [.keychainAccess, .providersAndKeys, .accountProfiles, .localRuntimes])

        XCTAssertEqual(
            Set(advancedAnchors),
            [.localAPI, .portablePreferences, .localExtensions, .customPricing]
        )
    }

    func testSettingsSearchMatchesAdvancedSections() {
        let mcpResults = SettingsSearchIndex.search(query: "mcp", chinese: false)
        XCTAssertEqual(mcpResults.first?.anchor, .localAPI)
        XCTAssertEqual(mcpResults.first?.tab, .advanced)

        let portableResults = SettingsSearchIndex.search(query: "portable preferences", chinese: false)
        XCTAssertEqual(portableResults.first?.anchor, .portablePreferences)
        XCTAssertEqual(portableResults.first?.tab, .advanced)

        let extResults = SettingsSearchIndex.search(query: "local extensions", chinese: false)
        XCTAssertEqual(extResults.first?.anchor, .localExtensions)
        XCTAssertEqual(extResults.first?.tab, .advanced)

        let pricingResults = SettingsSearchIndex.search(query: "custom pricing", chinese: false)
        XCTAssertEqual(pricingResults.first?.anchor, .customPricing)
        XCTAssertEqual(pricingResults.first?.tab, .advanced)
    }

    func testSettingsSearchMatchesTabsSectionsProvidersIDsAndAliasesIgnoringCaseAndAccents() {
        // Accent-insensitive and case-insensitive provider match ("Claudé" -> Claude).
        let claudeResults = SettingsSearchIndex.search(query: "  Claudé  ", chinese: false)
        XCTAssertTrue(claudeResults.contains { $0.providerKey == "claude" && $0.anchor == .providersAndKeys })

        // CLI alias match ("glm" -> z.ai, "agy" -> google-one, "lms" -> lmstudio under localRuntimes).
        let glmResults = SettingsSearchIndex.search(query: "GLM", chinese: false)
        XCTAssertTrue(glmResults.contains { $0.providerKey == "z.ai" && $0.anchor == .providersAndKeys })

        let agyResults = SettingsSearchIndex.search(query: "agy", chinese: false)
        XCTAssertTrue(agyResults.contains { $0.providerKey == "google-one" && $0.anchor == .providersAndKeys })

        let lmsResults = SettingsSearchIndex.search(query: "lms", chinese: false)
        XCTAssertTrue(lmsResults.contains { $0.anchor == .localRuntimes && $0.tab == .providers })

        // Section & tab title match with accents ("KÉEP AWAKÉ" -> .keepAwake, "Méñü Bär" -> .menuBar).
        let keepAwakeResults = SettingsSearchIndex.search(query: "KÉEP AWAKÉ", chinese: false)
        XCTAssertEqual(keepAwakeResults.first?.anchor, .keepAwake)
        XCTAssertEqual(keepAwakeResults.first?.tab, .general)

        let menuBarResults = SettingsSearchIndex.search(query: "Méñü Bär", chinese: false)
        XCTAssertEqual(menuBarResults.first?.anchor, .menuBar)
        XCTAssertEqual(menuBarResults.first?.tab, .menuBar)

        // Cycle Provider keyword finds General card.
        let cycleResults = SettingsSearchIndex.search(query: "cycle provider", chinese: false)
        XCTAssertTrue(cycleResults.contains { $0.anchor == .general && $0.tab == .general })

        // Custom provider indexed.
        let custom = [CustomProviderEntry(key: "acme-ai", displayName: "Café AI")]
        let customResults = SettingsSearchIndex.search(query: "cafe ai", customProviders: custom, chinese: false)
        XCTAssertTrue(customResults.contains { $0.providerKey == "acme-ai" && $0.anchor == .providersAndKeys })

        // Empty/whitespace query returns no results.
        XCTAssertTrue(SettingsSearchIndex.search(query: "   ", chinese: false).isEmpty)
    }

    func testSettingsSearchAndCycleProviderLocalizationKeys() {
        let keys = [
            "Cycle Provider",
            "Switch menu bar provider without activating app",
            "Search settings…",
            "No matching settings",
            "Try searching by tab, section, provider name, or CLI alias"
        ]
        for key in keys {
            XCTAssertFalse(L(key, chinese: false).isEmpty)
            XCTAssertNotEqual(L(key, chinese: false), L(key, chinese: true))
        }
    }
}
