import Foundation
import XCTest
@testable import ZMeterCore

final class HiddenQuotaCLITests: XCTestCase {
    private func makeSnapshotWithCopilot(baseDate: Date) -> CachedSnapshot {
        let claude = ProviderQuota(
            provider: "Claude", canonicalKey: "claude", plan: "Max",
            sessionRemainingPercent: 82.4, sessionResetsAt: baseDate.addingTimeInterval(3600),
            weeklyRemainingPercent: 64.1, weeklyResetsAt: baseDate.addingTimeInterval(86400),
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 82.4, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 64.1, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let codex = ProviderQuota(
            provider: "Codex", canonicalKey: "codex", plan: "Pro",
            sessionRemainingPercent: 45.0, sessionResetsAt: baseDate.addingTimeInterval(7200),
            weeklyRemainingPercent: 91.0, weeklyResetsAt: baseDate.addingTimeInterval(172_800),
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 45.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 91.0, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let copilot = ProviderQuota(
            provider: "Copilot", canonicalKey: "copilot", plan: "Individual",
            sessionRemainingPercent: nil, sessionResetsAt: nil,
            weeklyRemainingPercent: nil, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Chat", remainingPercent: 100, remainingLabel: nil, resetsAt: nil)]
        )
        let bucket = Bucket(tokens: 1_250_000, messages: 42, input: 300_000, output: 150_000, cacheRead: 800_000)
        return CachedSnapshot(
            generatedAt: baseDate, quotaUpdatedAt: baseDate, isQuotaStale: false, activeDays: 1,
            today: bucket, week: bucket, month: bucket, all: bucket,
            agents: [], liveAgents: [],
            quotas: [claude, codex, copilot],
            statusBarProviderKeys: ["claude", "codex"]
        )
    }

    func testCLIFormatterExcludesHiddenProvidersUncustomized() throws {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSnapshotWithCopilot(baseDate: baseDate)
        let settings = QuotaDisplaySettings(hiddenProviderKeys: ["claude", "copilot"])
        XCTAssertEqual(
            CLIFormatter.orderedActiveQuotas(from: snapshot, settings: settings).map(\.canonicalKey),
            ["codex"]
        )
        let status = CLIFormatter.formatStatusline(
            snapshot, settings: settings, maxAge: 600, now: baseDate.addingTimeInterval(30)
        )
        XCTAssertFalse(status.contains("Claude"))
        XCTAssertFalse(status.contains("Copilot"))
        XCTAssertTrue(status.contains("Codex"))

        let text = CLIFormatter.formatQuotaText(snapshot, settings: settings, stale: false, ageSeconds: 10)
        XCTAssertFalse(text.contains("Claude"))
        XCTAssertFalse(text.contains("Copilot"))
        XCTAssertTrue(text.contains("Codex"))

        let json = try CLIFormatter.formatQuotaJSON(snapshot, settings: settings, stale: false, ageSeconds: 10)
        let decoded = try SnapshotCache.makeDecoder().decode(CLIQuotaPayload.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.statusBarProviderKeys, ["codex"])
        XCTAssertEqual(decoded.quotas.map(\.canonicalKey), ["codex"])
    }

    func testCLIFormatterExcludesHiddenProvidersCustomized() throws {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSnapshotWithCopilot(baseDate: baseDate)
        let settings = QuotaDisplaySettings(
            statusBarProviderKeys: ["claude", "codex"],
            hiddenProviderKeys: ["codex", "github-copilot"],
            hasCustomized: true
        )
        XCTAssertEqual(
            CLIFormatter.orderedActiveQuotas(from: snapshot, settings: settings).map(\.canonicalKey),
            ["claude"]
        )
        let status = CLIFormatter.formatStatusline(
            snapshot, settings: settings, maxAge: 600, now: baseDate.addingTimeInterval(30)
        )
        XCTAssertTrue(status.contains("Claude"))
        XCTAssertFalse(status.contains("Codex"))
        XCTAssertFalse(status.contains("Copilot"))

        let text = CLIFormatter.formatQuotaText(snapshot, settings: settings, stale: false, ageSeconds: 10)
        XCTAssertTrue(text.contains("Claude"))
        XCTAssertFalse(text.contains("Codex"))
        XCTAssertFalse(text.contains("Copilot"))

        let json = try CLIFormatter.formatQuotaJSON(snapshot, settings: settings, stale: false, ageSeconds: 10)
        let decoded = try SnapshotCache.makeDecoder().decode(CLIQuotaPayload.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.statusBarProviderKeys, ["claude"])
        XCTAssertEqual(decoded.quotas.map(\.canonicalKey), ["claude"])
    }

    func testUsageFormattingExcludesHiddenProvidersAndBackfills() throws {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSnapshotWithCopilot(baseDate: baseDate)
        let settings = QuotaDisplaySettings(
            statusBarProviderKeys: ["claude"],
            hiddenProviderKeys: ["claude", "copilot"],
            hasCustomized: true
        )

        let usageText = CLIFormatter.formatUsageText(snapshot, settings: settings, stale: false, ageSeconds: 10)
        XCTAssertFalse(usageText.contains("Claude"))
        XCTAssertFalse(usageText.contains("Copilot"))
        XCTAssertTrue(usageText.contains("Codex"))

        let usageJSON = try CLIFormatter.formatUsageJSON(snapshot, settings: settings, stale: false, ageSeconds: 10)
        let decoded = try SnapshotCache.makeDecoder().decode(CLIUsagePayload.self, from: Data(usageJSON.utf8))
        XCTAssertEqual(decoded.statusBarProviderKeys, ["codex"])
        XCTAssertEqual(decoded.quotas.map(\.canonicalKey), ["codex"])

        let allHidden = QuotaDisplaySettings(hiddenProviderKeys: ["claude", "codex", "copilot"], hasCustomized: true)
        let emptyText = CLIFormatter.formatUsageText(snapshot, settings: allHidden, stale: false, ageSeconds: 10)
        XCTAssertFalse(emptyText.contains("Quotas:"))
        let emptyJSON = try CLIFormatter.formatUsageJSON(snapshot, settings: allHidden, stale: false, ageSeconds: 10)
        let emptyDecoded = try SnapshotCache.makeDecoder().decode(CLIUsagePayload.self, from: Data(emptyJSON.utf8))
        XCTAssertTrue(emptyDecoded.statusBarProviderKeys.isEmpty)
        XCTAssertTrue(emptyDecoded.quotas.isEmpty)
    }

    func testCLIRunnerUsageRespectsHiddenProviders() throws {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSnapshotWithCopilot(baseDate: baseDate)
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "HiddenQuotaCLITests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let cache = SnapshotCache(cacheURL: dir.appending(component: "snapshot.json"))
        try cache.write(snapshot)

        let suiteName = "com.zmeter.tests.hiddenusage.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        QuotaDisplayPersistence.save(
            QuotaDisplaySettings(
                statusBarProviderKeys: ["claude"],
                hiddenProviderKeys: ["claude", "copilot"],
                hasCustomized: true
            ),
            to: defaults
        )

        let runner = ZMeterCLIRunner(cache: cache, defaults: defaults, now: { baseDate.addingTimeInterval(20) })
        let textOut = runner.execute(ZMeterCLIOptions(command: .usage, format: .text))
        XCTAssertEqual(textOut.exitCode, 0)
        XCTAssertFalse(textOut.stdout.contains("Claude"))
        XCTAssertFalse(textOut.stdout.contains("Copilot"))
        XCTAssertTrue(textOut.stdout.contains("Codex"))

        let jsonOut = runner.execute(ZMeterCLIOptions(command: .usage, format: .json))
        XCTAssertEqual(jsonOut.exitCode, 0)
        let decoded = try SnapshotCache.makeDecoder().decode(CLIUsagePayload.self, from: Data(jsonOut.stdout.utf8))
        XCTAssertEqual(decoded.statusBarProviderKeys, ["codex"])
        XCTAssertEqual(decoded.quotas.map(\.canonicalKey), ["codex"])
    }
}
