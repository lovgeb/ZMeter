import AppKit
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class StatusBarOutageBadgeTests: XCTestCase {
    private func makeQuota(_ name: String, session: Double = 72, weekly: Double = 55) -> ProviderQuota {
        ProviderQuota(
            provider: name,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: nil,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: session, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Weekly", remainingPercent: weekly, remainingLabel: nil, resetsAt: nil)
            ]
        )
    }

    private func makeStatus(
        providerKey: String,
        severity: ProviderServiceSeverity,
        summary: String
    ) -> ProviderServiceStatus {
        ProviderServiceStatus(
            providerKey: providerKey,
            severity: severity,
            summary: summary,
            checkedAt: Date(timeIntervalSince1970: 1_750_000_000),
            statusPageURL: URL(string: "https://status.example.com") ?? URL(filePath: "/")
        )
    }

    func testStaleOpacityAppliesOnlyToGaugeBaseNotOutageBadges() {
        XCTAssertEqual(
            StatusBarQuotaGauge.gaugeBaseOpacity(isStale: false, showsStaleBadge: true),
            1.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            StatusBarQuotaGauge.gaugeBaseOpacity(isStale: false, showsStaleBadge: false),
            1.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            StatusBarQuotaGauge.gaugeBaseOpacity(isStale: true, showsStaleBadge: true),
            0.45,
            accuracy: 0.001
        )
        XCTAssertEqual(
            StatusBarQuotaGauge.gaugeBaseOpacity(isStale: true, showsStaleBadge: false),
            0.65,
            accuracy: 0.001
        )
        XCTAssertEqual(StatusBarQuotaGauge.outageBadgeOpacity, 1.0, accuracy: 0.001)
    }

    func testSeverityShapeMappingProducesFourDistinctShapes() {
        XCTAssertNil(StatusBarQuotaGauge.outageBadgeShape(for: .operational))
        XCTAssertEqual(StatusBarQuotaGauge.outageBadgeShape(for: .maintenance), .roundedSquare)
        XCTAssertEqual(StatusBarQuotaGauge.outageBadgeShape(for: .degraded), .upwardTriangle)
        XCTAssertEqual(StatusBarQuotaGauge.outageBadgeShape(for: .partialOutage), .diamond)
        XCTAssertEqual(StatusBarQuotaGauge.outageBadgeShape(for: .majorOutage), .octagon)

        let incidentSeverities: [ProviderServiceSeverity] = [
            .maintenance,
            .degraded,
            .partialOutage,
            .majorOutage
        ]
        let mappedShapes = incidentSeverities.compactMap { StatusBarQuotaGauge.outageBadgeShape(for: $0) }
        XCTAssertEqual(Set(mappedShapes).count, 4)

        let rect = CGRect(x: 0, y: 0, width: 5.5, height: 5.5)
        let paths = OutageBadgeShapeKind.allCases.map { OutageBadgeShape(kind: $0).path(in: rect) }
        for path in paths {
            XCTAssertFalse(path.isEmpty)
            XCTAssertTrue(rect.insetBy(dx: -0.01, dy: -0.01).contains(path.boundingRect))
        }
        XCTAssertEqual(Set(paths.map(\.description)).count, 4)
    }

    func testBadgeGeometryAndInterItemSpacingPreventOverlapAndVerticalClipping() {
        XCTAssertLessThanOrEqual(StatusBarQuotaGauge.outageBadgeVisualEnvelope, 5.5)
        XCTAssertEqual(StatusBarQuotaGauge.outageBadgeOffset.width, 0.6, accuracy: 0.001)
        XCTAssertEqual(StatusBarQuotaGauge.outageBadgeOffset.height, -1.0, accuracy: 0.001)

        let stylePairs: [(StatusBarProviderStyle, StatusBarProviderStyle)] = [
            (.rainbowRings, .rainbowRings),
            (.rainbowRings, .progressiveRings),
            (.rainbowRings, .bars),
            (.bars, .rainbowRings),
            (.bars, .bars),
            (.monochromeBars, .monochromeBars)
        ]
        for (previous, next) in stylePairs {
            let spacing = StatusBarQuotaGauge.interItemSpacing(from: previous, to: next)
            XCTAssertGreaterThan(spacing, StatusBarQuotaGauge.outageBadgeTrailingProtrusion)
        }

        // Single (17pt) and compact (16pt) rings centered inside a 22pt menu bar must not clip at top.
        let singleRingTopMargin: CGFloat = (22.0 - 17.0) / 2.0
        let compactRingTopMargin: CGFloat = (22.0 - 16.0) / 2.0
        XCTAssertLessThan(StatusBarQuotaGauge.outageBadgeTopProtrusion, singleRingTopMargin)
        XCTAssertLessThan(StatusBarQuotaGauge.outageBadgeTopProtrusion, compactRingTopMargin)
    }

    func testPlaceholderIncidentResolutionUsesHighestSeverity() {
        let emptyMode = StatusBarQuotaMode(items: [], placeholderStyle: .rainbowRings)
        let severities: [String: ProviderServiceSeverity] = [
            "z.ai": .maintenance,
            "claude": .majorOutage,
            "openai": .operational
        ]
        XCTAssertEqual(
            StatusBarQuotaGauge.placeholderIncidentSeverity(mode: emptyMode, providerSeverities: severities),
            .majorOutage
        )
        XCTAssertEqual(
            StatusBarQuotaGauge.badgeSeverity(for: nil, mode: emptyMode, providerSeverities: severities),
            .majorOutage
        )
        XCTAssertNil(StatusBarQuotaGauge.unpinnedIncidentSummary(mode: emptyMode, providerSeverities: severities))
    }

    func testUnpinnedIncidentResolutionExcludesPinnedAndDeduplicatesAliases() {
        let claude = makeQuota("Claude")
        let openai = makeQuota("OpenAI")
        let google = makeQuota("Google One")
        let pinnedMode = StatusBarQuotaMode.rings([claude, openai, google])

        let pinnedOnly: [String: ProviderServiceSeverity] = [
            "claude": .majorOutage,
            "openai": .degraded,
            "google-one": .operational
        ]
        XCTAssertNil(StatusBarQuotaGauge.unpinnedIncidentSummary(mode: pinnedMode, providerSeverities: pinnedOnly))
        XCTAssertEqual(
            StatusBarQuotaGauge.badgeSeverity(for: claude, mode: pinnedMode, providerSeverities: pinnedOnly),
            .majorOutage
        )
        XCTAssertEqual(
            StatusBarQuotaGauge.badgeSeverity(for: openai, mode: pinnedMode, providerSeverities: pinnedOnly),
            .degraded
        )
        XCTAssertNil(StatusBarQuotaGauge.badgeSeverity(for: google, mode: pinnedMode, providerSeverities: pinnedOnly))

        let singleUnpinned: [String: ProviderServiceSeverity] = [
            "claude": .majorOutage,
            "z.ai": .maintenance
        ]
        XCTAssertEqual(
            StatusBarQuotaGauge.unpinnedIncidentSummary(mode: pinnedMode, providerSeverities: singleUnpinned),
            UnpinnedIncidentSummary(highestSeverity: .maintenance, count: 1)
        )

        let multipleUnpinned: [String: ProviderServiceSeverity] = [
            "z.ai": .maintenance,
            "Z.ai": .degraded,
            "copilot": .partialOutage,
            "cursor": .operational
        ]
        XCTAssertEqual(
            StatusBarQuotaGauge.unpinnedIncidentSummary(mode: pinnedMode, providerSeverities: multipleUnpinned),
            UnpinnedIncidentSummary(highestSeverity: .partialOutage, count: 2)
        )
    }

    @MainActor
    func testOverflowAddsWidthOnlyForUnpinnedIncidents() {
        let mode = StatusBarQuotaMode.rings([
            makeQuota("Claude"),
            makeQuota("OpenAI"),
            makeQuota("Google One")
        ])

        for appearance in [NSAppearance.Name.darkAqua, NSAppearance.Name.aqua] {
            let cleanWidth = measuredGaugeWidth(mode: mode, severities: [:], isStale: true, appearance: appearance)
            let pinnedIncidentWidth = measuredGaugeWidth(
                mode: mode,
                severities: ["claude": .majorOutage, "openai": .degraded],
                isStale: true,
                appearance: appearance
            )
            let unpinnedIncidentWidth = measuredGaugeWidth(
                mode: mode,
                severities: ["claude": .majorOutage, "z.ai": .maintenance],
                isStale: true,
                appearance: appearance
            )
            XCTAssertEqual(pinnedIncidentWidth, cleanWidth, accuracy: 0.5)
            XCTAssertGreaterThan(unpinnedIncidentWidth, cleanWidth)
        }
    }

    @MainActor
    func testUnpinnedIncidentsAlignWithAccessibilityAndTooltip() {
        let mode = StatusBarQuotaMode.rings([
            makeQuota("Claude"),
            makeQuota("OpenAI"),
            makeQuota("Google One")
        ])
        let statuses: [String: ProviderServiceStatus] = [
            "claude": makeStatus(providerKey: "claude", severity: .majorOutage, summary: "API down"),
            "z.ai": makeStatus(providerKey: "z.ai", severity: .maintenance, summary: "Scheduled maintenance")
        ]
        let accessibility = StatusBarView.accessibilityText(
            tokens: "142k",
            mode: mode,
            providerStatuses: statuses,
            chinese: false
        )
        let tooltip = AppDelegate.statusTooltip(
            snapshot: nil,
            installedInventory: nil,
            statusBarQuotas: mode.displayedQuotas,
            activeQuotas: mode.displayedQuotas,
            statusBarStyle: .rings,
            providerStatuses: statuses,
            chinese: false
        )
        XCTAssertTrue(accessibility.contains("Major outage"))
        XCTAssertTrue(accessibility.contains("Maintenance"))
        XCTAssertTrue(tooltip.contains("Major outage"))
        XCTAssertTrue(tooltip.contains("Maintenance"))
    }

    @MainActor
    private func measuredGaugeWidth(
        mode: StatusBarQuotaMode,
        severities: [String: ProviderServiceSeverity],
        isStale: Bool,
        appearance: NSAppearance.Name
    ) -> CGFloat {
        let gauge = StatusBarQuotaGauge(mode: mode, isStale: isStale, providerSeverities: severities)
        let host = NSHostingView(rootView: gauge)
        host.appearance = NSAppearance(named: appearance)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.width
    }
}
