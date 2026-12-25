import AppKit
import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore

final class StatusItemAutosaveTests: XCTestCase {
    private var suiteName: String?

    override func tearDown() {
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            self.suiteName = nil
        }
        super.tearDown()
    }

    @MainActor
    private func makeIsolatedStore() -> Store {
        let name = "com.zmeter.tests.statusItemAutosave.\(UUID().uuidString)"
        suiteName = name
        let defaults = UserDefaults(suiteName: name) ?? UserDefaults()
        return Store(defaults: defaults)
    }

    @MainActor
    func testSetupStatusItemAssignsStableNonEmptyAutosaveName() throws {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})

        delegate.setupStatusItem()
        defer {
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        let item = try XCTUnwrap(delegate.statusItem)
        let autosaveName = try XCTUnwrap(item.autosaveName)
        XCTAssertFalse(autosaveName.isEmpty)
        XCTAssertEqual(autosaveName, AppDelegate.statusItemAutosaveName)
    }

    @MainActor
    func testSetupStatusItemKeepsAutosaveNameIdenticalAcrossRepeatedSetups() throws {
        _ = NSApplication.shared
        let store = makeIsolatedStore()
        let delegate = AppDelegate(store: store, activateApp: {})

        delegate.setupStatusItem()
        let firstItem = try XCTUnwrap(delegate.statusItem)
        let firstAutosaveName = try XCTUnwrap(firstItem.autosaveName)
        NSStatusBar.system.removeStatusItem(firstItem)
        delegate.statusItem = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        delegate.setupStatusItem()
        defer {
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        let secondItem = try XCTUnwrap(delegate.statusItem)
        let secondAutosaveName = try XCTUnwrap(secondItem.autosaveName)
        XCTAssertEqual(firstAutosaveName, AppDelegate.statusItemAutosaveName)
        XCTAssertEqual(secondAutosaveName, firstAutosaveName)
    }
}
