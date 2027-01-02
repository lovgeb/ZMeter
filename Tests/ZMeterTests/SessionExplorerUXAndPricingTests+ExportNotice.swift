import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension SessionExplorerUXAndPricingTests {
    @MainActor
    func testSessionExplorerViewModelBridgesDismissesAndIgnoresCanceledCSVExports() {
        XCTAssertEqual(SessionExplorerCSVExporter.exportNoticeDetail(sessionCount: 1, chinese: false), "1 session")
        XCTAssertEqual(SessionExplorerCSVExporter.exportNoticeDetail(sessionCount: 24, chinese: false), "24 sessions")
        XCTAssertEqual(SessionExplorerCSVExporter.exportNoticeDetail(sessionCount: 1, chinese: true), "1 个会话")
        XCTAssertEqual(SessionExplorerCSVExporter.exportNoticeDetail(sessionCount: 24, chinese: true), "24 个会话")

        let defaultsSuite = "zmeter.test.session-export-notice.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let scanner = SessionIndexScanner(claudeRoots: [], ompRoots: [], codexRoots: [], cacheName: nil)
        let store = Store(defaults: defaults, sessionIndexScanner: scanner)
        let state = SessionExplorerWindowState()
        let viewModel = SessionExplorerViewModel(state: state)
        viewModel.bind(to: store)
        defer { viewModel.unbind() }

        XCTAssertNil(viewModel.exportNotice)

        // Canceled save panel (nil URL) leaves exportNotice unchanged.
        SessionExplorerToolbarView.handleCSVExportResult(url: nil, sessionCount: 5) { url, count in
            viewModel.notifyExported(url: url, sessionCount: count)
        }
        XCTAssertNil(store.exportNotice)
        XCTAssertNil(viewModel.exportNotice)

        // Completed save panel populates store and viewModel with saved URL and row count detail.
        let exportedURL = URL(filePath: "/tmp/zmeter-sessions-last-7d.csv")
        SessionExplorerToolbarView.handleCSVExportResult(url: exportedURL, sessionCount: 24) { url, count in
            viewModel.notifyExported(url: url, sessionCount: count)
        }
        XCTAssertEqual(store.exportNotice?.url, exportedURL)
        XCTAssertEqual(viewModel.exportNotice?.url, exportedURL)
        XCTAssertEqual(
            viewModel.exportNotice?.detail,
            SessionExplorerCSVExporter.exportNoticeDetail(sessionCount: 24)
        )

        // Dismissing clears both store and viewModel.
        viewModel.dismissExportNotice()
        XCTAssertNil(store.exportNotice)
        XCTAssertNil(viewModel.exportNotice)

        // Unbinding clears active notice and stops receiving subsequent store updates.
        viewModel.notifyExported(url: exportedURL, sessionCount: 1)
        XCTAssertEqual(viewModel.exportNotice?.url, exportedURL)
        viewModel.unbind()
        XCTAssertNil(viewModel.exportNotice)

        let laterURL = URL(filePath: "/tmp/zmeter-sessions-all.csv")
        store.notifyExported(url: laterURL, detail: "3 sessions")
        XCTAssertEqual(store.exportNotice?.url, laterURL)
        XCTAssertNil(viewModel.exportNotice)
    }

    @MainActor
    func testSessionExplorerWindowWithExportNoticeRendersInDarkAndLightModes() {
        _ = NSApplication.shared
        let defaultsSuite = "zmeter.test.session-export-render.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let scanner = SessionIndexScanner(claudeRoots: [], ompRoots: [], codexRoots: [], cacheName: nil)
        let store = Store(defaults: defaults, sessionIndexScanner: scanner)
        store.indexedSessions = makeExportNoticeTestSessions()
        let state = SessionExplorerWindowState()
        let viewModel = SessionExplorerViewModel(state: state)
        viewModel.bind(to: store)
        defer { viewModel.unbind() }

        viewModel.notifyExported(
            url: URL(filePath: "/tmp/zmeter-sessions-last-7d.csv"),
            sessionCount: store.indexedSessions.count
        )

        for (scheme, appearanceName) in [
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
            (ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let root = SessionExplorerWindowView(viewModel: viewModel, state: state)
                .environment(\.colorScheme, scheme)
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(
                x: 0,
                y: 0,
                width: SessionExplorerWindowController.defaultMinSize.width,
                height: SessionExplorerWindowController.defaultMinSize.height
            )
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap rep for SessionExplorerWindowView (\(scheme))")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            XCTAssertGreaterThan(rep.pixelsWide, 800)
            XCTAssertGreaterThan(rep.pixelsHigh, 500)
        }
    }

    private func makeExportNoticeTestSessions() -> [IndexedSession] {
        let base = Date(timeIntervalSince1970: 1_798_467_720)
        return [
            IndexedSession(
                id: "claude-export-1",
                agentID: "claude",
                dayKey: "2026-12-28",
                startedAt: base,
                endedAt: base.addingTimeInterval(600),
                primaryModel: "claude-sonnet-4-5",
                modelsUsed: ["claude-sonnet-4-5"],
                inputTokens: 10000,
                estimatedCostUSD: 6.42,
                turnCount: 10
            ),
            IndexedSession(
                id: "codex-export-2",
                agentID: "codex",
                dayKey: "2026-12-28",
                startedAt: base.addingTimeInterval(-3600),
                endedAt: base.addingTimeInterval(-3000),
                primaryModel: "o3-mini",
                modelsUsed: ["o3-mini"],
                inputTokens: 8000,
                estimatedCostUSD: 3.18,
                turnCount: 8
            )
        ]
    }
}
