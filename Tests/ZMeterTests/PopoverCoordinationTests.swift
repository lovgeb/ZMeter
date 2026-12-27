import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class PopoverCoordinationTests: XCTestCase {
    @MainActor
    func testMainMenuAndContextMenuShareAllFiveAdvertisedShortcuts() throws {
        _ = NSApplication.shared
        let delegate = AppDelegate()

        let mainMenu = delegate.makeMainMenu()
        let appSubmenu = try XCTUnwrap(mainMenu.items.first?.submenu)
        let contextMenu = delegate.makeContextMenu()

        let expectedKeys = ["r", ",", "t", "l", "q"]
        XCTAssertEqual(AppShortcutCommand.allCases.map(\.keyEquivalent), expectedKeys)
        XCTAssertEqual(appSubmenu.items.filter { !$0.isSeparatorItem }.map(\.keyEquivalent), expectedKeys)

        for command in AppShortcutCommand.allCases {
            let mainItem = try XCTUnwrap(
                appSubmenu.items.first { $0.keyEquivalent == command.keyEquivalent },
                "Missing mainMenu item for Command+\(command.keyEquivalent)"
            )
            let contextItem = try XCTUnwrap(
                contextMenu.items.first { $0.keyEquivalent == command.keyEquivalent },
                "Missing contextMenu item for Command+\(command.keyEquivalent)"
            )

            XCTAssertEqual(mainItem.title, contextItem.title)
            XCTAssertEqual(mainItem.action, command.action)
            XCTAssertEqual(contextItem.action, command.action)
            XCTAssertEqual(mainItem.keyEquivalentModifierMask, [.command])
            XCTAssertEqual(contextItem.keyEquivalentModifierMask, [.command])
            if command.targetsDelegate {
                XCTAssertTrue(mainItem.target === delegate)
                XCTAssertTrue(contextItem.target === delegate)
            } else {
                XCTAssertNil(mainItem.target)
                XCTAssertNil(contextItem.target)
            }
        }
    }

    @MainActor
    func testShortcutMatchingRespectsModifiersAndIgnoresEditingKeys() {
        XCTAssertEqual(AppShortcutCommand.match(keyEquivalent: "r", modifiers: [.command]), .refresh)
        XCTAssertEqual(AppShortcutCommand.match(keyEquivalent: "R", modifiers: [.command, .capsLock]), .refresh)
        XCTAssertEqual(AppShortcutCommand.match(keyEquivalent: ",", modifiers: [.command]), .settings)
        XCTAssertEqual(AppShortcutCommand.match(keyEquivalent: "t", modifiers: [.command]), .openTUI)
        XCTAssertEqual(AppShortcutCommand.match(keyEquivalent: "l", modifiers: [.command]), .openLogs)
        XCTAssertEqual(AppShortcutCommand.match(keyEquivalent: "q", modifiers: [.command]), .quit)

        // Extra modifiers or non-command keys must not trigger app commands.
        XCTAssertNil(AppShortcutCommand.match(keyEquivalent: "r", modifiers: []))
        XCTAssertNil(AppShortcutCommand.match(keyEquivalent: "r", modifiers: [.command, .shift]))
        XCTAssertNil(AppShortcutCommand.match(keyEquivalent: "r", modifiers: [.command, .option]))
        XCTAssertNil(AppShortcutCommand.match(keyEquivalent: "r", modifiers: [.command, .control]))

        // Standard text editing shortcuts must never match.
        for editingKey in ["a", "c", "v", "x", "z"] {
            XCTAssertNil(AppShortcutCommand.match(keyEquivalent: editingKey, modifiers: [.command]))
        }
    }

    @MainActor
    func testPopoverShortcutsDispatchAndMonitorLifecycle() throws {
        _ = NSApplication.shared
        let delegate = try makeIsolatedDelegate()
        var tuiOpenedCount = 0
        var logsOpenedCount = 0
        var terminatedCount = 0
        delegate.onOpenTUI = { tuiOpenedCount += 1 }
        delegate.onOpenLogs = { logsOpenedCount += 1 }
        delegate.terminateApp = { terminatedCount += 1 }
        delegate.shouldReduceMotion = { true }

        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.behavior = .applicationDefined
        defer { cleanup(delegate) }

        XCTAssertFalse(delegate.hasPopoverKeyMonitor)
        let button = try XCTUnwrap(delegate.statusItem?.button)
        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertTrue(delegate.popover.isShown)
        XCTAssertTrue(delegate.hasPopoverKeyMonitor)

        XCTAssertNil(try delegate.handlePopoverKeyEvent(makeKeyEvent(characters: "t", modifiers: [.command])))
        XCTAssertEqual(tuiOpenedCount, 1)

        XCTAssertNil(try delegate.handlePopoverKeyEvent(makeKeyEvent(characters: "l", modifiers: [.command])))
        XCTAssertEqual(logsOpenedCount, 1)

        XCTAssertNil(try delegate.handlePopoverKeyEvent(makeKeyEvent(characters: "q", modifiers: [.command])))
        XCTAssertEqual(terminatedCount, 1)

        XCTAssertNil(try delegate.handlePopoverKeyEvent(makeKeyEvent(characters: "r", modifiers: [.command])))

        XCTAssertFalse(delegate.store.isShowingSettings)
        XCTAssertNil(try delegate.handlePopoverKeyEvent(makeKeyEvent(characters: ",", modifiers: [.command])))
        XCTAssertTrue(delegate.store.isShowingSettings)
        XCTAssertNil(try delegate.handlePopoverKeyEvent(makeKeyEvent(characters: ",", modifiers: [.command])))
        XCTAssertFalse(delegate.store.isShowingSettings)

        if delegate.popover.isShown {
            delegate.popover.performClose(nil)
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertFalse(delegate.popover.isShown)
        XCTAssertFalse(delegate.hasPopoverKeyMonitor)

        XCTAssertNotNil(try delegate.handlePopoverKeyEvent(makeKeyEvent(characters: "q", modifiers: [.command])))
        XCTAssertEqual(terminatedCount, 1)
    }

    @MainActor
    func testPopoverKeyHandlerPreservesTextEditingKeys() throws {
        _ = NSApplication.shared
        let delegate = try makeIsolatedDelegate()
        delegate.shouldReduceMotion = { true }
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.behavior = .applicationDefined
        defer { cleanup(delegate) }

        let button = try XCTUnwrap(delegate.statusItem?.button)
        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))

        let popoverWindow = try XCTUnwrap(delegate.popover.contentViewController?.view.window)
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 22))
        popoverWindow.contentView?.addSubview(textField)
        popoverWindow.makeFirstResponder(textField)
        defer { textField.removeFromSuperview() }

        let plainTyping = try makeKeyEvent(characters: "a", modifiers: [], windowNumber: popoverWindow.windowNumber)
        XCTAssertNotNil(delegate.handlePopoverKeyEvent(plainTyping))

        for editingKey in ["a", "c", "v", "x", "z"] {
            let editEvent = try makeKeyEvent(
                characters: editingKey,
                modifiers: [.command],
                windowNumber: popoverWindow.windowNumber
            )
            XCTAssertNotNil(
                delegate.handlePopoverKeyEvent(editEvent),
                "Command+\(editingKey) must pass through to focused text field"
            )
        }
    }

    @MainActor
    func testPopoverAnimationSyncsWithReduceMotionWithoutRestart() {
        _ = NSApplication.shared
        var reduceMotion = true
        let delegate = AppDelegate()
        delegate.shouldReduceMotion = { reduceMotion }

        delegate.setupPopover()
        XCTAssertFalse(delegate.popover.animates)

        reduceMotion = false
        delegate.popoverWillShow(Notification(name: NSPopover.willShowNotification, object: delegate.popover))
        XCTAssertTrue(delegate.popover.animates)
        XCTAssertTrue(delegate.hasPopoverKeyMonitor)

        reduceMotion = true
        delegate.popoverWillShow(Notification(name: NSPopover.willShowNotification, object: delegate.popover))
        XCTAssertFalse(delegate.popover.animates)

        // An explicit caller/test override (`popover.animates = false`) must not be clobbered on show.
        reduceMotion = false
        delegate.setupPopover()
        XCTAssertTrue(delegate.popover.animates)
        delegate.popover.animates = false
        delegate.popoverWillShow(Notification(name: NSPopover.willShowNotification, object: delegate.popover))
        XCTAssertFalse(delegate.popover.animates)

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertFalse(delegate.hasPopoverKeyMonitor)
    }

    @MainActor
    func testPopoverPreMeasuresNonZeroHeightBeforeFirstShow() throws {
        _ = NSApplication.shared
        let delegate = try makeIsolatedDelegate()
        delegate.shouldReduceMotion = { true }
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.behavior = .applicationDefined
        defer { cleanup(delegate) }

        let measuredSize = delegate.preparePopoverContentSize()
        XCTAssertEqual(measuredSize.width, ZMetrics.popoverWidth)
        XCTAssertGreaterThanOrEqual(measuredSize.height, ZMetrics.minPopoverHeight)
        XCTAssertEqual(delegate.popover.contentSize, measuredSize)
        XCTAssertEqual(delegate.popover.contentViewController?.preferredContentSize, measuredSize)

        let button = try XCTUnwrap(delegate.statusItem?.button)
        delegate.presentPopover(relativeTo: button)
        let popoverWindow = try XCTUnwrap(delegate.popover.contentViewController?.view.window)
        XCTAssertGreaterThanOrEqual(
            popoverWindow.frame.height,
            ZMetrics.minPopoverHeight,
            "First frame must not clamp to 108pt"
        )
    }

    // MARK: - Helpers

    private func makeKeyEvent(
        characters: String,
        modifiers: NSEvent.ModifierFlags,
        windowNumber: Int = 0
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: 0
            )
        )
    }

    @MainActor
    private func makeIsolatedDelegate() throws -> AppDelegate {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterPopoverCoordTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ZMeterTests.PopoverCoordination.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                if argv.contains("graph") {
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                if argv.contains("usage") {
                    return Data("[]".utf8)
                }
                return Data()
            }
        )
        let store = Store(
            service: service,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snapshot.json")),
            widgetSnapshotStore: WidgetSnapshotStore(fileURL: dir.appending(component: "widget.json")),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {}
        )
        return AppDelegate(store: store, activateApp: {})
    }

    @MainActor
    private func cleanup(_ delegate: AppDelegate) {
        delegate.popover.performClose(nil)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        if let item = delegate.statusItem {
            NSStatusBar.system.removeStatusItem(item)
            delegate.statusItem = nil
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
}
