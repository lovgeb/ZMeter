import AppKit
import Foundation
import SwiftUI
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

    func testSettingsSearchMatchesRecentControlsInEnglishAndChinese() {
        let enCases: [(String, SettingsSectionAnchor)] = [
            ("proxy", .general), ("socks5", .general), ("low power", .general),
            ("battery", .general), ("fx", .general), ("exchange rate", .general),
            ("status colors", .menuBar), ("high contrast", .menuBar),
            ("env var", .providersAndKeys), ("quota endpoint", .providersAndKeys),
            ("json", .providersAndKeys)
        ]
        for (query, expected) in enCases {
            let results = SettingsSearchIndex.search(query: query, chinese: false)
            XCTAssertEqual(results.first?.anchor, expected, "EN mismatch for '\(query)'")
        }
        let zhCases: [(String, SettingsSectionAnchor)] = [
            ("代理", .general), ("低电量", .general), ("汇率", .general),
            ("状态颜色", .menuBar), ("高对比度", .menuBar),
            ("环境变量", .providersAndKeys), ("额度端点", .providersAndKeys)
        ]
        for (query, expected) in zhCases {
            let results = SettingsSearchIndex.search(query: query, chinese: true)
            XCTAssertEqual(results.first?.anchor, expected, "ZH mismatch for '\(query)'")
        }
    }

    func testSettingsSearchSectionRowsUseTitleCaseAndNonDuplicateSubtitles() {
        let enSections = SettingsSearchIndex.staticIndex(chinese: false).sectionEntriesWithHidden
        let zhSections = SettingsSearchIndex.staticIndex(chinese: true).sectionEntriesWithHidden
        XCTAssertEqual(enSections.count, zhSections.count)
        for (enEntry, zhEntry) in zip(enSections, zhSections) {
            XCTAssertNotEqual(enEntry.title, enEntry.title.uppercased(), "ALL-CAPS title: \(enEntry.title)")
            let enSub = enEntry.subtitle ?? ""
            let zhSub = zhEntry.subtitle ?? ""
            XCTAssertFalse(enSub.isEmpty)
            XCTAssertFalse(zhSub.isEmpty)
            XCTAssertNotEqual(enSub, enEntry.tab.title(chinese: false))
            XCTAssertNotEqual(zhSub, zhEntry.tab.title(chinese: true))
            XCTAssertNotEqual(enEntry.title, zhEntry.title)
            XCTAssertNotEqual(enSub, zhSub)
        }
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

    func testSettingsSearchCachedMatchesUncachedAcrossLanguagesAndDynamicInputs() {
        let (customProviders, detectedQuotas) = makeSearchParityFixtures()
        let queries = [
            "mcp", "claude", "glm", "agy", "lms", "hidden", "隐藏",
            "cafe ai", "acme", "acme-cloud", "custom", "menu bar",
            "状态栏", "providers", "服务商", "a", "   "
        ]

        for chinese in [false, true] {
            let staticIndex = SettingsSearchIndex.staticIndex(chinese: chinese)
            XCTAssertEqual(staticIndex.sectionEntriesWithoutHidden.count, 14)
            XCTAssertEqual(staticIndex.sectionEntriesWithHidden.count, 15)
            XCTAssertEqual(staticIndex.sectionEntriesWithHidden[6].anchor, .hiddenProviders)

            for hasHiddenProviders in [false, true] {
                for query in queries {
                    let cached = SettingsSearchIndex.search(
                        query: query,
                        customProviders: customProviders,
                        detectedQuotas: detectedQuotas,
                        hasHiddenProviders: hasHiddenProviders,
                        chinese: chinese
                    )
                    let uncached = SettingsSearchIndex.uncachedSearch(
                        query: query,
                        customProviders: customProviders,
                        detectedQuotas: detectedQuotas,
                        hasHiddenProviders: hasHiddenProviders,
                        chinese: chinese
                    )
                    XCTAssertEqual(
                        cached,
                        uncached,
                        "Parity mismatch for query='\(query)' chinese=\(chinese) hidden=\(hasHiddenProviders)"
                    )
                }
            }
        }
    }

    func testSettingsSearchBuildsStaticIndexAtMostOncePerLanguage() {
        let custom = [CustomProviderEntry(key: "acme-ai", displayName: "Acme AI")]
        let detected = [
            makeSearchTestQuota(provider: "Z.ai", canonicalKey: "z.ai", accountKey: "z.ai", remaining: 65),
            makeSearchTestQuota(provider: "Nova", canonicalKey: "nova-cloud", accountKey: "nova-cloud", remaining: 50)
        ]

        for chinese in [false, true] {
            _ = SettingsSearchIndex.search(query: "claude", chinese: chinese)
            let initialCount = SettingsSearchIndex.staticIndexBuildCount(chinese: chinese)
            XCTAssertEqual(initialCount, 1)

            for iteration in 0 ..< 12 {
                _ = SettingsSearchIndex.search(
                    query: iteration.isMultiple(of: 2) ? "mcp" : "acme",
                    customProviders: custom,
                    detectedQuotas: detected,
                    hasHiddenProviders: iteration.isMultiple(of: 3),
                    chinese: chinese
                )
            }
            XCTAssertEqual(SettingsSearchIndex.staticIndexBuildCount(chinese: chinese), 1)
        }
    }

    @MainActor
    func testQuotaSettingsSearchSkipsReevaluationOnUnrelatedStoreUpdates() throws {
        _ = NSApplication.shared
        let suiteName = "com.zmeter.tests.settings.search.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let defaults = UserDefaults(suiteName: suiteName) ?? UserDefaults()
        let store = Store(defaults: defaults)
        store.quotas = makeSearchIsolationQuotas(zaiRemaining: 72, acmeRemaining: 80)

        var searchEvaluations = 0
        let host = NSHostingView(
            rootView: QuotaSettingsView(
                selectedTab: .general,
                searchQuery: "claude",
                onSearchEvaluation: { searchEvaluations += 1 }
            )
            .environmentObjects(from: store)
        )
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 600)
        drainSearchTestMainLoop(host: host)

        let baseline = searchEvaluations
        XCTAssertGreaterThan(baseline, 0)

        try applyUnrelatedSearchStoreUpdates(to: store)
        drainSearchTestMainLoop(host: host)
        XCTAssertEqual(searchEvaluations, baseline)

        store.quotaSettings.hiddenProviderKeys = ["claude"]
        drainSearchTestMainLoop(host: host)
        XCTAssertGreaterThan(searchEvaluations, baseline)

        let afterHidden = searchEvaluations
        store.quotaSettings.customProviders = [CustomProviderEntry(key: "nova-ai", displayName: "Nova AI")]
        drainSearchTestMainLoop(host: host)
        XCTAssertGreaterThan(searchEvaluations, afterHidden)
    }

    func testSettingsSearchCachedPerformanceBenchmark() {
        let customProviders = [CustomProviderEntry(key: "acme-ai", displayName: "Café AI")]
        let detectedQuotas = [
            makeSearchTestQuota(provider: "Z.ai", canonicalKey: "z.ai", accountKey: "z.ai", remaining: 72),
            makeSearchTestQuota(provider: "Claude", canonicalKey: "claude", accountKey: "claude", remaining: 60),
            makeSearchTestQuota(
                provider: "Acme Cloud",
                canonicalKey: "acme-cloud",
                accountKey: "acme-cloud:team",
                remaining: 80
            )
        ]
        let queries = ["claude", "mcp", "glm", "keep awake", "acme", "状态栏"]
        let iterations = 500
        let clock = ContinuousClock()

        let baselineDuration = clock.measure {
            for idx in 0 ..< iterations {
                _ = SettingsSearchIndex.uncachedSearch(
                    query: queries[idx % queries.count],
                    customProviders: customProviders,
                    detectedQuotas: detectedQuotas,
                    hasHiddenProviders: idx.isMultiple(of: 2),
                    chinese: idx.isMultiple(of: 6)
                )
            }
        }

        _ = SettingsSearchIndex.search(query: "claude", chinese: false)
        _ = SettingsSearchIndex.search(query: "状态栏", chinese: true)

        let cachedDuration = clock.measure {
            for idx in 0 ..< iterations {
                _ = SettingsSearchIndex.search(
                    query: queries[idx % queries.count],
                    customProviders: customProviders,
                    detectedQuotas: detectedQuotas,
                    hasHiddenProviders: idx.isMultiple(of: 2),
                    chinese: idx.isMultiple(of: 6)
                )
            }
        }

        XCTAssertLessThan(
            cachedDuration,
            baselineDuration,
            "Cached (\(cachedDuration)) should beat uncached (\(baselineDuration)) over \(iterations) calls"
        )
    }
}

private extension SettingsWindowTests {
    func makeSearchParityFixtures() -> ([CustomProviderEntry], [ProviderQuota]) {
        let customProviders = [
            CustomProviderEntry(key: "acme-ai", displayName: "Café AI"),
            CustomProviderEntry(key: "acme-ai", displayName: "Duplicate Ignored"),
            CustomProviderEntry(key: "claude", displayName: "Catalog Collision")
        ]
        let detectedQuotas = [
            makeSearchTestQuota(provider: "Z.ai", canonicalKey: "z.ai", accountKey: "z.ai", remaining: 72),
            makeSearchTestQuota(
                provider: "Acme Cloud",
                canonicalKey: "acme-cloud",
                accountKey: "acme-cloud:team",
                remaining: 80
            ),
            makeSearchTestQuota(
                provider: "Acme Duplicate",
                canonicalKey: "acme-cloud",
                accountKey: "acme-cloud:other",
                remaining: 40
            ),
            makeSearchTestQuota(
                provider: "Custom Collision",
                canonicalKey: "acme-ai",
                accountKey: "acme-ai:work",
                remaining: 55
            )
        ]
        return (customProviders, detectedQuotas)
    }

    func makeSearchIsolationQuotas(zaiRemaining: Double, acmeRemaining: Double) -> [ProviderQuota] {
        [
            makeSearchTestQuota(provider: "Z.ai", canonicalKey: "z.ai", accountKey: "z.ai", remaining: zaiRemaining),
            makeSearchTestQuota(
                provider: "Acme Cloud",
                canonicalKey: "acme-cloud",
                accountKey: "acme-cloud:team",
                remaining: acmeRemaining
            )
        ]
    }

    @MainActor
    func applyUnrelatedSearchStoreUpdates(to store: Store) throws {
        let statusURL = try XCTUnwrap(URL(string: "https://status.example.com"))
        let timestamp = Date(timeIntervalSince1970: 1_765_001_000)
        store.isQuotaRefreshing = true
        store.isQuotaRefreshing = false
        store.lastSuccessfulQuotaFetch = timestamp
        store.quotaHealth = QuotaHealthState(isStale: true)
        store.providerStatuses = [
            "claude": ProviderServiceStatus(
                providerKey: "claude",
                severity: .degraded,
                summary: "Elevated latency",
                checkedAt: timestamp,
                statusPageURL: statusURL
            )
        ]
        store.quotas = makeSearchIsolationQuotas(zaiRemaining: 51, acmeRemaining: 45)
        store.settingsAPIKeyInput = "sk-unrelated-draft"
    }

    func makeSearchTestQuota(
        provider: String,
        canonicalKey: String,
        accountKey: String,
        remaining: Double
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            accountKey: accountKey,
            plan: "Pro",
            sessionRemainingPercent: remaining,
            sessionResetsAt: nil,
            weeklyRemainingPercent: remaining,
            weeklyResetsAt: nil,
            metrics: []
        )
    }

    @MainActor
    func drainSearchTestMainLoop(host: NSView) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        host.layoutSubtreeIfNeeded()
    }
}
