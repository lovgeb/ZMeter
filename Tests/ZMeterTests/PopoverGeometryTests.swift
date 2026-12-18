import AppKit
import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

final class PopoverGeometryTests: XCTestCase {
    @MainActor
    func testPopoverStaysBelowStatusBarAndWithinScreenAcrossReopens() throws {
        _ = NSApplication.shared
        let savedDefaults = UserDefaults.standard.data(forKey: QuotaDisplayPersistence.defaultsKey)
        defer { restoreQuotaDefaults(savedDefaults) }

        let delegate = makeConfiguredDelegate()
        delegate.setupStatusItem()
        delegate.setupPopover()
        delegate.popover.animates = false
        delegate.popover.behavior = .applicationDefined

        defer {
            delegate.popover.performClose(nil)
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))

        let button = try XCTUnwrap(delegate.statusItem?.button)
        let buttonWindow = try XCTUnwrap(button.window)
        let screen = try XCTUnwrap(buttonWindow.screen ?? NSScreen.main)

        func check(_ label: String) throws {
            try assertPopoverBounds(
                label,
                delegate: delegate,
                button: button,
                buttonWindow: buttonWindow,
                screen: screen
            )
        }

        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        XCTAssertTrue(delegate.popover.isShown)
        try check("1st open")

        delegate.store.showQuotaSettings = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        try check("settings open")

        delegate.store.showQuotaSettings = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        try check("settings closed")

        delegate.popover.performClose(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertFalse(delegate.popover.isShown)

        delegate.presentPopover(relativeTo: button)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        XCTAssertTrue(delegate.popover.isShown)
        try check("2nd open")
    }

    private func restoreQuotaDefaults(_ savedDefaults: Data?) {
        if let savedDefaults {
            UserDefaults.standard.set(savedDefaults, forKey: QuotaDisplayPersistence.defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: QuotaDisplayPersistence.defaultsKey)
        }
    }

    @MainActor
    private func makeConfiguredDelegate() -> AppDelegate {
        let delegate = AppDelegate()
        delegate.store.snapshot = makeTallDashboardSnapshot()
        delegate.store.quotas = [makeSampleQuota()]
        delegate.store.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            statusBarProviderKeys: ["z.ai"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )
        delegate.store.onUpdate = { [weak delegate] in
            delegate?.updateTitle()
        }
        return delegate
    }

    private func makeTallDashboardSnapshot() -> UsageSnapshot {
        let calendar = Calendar.current
        let now = Date()
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.calendar = calendar

        let pairs = [
            ("claude", "claude-opus-4-6"),
            ("codex", "gpt-5.4"),
            ("omp", "gemini-4-neon"),
            ("zcode", "glm-5"),
            ("opencode", "claude-sonnet-4-6"),
            ("antigravity", "o3-pro")
        ]
        let contributions: [GraphJSON.Contribution] = (0 ..< 14).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else {
                return nil as GraphJSON.Contribution?
            }
            let rows = pairs.enumerated().map { index, pair in
                let base = (index + 1) * 10000
                return GraphJSON.ClientRow(
                    client: pair.0,
                    modelId: pair.1,
                    tokens: GraphJSON.TokenBreakdown(
                        input: base,
                        output: base / 2,
                        cacheRead: base * 3,
                        cacheWrite: base / 4,
                        reasoning: base / 5
                    )
                )
            }
            return GraphJSON.Contribution(
                date: dayFormatter.string(from: day),
                totals: GraphJSON.Totals(tokens: 500_000, messages: 42),
                clients: rows
            )
        }
        return SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 7_000_000), contributions: contributions),
            now: now,
            calendar: calendar
        )
    }

    private func makeSampleQuota() -> ProviderQuota {
        ProviderQuota(
            provider: "Z.ai",
            plan: "GLM",
            sessionRemainingPercent: 85,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 40,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "Session", remainingPercent: 85, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Weekly", remainingPercent: 40, remainingLabel: nil, resetsAt: nil)
            ]
        )
    }

    @MainActor
    private func assertPopoverBounds(
        _ context: String,
        delegate: AppDelegate,
        button: NSStatusBarButton,
        buttonWindow: NSWindow,
        screen: NSScreen
    ) throws {
        let popoverWindow = try XCTUnwrap(
            delegate.popover.contentViewController?.view.window,
            "\(context): missing popover window"
        )
        let buttonScreenRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        XCTAssertLessThanOrEqual(
            popoverWindow.frame.maxY,
            screen.frame.maxY,
            "\(context): popover top \(popoverWindow.frame.maxY) exceeds screen \(screen.frame.maxY)"
        )
        XCTAssertLessThanOrEqual(
            popoverWindow.frame.maxY,
            buttonScreenRect.minY + 4,
            "\(context): popover top \(popoverWindow.frame.maxY) rose above status bar \(buttonScreenRect.minY)"
        )
        XCTAssertLessThanOrEqual(
            abs(buttonScreenRect.minY - popoverWindow.frame.maxY),
            24,
            "\(context): gap below status item too large (\(buttonScreenRect.minY - popoverWindow.frame.maxY))"
        )
        XCTAssertGreaterThanOrEqual(
            popoverWindow.frame.minY,
            screen.visibleFrame.minY,
            "\(context): popover bottom \(popoverWindow.frame.minY) below visible \(screen.visibleFrame.minY)"
        )
        XCTAssertGreaterThanOrEqual(
            popoverWindow.frame.height,
            400,
            "\(context): expected tall dashboard popover"
        )
    }
}
