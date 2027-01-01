import Foundation
import XCTest
@testable import ZMeterCore
@testable import ZMeterShared

final class WidgetSuiteTests: XCTestCase {
    private func makeQuota(
        provider: String,
        canonicalKey: String,
        session: Double = 70,
        sessionReset: Date,
        weeklyReset: Date
    ) -> ProviderQuota {
        ProviderQuota(
            provider: provider,
            canonicalKey: canonicalKey,
            plan: "Pro",
            sessionRemainingPercent: session,
            sessionResetsAt: sessionReset,
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: 50,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: session,
                    remainingLabel: nil,
                    resetsAt: sessionReset,
                    windowDuration: QuotaWindowDuration.session
                ),
                QuotaMetricItem(
                    label: "Weekly",
                    remainingPercent: 50,
                    remainingLabel: nil,
                    resetsAt: weeklyReset,
                    windowDuration: QuotaWindowDuration.weekly
                )
            ]
        )
    }

    private func makeBurndownFixtures(providers: [String], now: Date) -> [WidgetQuotaBurndownSeries] {
        var burndown: [WidgetQuotaBurndownSeries] = []
        for key in providers {
            for window in QuotaHistoryWindow.allCases {
                let duration = window.defaultDuration
                let resetsAt = now.addingTimeInterval(duration * 0.5)
                let start = resetsAt.addingTimeInterval(-duration)
                let rawSamples = (0 ..< 120).map { step in
                    QuotaHistorySample(
                        capturedAt: start.addingTimeInterval((duration * 0.5 * Double(step) / 119.0).rounded()),
                        remainingPercent: max(0, 100.0 - Double(step) * 0.5),
                        resetsAt: resetsAt,
                        windowDuration: duration
                    )
                }
                burndown.append(
                    WidgetQuotaBurndownSeries(
                        providerKey: key,
                        window: window,
                        resetsAt: resetsAt,
                        windowDuration: duration,
                        samples: rawSamples
                    )
                )
            }
        }
        return burndown
    }

    func testBackwardCompatibleV1WidgetSnapshotDecodingDefaultsNewFieldsToNil() throws {
        let legacyJSON = """
        {
          "schemaVersion": 1,
          "generatedAt": "2026-06-15T12:00:00Z",
          "tokenTotals": {
            "todayTokens": 1250000,
            "weekTokens": 9800000,
            "todayInputTokens": 400000,
            "todayOutputTokens": 150000,
            "todayCacheTokens": 700000
          },
          "quotas": [],
          "displaySettings": {},
          "isQuotaStale": false,
          "subscribedProviderKeys": ["z.ai"],
          "providerTokenUsage": {"z.ai": 500000}
        }
        """
        let data = Data(legacyJSON.utf8)
        let decoded = try WidgetSnapshotStore.makeDecoder().decode(WidgetSnapshot.self, from: data)

        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.tokenTotals?.todayTokens, 1_250_000)
        XCTAssertNil(decoded.dailyUsageHistory)
        XCTAssertNil(decoded.spendBudget)
        XCTAssertNil(decoded.quotaBurndown)
    }

    func testExtendedWidgetSnapshotRoundTripCapsAndPayloadBudget() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let historyBars = (0 ..< 45).map { day in
            WidgetDailyUsageBar(
                date: String(format: "2026-05-%02d", (day % 28) + 1) + "-\(day)",
                totalTokens: (day + 1) * 1_000_000
            )
        }
        let providers = ["z.ai", "google-one", "claude", "codex"]
        let quotas = providers.enumerated().map { idx, key in
            makeQuota(
                provider: key.capitalized,
                canonicalKey: key,
                session: Double(80 - idx * 5),
                sessionReset: now.addingTimeInterval(Double(idx + 1) * 3600),
                weeklyReset: now.addingTimeInterval(Double(idx + 2) * 86400)
            )
        }
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: WidgetTokenTotals(todayTokens: 42_800_000, weekTokens: 312_400_000),
            quotas: quotas,
            displaySettings: .default,
            dailyUsageHistory: historyBars,
            spendBudget: WidgetSnapshot.makePlaceholderSpendBudget(),
            quotaBurndown: makeBurndownFixtures(providers: providers, now: now)
        )

        XCTAssertEqual(snapshot.dailyUsageHistory?.count, WidgetSnapshot.maxDailyUsageHistoryDays)
        XCTAssertEqual(snapshot.quotaBurndown?.count, 8)
        for series in snapshot.quotaBurndown ?? [] {
            XCTAssertLessThanOrEqual(series.samples.count, WidgetQuotaBurndownDownsampler.maxPointsPerWindow)
        }

        let encoded = try WidgetSnapshotStore.makeEncoder().encode(snapshot)
        XCTAssertLessThan(encoded.count, 256 * 1024, "Multi-provider WidgetSnapshot must stay under 256 KiB")

        let decoded = try WidgetSnapshotStore.makeDecoder().decode(WidgetSnapshot.self, from: encoded)
        XCTAssertEqual(decoded, snapshot)
    }

    func testBurndownDownsamplerPreservesEndpointsOrderAndCap() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let resetsAt = start.addingTimeInterval(QuotaWindowDuration.session)
        let samples = (0 ..< 200).map { index in
            QuotaHistorySample(
                capturedAt: start.addingTimeInterval(Double(index) * 60),
                remainingPercent: 100.0 - Double(index) * 0.25,
                resetsAt: resetsAt,
                windowDuration: QuotaWindowDuration.session
            )
        }

        let downsampled = WidgetQuotaBurndownDownsampler.downsample(samples, maxPoints: 48)
        XCTAssertEqual(downsampled.count, 48)
        XCTAssertEqual(downsampled.first, samples.first)
        XCTAssertEqual(downsampled.last, samples.last)
        for idx in 1 ..< downsampled.count {
            XCTAssertGreaterThan(downsampled[idx].capturedAt, downsampled[idx - 1].capturedAt)
        }

        XCTAssertTrue(WidgetQuotaBurndownDownsampler.downsample([], maxPoints: 48).isEmpty)
        XCTAssertEqual(WidgetQuotaBurndownDownsampler.downsample(Array(samples.prefix(10)), maxPoints: 48).count, 10)
        XCTAssertEqual(WidgetQuotaBurndownDownsampler.downsample(samples, maxPoints: 1), [samples[199]])
        XCTAssertEqual(WidgetQuotaBurndownDownsampler.downsample(samples, maxPoints: 2), [samples[0], samples[199]])
    }

    func testExtraLargeRefreshScheduleUsesUncappedProviders() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let quotas = (0 ..< 7).map { index in
            makeQuota(
                provider: "Provider \(index)",
                canonicalKey: "provider-\(index)",
                sessionReset: now.addingTimeInterval(index == 6 ? 180 : 1200),
                weeklyReset: now.addingTimeInterval(86400)
            )
        }
        let snapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: quotas,
            displaySettings: QuotaDisplaySettings(
                statusBarProviderKeys: ["provider-0", "provider-1"],
                hasCustomized: true
            )
        )

        let largeNext = WidgetRefreshSchedule.nextRefreshDate(for: snapshot, scope: .large, now: now)
        let extraLargeNext = WidgetRefreshSchedule.nextRefreshDate(for: snapshot, scope: .extraLarge, now: now)

        XCTAssertEqual(largeNext, now.addingTimeInterval(WidgetRefreshSchedule.defaultRefreshInterval))
        XCTAssertEqual(extraLargeNext, now.addingTimeInterval(180 + WidgetRefreshSchedule.resetBufferInterval))
    }
}

final class WidgetSwitcherAndFingerprintTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterWidgetSuiteTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testRenderFingerprintChangesWhenHistorySpendOrBurndownChanges() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let base = WidgetSnapshot.placeholder(now: now)
        let sameContentLater = WidgetSnapshot(
            generatedAt: now.addingTimeInterval(120),
            tokenTotals: base.tokenTotals,
            quotas: base.quotas,
            displaySettings: base.displaySettings,
            isQuotaStale: base.isQuotaStale,
            lastSuccessfulQuotaFetch: base.lastSuccessfulQuotaFetch,
            dailyUsageHistory: base.dailyUsageHistory,
            spendBudget: base.spendBudget,
            quotaBurndown: base.quotaBurndown
        )
        XCTAssertEqual(base.renderFingerprint, sameContentLater.renderFingerprint)

        let changedHistory = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: base.tokenTotals,
            quotas: base.quotas,
            displaySettings: base.displaySettings,
            dailyUsageHistory: [WidgetDailyUsageBar(date: "2026-06-15", totalTokens: 99_000_000)],
            spendBudget: base.spendBudget,
            quotaBurndown: base.quotaBurndown
        )
        XCTAssertNotEqual(base.renderFingerprint, changedHistory.renderFingerprint)

        let changedSpend = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: base.tokenTotals,
            quotas: base.quotas,
            displaySettings: base.displaySettings,
            dailyUsageHistory: base.dailyUsageHistory,
            spendBudget: WidgetSpendBudgetSummary(dailySpentUSD: 99.0, monthlySpentUSD: 500.0),
            quotaBurndown: base.quotaBurndown
        )
        XCTAssertNotEqual(base.renderFingerprint, changedSpend.renderFingerprint)

        let changedBurndown = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: base.tokenTotals,
            quotas: base.quotas,
            displaySettings: base.displaySettings,
            dailyUsageHistory: base.dailyUsageHistory,
            spendBudget: base.spendBudget,
            quotaBurndown: []
        )
        XCTAssertNotEqual(base.renderFingerprint, changedBurndown.renderFingerprint)
    }

    func testProviderSwitcherStorePersistsAndWrapsSelection() throws {
        let dir = try makeTempDir()
        let fileURL = dir.appending(component: "widget-switcher-state.json", directoryHint: .notDirectory)
        let store = WidgetProviderSwitcherStore(fileURL: fileURL)
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = WidgetSnapshot.placeholder(now: now)

        let initial = try XCTUnwrap(store.resolveSelection(from: snapshot))
        XCTAssertEqual(initial.index, 0)
        XCTAssertEqual(initial.total, 4)

        let steppedForward = try XCTUnwrap(store.step(delta: 1, snapshot: snapshot, now: now))
        XCTAssertEqual(steppedForward.index, 1)
        XCTAssertEqual(store.resolveSelection(from: snapshot)?.index, 1)

        let wrappedForward = try XCTUnwrap(store.step(delta: 3, snapshot: snapshot, now: now))
        XCTAssertEqual(wrappedForward.index, 0)

        let wrappedBackward = try XCTUnwrap(store.step(delta: -1, snapshot: snapshot, now: now))
        XCTAssertEqual(wrappedBackward.index, 3)

        let selection = try XCTUnwrap(store.resolveSelection(from: snapshot))
        XCTAssertEqual(selection.index, 3)
        XCTAssertEqual(selection.total, 4)
        XCTAssertEqual(selection.item.quota.canonicalKey, "codex")

        try Data("{corrupt".utf8).write(to: fileURL)
        XCTAssertEqual(store.resolveSelection(from: snapshot)?.index, 0)

        let emptySnapshot = WidgetSnapshot(
            generatedAt: now,
            tokenTotals: nil,
            quotas: [],
            displaySettings: .default
        )
        XCTAssertNil(store.resolveSelection(from: emptySnapshot))
        XCTAssertNil(store.step(delta: 1, snapshot: emptySnapshot, now: now))
        XCTAssertNil(store.step(delta: 1, snapshot: nil, now: now))

        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))
        XCTAssertEqual(entries, ["widget-switcher-state.json"])
    }

    func testWidgetAppGroupFileIOReadWriteAndErrorCleanup() throws {
        struct SamplePayload: Codable, Equatable {
            let name: String
            let count: Int
        }

        let dir = try makeTempDir()
        let nestedDir = dir.appending(component: "nested", directoryHint: .isDirectory)
        let fileURL = nestedDir.appending(component: "payload.json", directoryHint: .notDirectory)
        let encoder = WidgetSnapshotStore.makeEncoder()
        let decoder = WidgetSnapshotStore.makeDecoder()

        XCTAssertNil(WidgetAppGroupFileIO.readJSON(SamplePayload.self, from: fileURL, maxBytes: 1024, decoder: decoder))

        let first = SamplePayload(name: "first", count: 1)
        try WidgetAppGroupFileIO.writeAtomically(encoder.encode(first), to: fileURL)
        XCTAssertEqual(
            WidgetAppGroupFileIO.readJSON(SamplePayload.self, from: fileURL, maxBytes: 1024, decoder: decoder),
            first
        )

        let second = SamplePayload(name: "second", count: 2)
        try WidgetAppGroupFileIO.writeAtomically(encoder.encode(second), to: fileURL)
        XCTAssertEqual(
            WidgetAppGroupFileIO.readJSON(SamplePayload.self, from: fileURL, maxBytes: 1024, decoder: decoder),
            second
        )
        let entries = try FileManager.default.contentsOfDirectory(atPath: nestedDir.path(percentEncoded: false))
        XCTAssertEqual(entries, ["payload.json"])

        XCTAssertNil(WidgetAppGroupFileIO.readJSON(SamplePayload.self, from: fileURL, maxBytes: 4, decoder: decoder))

        try Data().write(to: fileURL)
        XCTAssertNil(WidgetAppGroupFileIO.readJSON(SamplePayload.self, from: fileURL, maxBytes: 1024, decoder: decoder))

        try Data("{corrupt".utf8).write(to: fileURL)
        XCTAssertNil(WidgetAppGroupFileIO.readJSON(SamplePayload.self, from: fileURL, maxBytes: 1024, decoder: decoder))

        let blockingDir = dir.appending(component: "blocking-dir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: blockingDir, withIntermediateDirectories: true)
        try Data("occupied".utf8).write(
            to: blockingDir.appending(component: "child.txt", directoryHint: .notDirectory)
        )
        do {
            try WidgetAppGroupFileIO.writeAtomically(Data("{}".utf8), to: blockingDir)
            XCTFail("Expected POSIX rename failure when target is a non-empty directory")
        } catch let error as NSError {
            XCTAssertEqual(error.domain, NSPOSIXErrorDomain)
        }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))
        XCTAssertFalse(remaining.contains { $0.hasSuffix(".tmp") })
    }

    func testSharedQuotaBurndownGeometryMatchesExpectedCoordinates() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let duration = QuotaWindowDuration.session
        let resetsAt = start.addingTimeInterval(duration)
        let samples = [
            QuotaHistorySample(
                capturedAt: start.addingTimeInterval(duration * 0.25),
                remainingPercent: 80,
                resetsAt: resetsAt,
                windowDuration: duration
            ),
            QuotaHistorySample(
                capturedAt: start.addingTimeInterval(duration * 0.50),
                remainingPercent: 60,
                resetsAt: resetsAt,
                windowDuration: duration
            )
        ]

        let geometry = QuotaBurndownGeometry.make(
            samples: samples,
            resetsAt: resetsAt,
            windowDuration: duration,
            orientation: .remaining
        )
        XCTAssertTrue(geometry.hasEvenUseGuide)
        XCTAssertEqual(geometry.evenUseGuidePoints.count, 2)
        XCTAssertEqual(geometry.points.count, 2)
        XCTAssertEqual(geometry.points[0].normalizedX, 0.25, accuracy: 1e-6)
        XCTAssertEqual(geometry.points[0].normalizedY, 0.80, accuracy: 1e-6)
        XCTAssertEqual(geometry.points[1].normalizedX, 0.50, accuracy: 1e-6)
        XCTAssertEqual(geometry.points[1].normalizedY, 0.60, accuracy: 1e-6)
    }
}
