import AppKit
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class BannerComponentsTests: XCTestCase {
    @MainActor
    func testExportNoticeBannerRendersInDarkAndLightModes() {
        let notice = Store.ExportNotice(url: URL(filePath: "/tmp/ZMeter-2026-12-report.png"))
        for (scheme, appearanceName) in [
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
            (ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let root = ExportNoticeBanner(notice: notice) {}
                .environment(\.colorScheme, scheme)
                .padding(8)
                .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.94))
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 80)
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            let size = NSSize(width: ZMetrics.popoverWidth, height: max(fit.height, 40))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap rep for ExportNoticeBanner (\(scheme))")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            XCTAssertGreaterThan(rep.pixelsWide, 200)
            XCTAssertGreaterThan(rep.pixelsHigh, 30)
        }
    }

    @MainActor
    func testSubscriptionLedgerWindowWithExportNoticeRendersInDarkAndLightModes() {
        let store = Store()
        store.snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        )
        store.subscriptions = [:]
        store.exportNotice = Store.ExportNotice(url: URL(filePath: "/tmp/ZMeter-ledger-2026.csv"))
        let state = SubscriptionLedgerWindowState(year: 2026)

        for (scheme, appearanceName) in [
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
            (ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let root = SubscriptionLedgerWindowView(state: state)
                .environmentObject(store)
                .environment(\.colorScheme, scheme)
                .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.94))
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(
                x: 0,
                y: 0,
                width: ZMetrics.ledgerWindowMinWidth,
                height: ZMetrics.ledgerWindowMinHeight
            )
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap rep for SubscriptionLedgerWindowView (\(scheme))")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            XCTAssertGreaterThan(rep.pixelsWide, 600)
            XCTAssertGreaterThan(rep.pixelsHigh, 400)
        }
    }

    @MainActor
    func testSharedDismissAndRemediationControlsRenderCleanly() {
        let error = ScanError.from(.binaryNotFound, chinese: false)
        for (scheme, appearanceName) in [
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
            (ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let root = VStack(alignment: .leading, spacing: 10) {
                HStack {
                    BannerDismissButton {}
                    TimedCopyPillButton(text: "npm install -g tokscale", resetKey: error)
                }
                RemediationCommandView(command: "npm install -g tokscale", error: error, style: .card)
                RemediationCommandView(command: "npm install -g tokscale", error: error, style: .compact)
                ErrorLogWell(text: "stderr line 1\nstderr line 2", maxHeight: 120)
            }
            .padding(10)
            .environment(\.colorScheme, scheme)
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 320)
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            XCTAssertGreaterThan(fit.width, 100)
            XCTAssertGreaterThan(fit.height, 100)
        }
    }

    @MainActor
    func testQuotaWebhookEditorViewRendersInDarkAndLightModes() {
        for hasSavedURL in [false, true] {
            for (scheme, appearanceName) in [
                (ColorScheme.dark, NSAppearance.Name.darkAqua),
                (ColorScheme.light, NSAppearance.Name.aqua)
            ] {
                let root = QuotaWebhookEditorView(
                    label: .constant("Ops Alerts"),
                    format: .constant(.slack),
                    providerKey: .constant(nil),
                    urlInput: .constant(""),
                    validationError: nil,
                    hasSavedURL: hasSavedURL,
                    pendingClearURL: false,
                    scopeOptions: [(key: "openai", name: "OpenAI")],
                    scopeTitle: "All providers",
                    onSave: {},
                    onClearURL: hasSavedURL ? {} : nil,
                    onUndoClearURL: nil,
                    onCancel: {}
                )
                .environment(\.colorScheme, scheme)
                .padding(8)
                .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.94))
                let hosting = NSHostingView(rootView: root)
                hosting.appearance = NSAppearance(named: appearanceName)
                hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 180)
                hosting.layoutSubtreeIfNeeded()
                let fit = hosting.fittingSize
                let size = NSSize(width: ZMetrics.popoverWidth, height: max(fit.height, 80))
                hosting.frame = NSRect(origin: .zero, size: size)
                hosting.layoutSubtreeIfNeeded()

                guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                    XCTFail("Failed to allocate bitmap rep for QuotaWebhookEditorView (\(scheme))")
                    continue
                }
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                XCTAssertGreaterThan(rep.pixelsWide, 200)
                XCTAssertGreaterThan(rep.pixelsHigh, 60)
            }
        }
    }

    @MainActor
    func testProviderOutageBannerCardRendersInDarkAndLightModes() throws {
        let anchor = Date(timeIntervalSince1970: 1_760_000_000)
        let statusURL = try XCTUnwrap(URL(string: "https://status.openai.com"))
        let status = ProviderServiceStatus(
            providerKey: "openai",
            severity: .degraded,
            incidentID: "inc-1",
            summary: "Elevated error rates on API requests.",
            checkedAt: anchor.addingTimeInterval(-180),
            statusPageURL: statusURL
        )
        for (scheme, appearanceName) in [
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
            (ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let root = ProviderOutageBannerCard(
                status: status,
                now: anchor,
                onOpenStatusPage: {},
                onDismiss: {}
            )
            .environment(\.colorScheme, scheme)
            .padding(8)
            .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.94))
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 120)
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            let size = NSSize(width: ZMetrics.popoverWidth, height: max(fit.height, 60))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap rep for ProviderOutageBannerCard (\(scheme))")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            XCTAssertGreaterThan(rep.pixelsWide, 200)
            XCTAssertGreaterThan(rep.pixelsHigh, 40)
        }
    }
}
