import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class OnboardingChecklistTests: XCTestCase {
    private var suiteNames: [String] = []

    override func tearDown() {
        for name in suiteNames {
            UserDefaults.standard.removePersistentDomain(forName: name)
        }
        suiteNames.removeAll()
        super.tearDown()
    }

    @MainActor
    private func makeIsolatedDefaults() throws -> UserDefaults {
        let name = "com.zmeter.tests.onboarding.\(UUID().uuidString)"
        suiteNames.append(name)
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    @MainActor
    func testDismissOnboardingPersistsAcrossStoreInstancesAndCanReset() throws {
        let defaults = try makeIsolatedDefaults()
        let firstStore = Store(defaults: defaults)
        XCTAssertFalse(firstStore.isOnboardingDismissed)
        XCTAssertTrue(firstStore.shouldAutoOpenFirstRunOnboarding)

        firstStore.dismissOnboarding()
        XCTAssertTrue(firstStore.isOnboardingDismissed)
        XCTAssertFalse(firstStore.shouldAutoOpenFirstRunOnboarding)
        XCTAssertTrue(defaults.bool(forKey: Store.onboardingDismissedDefaultsKey))

        let relaunchedStore = Store(defaults: defaults)
        XCTAssertTrue(relaunchedStore.isOnboardingDismissed)
        XCTAssertFalse(relaunchedStore.shouldAutoOpenFirstRunOnboarding)

        relaunchedStore.resetOnboardingDismissal()
        XCTAssertFalse(relaunchedStore.isOnboardingDismissed)
        XCTAssertTrue(relaunchedStore.shouldAutoOpenFirstRunOnboarding)
        XCTAssertNil(defaults.object(forKey: Store.onboardingDismissedDefaultsKey))
    }

    @MainActor
    func testAutoOpenOnboardingRespectsSnapshotDismissalAndWindowFlag() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.isBinaryMissing = false
        store.snapshot = nil
        let delegate = AppDelegate(store: store)

        // First launch with tokscale installed and no snapshot auto-opens once.
        XCTAssertTrue(delegate.shouldAutoOpenOnboardingPopover(environment: [:]))

        // ZMETER_WINDOW=1 suppresses auto-open.
        XCTAssertFalse(delegate.shouldAutoOpenOnboardingPopover(environment: ["ZMETER_WINDOW": "1"]))

        // Receiving a snapshot suppresses auto-open.
        let emptyGraph = GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        store.snapshot = SnapshotBuilder.build(from: emptyGraph, now: Date())
        XCTAssertFalse(delegate.shouldAutoOpenOnboardingPopover(environment: [:]))

        // Clearing snapshot and dismissing onboarding suppresses auto-open.
        store.snapshot = nil
        store.dismissOnboarding()
        XCTAssertFalse(delegate.shouldAutoOpenOnboardingPopover(environment: [:]))
    }

    @MainActor
    func testOnboardingDetectedProvidersMarksConfiguredStatusAndOrdersUnconfiguredFirst() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.installedAgentInventory = InstalledAgentInventory(
            installedKnownIDs: ["claude", "codex", "cursor"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: Date()
        )
        store.providerKeySources = [
            "claude": .none,
            "codex": .none,
            "cursor": .keychain
        ]

        let items = store.onboardingDetectedProviders(chinese: false)
        XCTAssertEqual(items.map(\.key), ["claude", "codex", "cursor"])
        XCTAssertEqual(items.map(\.isConfigured), [false, false, true])

        // Adding a live quota marks codex as configured and moves it after unconfigured items.
        store.quotas = [
            ProviderQuota(
                provider: "Codex",
                canonicalKey: "codex",
                plan: "Plus",
                sessionRemainingPercent: 80,
                sessionResetsAt: nil,
                weeklyRemainingPercent: nil,
                weeklyResetsAt: nil,
                metrics: []
            )
        ]
        let updatedItems = store.onboardingDetectedProviders(chinese: false)
        XCTAssertEqual(updatedItems.map(\.key), ["claude", "codex", "cursor"])
        XCTAssertEqual(updatedItems.map(\.isConfigured), [false, true, true])
    }

    @MainActor
    func testOpenProviderSetupExpandsProviderAndOpensProvidersTab() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        XCTAssertNil(store.settingsExpandedProviderKey)
        XCTAssertFalse(store.isShowingSettings)

        store.openProviderSetup(forProvider: "Claude")
        XCTAssertEqual(store.settingsExpandedProviderKey, "claude")
        XCTAssertEqual(store.selectedSettingsTab, .providers)
        XCTAssertTrue(store.isShowingSettings)
    }

    @MainActor
    func testOnboardingConstantsAndLocalization() {
        XCTAssertEqual(SetupCardView.maxVisibleDetectedAgents, 4)
        XCTAssertEqual(Store.tokscaleLoginCommand, "tokscale login")

        let keys = [
            "GET STARTED",
            "Skip for now",
            "DETECTED AGENTS",
            "Not set up",
            "Configured",
            "Set up",
            "View all in Providers & Keys",
            "Show setup checklist",
            "LOCAL RUNTIMES",
            "Running",
            "Monitored",
            "Paused",
            "Manage",
            "Run in Terminal",
            "tokscale CLI is not installed. Reopen the setup checklist to install it later."
        ]
        for key in keys {
            let english = L(key, chinese: false)
            let chinese = L(key, chinese: true)
            XCTAssertFalse(english.isEmpty)
            XCTAssertFalse(chinese.isEmpty)
            XCTAssertNotEqual(english, chinese)
        }
        XCTAssertTrue(Store.canRunInTerminal(Store.tokscaleLoginCommand))
    }

    @MainActor
    func testEmptySnapshotCardStateHonorsDismissalEvenWhenBinaryIsMissing() {
        XCTAssertEqual(
            DashboardView.resolveEmptySnapshotCardState(
                isBinaryMissing: true,
                isOnboardingDismissed: false,
                hasError: false,
                isLoading: false
            ),
            .setupChecklist
        )
        XCTAssertEqual(
            DashboardView.resolveEmptySnapshotCardState(
                isBinaryMissing: true,
                isOnboardingDismissed: true,
                hasError: false,
                isLoading: false
            ),
            .dismissedEmptyState(isBinaryMissing: true)
        )
        XCTAssertEqual(
            DashboardView.resolveEmptySnapshotCardState(
                isBinaryMissing: false,
                isOnboardingDismissed: true,
                hasError: false,
                isLoading: false
            ),
            .dismissedEmptyState(isBinaryMissing: false)
        )
        XCTAssertEqual(
            DashboardView.resolveEmptySnapshotCardState(
                isBinaryMissing: false,
                isOnboardingDismissed: false,
                hasError: true,
                isLoading: false
            ),
            .initialLoadRecovery
        )
        XCTAssertEqual(
            DashboardView.resolveEmptySnapshotCardState(
                isBinaryMissing: false,
                isOnboardingDismissed: false,
                hasError: false,
                isLoading: true
            ),
            .loading
        )
    }

    @MainActor
    func testOnboardingSeparatesLocalRuntimesFromCloudProvidersAndComputesStatuses() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.installedAgentInventory = InstalledAgentInventory(
            installedKnownIDs: ["claude", "ollama", "lmstudio", "omlx"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: Date()
        )
        store.providerKeySources = ["claude": .none]
        store.localRuntimes = [
            LocalRuntimeSnapshot(kind: .ollama, isRunning: true)
        ]
        var nextSettings = store.quotaSettings
        nextSettings.localRuntimeSettings.setEnabled(false, for: .omlx)
        store.quotaSettings = nextSettings

        let cloudProviders = store.onboardingDetectedProviders(chinese: false)
        XCTAssertEqual(cloudProviders.map(\.key), ["claude"])

        let localRuntimes = store.onboardingLocalRuntimes(chinese: false)
        XCTAssertEqual(localRuntimes.map(\.kind), [.ollama, .lmstudio, .omlx])
        XCTAssertEqual(localRuntimes.map(\.status), [.running, .monitored, .paused])
        XCTAssertTrue(store.shouldShowLocalRuntimesCard)
    }

    @MainActor
    func testOpenLocalRuntimesSettingsAndProviderSetupGuardTargetLocalRuntimesAnchor() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.settingsExpandedProviderKey = "claude"

        store.openLocalRuntimesSettings()
        XCTAssertTrue(store.isShowingSettings)
        XCTAssertEqual(store.selectedSettingsTab, .providers)
        XCTAssertEqual(store.pendingSettingsSectionAnchor, .localRuntimes)
        XCTAssertNil(store.settingsExpandedProviderKey)

        store.closeSettings()
        store.settingsExpandedProviderKey = "codex"
        store.openProviderSetup(forProvider: "ollama")
        XCTAssertTrue(store.isShowingSettings)
        XCTAssertEqual(store.selectedSettingsTab, .providers)
        XCTAssertEqual(store.pendingSettingsSectionAnchor, .localRuntimes)
        XCTAssertNil(store.settingsExpandedProviderKey)
    }
}

@MainActor
extension OnboardingChecklistTests {
    func testSetupCardViewRendersCleanlyInDarkAndLightModes() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults)
        store.isBinaryMissing = true
        store.installedAgentInventory = InstalledAgentInventory(
            installedKnownIDs: ["claude", "codex", "cursor", "ollama", "lmstudio", "omlx"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: Date()
        )
        store.providerKeySources = [
            "claude": .none,
            "codex": .keychain,
            "cursor": .none
        ]
        store.localRuntimes = [
            LocalRuntimeSnapshot(kind: .ollama, isRunning: true)
        ]
        var nextSettings = store.quotaSettings
        nextSettings.localRuntimeSettings.setEnabled(false, for: .omlx)
        store.quotaSettings = nextSettings

        for (scheme, appearanceName) in [
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
            (ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let root = SetupCardView()
                .environmentObjects(from: store)
                .padding(10)
                .environment(\.colorScheme, scheme)
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 600)
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            XCTAssertGreaterThan(fit.width, 100)
            XCTAssertLessThanOrEqual(fit.width, ZMetrics.popoverWidth + 1)
            XCTAssertGreaterThan(fit.height, 100)
        }
    }
}
