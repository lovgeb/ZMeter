import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class SafeNumericsDoubleBoundsTests: XCTestCase {
    private let baseNow = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeSampleQuota() -> ProviderQuota {
        ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            sessionRemainingPercent: 50,
            sessionResetsAt: baseNow.addingTimeInterval(3600),
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: 40,
            weeklyResetsAt: baseNow.addingTimeInterval(86400),
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: 50,
                    remainingLabel: nil,
                    resetsAt: baseNow.addingTimeInterval(3600),
                    windowDuration: QuotaWindowDuration.session
                )
            ]
        )
    }

    func testOmpUsageParserRejectsExtremeTimestampsAndDurations() throws {
        let json = """
        {
          "reports": [
            {
              "provider": "anthropic",
              "plan": "Max",
              "limits": [
                {
                  "id": "session-5h",
                  "label": "5h",
                  "window": { "id": "5h", "label": "5h", "durationMs": 1e26, "resetsAt": 1e25 },
                  "amount": { "remainingFraction": 0.6 }
                },
                {
                  "id": "custom-limit",
                  "label": "Custom",
                  "window": { "id": "custom", "label": "Custom", "durationMs": 1e26, "resetsAt": -1e25 },
                  "amount": { "remainingFraction": 0.4 }
                }
              ]
            }
          ]
        }
        """

        let parsed = try OmpUsageParser.parse(data: Data(json.utf8))
        let quota = try XCTUnwrap(parsed.quotas.first)
        XCTAssertNil(quota.sessionResetsAt)
        XCTAssertEqual(quota.sessionWindowDuration, QuotaWindowDuration.session)

        let byLabel = Dictionary(uniqueKeysWithValues: quota.metrics.map { ($0.label, $0) })
        XCTAssertNil(byLabel["5h"]?.resetsAt)
        XCTAssertEqual(byLabel["5h"]?.windowDuration, QuotaWindowDuration.session)
        XCTAssertNil(byLabel["Custom"]?.resetsAt)
        XCTAssertNil(byLabel["Custom"]?.windowDuration)
        XCTAssertNil(Fmt.resetCountdown(until: quota.sessionResetsAt, now: baseNow))
    }

    func testCountdownAndPaceFormattersHandleExtremeIntervals() {
        XCTAssertNil(Fmt.resetCountdown(until: Date(timeIntervalSince1970: 1e25), now: baseNow))
        XCTAssertEqual(Fmt.resetCountdown(until: Date(timeIntervalSince1970: -1e25), now: baseNow), "0m")
        XCTAssertNil(Fmt.resetCountdown(until: Date(timeIntervalSince1970: .infinity), now: baseNow))
        XCTAssertNil(Fmt.resetCountdown(until: Date(timeIntervalSince1970: -.infinity), now: baseNow))
        XCTAssertNil(Fmt.resetCountdown(until: Date(timeIntervalSince1970: .nan), now: baseNow))
        XCTAssertEqual(Fmt.resetCountdown(until: baseNow.addingTimeInterval(35 * 60), now: baseNow), "35m")

        let extremeDuration = QuotaPaceFormatter.compactDuration(1e25)
        XCTAssertTrue(extremeDuration.contains("d"))
        XCTAssertEqual(QuotaPaceFormatter.compactDuration(-1e25), "<1m")
        XCTAssertEqual(QuotaPaceFormatter.compactDuration(.infinity), "<1m")
        XCTAssertEqual(QuotaPaceFormatter.compactDuration(-.infinity), "<1m")
        XCTAssertEqual(QuotaPaceFormatter.compactDuration(.nan), "<1m")
        XCTAssertEqual(QuotaPaceFormatter.compactDuration(38 * 60), "38m")
    }

    func testCachedSnapshotDecodingClampsExtremeQuotaValues() throws {
        let snapshot = CachedSnapshot(
            generatedAt: baseNow,
            quotas: [makeSampleQuota()],
            statusBarProviderKeys: ["claude"]
        )
        let encoded = try SnapshotCache.makeEncoder().encode(snapshot)
        let tampered = try XCTUnwrap(String(data: encoded, encoding: .utf8))
            .replacingOccurrences(of: "\"sessionRemainingPercent\":50", with: "\"sessionRemainingPercent\":1e30")
            .replacingOccurrences(of: "\"weeklyRemainingPercent\":40", with: "\"weeklyRemainingPercent\":-1e30")
            .replacingOccurrences(of: "\"remainingPercent\":50", with: "\"remainingPercent\":1e30")
            .replacingOccurrences(of: "\"sessionWindowDuration\":18000", with: "\"sessionWindowDuration\":1e26")
            .replacingOccurrences(of: "\"weeklyWindowDuration\":604800", with: "\"weeklyWindowDuration\":-100")
            .replacingOccurrences(of: "\"windowDuration\":18000", with: "\"windowDuration\":1e26")

        let decoded = try SnapshotCache.makeDecoder().decode(CachedSnapshot.self, from: Data(tampered.utf8))
        let quota = try XCTUnwrap(decoded.quotas.first)
        XCTAssertEqual(quota.sessionRemainingPercent, 100)
        XCTAssertEqual(quota.weeklyRemainingPercent, 0)
        XCTAssertNil(quota.sessionWindowDuration)
        XCTAssertNil(quota.weeklyWindowDuration)
        XCTAssertEqual(quota.metrics.first?.remainingPercent, 100)
        XCTAssertNil(quota.metrics.first?.windowDuration)

        let statusline = CLIFormatter.formatStatusline(decoded, now: baseNow)
        XCTAssertTrue(statusline.contains("5h 100%"))
        XCTAssertTrue(statusline.contains("7d 0%"))
    }

    func testWidgetSnapshotDecodingAndSharedPercentFormatterHandleExtremeValues() throws {
        let snapshot = WidgetSnapshot(
            generatedAt: baseNow,
            tokenTotals: WidgetTokenTotals(todayTokens: 1000, weekTokens: 5000),
            quotas: [makeSampleQuota()],
            displaySettings: .default
        )
        let encoded = try WidgetSnapshotStore.makeEncoder().encode(snapshot)
        let tampered = try XCTUnwrap(String(data: encoded, encoding: .utf8))
            .replacingOccurrences(of: "\"sessionRemainingPercent\":50", with: "\"sessionRemainingPercent\":1e30")
            .replacingOccurrences(of: "\"weeklyRemainingPercent\":40", with: "\"weeklyRemainingPercent\":-1e30")
            .replacingOccurrences(of: "\"remainingPercent\":50", with: "\"remainingPercent\":1e30")
            .replacingOccurrences(of: "\"windowDuration\":18000", with: "\"windowDuration\":1e26")

        let decoded = try WidgetSnapshotStore.makeDecoder().decode(WidgetSnapshot.self, from: Data(tampered.utf8))
        let quota = try XCTUnwrap(decoded.quotas.first)
        XCTAssertEqual(quota.sessionRemainingPercent, 100)
        XCTAssertEqual(quota.weeklyRemainingPercent, 0)
        XCTAssertEqual(quota.metrics.first?.remainingPercent, 100)
        XCTAssertNil(quota.metrics.first?.windowDuration)

        XCTAssertEqual(SharedPercentFormatter.roundedPercent(1e30), "100%")
        XCTAssertEqual(SharedPercentFormatter.roundedPercent(-1e30), "0%")
        XCTAssertEqual(SharedPercentFormatter.roundedPercent(.nan), "—")
        XCTAssertEqual(SharedPercentFormatter.roundedPercent(.infinity), "—")
        XCTAssertEqual(SharedPercentFormatter.roundedPercent(-.infinity), "—")
        XCTAssertEqual(SharedPercentFormatter.roundedPercent(76.5), "77%")
        XCTAssertEqual(SharedPercentFormatter.roundedPercent(54.0), "54%")
    }

    func testCLIFormatterHandlesExtremePercentsAndAges() {
        let extremeQuota = ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            sessionRemainingPercent: 1e30,
            sessionResetsAt: nil,
            weeklyRemainingPercent: -1e30,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: 1e30, remainingLabel: nil, resetsAt: nil)]
        )
        let metricOnlyQuota = ProviderQuota(
            provider: "Copilot",
            canonicalKey: "copilot",
            plan: "Pro",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "High", remainingPercent: 1e30, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Low", remainingPercent: -1e30, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "NaN", remainingPercent: .nan, remainingLabel: "fallback", resetsAt: nil),
                QuotaMetricItem(label: "Inf", remainingPercent: .infinity, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let snapshot = CachedSnapshot(
            generatedAt: Date(timeIntervalSince1970: -1e25),
            isQuotaStale: true,
            quotas: [extremeQuota, metricOnlyQuota],
            statusBarProviderKeys: ["claude"]
        )

        let statusline = CLIFormatter.formatStatusline(snapshot, now: baseNow)
        XCTAssertTrue(statusline.contains("5h 100%"))
        XCTAssertTrue(statusline.contains("7d 0%"))
        XCTAssertTrue(statusline.contains("stale"))

        let quotaText = CLIFormatter.formatQuotaText(snapshot, stale: true, ageSeconds: Int.max)
        XCTAssertTrue(quotaText.contains("High 100%"))
        XCTAssertTrue(quotaText.contains("Low 0%"))
        XCTAssertTrue(quotaText.contains("NaN fallback"))
        XCTAssertFalse(quotaText.contains("Inf"))
    }

    func testCLIRunnerHandlesExtremeSnapshotAges() throws {
        let now = baseNow
        let extremeQuota = ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            sessionRemainingPercent: 1e30,
            sessionResetsAt: nil,
            weeklyRemainingPercent: -1e30,
            weeklyResetsAt: nil,
            metrics: []
        )
        let snapshot = CachedSnapshot(
            generatedAt: Date(timeIntervalSince1970: -1e25),
            isQuotaStale: true,
            quotas: [extremeQuota],
            statusBarProviderKeys: ["claude"]
        )

        let suiteName = "com.zmeter.tests.safenumerics.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterSafeNumericsCLI-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let runner = ZMeterCLIRunner(
            cache: SnapshotCache(cacheURL: dir.appending(component: "snapshot.json")),
            defaults: defaults,
            now: { now },
            fetchUsageLive: { _ in snapshot },
            fetchQuotaLive: { _ in snapshot }
        )
        let usageOutput = runner.execute(ZMeterCLIOptions(command: .usage, format: .text, fresh: true))
        XCTAssertEqual(usageOutput.exitCode, 0)
        XCTAssertTrue(usageOutput.stdout.contains("5h 100% left"))

        let quotaOutput = runner.execute(ZMeterCLIOptions(command: .quota, format: .text, fresh: true))
        XCTAssertEqual(quotaOutput.exitCode, 0)
        XCTAssertTrue(quotaOutput.stdout.contains("7d 0% left"))
    }

    func testStaleAndActivityAgeFormattersHandleExtremeDates() {
        let extremePast = Date(timeIntervalSince1970: -1e25)
        let extremeFuture = Date(timeIntervalSince1970: 1e25)
        let nanDate = Date(timeIntervalSince1970: .nan)
        let infDate = Date(timeIntervalSince1970: .infinity)
        let negInfDate = Date(timeIntervalSince1970: -.infinity)

        let pastStale = QuotaHealthState.staleAgeLabel(since: extremePast, now: baseNow, chinese: false)
        XCTAssertTrue(pastStale?.hasSuffix("d ago") == true)
        XCTAssertEqual(QuotaHealthState.staleAgeLabel(since: extremeFuture, now: baseNow, chinese: false), "just now")
        XCTAssertEqual(QuotaHealthState.staleAgeLabel(since: extremeFuture, now: baseNow, chinese: true), "刚刚")
        XCTAssertNil(QuotaHealthState.staleAgeLabel(since: nanDate, now: baseNow, chinese: false))
        XCTAssertNil(QuotaHealthState.staleAgeLabel(since: infDate, now: baseNow, chinese: false))
        XCTAssertNil(QuotaHealthState.staleAgeLabel(since: negInfDate, now: baseNow, chinese: false))
        XCTAssertEqual(
            QuotaHealthState.staleAgeLabel(since: baseNow.addingTimeInterval(-180), now: baseNow, chinese: false),
            "3m ago"
        )

        XCTAssertTrue(DashboardView.activityAge(extremePast, now: baseNow, chinese: false).hasSuffix("min ago"))
        XCTAssertEqual(DashboardView.activityAge(extremeFuture, now: baseNow, chinese: false), "active just now")
        XCTAssertEqual(DashboardView.activityAge(extremeFuture, now: baseNow, chinese: true), "刚刚活跃")
        XCTAssertEqual(DashboardView.activityAge(nanDate, now: baseNow, chinese: false), "active just now")
        XCTAssertEqual(DashboardView.activityAge(infDate, now: baseNow, chinese: false), "active just now")
        XCTAssertEqual(DashboardView.activityAge(negInfDate, now: baseNow, chinese: false), "active just now")

        XCTAssertTrue(DashboardView.compactActivityAge(extremePast, now: baseNow, chinese: false).hasSuffix("m ago"))
        XCTAssertEqual(DashboardView.compactActivityAge(extremeFuture, now: baseNow, chinese: false), "now")
        XCTAssertEqual(DashboardView.compactActivityAge(extremeFuture, now: baseNow, chinese: true), "刚刚")
        XCTAssertEqual(DashboardView.compactActivityAge(nanDate, now: baseNow, chinese: false), "now")
        XCTAssertEqual(DashboardView.compactActivityAge(infDate, now: baseNow, chinese: false), "now")
        XCTAssertEqual(DashboardView.compactActivityAge(negInfDate, now: baseNow, chinese: false), "now")
    }
}
