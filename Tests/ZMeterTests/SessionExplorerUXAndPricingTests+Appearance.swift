import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension SessionExplorerUXAndPricingTests {
    func testInspectorPaletteAdaptsToLightAndDarkModesWithSharedTokens() {
        let light = SessionExplorerInspectorPalette(colorScheme: .light)
        let dark = SessionExplorerInspectorPalette(colorScheme: .dark)

        let lightPositive = ZColor.positive(for: .light)
        let darkPositive = ZColor.positive(for: .dark)

        XCTAssertEqual(light.cacheSavingsAccent, lightPositive)
        XCTAssertEqual(light.cacheSavingsText, .primary)
        XCTAssertNotEqual(light.cacheSavingsText, light.cacheSavingsAccent)
        XCTAssertEqual(light.cacheSavingsFill, lightPositive.opacity(0.10))
        XCTAssertEqual(light.cacheSavingsBorder, lightPositive.opacity(0.24))

        XCTAssertEqual(dark.cacheSavingsAccent, darkPositive)
        XCTAssertEqual(dark.cacheSavingsText, darkPositive)
        XCTAssertEqual(dark.cacheSavingsFill, darkPositive.opacity(0.14))
        XCTAssertEqual(dark.cacheSavingsBorder, darkPositive.opacity(0.32))

        for palette in [light, dark] {
            XCTAssertEqual(palette.tokenInput, ModelColor.input)
            XCTAssertEqual(palette.tokenOutput, ModelColor.output)
            XCTAssertEqual(palette.tokenCache, ModelColor.cacheRead)
        }

        XCTAssertEqual(light.tokenTrack, Color.primary.opacity(0.08))
        XCTAssertEqual(dark.tokenTrack, Color.primary.opacity(0.10))
        XCTAssertNotEqual(light, dark)
    }

    @MainActor
    func testInspectorViewRendersInLightAndDarkModesIncludingZeroCacheAndZeroTokens() {
        let sessions = makeAppearanceTestSessions()
        XCTAssertNotNil(sessions[0].cacheShare)
        XCTAssertEqual(sessions[1].cacheShare, 0)
        XCTAssertNil(sessions[2].cacheShare)
        XCTAssertEqual(sessions[2].totalTokens, 0)

        for session in sessions {
            for (scheme, appearanceName) in [
                (ColorScheme.light, NSAppearance.Name.aqua),
                (ColorScheme.dark, NSAppearance.Name.darkAqua)
            ] {
                let root = SessionExplorerInspectorView(session: session, currencyContext: .usdFallback)
                    .environment(\.colorScheme, scheme)
                let hosting = NSHostingView(rootView: root)
                hosting.appearance = NSAppearance(named: appearanceName)
                hosting.frame = NSRect(x: 0, y: 0, width: 340, height: 520)
                hosting.layoutSubtreeIfNeeded()
                guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                    XCTFail("Failed to allocate bitmap rep for \(session.id) (\(scheme))")
                    continue
                }
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                XCTAssertGreaterThan(rep.pixelsWide, 200)
                XCTAssertGreaterThan(rep.pixelsHigh, 200)
            }
        }
    }

    private func makeAppearanceTestSessions() -> [IndexedSession] {
        let base = Date(timeIntervalSince1970: 1_798_467_720)
        let cachedSession = IndexedSession(
            id: "sess-cached",
            agentID: "claude",
            dayKey: "2026-12-30",
            startedAt: base,
            endedAt: base.addingTimeInterval(1800),
            primaryModel: "claude-sonnet-4-5",
            modelsUsed: ["claude-sonnet-4-5"],
            inputTokens: 75000,
            outputTokens: 58000,
            cacheReadTokens: 285_200,
            estimatedCostUSD: 1.42,
            estimatedCacheSavingsUSD: 0.94,
            turnCount: 1,
            turns: [SessionTurnRecord(turnIndex: 1, timestamp: base, model: "claude-sonnet-4-5", inputTokens: 75000)]
        )
        let zeroCacheSession = IndexedSession(
            id: "sess-no-cache",
            agentID: "codex",
            dayKey: "2026-12-30",
            startedAt: base,
            endedAt: base.addingTimeInterval(300),
            primaryModel: "o3-mini",
            modelsUsed: ["o3-mini"],
            inputTokens: 12000,
            outputTokens: 4000,
            estimatedCostUSD: 0.18,
            turnCount: 1
        )
        let zeroTokenSession = IndexedSession(
            id: "sess-zero-tokens",
            agentID: "claude",
            dayKey: "2026-12-30",
            startedAt: base,
            endedAt: base,
            primaryModel: "claude-sonnet-4-5",
            modelsUsed: ["claude-sonnet-4-5"]
        )
        return [cachedSession, zeroCacheSession, zeroTokenSession]
    }
}
