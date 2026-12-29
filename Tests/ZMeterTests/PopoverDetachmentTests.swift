import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

@MainActor
final class PopoverDetachmentTests: XCTestCase {
    func testPopoverStartsDetachedAndStopsBodyEvaluationsWhenClosed() throws {
        _ = NSApplication.shared
        let delegate = try makeIsolatedDelegate()
        delegate.shouldReduceMotion = { true }

        var bodyEvaluationCount = 0
        delegate.onDashboardBodyEvaluation = {
            bodyEvaluationCount += 1
        }

        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.behavior = .applicationDefined
        defer { cleanup(delegate) }

        XCTAssertFalse(delegate.isPopoverRootViewAttached)

        // Background Store mutations before first open must not evaluate DashboardView.body.
        mutateStoreForBackgroundRefresh(delegate.store)
        delegate.popover.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(bodyEvaluationCount, 0)

        let button = try XCTUnwrap(delegate.statusItem?.button)
        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertTrue(delegate.popover.isShown)
        XCTAssertTrue(delegate.isPopoverRootViewAttached)
        XCTAssertGreaterThan(bodyEvaluationCount, 0)

        delegate.popover.performClose(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertFalse(delegate.popover.isShown)
        XCTAssertFalse(delegate.isPopoverRootViewAttached)

        let evaluationsAfterClose = bodyEvaluationCount
        mutateStoreForBackgroundRefresh(delegate.store)
        delegate.popover.contentViewController?.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(bodyEvaluationCount, evaluationsAfterClose)

        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertTrue(delegate.popover.isShown)
        XCTAssertTrue(delegate.isPopoverRootViewAttached)
        XCTAssertGreaterThan(bodyEvaluationCount, evaluationsAfterClose)
    }

    func testPreparePopoverContentSizeAttachesAndMeasuresHeightAfterClose() throws {
        _ = NSApplication.shared
        let delegate = try makeIsolatedDelegate()
        delegate.shouldReduceMotion = { true }
        delegate.setupPopover()
        defer { cleanup(delegate) }

        XCTAssertFalse(delegate.isPopoverRootViewAttached)

        let firstSize = delegate.preparePopoverContentSize()
        XCTAssertTrue(delegate.isPopoverRootViewAttached)
        XCTAssertEqual(firstSize.width, ZMetrics.popoverWidth)
        XCTAssertGreaterThanOrEqual(firstSize.height, ZMetrics.minPopoverHeight)

        delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: delegate.popover))
        XCTAssertFalse(delegate.isPopoverRootViewAttached)

        let reopenedSize = delegate.preparePopoverContentSize()
        XCTAssertTrue(delegate.isPopoverRootViewAttached)
        XCTAssertEqual(reopenedSize.width, ZMetrics.popoverWidth)
        XCTAssertGreaterThanOrEqual(reopenedSize.height, ZMetrics.minPopoverHeight)
    }

    func testPopoverDoesNotDetachWhileModalPanelSessionIsActive() throws {
        _ = NSApplication.shared
        let delegate = try makeIsolatedDelegate()
        delegate.shouldReduceMotion = { true }
        delegate.setupPopover()
        defer { cleanup(delegate) }

        _ = delegate.preparePopoverContentSize()
        XCTAssertTrue(delegate.isPopoverRootViewAttached)

        delegate.beginModalPanelSession()
        XCTAssertEqual(delegate.activeModalPanelCount, 1)

        delegate.detachPopoverRootView()
        XCTAssertTrue(delegate.isPopoverRootViewAttached)

        delegate.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: delegate.popover))
        XCTAssertTrue(delegate.isPopoverRootViewAttached)

        delegate.endModalPanelSession()
        XCTAssertEqual(delegate.activeModalPanelCount, 0)

        delegate.detachPopoverRootView()
        XCTAssertFalse(delegate.isPopoverRootViewAttached)
    }

    func testDashboardViewStatePersistsSelectionsAcrossCloseAndReopen() throws {
        _ = NSApplication.shared
        let delegate = try makeIsolatedDelegate()
        delegate.shouldReduceMotion = { true }
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.behavior = .applicationDefined
        defer { cleanup(delegate) }

        delegate.dashboardState.selectedPeriod = .week
        delegate.dashboardState.periodOffset = -2
        delegate.dashboardState.selectedModelAgent = "claude"
        delegate.dashboardState.expandedQuotaProviders = ["z.ai"]

        let button = try XCTUnwrap(delegate.statusItem?.button)
        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertTrue(delegate.isPopoverRootViewAttached)

        delegate.popover.performClose(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertFalse(delegate.isPopoverRootViewAttached)

        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertTrue(delegate.isPopoverRootViewAttached)

        XCTAssertEqual(delegate.dashboardState.selectedPeriod, .week)
        XCTAssertEqual(delegate.dashboardState.periodOffset, -2)
        XCTAssertEqual(delegate.dashboardState.selectedModelAgent, "claude")
        XCTAssertEqual(delegate.dashboardState.expandedQuotaProviders, ["z.ai"])
        XCTAssertGreaterThan(delegate.dashboardState.scrollContentHeight, 0)
        XCTAssertGreaterThan(delegate.dashboardState.headerHeight, 0)
        XCTAssertGreaterThan(delegate.dashboardState.footerHeight, 0)
    }

    func testDashboardViewDefaultInitializerClampsOffsetAndRemainsCompatible() {
        let defaultView = DashboardView()
        XCTAssertEqual(defaultView.state.periodOffset, 0)
        XCTAssertEqual(defaultView.state.scrollContentHeight, ZMetrics.defaultScrollContentHeight)
        XCTAssertEqual(defaultView.state.headerHeight, ZMetrics.defaultHeaderHeight)
        XCTAssertEqual(defaultView.state.footerHeight, ZMetrics.defaultFooterHeight)

        let configuredView = DashboardView(
            unclipped: true,
            isSnapshot: true,
            initialPeriod: .month,
            initialPeriodOffset: 3,
            initialSelectedAgent: "codex"
        )
        XCTAssertEqual(configuredView.state.selectedPeriod, .month)
        XCTAssertEqual(configuredView.state.periodOffset, 0)
        XCTAssertEqual(configuredView.state.selectedModelAgent, "codex")
    }

    // MARK: - Helpers

    private func mutateStoreForBackgroundRefresh(_ store: Store) {
        store.loading.toggle()
        store.quotas = [
            ProviderQuota(
                provider: "Z.ai",
                plan: "GLM",
                sessionRemainingPercent: store.loading ? 72 : 68,
                sessionResetsAt: nil,
                weeklyRemainingPercent: 45,
                weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(
                        label: "Session",
                        remainingPercent: store.loading ? 72 : 68,
                        remainingLabel: nil,
                        resetsAt: nil
                    )
                ]
            )
        ]
        store.errorMessage = store.loading ? "transient refresh error" : nil
    }

    private func makeIsolatedDelegate() throws -> AppDelegate {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterPopoverDetachTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ZMeterTests.PopoverDetachment.\(UUID().uuidString)"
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
        let mockBinDir = dir.appending(component: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mockBinDir, withIntermediateDirectories: true)
        let mockClaudeURL = mockBinDir.appending(component: "claude")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: mockClaudeURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: mockClaudeURL.path(percentEncoded: false)
        )
        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [mockBinDir.path(percentEncoded: false)],
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: false
        )
        let store = Store(
            service: service,
            installedAgentDetector: detector,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snapshot.json")),
            widgetSnapshotStore: WidgetSnapshotStore(fileURL: dir.appending(component: "widget.json")),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {}
        )
        return AppDelegate(store: store, activateApp: {})
    }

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
