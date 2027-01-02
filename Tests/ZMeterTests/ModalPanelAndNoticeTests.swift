import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class ModalPanelAndNoticeTests: XCTestCase {
    private enum TestError: Error {
        case failed
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterModalPanelTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    @MainActor
    private func makeTestStore() throws -> Store {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.ModalPanel.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            userDefaults: defaults,
            now: Date.init,
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { _, _, _, _ in Data() }
        )
        let snapshotCache = SnapshotCache(
            cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
        )
        let widgetSnapshotStore = WidgetSnapshotStore(
            fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        )
        let widgetReloader = DebouncedWidgetReloader(debounceInterval: 0) {}
        return Store(
            service: service,
            defaults: defaults,
            now: Date.init,
            snapshotCache: snapshotCache,
            widgetSnapshotStore: widgetSnapshotStore,
            widgetReloader: widgetReloader
        )
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 1.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    @MainActor
    private func waitUntilAsync(timeout: TimeInterval = 1.0, condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    func testModalPanelCoordinatorSuspendsPopoverDismissalAcrossNestedAndThrowingPanels() throws {
        let store = try makeTestStore()
        var activationCount = 0
        let delegate = AppDelegate(store: store, activateApp: { activationCount += 1 })
        delegate.popover.behavior = .transient
        ModalPanelCoordinator.suspender = delegate
        defer { ModalPanelCoordinator.suspender = nil }

        XCTAssertEqual(delegate.activeModalPanelCount, 0)
        XCTAssertEqual(delegate.popover.behavior, .transient)
        XCTAssertTrue(delegate.popoverShouldClose(delegate.popover))

        let result: String = ModalPanelCoordinator.runModal {
            XCTAssertEqual(delegate.activeModalPanelCount, 1)
            XCTAssertEqual(delegate.popover.behavior, .applicationDefined)
            XCTAssertFalse(delegate.popoverShouldClose(delegate.popover))

            ModalPanelCoordinator.runModal {
                XCTAssertEqual(delegate.activeModalPanelCount, 2)
                XCTAssertEqual(delegate.popover.behavior, .applicationDefined)
                XCTAssertFalse(delegate.popoverShouldClose(delegate.popover))
            }

            XCTAssertEqual(delegate.activeModalPanelCount, 1)
            XCTAssertEqual(delegate.popover.behavior, .applicationDefined)
            XCTAssertFalse(delegate.popoverShouldClose(delegate.popover))
            return "saved"
        }

        XCTAssertEqual(result, "saved")
        XCTAssertEqual(activationCount, 2)
        XCTAssertEqual(delegate.activeModalPanelCount, 0)
        XCTAssertEqual(delegate.popover.behavior, .transient)
        XCTAssertTrue(delegate.popoverShouldClose(delegate.popover))

        XCTAssertThrowsError(try ModalPanelCoordinator.runModal {
            XCTAssertEqual(delegate.activeModalPanelCount, 1)
            XCTAssertEqual(delegate.popover.behavior, .applicationDefined)
            XCTAssertFalse(delegate.popoverShouldClose(delegate.popover))
            throw TestError.failed
        })

        XCTAssertEqual(delegate.activeModalPanelCount, 0)
        XCTAssertEqual(delegate.popover.behavior, .transient)
        XCTAssertTrue(delegate.popoverShouldClose(delegate.popover))
    }

    @MainActor
    func testExportNoticeDefersAutoDismissUntilPopoverIsOpen() throws {
        let store = try makeTestStore()
        XCTAssertEqual(store.exportNoticeDismissDelay, 4)
        store.exportNoticeDismissDelay = 0.08
        store.isPopoverOpen = false

        let exportedURL = URL(filePath: "/tmp/ZMeter-2026-12.png")
        store.notifyExported(url: exportedURL)
        XCTAssertEqual(store.exportNotice?.url, exportedURL)

        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.16))
        XCTAssertEqual(store.exportNotice?.url, exportedURL)

        store.isPopoverOpen = true
        XCTAssertEqual(store.exportNotice?.url, exportedURL)

        waitUntil(timeout: 1.0) { store.exportNotice == nil }
        XCTAssertNil(store.exportNotice)
    }

    @MainActor
    func testExportNoticeAutoDismissesWhenPopoverIsAlreadyOpen() throws {
        let store = try makeTestStore()
        store.exportNoticeDismissDelay = 0.08
        store.isPopoverOpen = true

        let exportedURL = URL(filePath: "/tmp/ZMeter-2026-12.csv")
        store.notifyExported(url: exportedURL)
        XCTAssertEqual(store.exportNotice?.url, exportedURL)

        waitUntil(timeout: 1.0) { store.exportNotice == nil }
        XCTAssertNil(store.exportNotice)
    }

    @MainActor
    func testCopyDiagnosticsSetsClipboardNoticeAndAutoDismissesWhenPopoverOpen() async throws {
        let store = try makeTestStore()
        store.exportNoticeDismissDelay = 0.08
        store.isPopoverOpen = true

        let bundle = await store.copyDiagnostics().value
        XCTAssertFalse(bundle.isEmpty)
        XCTAssertEqual(store.exportNotice?.destination, .clipboard(L("diagnostics")))

        try await waitUntilAsync(timeout: 1.0) { store.exportNotice == nil }
        XCTAssertNil(store.exportNotice)
    }

    @MainActor
    func testCopyDiagnosticsDefersAutoDismissUntilPopoverOpens() async throws {
        let store = try makeTestStore()
        store.exportNoticeDismissDelay = 0.08
        store.isPopoverOpen = false

        let bundle = await store.copyDiagnostics().value
        XCTAssertFalse(bundle.isEmpty)
        XCTAssertEqual(store.exportNotice?.destination, .clipboard(L("diagnostics")))

        try await Task.sleep(nanoseconds: 160_000_000)
        XCTAssertEqual(store.exportNotice?.destination, .clipboard(L("diagnostics")))

        store.isPopoverOpen = true
        XCTAssertEqual(store.exportNotice?.destination, .clipboard(L("diagnostics")))

        try await waitUntilAsync(timeout: 1.0) { store.exportNotice == nil }
        XCTAssertNil(store.exportNotice)
    }

    @MainActor
    func testInlineNoticesDismissExplicitly() throws {
        let store = try makeTestStore()
        store.portablePreferencesNotice = Store.PortablePreferencesNotice(
            kind: .error,
            message: "Could not decode preferences JSON"
        )
        store.setupNotice = L("Selected file is not executable")

        store.dismissPortablePreferencesNotice()
        XCTAssertNil(store.portablePreferencesNotice)

        store.dismissSetupNotice()
        XCTAssertNil(store.setupNotice)
    }

    @MainActor
    func testStoreTracksExportingStateWithReferenceCounting() throws {
        let store = try makeTestStore()
        XCTAssertFalse(store.isExporting)

        store.endExport()
        XCTAssertFalse(store.isExporting)

        store.setExporting(true)
        XCTAssertTrue(store.isExporting)

        store.beginExport()
        XCTAssertTrue(store.isExporting)

        store.setExporting(false)
        XCTAssertTrue(store.isExporting)

        store.endExport()
        XCTAssertFalse(store.isExporting)
    }
}
