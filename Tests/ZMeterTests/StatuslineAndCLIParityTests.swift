import Foundation
import XCTest
@testable import ZMeterCore

final class StatuslineAndCLIParityTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "StatuslineParityTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeSampleQuotas(baseDate: Date) -> [ProviderQuota] {
        let claude = ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            sessionRemainingPercent: 78.0,
            sessionResetsAt: baseDate.addingTimeInterval(2 * 3600 + 14 * 60),
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: 64.0,
            weeklyResetsAt: baseDate.addingTimeInterval(3 * 86400),
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 78.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 64.0, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let codex = ProviderQuota(
            provider: "Codex",
            canonicalKey: "codex",
            plan: "Pro",
            sessionRemainingPercent: 12.0,
            sessionResetsAt: baseDate.addingTimeInterval(3600),
            sessionWindowDuration: QuotaWindowDuration.session,
            weeklyRemainingPercent: 88.0,
            weeklyResetsAt: baseDate.addingTimeInterval(5 * 86400),
            weeklyWindowDuration: QuotaWindowDuration.weekly,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 12.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 88.0, remainingLabel: nil, resetsAt: nil)
            ]
        )
        return [claude, codex]
    }

    private func makeSampleAgents() -> [AgentUsage] {
        let claudeAgent = AgentUsage(
            id: "claude",
            today: Bucket(tokens: 500_000, messages: 12, estimatedCostUSD: 4.20, pricedTokens: 500_000),
            week: Bucket(tokens: 2_000_000, messages: 60, estimatedCostUSD: 16.50, pricedTokens: 2_000_000),
            month: Bucket(tokens: 8_000_000, messages: 240, estimatedCostUSD: 62.00, pricedTokens: 8_000_000),
            all: Bucket(tokens: 20_000_000, messages: 600, estimatedCostUSD: 155.00, pricedTokens: 20_000_000),
            models: [
                AgentModelRow(
                    model: "claude-opus-4-6",
                    tokens: 500_000,
                    input: 200_000,
                    output: 100_000,
                    cacheRead: 200_000,
                    estimatedCostUSD: 4.20,
                    pricedTokens: 500_000
                )
            ]
        )
        let codexAgent = AgentUsage(
            id: "codex",
            today: Bucket(tokens: 250_000, messages: 5, estimatedCostUSD: 1.80, pricedTokens: 250_000),
            week: Bucket(tokens: 1_000_000, messages: 20, estimatedCostUSD: 7.50, pricedTokens: 1_000_000),
            month: Bucket(tokens: 4_000_000, messages: 80, estimatedCostUSD: 28.00, pricedTokens: 4_000_000),
            all: Bucket(tokens: 10_000_000, messages: 200, estimatedCostUSD: 70.00, pricedTokens: 10_000_000),
            models: [
                AgentModelRow(
                    model: "gpt-5-codex",
                    tokens: 250_000,
                    input: 150_000,
                    output: 50000,
                    cacheRead: 50000,
                    estimatedCostUSD: 1.80,
                    pricedTokens: 250_000
                )
            ]
        )
        return [claudeAgent, codexAgent]
    }

    private func makeSnapshot(baseDate: Date = Date(timeIntervalSince1970: 1_760_000_000)) -> CachedSnapshot {
        CachedSnapshot(
            generatedAt: baseDate,
            quotaUpdatedAt: baseDate,
            isQuotaStale: false,
            activeDays: 14,
            today: Bucket(tokens: 750_000, messages: 17, estimatedCostUSD: 6.00, pricedTokens: 750_000),
            week: Bucket(tokens: 3_000_000, messages: 80, estimatedCostUSD: 24.00, pricedTokens: 3_000_000),
            month: Bucket(tokens: 12_000_000, messages: 320, estimatedCostUSD: 90.00, pricedTokens: 12_000_000),
            all: Bucket(tokens: 30_000_000, messages: 800, estimatedCostUSD: 225.00, pricedTokens: 30_000_000),
            agents: makeSampleAgents(),
            liveAgents: [],
            quotas: makeSampleQuotas(baseDate: baseDate),
            statusBarProviderKeys: ["claude", "codex"]
        )
    }

    func testStatuslineConfigPersistenceRoundTripAndSanitization() throws {
        let suiteName = "com.zmeter.tests.statusline.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(StatuslineConfigPersistence.load(from: defaults), .default)

        var config = StatuslineConfig(
            show5h: true,
            show7d: false,
            showProgressBar: true,
            showPace: true,
            showResetCountdown: true,
            showTokens: false,
            showCost: true,
            ansiMode: .pace,
            providerFilter: "  Anthropic  "
        )
        StatuslineConfigPersistence.save(config, to: defaults)

        let loaded = StatuslineConfigPersistence.load(from: defaults)
        XCTAssertEqual(loaded.providerFilter, "claude")
        XCTAssertEqual(loaded.ansiMode, .pace)
        XCTAssertTrue(loaded.showProgressBar)
        XCTAssertTrue(loaded.showCost)
        XCTAssertFalse(loaded.showTokens)

        config.toggle(.cost)
        XCTAssertFalse(config.isEnabled(.cost))
    }

    func testCLIOptionsParseCostAndProviderFlags() throws {
        let costText = try ZMeterCLIOptions.parse(["cost", "--provider", "claude", "--format", "text"])
        XCTAssertEqual(costText.command, .cost)
        XCTAssertEqual(costText.provider, "claude")
        XCTAssertEqual(costText.format, .text)

        let costJSON = try ZMeterCLIOptions.parse(["cost", "--provider=codex", "--format=json"])
        XCTAssertEqual(costJSON.command, .cost)
        XCTAssertEqual(costJSON.provider, "codex")
        XCTAssertEqual(costJSON.format, .json)

        let statusline = try ZMeterCLIOptions.parse(["statusline", "--provider", "anthropic"])
        XCTAssertEqual(statusline.command, .statusline)
        XCTAssertEqual(statusline.provider, "anthropic")

        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["cost", "--provider"]))
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["usage", "--provider="]))
    }

    func testStatuslineRendersSegmentsANSIColorsAndProviderFilter() {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSnapshot(baseDate: baseDate)
        let config = StatuslineConfig(
            show5h: true,
            show7d: true,
            showProgressBar: true,
            showPace: true,
            showResetCountdown: true,
            showTokens: false,
            showCost: true,
            ansiMode: .off
        )

        let plain = CLIFormatter.formatStatusline(
            snapshot,
            config: config,
            provider: "claude",
            now: baseDate
        )
        XCTAssertTrue(plain.contains("Claude"))
        XCTAssertFalse(plain.contains("Codex"))
        XCTAssertTrue(plain.contains("5h 78%"))
        XCTAssertTrue(plain.contains("7d 64%"))
        XCTAssertTrue(plain.contains("▓"))
        XCTAssertTrue(plain.contains("2h14m"))
        XCTAssertTrue(plain.contains("$4.20"))
        XCTAssertFalse(plain.contains("\u{001B}["))

        var basicConfig = config
        basicConfig.ansiMode = .basic
        let basic = CLIFormatter.formatStatusline(snapshot, config: basicConfig, provider: "claude", now: baseDate)
        XCTAssertTrue(basic.contains("\u{001B}[32m"))
        XCTAssertTrue(basic.contains("\u{001B}[33m"))
        XCTAssertTrue(basic.contains("\u{001B}[0m"))

        var paceConfig = config
        paceConfig.ansiMode = .pace
        let hotCodex = CLIFormatter.formatStatusline(snapshot, config: paceConfig, provider: "codex", now: baseDate)
        XCTAssertTrue(hotCodex.contains("Hot"))
        XCTAssertTrue(hotCodex.contains("\u{001B}[31m"))
    }

    func testCostTextAndJSONHonorProviderFilter() throws {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSnapshot(baseDate: baseDate)

        let allText = CLIFormatter.formatCostText(snapshot, stale: false, ageSeconds: 10)
        XCTAssertTrue(allText.contains("Today: $6.00"))
        XCTAssertTrue(allText.contains("All:   $225.00"))
        XCTAssertTrue(allText.contains("claude-opus-4-6"))
        XCTAssertTrue(allText.contains("gpt-5-codex"))

        let claudeJSON = try CLIFormatter.formatCostJSON(
            snapshot,
            provider: "anthropic",
            stale: false,
            ageSeconds: 10
        )
        let decoded = try SnapshotCache.makeDecoder().decode(CLICostPayload.self, from: Data(claudeJSON.utf8))
        XCTAssertEqual(decoded.provider, "claude")
        XCTAssertEqual(decoded.today.estimatedCostUSD, 4.20, accuracy: 0.001)
        XCTAssertEqual(decoded.week.estimatedCostUSD, 16.50, accuracy: 0.001)
        XCTAssertEqual(decoded.month.estimatedCostUSD, 62.00, accuracy: 0.001)
        XCTAssertEqual(decoded.all.estimatedCostUSD, 155.00, accuracy: 0.001)
        XCTAssertEqual(decoded.models.map(\.model), ["claude-opus-4-6"])
    }

    func testCLIRunnerAppliesProviderFilterAndSharedStatuslineConfig() throws {
        let dir = try makeTempDir()
        let cache = SnapshotCache(cacheURL: dir.appending(component: "snapshot.json"))
        let now = Date(timeIntervalSince1970: 1_760_000_030)
        try cache.write(makeSnapshot(baseDate: now.addingTimeInterval(-30)))

        let suiteName = "com.zmeter.tests.runner.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        StatuslineConfigPersistence.save(
            StatuslineConfig(show5h: true, show7d: false, showTokens: false, showCost: true),
            to: defaults
        )

        let runner = ZMeterCLIRunner(cache: cache, defaults: defaults, now: { now })

        let statusOut = runner.execute(ZMeterCLIOptions(command: .statusline, provider: "claude"))
        XCTAssertEqual(statusOut.exitCode, 0)
        XCTAssertTrue(statusOut.stdout.contains("Claude 5h 78%"))
        XCTAssertTrue(statusOut.stdout.contains("$4.20"))
        XCTAssertFalse(statusOut.stdout.contains("Codex"))

        let usageOut = runner.execute(ZMeterCLIOptions(command: .usage, format: .json, provider: "codex"))
        XCTAssertEqual(usageOut.exitCode, 0)
        let usage = try SnapshotCache.makeDecoder().decode(CLIUsagePayload.self, from: Data(usageOut.stdout.utf8))
        XCTAssertEqual(usage.agents.map(\.id), ["codex"])
        XCTAssertEqual(usage.quotas.map(\.canonicalKey), ["codex"])

        let quotaOut = runner.execute(ZMeterCLIOptions(command: .quota, format: .json, provider: "claude"))
        XCTAssertEqual(quotaOut.exitCode, 0)
        let quota = try SnapshotCache.makeDecoder().decode(CLIQuotaPayload.self, from: Data(quotaOut.stdout.utf8))
        XCTAssertEqual(quota.quotas.map(\.canonicalKey), ["claude"])

        let costOut = runner.execute(ZMeterCLIOptions(command: .cost, format: .json, provider: "claude"))
        XCTAssertEqual(costOut.exitCode, 0)
        let cost = try SnapshotCache.makeDecoder().decode(CLICostPayload.self, from: Data(costOut.stdout.utf8))
        XCTAssertEqual(cost.today.estimatedCostUSD, 4.20, accuracy: 0.001)
    }
}

final class CLIInstallerAndClaudeCodeTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "CLIInstallerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testCLIInstallerPrefersHomebrewBeforePrimaryAndFallback() throws {
        let dir = try makeTempDir()
        let source = dir.appending(component: "zmeter-bin")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: source)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: source.path(percentEncoded: false)
        )

        let homebrewDir = dir.appending(component: "homebrew-bin")
        let usrLocalDir = dir.appending(component: "usr-local-bin")
        let fallbackDir = dir.appending(component: "local-bin")
        try FileManager.default.createDirectory(at: homebrewDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: usrLocalDir, withIntermediateDirectories: true)

        let preferred = try CLIInstaller.install(
            sourceURL: source,
            candidateDirs: [homebrewDir, usrLocalDir, fallbackDir]
        )
        XCTAssertFalse(preferred.usedFallbackDirectory)
        XCTAssertEqual(
            preferred.destinationPath,
            homebrewDir.appending(component: "zmeter").path(percentEncoded: false)
        )
        XCTAssertEqual(
            CLIInstaller.existingInstallPath(candidateDirs: [homebrewDir, usrLocalDir, fallbackDir]),
            preferred.destinationPath
        )

        let roHomebrew = dir.appending(component: "ro-homebrew")
        try FileManager.default.createDirectory(at: roHomebrew, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555],
            ofItemAtPath: roHomebrew.path(percentEncoded: false)
        )
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: roHomebrew.path(percentEncoded: false)
            )
        }

        let secondary = try CLIInstaller.install(
            sourceURL: source,
            candidateDirs: [roHomebrew, usrLocalDir, fallbackDir]
        )
        XCTAssertFalse(secondary.usedFallbackDirectory)
        XCTAssertEqual(
            secondary.destinationPath,
            usrLocalDir.appending(component: "zmeter").path(percentEncoded: false)
        )
    }

    func testClaudeCodeSettingsInstallerMergesBacksUpAndResetsCleanly() throws {
        let dir = try makeTempDir()
        let settingsURL = dir.appending(path: ".claude/settings.json")
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let original = """
        {
          "model": "claude-opus-4-6",
          "permissions": {
            "allow": ["Bash(git status)"]
          }
        }
        """
        try Data(original.utf8).write(to: settingsURL)

        let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)
        XCTAssertFalse(ClaudeCodeSettingsInstaller.status(settingsURL: settingsURL).isConfigured)

        let installed = try ClaudeCodeSettingsInstaller.install(settingsURL: settingsURL, now: fixedDate)
        XCTAssertNotNil(installed.backupPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.backupPath ?? ""))
        XCTAssertTrue(ClaudeCodeSettingsInstaller.status(settingsURL: settingsURL).isConfigured)

        let mergedData = try Data(contentsOf: settingsURL)
        let merged = try XCTUnwrap(JSONSerialization.jsonObject(with: mergedData) as? [String: Any])
        XCTAssertEqual(merged["model"] as? String, "claude-opus-4-6")
        XCTAssertNotNil(merged["permissions"])
        let statusLine = try XCTUnwrap(merged["statusLine"] as? [String: Any])
        XCTAssertEqual(statusLine["type"] as? String, "command")
        XCTAssertEqual(statusLine["command"] as? String, "zmeter statusline")

        let reset = try ClaudeCodeSettingsInstaller.reset(settingsURL: settingsURL, now: fixedDate)
        XCTAssertTrue(reset.removedEntry)
        XCTAssertNotNil(reset.backupPath)
        XCTAssertFalse(ClaudeCodeSettingsInstaller.status(settingsURL: settingsURL).isConfigured)

        let afterResetData = try Data(contentsOf: settingsURL)
        let afterReset = try XCTUnwrap(JSONSerialization.jsonObject(with: afterResetData) as? [String: Any])
        XCTAssertNil(afterReset["statusLine"])
        XCTAssertEqual(afterReset["model"] as? String, "claude-opus-4-6")
        XCTAssertNotNil(afterReset["permissions"])

        XCTAssertTrue(ClaudeCodeSettingsInstaller.shellSnippet().contains("zmeter statusline"))
    }

    func testClaudeCodeSettingsInstallerRejectsInvalidJSON() throws {
        let dir = try makeTempDir()
        let settingsURL = dir.appending(component: "settings.json")
        try Data("[1, 2, 3]".utf8).write(to: settingsURL)

        XCTAssertThrowsError(try ClaudeCodeSettingsInstaller.install(settingsURL: settingsURL)) { error in
            XCTAssertEqual(
                error as? ClaudeCodeInstallError,
                .invalidJSON(path: settingsURL.path(percentEncoded: false))
            )
        }
    }
}
