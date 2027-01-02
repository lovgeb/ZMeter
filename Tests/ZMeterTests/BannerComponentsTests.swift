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
                .environmentObjects(from: store)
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
    func testAllowedTerminalCommandsAllowlist() {
        let allowed = [
            "omp login",
            "agy login",
            "tokscale login",
            "npm install -g tokscale",
            "  agy login\n",
            "\t npm install -g tokscale "
        ]
        for command in allowed {
            XCTAssertTrue(
                Store.canRunInTerminal(command),
                "Expected allowlist to accept '\(command)'"
            )
        }

        let rejected = [
            "",
            "   ",
            "tokscale tui",
            "rm -rf /",
            "omp login; whoami",
            "agy login && open -a Calculator",
            "tokscale login | cat /etc/passwd",
            "npm install -g tokscale $(id)",
            "omp login\nwhoami",
            "\"omp login\""
        ]
        let store = Store()
        for command in rejected {
            XCTAssertFalse(
                Store.canRunInTerminal(command),
                "Expected allowlist to reject '\(command)'"
            )
            XCTAssertFalse(
                store.runAllowedCommandInTerminal(command),
                "Expected runAllowedCommandInTerminal to reject '\(command)'"
            )
        }

        XCTAssertEqual(L("Run in Terminal", chinese: false), "Run in Terminal")
        XCTAssertEqual(L("Run in Terminal", chinese: true), "在终端运行")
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
                    RunInTerminalPillButton {}
                    TimedCopyPillButton(text: "npm install -g tokscale", resetKey: error)
                }
                RemediationCommandView(
                    command: "npm install -g tokscale",
                    error: error,
                    style: .card,
                    onRunInTerminal: {}
                )
                RemediationCommandView(
                    command: "npm install -g tokscale",
                    error: error,
                    style: .compact,
                    onRunInTerminal: {}
                )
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
            XCTAssertLessThanOrEqual(fit.width, ZMetrics.popoverWidth + 1)
            XCTAssertGreaterThan(fit.height, 100)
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

    @MainActor
    func testPopoverAlertBannerCardAndSecondaryPillRenderInDarkAndLightModes() {
        for (scheme, appearanceName) in [
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
            (ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let root = PopoverAlertBannerCard(
                iconName: "exclamationmark.triangle",
                title: "Quota refresh paused · 5m ago",
                detail: "Authentication expired for Claude Code. Sign in again to resume updates.",
                accentColor: ZColor.warning(for: scheme),
                onDismiss: {},
                content: {
                    HStack(spacing: 6) {
                        BannerSecondaryPillButton(title: L("Providers & Keys")) {}
                        BannerSecondaryPillButton(title: L("Open Log")) {}
                        Spacer(minLength: 0)
                    }
                }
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
                XCTFail("Failed to allocate bitmap rep for PopoverAlertBannerCard (\(scheme))")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            XCTAssertGreaterThan(rep.pixelsWide, 200)
            XCTAssertGreaterThan(rep.pixelsHigh, 40)
        }
    }
}

@MainActor
extension BannerComponentsTests {
    func testExportNoticeBannerMessageFormatsOptionalDetail() {
        let fileURL = URL(filePath: "/tmp/zmeter-sessions-last-7d.csv")
        let plainNotice = Store.ExportNotice(url: fileURL)
        XCTAssertEqual(
            ExportNoticeBanner.message(for: plainNotice, chinese: false),
            "Saved zmeter-sessions-last-7d.csv"
        )
        XCTAssertEqual(
            ExportNoticeBanner.message(for: plainNotice, chinese: true),
            "已保存 zmeter-sessions-last-7d.csv"
        )

        let detailedNotice = Store.ExportNotice(url: fileURL, detail: "24 sessions")
        XCTAssertEqual(
            ExportNoticeBanner.message(for: detailedNotice, chinese: false),
            "Saved zmeter-sessions-last-7d.csv · 24 sessions"
        )

        let emptyDetailNotice = Store.ExportNotice(url: fileURL, detail: "")
        XCTAssertEqual(
            ExportNoticeBanner.message(for: emptyDetailNotice, chinese: false),
            "Saved zmeter-sessions-last-7d.csv"
        )

        let clipboardNotice = Store.ExportNotice(copiedLabel: "2026-12", detail: "PNG")
        XCTAssertEqual(
            ExportNoticeBanner.message(for: clipboardNotice, chinese: false),
            "Copied 2026-12 to clipboard · PNG"
        )

        let diagnosticsNoticeEN = Store.ExportNotice(copiedLabel: L("diagnostics", chinese: false))
        XCTAssertEqual(
            ExportNoticeBanner.message(for: diagnosticsNoticeEN, chinese: false),
            "Copied diagnostics to clipboard"
        )

        let diagnosticsNoticeZH = Store.ExportNotice(copiedLabel: L("diagnostics", chinese: true))
        XCTAssertEqual(
            ExportNoticeBanner.message(for: diagnosticsNoticeZH, chinese: true),
            "已复制 诊断信息 到剪贴板"
        )
    }

    func testExportNoticeBannerWithDetailRendersInDarkAndLightModes() {
        let notice = Store.ExportNotice(
            url: URL(filePath: "/tmp/zmeter-sessions-last-7d.csv"),
            detail: "24 sessions"
        )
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
            hosting.frame = NSRect(x: 0, y: 0, width: 520, height: 80)
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            let size = NSSize(width: 520, height: max(fit.height, 40))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap rep for detailed ExportNoticeBanner (\(scheme))")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            XCTAssertGreaterThan(rep.pixelsWide, 200)
            XCTAssertGreaterThan(rep.pixelsHigh, 30)
        }
    }

    func testDiagnosticsClipboardNoticeAndFlowBannerRenderInDarkAndLightModes() {
        let store = Store()
        store.exportNotice = Store.ExportNotice(copiedLabel: L("diagnostics", chinese: false))
        for (scheme, appearanceName) in [
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
            (ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let root = VStack(spacing: 8) {
                PopoverAlertBannerCard(
                    iconName: "exclamationmark.triangle",
                    title: "Quota check failed",
                    detail: "Quota request timed out",
                    accentColor: ZColor.warning(for: scheme),
                    onDismiss: {},
                    content: {
                        BannerPillFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            BannerSecondaryPillButton(title: L("Refreshing…")) {}
                            BannerSecondaryPillButton(title: L("Providers & Keys")) {}
                            BannerSecondaryPillButton(title: L("Open Log")) {}
                            BannerSecondaryPillButton(title: L("Copy Diagnostics")) {}
                            BannerSecondaryPillButton(title: L("Help")) {}
                        }
                    }
                )
                DashboardBottomNoticeOverlay(isShowingSettings: true)
                    .environmentObjects(from: store)
            }
            .environment(\.colorScheme, scheme)
            .padding(8)
            .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.94))

            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 220)
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            XCTAssertLessThanOrEqual(fit.width, ZMetrics.popoverWidth + 1)
            let size = NSSize(width: ZMetrics.popoverWidth, height: max(fit.height, 100))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap rep for diagnostics banner/notice (\(scheme))")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            XCTAssertGreaterThan(rep.pixelsWide, 200)
            XCTAssertGreaterThan(rep.pixelsHigh, 80)
        }
    }
}
