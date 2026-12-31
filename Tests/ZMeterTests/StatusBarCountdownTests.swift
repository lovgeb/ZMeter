import AppKit
import Combine
import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

final class StatusBarCountdownTests: XCTestCase {
    private func makeAnchorDate() -> Date {
        Date(timeIntervalSince1970: 1_776_254_400) // 2026-04-15T12:00:00Z
    }

    private func makeIsolatedDefaults() throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.zmeter.tests.countdown.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeQuota(sessionResetsAt: Date?, weeklyResetsAt: Date? = nil) -> ProviderQuota {
        ProviderQuota(
            provider: "Z.ai",
            plan: "Pro",
            sessionRemainingPercent: 80,
            sessionResetsAt: sessionResetsAt,
            weeklyRemainingPercent: 60,
            weeklyResetsAt: weeklyResetsAt,
            metrics: [
                QuotaMetricItem(label: "Session", remainingPercent: 80, remainingLabel: nil, resetsAt: sessionResetsAt),
                QuotaMetricItem(label: "Weekly", remainingPercent: 60, remainingLabel: nil, resetsAt: weeklyResetsAt)
            ]
        )
    }

    private func makeCountdownSettings(
        readoutMode: StatusBarReadoutMode = .resetCountdown,
        refreshInterval: RefreshInterval = .manual
    ) -> QuotaDisplaySettings {
        QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            readoutMode: readoutMode,
            statusBarProviderKeys: ["z.ai"],
            todayCardProviderKeys: [],
            hasCustomized: true,
            refreshInterval: refreshInterval
        )
    }

    func testNextResetCountdownBoundaryDelayAcrossRanges() throws {
        let now = makeAnchorDate()
        XCTAssertNil(Fmt.nextResetCountdownBoundaryDelay(until: nil, now: now))
        XCTAssertNil(Fmt.nextResetCountdownBoundaryDelay(until: now, now: now))
        XCTAssertNil(Fmt.nextResetCountdownBoundaryDelay(until: now.addingTimeInterval(-120), now: now))

        // Under 1 minute -> transitions to 0m at exact reset date
        let delay35s = try XCTUnwrap(
            Fmt.nextResetCountdownBoundaryDelay(until: now.addingTimeInterval(35), now: now)
        )
        XCTAssertEqual(delay35s, 35, accuracy: 0.001)
        XCTAssertEqual(Fmt.resetCountdown(until: now.addingTimeInterval(35), now: now), "1m")
        XCTAssertEqual(Fmt.resetCountdown(until: now.addingTimeInterval(35), now: now.addingTimeInterval(35)), "0m")

        // Under 24 hours -> aligns to next minute boundary
        let reset4h20m35s = now.addingTimeInterval(4 * 3600 + 20 * 60 + 35)
        let delayMinute = try XCTUnwrap(Fmt.nextResetCountdownBoundaryDelay(until: reset4h20m35s, now: now))
        XCTAssertEqual(delayMinute, 35, accuracy: 0.001)
        XCTAssertEqual(Fmt.resetCountdown(until: reset4h20m35s, now: now), "4h21m")
        XCTAssertEqual(Fmt.resetCountdown(until: reset4h20m35s, now: now.addingTimeInterval(delayMinute)), "4h20m")

        // 24 hours or more -> aligns to next hour boundary (1d -> 23h59m after 1 hour from 24h59m)
        let reset24h59m = now.addingTimeInterval(24 * 3600 + 59 * 60)
        let delayHour = try XCTUnwrap(Fmt.nextResetCountdownBoundaryDelay(until: reset24h59m, now: now))
        XCTAssertEqual(delayHour, 3600, accuracy: 0.001)
        XCTAssertEqual(Fmt.resetCountdown(until: reset24h59m, now: now), "1d")
        XCTAssertEqual(Fmt.resetCountdown(until: reset24h59m, now: now.addingTimeInterval(delayHour)), "23h59m")

        // Multi-day hour boundary (25h30m -> 1d1h transitions to 1d after 31 minutes)
        let reset25h30m = now.addingTimeInterval(25 * 3600 + 30 * 60)
        let delayMultiDay = try XCTUnwrap(Fmt.nextResetCountdownBoundaryDelay(until: reset25h30m, now: now))
        XCTAssertEqual(delayMultiDay, 31 * 60, accuracy: 0.001)
        XCTAssertEqual(Fmt.resetCountdown(until: reset25h30m, now: now), "1d1h")
        XCTAssertEqual(Fmt.resetCountdown(until: reset25h30m, now: now.addingTimeInterval(delayMultiDay)), "1d")
    }

    @MainActor
    func testStatusBarStateDeduplicatesUnchangedCountdownDisplay() {
        let now = makeAnchorDate()
        let resetDate = now.addingTimeInterval(4 * 3600 + 20 * 60 + 45)
        let quotas = [makeQuota(sessionResetsAt: resetDate)]
        let settings = makeCountdownSettings(readoutMode: .percentAndReset)
        let state = StatusBarState()

        let initialChanged = state.update(
            snapshot: nil,
            quotas: quotas,
            quotaSettings: settings,
            statusBarNow: now
        )
        XCTAssertTrue(initialChanged)
        XCTAssertEqual(state.content.readoutText, "80% · 4h21m")

        var emissions = 0
        let cancellable = state.objectWillChange.sink { emissions += 1 }
        defer { cancellable.cancel() }

        // 30 seconds later is still 4h21m -> no publish
        let sameDisplayChanged = state.update(
            snapshot: nil,
            quotas: quotas,
            quotaSettings: settings,
            statusBarNow: now.addingTimeInterval(30)
        )
        XCTAssertFalse(sameDisplayChanged)
        XCTAssertEqual(emissions, 0)

        // Crossing the 45-second boundary changes 4h21m -> 4h20m -> publishes once
        let boundaryChanged = state.update(
            snapshot: nil,
            quotas: quotas,
            quotaSettings: settings,
            statusBarNow: now.addingTimeInterval(45)
        )
        XCTAssertTrue(boundaryChanged)
        XCTAssertEqual(emissions, 1)
        XCTAssertEqual(state.content.readoutText, "80% · 4h20m")
    }

    @MainActor
    func testCountdownTicksEmitZeroStoreChangesAndFitOnlyOnDisplayChange() throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let anchor = makeAnchorDate()
        var currentNow = anchor
        let resetDate = anchor.addingTimeInterval(3600 + 40) // 1h1m -> transitions to 1h at +40s
        let store = Store(defaults: defaults, now: { currentNow })
        store.quotas = [makeQuota(sessionResetsAt: resetDate)]
        store.quotaSettings = makeCountdownSettings(readoutMode: .resetCountdown)

        let delegate = AppDelegate(store: store, now: { currentNow })
        store.onUpdate = { [weak delegate] in delegate?.updateTitle() }
        delegate.setupStatusItem()
        defer {
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        XCTAssertEqual(delegate.fitStatusItemCount, 1)
        XCTAssertEqual(store.statusBarState.content.readoutText, "1h1m")

        // Let Store.init's async API key state refresh settle before measuring countdown emissions.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        var storeEmissions = 0
        let cancellable = store.quotaStore.objectWillChange.sink { storeEmissions += 1 }
        defer { cancellable.cancel() }

        // Mid-minute tick: display stays "1h1m" -> 0 Store emissions, 0 extra fitStatusItem passes
        currentNow = anchor.addingTimeInterval(20)
        store.handleReadoutCountdownTick()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(storeEmissions, 0)
        XCTAssertEqual(delegate.fitStatusItemCount, 1)

        // Boundary tick: "1h1m" -> "1h" -> 0 Store emissions, exactly 1 extra fitStatusItem pass
        currentNow = anchor.addingTimeInterval(40)
        store.handleReadoutCountdownTick()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(storeEmissions, 0)
        XCTAssertEqual(store.statusBarState.content.readoutText, "1h")
        XCTAssertEqual(delegate.fitStatusItemCount, 2)
    }

    @MainActor
    func testTimerCancelsWhenDisabledMissingOrElapsedAndReschedulesOnUpdatesAndWake() throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let anchor = makeAnchorDate()
        var currentNow = anchor
        let store = Store(defaults: defaults, now: { currentNow })
        store.quotaSettings = makeCountdownSettings(readoutMode: .resetCountdown, refreshInterval: .manual)

        // Missing reset date -> no timer scheduled
        store.quotas = [makeQuota(sessionResetsAt: nil)]
        XCTAssertFalse(store.hasScheduledReadoutCountdownTimer)
        XCTAssertNil(store.scheduledCountdownDelay)

        // Quota update with future reset date -> schedules boundary-aligned timer
        let resetDate = anchor.addingTimeInterval(120 + 25) // 2m25s -> 3m, boundary in 25s
        store.quotas = [makeQuota(sessionResetsAt: resetDate)]
        XCTAssertTrue(store.hasScheduledReadoutCountdownTimer)
        XCTAssertEqual(try XCTUnwrap(store.scheduledCountdownDelay), 25, accuracy: 0.001)

        // Wake after 1 minute -> refreshes display immediately and reschedules remaining 25s to 1m
        currentNow = anchor.addingTimeInterval(60)
        store.handleSystemWake()
        XCTAssertEqual(store.statusBarState.content.readoutText, "2m")
        XCTAssertEqual(try XCTUnwrap(store.scheduledCountdownDelay), 25, accuracy: 0.001)

        // Calendar day change past reset -> shows 0m and cancels timer
        currentNow = resetDate.addingTimeInterval(10)
        store.handleCalendarDayChanged()
        XCTAssertEqual(store.statusBarState.content.readoutText, "0m")
        XCTAssertFalse(store.hasScheduledReadoutCountdownTimer)
        XCTAssertNil(store.scheduledCountdownDelay)

        // Fresh quota data restarts timer; disabling countdown cancels it
        store.quotas = [makeQuota(sessionResetsAt: currentNow.addingTimeInterval(26 * 3600))]
        XCTAssertTrue(store.hasScheduledReadoutCountdownTimer)
        XCTAssertEqual(try XCTUnwrap(store.scheduledCountdownDelay), 60, accuracy: 0.001)

        store.quotaSettings = makeCountdownSettings(readoutMode: .tokens, refreshInterval: .manual)
        XCTAssertFalse(store.hasScheduledReadoutCountdownTimer)
        XCTAssertNil(store.scheduledCountdownDelay)
    }

    @MainActor
    func testCountdownTimerRespectsResetTimeDisplayStyle() throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let anchor = makeAnchorDate()
        let resetDate = anchor.addingTimeInterval(4 * 3600 + 20 * 60 + 25)
        let store = Store(defaults: defaults, now: { anchor })
        store.quotas = [makeQuota(sessionResetsAt: resetDate)]
        store.quotaSettings = makeCountdownSettings(readoutMode: .percentAndReset, refreshInterval: .manual)

        // Default `.countdown` schedules timer
        XCTAssertTrue(store.hasScheduledReadoutCountdownTimer)
        XCTAssertEqual(try XCTUnwrap(store.scheduledCountdownDelay), 25, accuracy: 0.001)

        // `.clockTime` cancels periodic countdown timer
        store.setResetTimeDisplayStyle(.clockTime)
        XCTAssertEqual(store.quotaSettings.resetTimeDisplayStyle, .clockTime)
        XCTAssertFalse(store.hasScheduledReadoutCountdownTimer)
        XCTAssertNil(store.scheduledCountdownDelay)

        // `.countdownAndClock` re-schedules periodic countdown timer and includes both parts
        store.setResetTimeDisplayStyle(.countdownAndClock)
        XCTAssertEqual(store.quotaSettings.resetTimeDisplayStyle, .countdownAndClock)
        XCTAssertTrue(store.hasScheduledReadoutCountdownTimer)
        XCTAssertEqual(try XCTUnwrap(store.scheduledCountdownDelay), 25, accuracy: 0.001)
        let combinedReadout = try XCTUnwrap(store.statusBarState.content.readoutText)
        XCTAssertTrue(combinedReadout.hasPrefix("80% · 4h21m ("))
        XCTAssertTrue(combinedReadout.hasSuffix(")"))
    }
}

extension StatusBarCountdownTests {
    func testStatusBarLayoutModeCodableAndLegacyDefault() throws {
        let legacyJSON = #"{"statusBarStyle":"rings","readoutMode":"percent"}"#
        let decodedLegacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.statusBarLayoutMode, .mergedHorizontal)

        for layoutMode in StatusBarLayoutMode.allCases {
            var settings = QuotaDisplaySettings.default
            settings.setStatusBarLayoutMode(layoutMode)
            let data = try JSONEncoder().encode(settings)
            let roundTripped = try JSONDecoder().decode(QuotaDisplaySettings.self, from: data)
            XCTAssertEqual(roundTripped.statusBarLayoutMode, layoutMode)
            XCTAssertEqual(roundTripped.sanitized.statusBarLayoutMode, layoutMode)
        }
    }

    func testStatusBarContentSlicingForSeparateProviderItems() throws {
        let now = makeAnchorDate()
        let claude = ProviderQuota(
            provider: "Claude", plan: "Max", sessionRemainingPercent: 72,
            sessionResetsAt: now.addingTimeInterval(2 * 3600), weeklyRemainingPercent: 55,
            weeklyResetsAt: nil, metrics: []
        )
        let codex = ProviderQuota(
            provider: "Codex", plan: "Pro", sessionRemainingPercent: 34,
            sessionResetsAt: now.addingTimeInterval(45 * 60), weeklyRemainingPercent: 80,
            weeklyResetsAt: nil, metrics: []
        )
        let mode = StatusBarQuotaMode(items: [
            StatusBarQuotaItem(quota: claude, style: .rainbowRings),
            StatusBarQuotaItem(quota: codex, style: .bars)
        ])
        let statusURL = try XCTUnwrap(URL(string: "https://status.anthropic.com"))
        let content = StatusBarContent(
            mode: mode, layoutMode: .separateItems, formattedTodayTokens: "12K",
            readoutMode: .percentAndReset, statusBarNow: now,
            providerStatuses: ["claude": ProviderServiceStatus(
                providerKey: "claude",
                severity: .degraded,
                summary: "Elevated error rate",
                checkedAt: now,
                statusPageURL: statusURL
            )]
        )

        let claudeSlice = content.sliced(for: mode.items[0], showMonogram: true)
        let codexSlice = content.sliced(for: mode.items[1], showMonogram: true)
        XCTAssertEqual(claudeSlice.mode.items.map(\.quota.accountKey), ["claude"])
        XCTAssertEqual(claudeSlice.readoutText, "72% · 2h")
        XCTAssertEqual(claudeSlice.providerStatuses["claude"]?.severity, .degraded)
        XCTAssertTrue(claudeSlice.showsMonogramForSingleItem)
        XCTAssertEqual(codexSlice.mode.items.map(\.quota.accountKey), ["codex"])
        XCTAssertEqual(codexSlice.readoutText, "34% · 45m")
        XCTAssertTrue(codexSlice.providerStatuses.isEmpty)
    }

    func testStackedRowReadoutsAndFallbackBehavior() {
        let now = makeAnchorDate()
        let first = makeQuota(sessionResetsAt: now.addingTimeInterval(90 * 60))
        let second = ProviderQuota(
            provider: "Claude", plan: "Max", sessionRemainingPercent: 45,
            sessionResetsAt: now.addingTimeInterval(3 * 3600 + 15 * 60), weeklyRemainingPercent: 70,
            weeklyResetsAt: nil, metrics: []
        )
        let third = ProviderQuota(
            provider: "Codex", plan: "Pro", sessionRemainingPercent: 20,
            sessionResetsAt: nil, weeklyRemainingPercent: nil, weeklyResetsAt: nil, metrics: []
        )
        let twoMode = StatusBarQuotaMode.rings([first, second])
        func rows(_ mode: StatusBarQuotaMode, _ layout: StatusBarLayoutMode,
                  _ readout: StatusBarReadoutMode) -> [String]?
        {
            StatusBarView.stackedRowReadouts(mode: mode, layoutMode: layout, readoutMode: readout, now: now)
        }

        XCTAssertEqual(rows(twoMode, .mergedStacked, .percent), ["80%", "45%"])
        XCTAssertEqual(rows(twoMode, .mergedStacked, .resetCountdown), ["1h30m", "3h15m"])
        XCTAssertEqual(rows(twoMode, .mergedStacked, .percentAndReset), ["80% · 1h30m", "45% · 3h15m"])
        XCTAssertNil(rows(twoMode, .mergedStacked, .iconOnly))
        XCTAssertNil(rows(twoMode, .mergedStacked, .tokens))
        XCTAssertNil(rows(twoMode, .mergedHorizontal, .percent))
        XCTAssertNil(rows(StatusBarQuotaMode.rings([first]), .mergedStacked, .percent))
        XCTAssertNil(rows(StatusBarQuotaMode.rings([first, second, third]), .mergedStacked, .percent))
    }

    @MainActor
    func testSeparateStatusItemsLifecycleAutosaveAndPopoverAnchorRouting() throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let anchor = makeAnchorDate()
        let first = makeQuota(sessionResetsAt: anchor.addingTimeInterval(3600))
        let second = ProviderQuota(
            provider: "Claude", plan: "Max", sessionRemainingPercent: 45,
            sessionResetsAt: anchor.addingTimeInterval(2 * 3600), weeklyRemainingPercent: 70,
            weeklyResetsAt: nil, metrics: []
        )
        let store = Store(defaults: defaults, now: { anchor })
        store.quotas = [first, second]
        store.quotaSettings = QuotaDisplaySettings(
            statusBarLayoutMode: .separateItems, readoutMode: .percent,
            statusBarProviderKeys: ["z.ai", "claude"], hasCustomized: true, refreshInterval: .manual
        )
        let delegate = AppDelegate(store: store, now: { anchor }, activateApp: {})
        store.onUpdate = { [weak delegate] in delegate?.updateTitle() }
        delegate.setupStatusItem()
        delegate.setupPopover()
        defer { delegate.removeAllStatusItems() }

        XCTAssertEqual(delegate.providerStatusItemOrder, ["z.ai", "claude"])
        XCTAssertEqual(delegate.statusItem?.isVisible, false)
        let zController = try XCTUnwrap(delegate.providerStatusItems["z.ai"])
        let cController = try XCTUnwrap(delegate.providerStatusItems["claude"])
        XCTAssertEqual(zController.statusItem.autosaveName, "com.zmeter.menubar.statusItem.z.ai")
        XCTAssertEqual(cController.statusItem.autosaveName, "com.zmeter.menubar.statusItem.claude")
        let cButton = try XCTUnwrap(cController.statusItem.button)
        delegate.presentPopover(relativeTo: cButton)
        XCTAssertTrue(delegate.lastPopoverAnchorButton === cButton)
        XCTAssertTrue(delegate.activeStatusBarButton() === cButton)
        delegate.dismissPopover()

        store.quotas = []
        delegate.updateTitle()
        XCTAssertTrue(delegate.providerStatusItems.isEmpty)
        XCTAssertEqual(delegate.statusItem?.isVisible, true)
    }
}
