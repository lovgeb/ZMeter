import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SessionExplorerUXAndPricingTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-session-explorer-ux-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testLocalAPISessionItemExposesOptionalTruncationMetadata() throws {
        let truncated = makeTruncatedSession(totalTurns: 342, shownTurns: 250)
        let short = makeShortSession()

        let truncatedItem = LocalAPISessionItem(from: truncated)
        XCTAssertEqual(truncatedItem.turnsTruncated, true)
        XCTAssertEqual(truncatedItem.omittedTurnCount, 92)
        XCTAssertEqual(truncatedItem.turns.first?.turnIndex, 93)
        XCTAssertEqual(truncatedItem.turns.last?.turnIndex, 342)

        let shortItem = LocalAPISessionItem(from: short)
        XCTAssertNil(shortItem.turnsTruncated)
        XCTAssertNil(shortItem.omittedTurnCount)

        let encoded = try SnapshotCache.makeEncoder().encode(truncatedItem)
        let decoded = try SnapshotCache.makeDecoder().decode(LocalAPISessionItem.self, from: encoded)
        XCTAssertEqual(decoded.turnsTruncated, true)
        XCTAssertEqual(decoded.omittedTurnCount, 92)
    }

    func testTurnBreakdownPresentationFormatsEnglishAndChineseForTruncatedAndFullSessions() {
        let base = Date(timeIntervalSince1970: 1_798_467_720)
        let turns250 = (93 ... 342).map { index in
            SessionTurnRecord(turnIndex: index, timestamp: base, model: "claude-sonnet-4-5", inputTokens: 100)
        }
        let truncated = IndexedSession(
            id: "long",
            agentID: "claude",
            dayKey: "2026-12-28",
            startedAt: base,
            endedAt: base,
            primaryModel: "claude-sonnet-4-5",
            modelsUsed: ["claude-sonnet-4-5"],
            turnCount: 342,
            turns: turns250
        )

        let enTruncated = SessionTurnBreakdownPresentation(session: truncated, chinese: false)
        XCTAssertEqual(enTruncated.headerLabel, "Latest 250 of 342 turns")
        XCTAssertEqual(
            enTruncated.truncationNotice,
            "Showing latest 250 turns. Turns 1–92 omitted; totals include all 342 turns."
        )

        let zhTruncated = SessionTurnBreakdownPresentation(session: truncated, chinese: true)
        XCTAssertEqual(zhTruncated.headerLabel, "最新 250 / 共 342 轮")
        XCTAssertEqual(zhTruncated.truncationNotice, "仅显示最新 250 轮，已省略第 1–92 轮；总计包含全部 342 轮。")

        let full = IndexedSession(
            id: "full",
            agentID: "claude",
            dayKey: "2026-12-28",
            startedAt: base,
            endedAt: base,
            primaryModel: "claude-sonnet-4-5",
            modelsUsed: ["claude-sonnet-4-5"],
            turnCount: 1,
            turns: [SessionTurnRecord(turnIndex: 1, timestamp: base, model: "claude-sonnet-4-5", inputTokens: 100)]
        )
        let enFull = SessionTurnBreakdownPresentation(session: full, chinese: false)
        XCTAssertEqual(enFull.headerLabel, "1 turn")
        XCTAssertNil(enFull.truncationNotice)
    }

    @MainActor
    func testReloadCustomPricingAndAutoPriceLocalModelsRefreshIndexedSessions() throws {
        let defaultsSuite = "zmeter.test.session-pricing.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let claudeRoot = tempDir.appending(component: "claude", directoryHint: .isDirectory)
        let cacheDir = tempDir.appending(component: "cache", directoryHint: .isDirectory)
        let pricingDir = tempDir.appending(component: "pricing", directoryHint: .isDirectory)
        for dir in [claudeRoot, cacheDir, pricingDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let line = "{\"timestamp\":\"2026-12-28T10:00:00Z\",\"message\":{\"role\":\"assistant\","
            + "\"model\":\"qwen3-coder\",\"usage\":{\"input_tokens\":1000000,\"output_tokens\":0}}}\n"
        try Data(line.utf8).write(to: claudeRoot.appending(component: "local.jsonl"))

        let missingT3 = T3Reader(dbURL: tempDir.appending(component: "missing.sqlite"), cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [claudeRoot],
            ompRoots: [],
            codexRoots: [],
            t3Reader: missingT3,
            cacheName: "store-pricing.json",
            cacheDir: cacheDir,
            coldThrottleInterval: 0
        )
        let store = Store(
            defaults: defaults,
            customPricingDirectoryURL: pricingDir,
            sessionIndexScanner: scanner
        )

        store.refreshSessionIndex(forceFullScan: true)
        waitForSessionIndexIdle(store)
        XCTAssertEqual(store.indexedSessions.first?.estimatedCostUSD ?? -1, 0.0, accuracy: 0.0001)

        let pricingJSON = """
        {
          "qwen3-coder": { "input": 7.25, "output": 14.5 }
        }
        """
        try Data(pricingJSON.utf8).write(to: pricingDir.appending(component: LocalPricingResolver.fileName))
        store.reloadCustomPricing()
        let pricingDeadline = Date().addingTimeInterval(5.0)
        while store.localPricingResolver.overlayStatus != .loaded(count: 1, skippedCount: 0), Date() < pricingDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        waitForSessionIndexIdle(store)
        XCTAssertEqual(store.indexedSessions.first?.estimatedCostUSD ?? -1, 7.25, accuracy: 0.0001)
    }

    @MainActor
    func testWindowKeyboardMonitorHandlesSlashFindAndArrowNavigation() throws {
        let (controller, cleanup) = makeKeyboardController()
        defer { cleanup() }

        controller.show(dayKey: "2026-12-28")
        XCTAssertTrue(controller.hasKeyMonitor)

        let window = try XCTUnwrap(controller.window)
        let initialFocusCount = controller.state.focusSearchTrigger

        // Pressing `/` outside text input focuses search and consumes the event.
        let slashOutside = try makeKeyEvent(characters: "/", keyCode: 44, windowNumber: window.windowNumber)
        XCTAssertNil(controller.handleKeyEvent(slashOutside))
        XCTAssertEqual(controller.state.focusSearchTrigger, initialFocusCount + 1)

        // Down arrow moves selection from default row 0 to row 1; Up returns to row 0.
        let downEvent = try makeKeyEvent(
            characters: "",
            keyCode: SessionExplorerWindowController.downArrowKeyCode,
            windowNumber: window.windowNumber
        )
        XCTAssertNil(controller.handleKeyEvent(downEvent))
        XCTAssertEqual(controller.state.selectedSessionID, "codex-b2")

        let upEvent = try makeKeyEvent(
            characters: "",
            keyCode: SessionExplorerWindowController.upArrowKeyCode,
            windowNumber: window.windowNumber
        )
        XCTAssertNil(controller.handleKeyEvent(upEvent))
        XCTAssertEqual(controller.state.selectedSessionID, "claude-a1")

        // When a text field is first responder, `/` passes through untouched so `claude/sonnet` can be typed.
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 160, height: 22))
        window.contentView?.addSubview(textField)
        window.makeFirstResponder(textField)
        defer { textField.removeFromSuperview() }

        let slashInside = try makeKeyEvent(characters: "/", keyCode: 44, windowNumber: window.windowNumber)
        XCTAssertNotNil(controller.handleKeyEvent(slashInside))

        // Cmd+F focuses search even while text input is active.
        let findEvent = try makeKeyEvent(
            characters: "f",
            keyCode: 3,
            modifiers: [.command],
            windowNumber: window.windowNumber
        )
        XCTAssertNil(controller.handleKeyEvent(findEvent))
        XCTAssertEqual(controller.state.focusSearchTrigger, initialFocusCount + 2)
    }

    @MainActor
    func testProgressiveEscapeAndReopenFromDockResetStaleSpikeDayFilters() throws {
        let (controller, cleanup) = makeKeyboardController()
        defer { cleanup() }

        controller.show(dayKey: "2026-12-28")
        let window = try XCTUnwrap(controller.window)

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 160, height: 22))
        window.contentView?.addSubview(textField)
        window.makeFirstResponder(textField)
        defer { textField.removeFromSuperview() }

        // Progressive Esc: 1) clear search text, 2) exit search focus, 3) clear active filters.
        controller.state.searchText = "claude/sonnet"
        let escEvent = try makeKeyEvent(
            characters: "\u{1B}",
            keyCode: SessionExplorerWindowController.escapeKeyCode,
            windowNumber: window.windowNumber
        )
        XCTAssertNil(controller.handleKeyEvent(escEvent))
        XCTAssertEqual(controller.state.searchText, "")
        XCTAssertTrue(KeyboardShortcutGuard.isTextInputActive(firstResponder: window.firstResponder))

        let defocusBefore = controller.state.defocusSearchTrigger
        XCTAssertNil(controller.handleKeyEvent(escEvent))
        XCTAssertEqual(controller.state.defocusSearchTrigger, defocusBefore + 1)
        XCTAssertFalse(KeyboardShortcutGuard.isTextInputActive(firstResponder: window.firstResponder))

        XCTAssertEqual(controller.state.datePreset, .day("2026-12-28"))
        XCTAssertNil(controller.handleKeyEvent(escEvent))
        XCTAssertEqual(controller.state.datePreset, .all)

        // Closing removes the key monitor; reopening with nil dayKey resets stale spike-day filters.
        controller.state.configureForSpikeDay("2026-12-28")
        controller.state.searchText = "stale"
        controller.state.selectedAgentID = "claude"
        controller.close()
        XCTAssertFalse(controller.hasKeyMonitor)

        controller.show(dayKey: nil)
        XCTAssertTrue(controller.hasKeyMonitor)
        XCTAssertEqual(controller.state.datePreset, .all)
        XCTAssertEqual(controller.state.searchText, "")
        XCTAssertNil(controller.state.selectedAgentID)
        XCTAssertNil(controller.state.selectedModelID)
        XCTAssertEqual(controller.state.sortField, .startTime)
        XCTAssertFalse(controller.state.sortAscending)
    }

    @MainActor
    func testContextualEmptyStateResolutionCoversAllThreeModes() {
        let state = SessionExplorerWindowState()

        XCTAssertEqual(
            SessionExplorerEmptyStateKind.resolve(totalIndexedCount: 0, visibleCount: 0, state: state),
            .emptyIndex
        )

        state.configureForSpikeDay("2026-12-20")
        XCTAssertEqual(
            SessionExplorerEmptyStateKind.resolve(totalIndexedCount: 12, visibleCount: 0, state: state),
            .unindexedSpikeDay(dayKey: "2026-12-20")
        )

        state.searchText = "claude/sonnet"
        XCTAssertEqual(
            SessionExplorerEmptyStateKind.resolve(totalIndexedCount: 12, visibleCount: 0, state: state),
            .filteredEmpty
        )

        XCTAssertNil(
            SessionExplorerEmptyStateKind.resolve(totalIndexedCount: 12, visibleCount: 3, state: state)
        )
    }
}

private extension SessionExplorerUXAndPricingTests {
    func makeTruncatedSession(totalTurns: Int, shownTurns: Int) -> IndexedSession {
        let base = Date(timeIntervalSince1970: 1_798_467_720)
        let firstIndex = max(1, totalTurns - shownTurns + 1)
        let latestTurns = (firstIndex ... totalTurns).map { index in
            SessionTurnRecord(
                turnIndex: index,
                timestamp: base.addingTimeInterval(Double(index)),
                model: "claude-sonnet-4-5",
                inputTokens: 1000,
                outputTokens: 200,
                estimatedCostUSD: 0.02
            )
        }
        return IndexedSession(
            id: "sess-long",
            agentID: "claude",
            dayKey: "2026-12-28",
            startedAt: base,
            endedAt: base.addingTimeInterval(Double(totalTurns)),
            primaryModel: "claude-sonnet-4-5",
            modelsUsed: ["claude-sonnet-4-5"],
            inputTokens: totalTurns * 1000,
            outputTokens: totalTurns * 200,
            estimatedCostUSD: 6.42,
            turnCount: totalTurns,
            turns: latestTurns
        )
    }

    func makeShortSession() -> IndexedSession {
        let base = Date(timeIntervalSince1970: 1_798_467_720)
        return IndexedSession(
            id: "sess-short",
            agentID: "codex",
            dayKey: "2026-12-28",
            startedAt: base,
            endedAt: base.addingTimeInterval(60),
            primaryModel: "o3-mini",
            modelsUsed: ["o3-mini"],
            inputTokens: 1000,
            outputTokens: 500,
            estimatedCostUSD: 0.12,
            turnCount: 1,
            turns: [SessionTurnRecord(turnIndex: 1, timestamp: base, model: "o3-mini", inputTokens: 1000)]
        )
    }

    @MainActor
    func makeKeyboardController() -> (SessionExplorerWindowController, @MainActor () -> Void) {
        _ = NSApplication.shared
        let defaultsSuite = "zmeter.test.session-kbd.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        let scanner = SessionIndexScanner(claudeRoots: [], ompRoots: [], codexRoots: [], cacheName: nil)
        let store = Store(defaults: defaults, sessionIndexScanner: scanner)
        store.indexedSessions = sampleSessions()
        let controller = SessionExplorerWindowController(store: store)
        return (controller, {
            _ = store
            controller.close()
            defaults.removePersistentDomain(forName: defaultsSuite)
        })
    }

    func sampleSessions() -> [IndexedSession] {
        let base = Date(timeIntervalSince1970: 1_798_467_720)
        return [
            IndexedSession(
                id: "claude-a1",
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
                id: "codex-b2",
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

    @MainActor
    func waitForSessionIndexIdle(_ store: Store, timeout: TimeInterval = 5.0) {
        let deadline = Date().addingTimeInterval(timeout)
        while store.isRefreshingSessionIndex, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }

    func makeKeyEvent(
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        windowNumber: Int
    ) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }
}
