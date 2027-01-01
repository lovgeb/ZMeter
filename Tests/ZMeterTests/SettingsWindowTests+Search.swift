import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension SettingsWindowTests {
    func testSettingsSectionAnchorsCoverAllThreeTabs() {
        let generalAnchors = SettingsSectionAnchor.allCases.filter { $0.tab == .general }
        let menuBarAnchors = SettingsSectionAnchor.allCases.filter { $0.tab == .menuBar }
        let providerAnchors = SettingsSectionAnchor.allCases.filter { $0.tab == .providers }

        XCTAssertTrue(generalAnchors.contains(.general))
        XCTAssertTrue(generalAnchors.contains(.paceSchedule))
        XCTAssertTrue(generalAnchors.contains(.spendBudget))
        XCTAssertTrue(generalAnchors.contains(.keepAwake))
        XCTAssertTrue(generalAnchors.contains(.localAPI))
        XCTAssertTrue(generalAnchors.contains(.portablePreferences))

        XCTAssertTrue(menuBarAnchors.contains(.menuBar))
        XCTAssertTrue(menuBarAnchors.contains(.popoverHeader))
        XCTAssertTrue(menuBarAnchors.contains(.hiddenProviders))

        XCTAssertTrue(providerAnchors.contains(.keychainAccess))
        XCTAssertTrue(providerAnchors.contains(.providersAndKeys))
        XCTAssertTrue(providerAnchors.contains(.accountProfiles))
        XCTAssertTrue(providerAnchors.contains(.localRuntimes))
        XCTAssertTrue(providerAnchors.contains(.localExtensions))
        XCTAssertTrue(providerAnchors.contains(.customPricing))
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
