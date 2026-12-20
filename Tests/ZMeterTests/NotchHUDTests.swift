import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class NotchHUDTests: XCTestCase {
    func testQuotaDisplaySettingsNotchHUDDefaultsAndCodableRoundTrip() throws {
        let defaults = QuotaDisplaySettings.default
        XCTAssertFalse(defaults.notchHUDEnabled)
        XCTAssertFalse(defaults.notchHUDShowOnExternalDisplays)
        XCTAssertFalse(defaults.notchHUDAutoHideWhenIdle)

        var customized = defaults
        customized.setNotchHUDEnabled(true)
        customized.setNotchHUDShowOnExternalDisplays(true)
        customized.setNotchHUDAutoHideWhenIdle(true)

        let data = try JSONEncoder().encode(customized)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: data)
        XCTAssertTrue(decoded.notchHUDEnabled)
        XCTAssertTrue(decoded.notchHUDShowOnExternalDisplays)
        XCTAssertTrue(decoded.notchHUDAutoHideWhenIdle)
        XCTAssertEqual(decoded.sanitized, customized.sanitized)
    }

    func testQuotaDisplaySettingsDecodesLegacyJSONWithoutNotchKeys() throws {
        let legacyJSON = """
        {
          "statusBarStyle": "rings",
          "ringStyle": "rainbowSegments",
          "readoutMode": "tokens",
          "quotaOrientation": "remaining",
          "providerStyles": {},
          "statusBarProviderKeys": ["z.ai"],
          "todayCardProviderKeys": [],
          "hiddenProviderKeys": [],
          "hasCustomized": true,
          "alertsEnabled": false,
          "lowThresholdPercent": 15,
          "notifyOnReset": true,
          "refreshInterval": "auto"
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: data)
        XCTAssertFalse(decoded.notchHUDEnabled)
        XCTAssertFalse(decoded.notchHUDShowOnExternalDisplays)
        XCTAssertFalse(decoded.notchHUDAutoHideWhenIdle)
    }

    func testNotchGeometryDetectsPhysicalNotchAndFlanksCenter() {
        let notched = NotchScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            safeAreaInsetsTop: 32,
            auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 666, height: 32),
            auxiliaryTopRightArea: CGRect(x: 846, y: 950, width: 666, height: 32)
        )
        let geometry = NotchGeometry.resolve(for: notched)
        XCTAssertTrue(geometry.hasPhysicalNotch)
        XCTAssertEqual(geometry.notchWidth, 180, accuracy: 0.5)
        XCTAssertEqual(geometry.notchHeight, 32, accuracy: 0.5)
        XCTAssertEqual(geometry.notchCenterX, 756, accuracy: 0.5)

        let compactFrame = geometry.panelFrame(isExpanded: false)
        XCTAssertEqual(compactFrame.maxY, notched.frame.maxY, accuracy: 0.5)
        XCTAssertEqual(compactFrame.midX, 756, accuracy: 1.0)
        XCTAssertGreaterThan(compactFrame.width, geometry.notchWidth)

        let expandedFrame = geometry.panelFrame(isExpanded: true)
        XCTAssertEqual(expandedFrame.maxY, notched.frame.maxY, accuracy: 0.5)
        XCTAssertEqual(expandedFrame.midX, 756, accuracy: 1.0)
        XCTAssertEqual(expandedFrame.width, NotchGeometry.expandedWidth, accuracy: 0.5)
    }

    func testNotchGeometryExternalDisplayFallbackRespectsSetting() {
        let external = NotchScreenDescriptor(
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            safeAreaInsetsTop: 0
        )

        XCTAssertNil(
            NotchGeometry.targetDescriptor(
                from: [external],
                mainScreen: external,
                showOnExternalDisplays: false
            )
        )

        let target = NotchGeometry.targetDescriptor(
            from: [external],
            mainScreen: external,
            showOnExternalDisplays: true
        )
        XCTAssertEqual(target, external)

        let geometry = NotchGeometry.resolve(for: external)
        XCTAssertFalse(geometry.hasPhysicalNotch)
        let frame = geometry.panelFrame(isExpanded: false)
        XCTAssertEqual(frame.maxY, external.frame.maxY, accuracy: 0.5)
        XCTAssertEqual(frame.midX, external.frame.midX, accuracy: 1.0)
        XCTAssertEqual(frame.width, NotchGeometry.virtualCompactWidth, accuracy: 0.5)
    }

    func testSnapshotPrioritizesQuotaLowOverAgentsWorking() {
        let lowQuota = makeQuota(provider: "Claude", key: "claude", session: 12, weekly: 64)
        let agent = makeLiveAgent(id: "claude", model: "claude-sonnet-4", todayTokens: 48200)
        let settings = QuotaDisplaySettings(lowThresholdPercent: 15)

        let snapshot = NotchHUDSnapshot.build(
            liveAgents: [agent],
            statusBarQuotas: [lowQuota],
            settings: settings,
            chinese: false
        )

        XCTAssertEqual(
            snapshot.priorityState,
            .quotaLow(providerName: "Claude", displayedPercent: 12, isCritical: false)
        )
        XCTAssertEqual(snapshot.primaryQuotaDisplayedPercent, 12)
        XCTAssertTrue(snapshot.primaryQuotaIsLow)
        XCTAssertFalse(snapshot.primaryQuotaIsCritical)
        XCTAssertFalse(snapshot.shouldAutoHide)
    }

    func testSnapshotQuotaLowRespectsUsedOrientationForBothWings() {
        let lowQuota = makeQuota(provider: "Claude", key: "claude", session: 12, weekly: 64)
        let settings = QuotaDisplaySettings(quotaOrientation: .used, lowThresholdPercent: 15)

        let snapshot = NotchHUDSnapshot.build(
            liveAgents: [],
            statusBarQuotas: [lowQuota],
            settings: settings,
            chinese: false
        )

        XCTAssertEqual(
            snapshot.priorityState,
            .quotaLow(providerName: "Claude", displayedPercent: 88, isCritical: false)
        )
        XCTAssertEqual(snapshot.primaryQuotaDisplayedPercent, 88)
        XCTAssertTrue(snapshot.primaryQuotaIsLow)
        XCTAssertFalse(snapshot.primaryQuotaIsCritical)
    }

    func testSnapshotNonWindowQuotasDoNotDisplaceValidWindowQuotas() {
        let quotas = [
            makeQuota(provider: "BillingA", key: "billing-a", session: nil, weekly: nil),
            makeQuota(provider: "BillingB", key: "billing-b", session: nil, weekly: nil),
            makeQuota(provider: "BillingC", key: "billing-c", session: nil, weekly: nil),
            makeQuota(provider: "Claude", key: "claude", session: 72, weekly: 64),
            makeQuota(provider: "Codex", key: "codex", session: 84, weekly: nil)
        ]

        let snapshot = NotchHUDSnapshot.build(
            liveAgents: [],
            statusBarQuotas: quotas,
            settings: .default,
            chinese: false
        )

        XCTAssertEqual(snapshot.quotas.count, 3)
        XCTAssertEqual(snapshot.quotas.map(\.id), ["claude-5h", "claude-weekly", "codex-5h"])
        XCTAssertEqual(snapshot.quotas.map(\.displayedPercent), [72, 64, 84])
    }

    func testNotchGeometryClampsWidthToNonNegativeOnNarrowScreens() {
        for width in [CGFloat(0), CGFloat(10), CGFloat(15)] {
            let virtualNarrow = NotchScreenDescriptor(
                frame: CGRect(x: 0, y: 0, width: width, height: 600),
                safeAreaInsetsTop: 0
            )
            let virtualGeometry = NotchGeometry.resolve(for: virtualNarrow)
            XCTAssertEqual(virtualGeometry.compactWidth, 0, accuracy: 0.001)
            XCTAssertEqual(virtualGeometry.expandedPanelWidth, 0, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(virtualGeometry.panelFrame(isExpanded: false).width, 0)
            XCTAssertGreaterThanOrEqual(virtualGeometry.panelFrame(isExpanded: true).width, 0)

            let physicalNarrow = NotchScreenDescriptor(
                frame: CGRect(x: 0, y: 0, width: width, height: 600),
                safeAreaInsetsTop: 32
            )
            let physicalGeometry = NotchGeometry.resolve(for: physicalNarrow)
            XCTAssertEqual(physicalGeometry.compactWidth, 0, accuracy: 0.001)
            XCTAssertEqual(physicalGeometry.expandedPanelWidth, 0, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(physicalGeometry.panelFrame(isExpanded: false).width, 0)
            XCTAssertGreaterThanOrEqual(physicalGeometry.panelFrame(isExpanded: true).width, 0)
        }
    }

    func testSnapshotCapsAgentsAndQuotasToThreeAndFormatsHourOrTodayTokens() {
        let agents = [
            makeLiveAgent(id: "claude", model: "claude-sonnet-4", hourTokens: 12500, todayTokens: 48200),
            makeLiveAgent(id: "codex", model: "o3", todayTokens: 19400),
            makeLiveAgent(id: "zcode", model: "glm-5", todayTokens: 9100),
            makeLiveAgent(id: "opencode", model: "gpt-5", todayTokens: 3200)
        ]
        let quotas = [
            makeQuota(provider: "Claude", key: "claude", session: 72, weekly: 64),
            makeQuota(provider: "Codex", key: "codex", session: 84, weekly: 90)
        ]

        let snapshot = NotchHUDSnapshot.build(
            liveAgents: agents,
            statusBarQuotas: quotas,
            settings: .default,
            chinese: false
        )

        XCTAssertEqual(snapshot.priorityState, .agentsWorking(count: 4))
        XCTAssertEqual(snapshot.agents.count, 3)
        XCTAssertEqual(snapshot.agents[0].topModel, "claude-sonnet-4")
        XCTAssertTrue(snapshot.agents[0].tokenSummary.contains("12.5K"))
        XCTAssertTrue(snapshot.agents[1].tokenSummary.contains("19.4K"))
        XCTAssertEqual(snapshot.quotas.count, 3)
        XCTAssertEqual(snapshot.quotas.map(\.displayedPercent), [72, 64, 84])
    }

    func testSnapshotAutoHideWhenIdleBehavior() {
        let healthyQuota = makeQuota(provider: "Z.ai", key: "z.ai", session: 78, weekly: 60)
        let settings = QuotaDisplaySettings(
            lowThresholdPercent: 15,
            notchHUDEnabled: true,
            notchHUDAutoHideWhenIdle: true
        )

        let idleSnapshot = NotchHUDSnapshot.build(
            liveAgents: [],
            statusBarQuotas: [healthyQuota],
            settings: settings,
            chinese: false
        )
        XCTAssertEqual(idleSnapshot.priorityState, .quotaGlance(providerName: "Z.ai", displayedPercent: 78))
        XCTAssertTrue(idleSnapshot.shouldAutoHide)

        let workingSnapshot = NotchHUDSnapshot.build(
            liveAgents: [makeLiveAgent(id: "claude", model: "claude-sonnet-4", todayTokens: 5000)],
            statusBarQuotas: [healthyQuota],
            settings: settings,
            chinese: false
        )
        XCTAssertFalse(workingSnapshot.shouldAutoHide)
    }

    @MainActor
    func testNotchHUDPanelNeverStealsFocusAndJoinsAllSpaces() {
        _ = NSApplication.shared
        let panel = NotchHUDPanel(contentRect: NSRect(x: 0, y: 0, width: 248, height: 28))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        panel.close()
    }
}

private extension NotchHUDTests {
    func makeQuota(
        provider: String,
        key: String,
        session: Double?,
        weekly: Double?
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: key,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: nil,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: nil,
            metrics: []
        )
    }

    func makeLiveAgent(
        id: String,
        model: String,
        hourTokens: Int? = nil,
        todayTokens: Int
    ) -> LiveAgent {
        let hour = hourTokens.map { LiveAgent.HourStat(tokens: $0, messages: 3) }
        let bucket = Bucket(
            tokens: todayTokens,
            messages: 5,
            input: todayTokens / 2,
            output: todayTokens / 2
        )
        return LiveAgent(
            id: id,
            hour: hour,
            lastActivity: Date(),
            today: bucket,
            models: [model]
        )
    }
}
