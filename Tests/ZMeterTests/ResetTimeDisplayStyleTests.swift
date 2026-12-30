import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

@MainActor
final class ResetTimeDisplayStyleTests: XCTestCase {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

    private struct Fixture {
        let now: Date
        let sessionReset: Date
        let quota: ProviderQuota
    }

    private func makeFixture() throws -> Fixture {
        let baseNow = try XCTUnwrap(
            utcCalendar.date(from: DateComponents(year: 2026, month: 5, day: 15, hour: 9, minute: 0))
        )
        let sessionReset = baseNow.addingTimeInterval(4 * 3600 + 20 * 60)
        let weeklyReset = baseNow.addingTimeInterval(3 * 86400 + 2 * 3600)
        let quota = ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 76,
            sessionResetsAt: sessionReset,
            weeklyRemainingPercent: 54,
            weeklyResetsAt: weeklyReset,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 76, remainingLabel: nil, resetsAt: sessionReset),
                QuotaMetricItem(label: "Weekly", remainingPercent: 54, remainingLabel: nil, resetsAt: weeklyReset)
            ]
        )
        return Fixture(now: baseNow, sessionReset: sessionReset, quota: quota)
    }

    func testLegacyDecodingAndPortablePreferencesRoundTrip() throws {
        let legacyJSON = #"{"statusBarStyle":"rings","readoutMode":"percentAndReset"}"#
        let decodedLegacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.resetTimeDisplayStyle, .countdown)

        var customSettings = QuotaDisplaySettings.default
        customSettings.setResetTimeDisplayStyle(.countdownAndClock)
        let encoded = try JSONEncoder().encode(customSettings)
        let decodedCustom = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(decodedCustom.resetTimeDisplayStyle, .countdownAndClock)

        let bundle = PortablePreferencesBundle(
            schemaVersion: PortablePreferencesBundle.currentSchemaVersion,
            quotaSettings: customSettings,
            subscriptions: [:]
        )
        let bundleData = try PortablePreferencesStore.encode(bundle)
        let decodedBundle = try PortablePreferencesStore.decode(from: bundleData)
        XCTAssertEqual(decodedBundle.quotaSettings.resetTimeDisplayStyle, .countdownAndClock)

        let preview = PortablePreferencesImportPreview(
            fileURL: URL(filePath: "/tmp/zmeter-reset-style.json"),
            bundle: decodedBundle,
            currentSettings: .default,
            currentSubscriptions: [:]
        )
        XCTAssertEqual(preview.displayChangeCount, 1)
    }

    func testStatusBarReadoutHonorsResetTimeDisplayStyle() throws {
        let fixture = try makeFixture()
        let calendar = utcCalendar
        let enGB = Locale(identifier: "en_GB")
        let mode = StatusBarQuotaMode.rings([fixture.quota])

        func readout(_ readoutMode: StatusBarReadoutMode, style: ResetTimeDisplayStyle) -> String? {
            StatusBarView.readoutText(
                mode: mode,
                tokens: "12.3K",
                readoutMode: readoutMode,
                resetTimeDisplayStyle: style,
                now: fixture.now,
                calendar: calendar,
                locale: enGB,
                chinese: false
            )
        }

        XCTAssertEqual(readout(.percentAndReset, style: .countdown), "76% · 4h20m")
        XCTAssertEqual(readout(.percentAndReset, style: .clockTime), "76% · 13:20")
        XCTAssertEqual(readout(.percentAndReset, style: .countdownAndClock), "76% · 4h20m (13:20)")
        XCTAssertEqual(readout(.tokens, style: .clockTime), "12.3K")
        XCTAssertEqual(readout(.percent, style: .clockTime), "76%")
        XCTAssertNil(readout(.iconOnly, style: .clockTime))
    }

    func testPopoverTooltipHonorsResetStyle() throws {
        let fixture = try makeFixture()
        let calendar = utcCalendar
        let enGB = Locale(identifier: "en_GB")

        let popoverCountdownEN = DashboardView.otherQuotaTooltip(
            fixture.quota,
            resetTimeDisplayStyle: .countdown,
            now: fixture.now,
            chinese: false,
            calendar: calendar,
            locale: enGB
        )
        XCTAssertTrue(popoverCountdownEN.contains("resets in 4h20m"))
        XCTAssertTrue(popoverCountdownEN.contains("resets in 3d2h"))

        let popoverCombinedEN = DashboardView.otherQuotaTooltip(
            fixture.quota,
            resetTimeDisplayStyle: .countdownAndClock,
            now: fixture.now,
            chinese: false,
            calendar: calendar,
            locale: enGB
        )
        XCTAssertTrue(popoverCombinedEN.contains("resets in 4h20m (13:20)"))

        let popoverCountdownZH = DashboardView.otherQuotaTooltip(
            fixture.quota,
            resetTimeDisplayStyle: .countdown,
            now: fixture.now,
            chinese: true,
            calendar: calendar
        )
        XCTAssertTrue(popoverCountdownZH.contains("4h20m 后重置"))
    }

    func testStatusBarAndLimitingTooltipsHonorResetStyle() throws {
        let fixture = try makeFixture()
        let calendar = utcCalendar
        let enGB = Locale(identifier: "en_GB")

        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 12300), contributions: [])
        )
        let statusCountdownEN = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [fixture.quota],
            activeQuotas: [fixture.quota],
            statusBarStyle: .rings,
            resetTimeDisplayStyle: .countdown,
            chinese: false,
            calendar: calendar,
            now: fixture.now
        )
        XCTAssertTrue(statusCountdownEN.contains("resets in 4h20m"))

        let limitingSelection = LimitingQuotaSelection(
            providerKey: fixture.quota.accountKey,
            providerName: fixture.quota.displayTitle,
            window: .session,
            tier: .remainingPercent,
            remainingPercent: 76,
            resetsAt: fixture.sessionReset,
            projectedDepletionDate: nil,
            projectedDepletionInterval: nil,
            assessment: nil
        )
        let limitingLine = LimitingQuotaFormatter.tooltipHeaderLine(
            for: limitingSelection,
            resetTimeDisplayStyle: .countdownAndClock,
            now: fixture.now,
            calendar: calendar,
            locale: enGB,
            chinese: false
        )
        XCTAssertTrue(limitingLine.contains("resets in 4h20m (13:20)"))
    }

    func testWidgetRenderFingerprintTracksResetTimeDisplayStyle() throws {
        let fixture = try makeFixture()
        let baseSettings = QuotaDisplaySettings.default
        var clockSettings = baseSettings
        clockSettings.setResetTimeDisplayStyle(.clockTime)

        let baseSnapshot = WidgetSnapshot(
            generatedAt: fixture.now,
            tokenTotals: WidgetTokenTotals(todayTokens: 100, weekTokens: 500),
            quotas: [fixture.quota],
            displaySettings: baseSettings,
            isQuotaStale: false,
            lastSuccessfulQuotaFetch: fixture.now
        )
        let clockSnapshot = WidgetSnapshot(
            generatedAt: fixture.now,
            tokenTotals: baseSnapshot.tokenTotals,
            quotas: baseSnapshot.quotas,
            displaySettings: clockSettings,
            isQuotaStale: false,
            lastSuccessfulQuotaFetch: fixture.now
        )
        XCTAssertNotEqual(baseSnapshot.renderFingerprint, clockSnapshot.renderFingerprint)
    }
}

extension ResetTimeDisplayStyleTests {
    private func makeIsolatedDefaults() throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.zmeter.tests.reset-style.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterResetStyleTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    func testSetResetTimeDisplayStyleTriggersImmediateWidgetSync() throws {
        let fixture = try makeFixture()
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
        let snapshotStore = WidgetSnapshotStore(fileURL: fileURL)
        var reloadCount = 0
        let reloader = DebouncedWidgetReloader(
            debounceInterval: 0,
            minimumReloadInterval: 900,
            now: { fixture.now },
            reloadHandler: { reloadCount += 1 }
        )
        defer { reloader.cancel() }

        let store = Store(
            defaults: defaults,
            now: { fixture.now },
            widgetSnapshotStore: snapshotStore,
            widgetReloader: reloader
        )
        store.quotas = [fixture.quota]

        store.flushUpdates()
        waitUntil { reloadCount == 1 }
        snapshotStore.waitForPendingWrites()
        XCTAssertEqual(reloadCount, 1)
        XCTAssertEqual(snapshotStore.load()?.displaySettings.resetTimeDisplayStyle, .countdown)

        store.setResetTimeDisplayStyle(.clockTime)
        waitUntil { reloadCount == 2 }
        snapshotStore.waitForPendingWrites()
        XCTAssertEqual(reloadCount, 2)
        XCTAssertEqual(snapshotStore.load()?.displaySettings.resetTimeDisplayStyle, .clockTime)

        store.setResetTimeDisplayStyle(.clockTime)
        snapshotStore.waitForPendingWrites()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(reloadCount, 2)
        XCTAssertEqual(snapshotStore.writeAttemptCount, 2)

        store.setResetTimeDisplayStyle(.countdownAndClock)
        waitUntil { reloadCount == 3 }
        snapshotStore.waitForPendingWrites()
        XCTAssertEqual(reloadCount, 3)
        XCTAssertEqual(snapshotStore.load()?.displaySettings.resetTimeDisplayStyle, .countdownAndClock)
    }
}
