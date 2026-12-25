import Foundation
import XCTest
@testable import ZMeterCore

final class ZMeterCoreCLITests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterCoreCLITests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeSampleSnapshot(
        generatedAt: Date = Date(timeIntervalSince1970: 1_760_000_000),
        isQuotaStale: Bool = false,
        statusBarProviderKeys: [String] = ["claude", "codex"]
    ) -> CachedSnapshot {
        let claudeQuota = ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            sessionRemainingPercent: 82.4,
            sessionResetsAt: generatedAt.addingTimeInterval(3600),
            weeklyRemainingPercent: 64.1,
            weeklyResetsAt: generatedAt.addingTimeInterval(86400),
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 82.4, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 64.1, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let codexQuota = ProviderQuota(
            provider: "Codex",
            canonicalKey: "codex",
            plan: "Pro",
            sessionRemainingPercent: 45.0,
            sessionResetsAt: generatedAt.addingTimeInterval(7200),
            weeklyRemainingPercent: 91.0,
            weeklyResetsAt: generatedAt.addingTimeInterval(172_800),
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 45.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 91.0, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let today = Bucket(tokens: 1_250_000, messages: 42, input: 300_000, output: 150_000, cacheRead: 800_000)
        let week = Bucket(tokens: 8_500_000, messages: 210, input: 2_000_000, output: 1_000_000, cacheRead: 5_500_000)
        let month = Bucket(
            tokens: 32_000_000,
            messages: 900,
            input: 8_000_000,
            output: 4_000_000,
            cacheRead: 20_000_000
        )
        let all = Bucket(
            tokens: 120_000_000,
            messages: 3400,
            input: 30_000_000,
            output: 15_000_000,
            cacheRead: 75_000_000
        )

        let agent = AgentUsage(
            id: "claude",
            today: today,
            week: week,
            month: month,
            all: all,
            models: [
                AgentModelRow(
                    model: "claude-opus-4-6",
                    tokens: 1_250_000,
                    input: 300_000,
                    output: 150_000,
                    cacheRead: 800_000
                )
            ]
        )
        let liveAgent = LiveAgent(
            id: "claude",
            hour: LiveAgent.HourStat(tokens: 240_000, messages: 8),
            lastActivity: generatedAt,
            today: today,
            models: ["claude-opus-4-6"]
        )

        return CachedSnapshot(
            generatedAt: generatedAt,
            quotaUpdatedAt: generatedAt,
            isQuotaStale: isQuotaStale,
            activeDays: 28,
            today: today,
            week: week,
            month: month,
            all: all,
            agents: [agent],
            liveAgents: [liveAgent],
            quotas: [claudeQuota, codexQuota],
            statusBarProviderKeys: statusBarProviderKeys
        )
    }

    func testSnapshotCacheAtomicRoundTripAndZeroPII() throws {
        let dir = try makeTempDir()
        let cacheURL = dir.appending(path: "nested/snapshot.json")
        let cache = SnapshotCache(cacheURL: cacheURL)
        XCTAssertNil(cache.read())

        let expected = makeSampleSnapshot()
        try cache.write(expected)

        let decoded = try XCTUnwrap(cache.read())
        XCTAssertEqual(decoded, expected)

        let raw = try String(contentsOf: cacheURL, encoding: .utf8)
        XCTAssertFalse(raw.contains("apiKey"))
        XCTAssertFalse(raw.contains("oauth"))
        XCTAssertFalse(raw.contains("email"))
    }

    func testSnapshotCacheReturnsNilOnCorruptJSON() throws {
        let dir = try makeTempDir()
        let cacheURL = dir.appending(component: "snapshot.json")
        try Data("{not-valid-json".utf8).write(to: cacheURL)

        let cache = SnapshotCache(cacheURL: cacheURL)
        XCTAssertNil(cache.read())
    }

    func testStatuslineFormattingRespectsSettingsOrderAndStaleness() {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSampleSnapshot(generatedAt: baseDate)
        let settings = QuotaDisplaySettings(
            statusBarProviderKeys: ["codex", "claude"],
            hasCustomized: true
        )

        let freshLine = CLIFormatter.formatStatusline(
            snapshot,
            settings: settings,
            maxAge: 600,
            now: baseDate.addingTimeInterval(30)
        )
        XCTAssertEqual(freshLine, "Codex 5h 45% · 7d 91% | Claude 5h 82% · 7d 64% | Today 1.3M tok")
        XCTAssertFalse(freshLine.contains("\n"))
        XCTAssertFalse(freshLine.contains("stale"))

        let staleLine = CLIFormatter.formatStatusline(
            snapshot,
            settings: settings,
            maxAge: 600,
            now: baseDate.addingTimeInterval(900)
        )
        XCTAssertTrue(staleLine.hasSuffix("(stale 15m)"))
    }

    func testUsageAndQuotaJSONFormattingProduceValidJSON() throws {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let snapshot = makeSampleSnapshot(generatedAt: baseDate)

        let usageJSON = try CLIFormatter.formatUsageJSON(snapshot, stale: false, ageSeconds: 12)
        let usageDecoded = try SnapshotCache.makeDecoder().decode(
            CLIUsagePayload.self,
            from: Data(usageJSON.utf8)
        )
        XCTAssertEqual(usageDecoded.today.tokens, 1_250_000)
        XCTAssertEqual(usageDecoded.agents.count, 1)
        XCTAssertEqual(usageDecoded.liveAgents.count, 1)
        XCTAssertEqual(usageDecoded.quotas.count, 2)
        XCTAssertFalse(usageDecoded.stale)

        let quotaJSON = try CLIFormatter.formatQuotaJSON(
            snapshot,
            settings: QuotaDisplaySettings(statusBarProviderKeys: ["codex"], hasCustomized: true),
            stale: true,
            ageSeconds: 420
        )
        let quotaDecoded = try SnapshotCache.makeDecoder().decode(
            CLIQuotaPayload.self,
            from: Data(quotaJSON.utf8)
        )
        XCTAssertEqual(quotaDecoded.statusBarProviderKeys, ["codex"])
        XCTAssertEqual(quotaDecoded.quotas.first?.canonicalKey, "codex")
        XCTAssertTrue(quotaDecoded.stale)
    }

    func testCLIOptionParsing() throws {
        let statusline = try ZMeterCLIOptions.parse(["statusline", "--max-age", "120"])
        XCTAssertEqual(statusline.command, .statusline)
        XCTAssertEqual(statusline.maxAge, 120)
        XCTAssertFalse(statusline.fresh)

        let usage = try ZMeterCLIOptions.parse(["usage", "--format", "json", "--fresh", "--max-age=60"])
        XCTAssertEqual(usage.command, .usage)
        XCTAssertEqual(usage.format, .json)
        XCTAssertTrue(usage.fresh)
        XCTAssertEqual(usage.maxAge, 60)

        let quota = try ZMeterCLIOptions.parse(["quota", "--format=text"])
        XCTAssertEqual(quota.command, .quota)
        XCTAssertEqual(quota.format, .text)

        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["unknown"]))
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["usage", "--format", "xml"]))
        XCTAssertThrowsError(try ZMeterCLIOptions.parse(["usage", "--max-age", "-5"]))
    }

    func testCLIRunnerStatuslineReadsCacheWithoutLiveFetch() throws {
        let dir = try makeTempDir()
        let cache = SnapshotCache(cacheURL: dir.appending(component: "snapshot.json"))
        let now = Date(timeIntervalSince1970: 1_760_000_100)
        try cache.write(makeSampleSnapshot(generatedAt: now.addingTimeInterval(-20)))

        let suiteName = "com.zmeter.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        var liveFetchCalled = false
        let runner = ZMeterCLIRunner(
            cache: cache,
            defaults: defaults,
            now: { now },
            fetchUsageLive: { _ in
                liveFetchCalled = true
                throw TokscaleError.binaryNotFound
            },
            fetchQuotaLive: { _ in
                liveFetchCalled = true
                throw TokscaleError.binaryNotFound
            }
        )

        let output = runner.execute(ZMeterCLIOptions(command: .statusline))
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertFalse(liveFetchCalled)
        XCTAssertTrue(output.stdout.contains("Today 1.3M tok"))
        XCTAssertTrue(output.stderr.isEmpty)
    }

    func testCLIRunnerUsageMissingTokscaleExitsNonZeroWithActionableStderr() throws {
        let dir = try makeTempDir()
        let cache = SnapshotCache(cacheURL: dir.appending(component: "missing.json"))
        let suiteName = "com.zmeter.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let runner = ZMeterCLIRunner(
            cache: cache,
            defaults: defaults,
            now: Date.init,
            fetchUsageLive: { _ in throw TokscaleError.binaryNotFound },
            fetchQuotaLive: { _ in throw TokscaleError.binaryNotFound }
        )

        let output = runner.execute(ZMeterCLIOptions(command: .usage, format: .json))
        XCTAssertNotEqual(output.exitCode, 0)
        XCTAssertTrue(output.stdout.isEmpty)
        XCTAssertTrue(output.stderr.contains("tokscale"))
        XCTAssertTrue(output.stderr.contains("npm install -g tokscale"))
    }

    func testCLIRunnerUsageRedactsTokscaleErrorStderr() throws {
        let dir = try makeTempDir()
        let cache = SnapshotCache(cacheURL: dir.appending(component: "missing.json"))
        let suiteName = "com.zmeter.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let rawMessage = "HTTP 401 Authorization: Bearer PLACEHOLDER_TOKEN_12345 /Users/alice/.config"
        let runner = ZMeterCLIRunner(
            cache: cache,
            defaults: defaults,
            now: Date.init,
            fetchUsageLive: { _ in throw TokscaleError.executionFailed(exitCode: 1, message: rawMessage) },
            fetchQuotaLive: { _ in throw TokscaleError.binaryNotFound }
        )

        let output = runner.execute(ZMeterCLIOptions(command: .usage, format: .json))
        XCTAssertEqual(output.exitCode, 1)
        XCTAssertTrue(output.stdout.isEmpty)
        XCTAssertTrue(output.stderr.hasPrefix("Error: tokscale exited with code 1:"))
        XCTAssertTrue(output.stderr.contains("[REDACTED]"))
        XCTAssertTrue(output.stderr.contains("/Users/<redacted>/.config"))
        XCTAssertFalse(output.stderr.contains("PLACEHOLDER_TOKEN_12345"))
        XCTAssertFalse(output.stderr.contains("/Users/alice"))
    }

    func testCLIRunnerQuotaRedactsQuotaFetchFailureStderr() throws {
        let dir = try makeTempDir()
        let cache = SnapshotCache(cacheURL: dir.appending(component: "missing.json"))
        let suiteName = "com.zmeter.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let rawMessage = "HTTP 401 Authorization: Bearer PLACEHOLDER_TOKEN_12345 /Users/alice/.config"
        let quotaError = QuotaFetchFailure(
            underlying: TokscaleError.executionFailed(exitCode: 1, message: rawMessage),
            sourceHealth: []
        )
        let runner = ZMeterCLIRunner(
            cache: cache,
            defaults: defaults,
            now: Date.init,
            fetchUsageLive: { _ in throw TokscaleError.binaryNotFound },
            fetchQuotaLive: { _ in throw quotaError }
        )

        let output = runner.execute(ZMeterCLIOptions(command: .quota, format: .json))
        XCTAssertEqual(output.exitCode, 1)
        XCTAssertTrue(output.stdout.isEmpty)
        XCTAssertTrue(output.stderr.hasPrefix("Error: tokscale exited with code 1:"))
        XCTAssertTrue(output.stderr.contains("[REDACTED]"))
        XCTAssertTrue(output.stderr.contains("/Users/<redacted>/.config"))
        XCTAssertFalse(output.stderr.contains("PLACEHOLDER_TOKEN_12345"))
        XCTAssertFalse(output.stderr.contains("/Users/alice"))
    }

    func testCLIRunnerPreservesEmptyTokscaleErrorAndRedactsParseError() throws {
        let dir = try makeTempDir()
        let cache = SnapshotCache(cacheURL: dir.appending(component: "missing.json"))
        let suiteName = "com.zmeter.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let runner = ZMeterCLIRunner(
            cache: cache,
            defaults: defaults,
            now: Date.init,
            fetchUsageLive: { _ in throw TokscaleError.executionFailed(exitCode: 1, message: "") },
            fetchQuotaLive: { _ in throw TokscaleError.binaryNotFound }
        )

        let emptyOutput = runner.execute(ZMeterCLIOptions(command: .usage, format: .text))
        XCTAssertEqual(emptyOutput.exitCode, 1)
        XCTAssertEqual(emptyOutput.stderr, "Error: tokscale exited with code 1")

        let parseOutput = ZMeterCLIRunner.run(
            arguments: ["usage", "--format", "Bearer PLACEHOLDER_TOKEN_12345 /Users/alice/.config"]
        )
        XCTAssertEqual(parseOutput.exitCode, 2)
        XCTAssertTrue(parseOutput.stdout.isEmpty)
        XCTAssertTrue(parseOutput.stderr.hasPrefix("Error: "))
        XCTAssertTrue(parseOutput.stderr.contains("[REDACTED]"))
        XCTAssertTrue(parseOutput.stderr.contains("/Users/<redacted>/.config"))
        XCTAssertFalse(parseOutput.stderr.contains("PLACEHOLDER_TOKEN_12345"))
        XCTAssertFalse(parseOutput.stderr.contains("/Users/alice"))
    }

    func testCLIRunnerUsageFreshReturnsValidJSON() throws {
        let dir = try makeTempDir()
        let cache = SnapshotCache(cacheURL: dir.appending(component: "snapshot.json"))
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let suiteName = "com.zmeter.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let freshSnapshot = makeSampleSnapshot(generatedAt: now)
        let runner = ZMeterCLIRunner(
            cache: cache,
            defaults: defaults,
            now: { now },
            fetchUsageLive: { _ in freshSnapshot },
            fetchQuotaLive: { _ in freshSnapshot }
        )

        let output = runner.execute(ZMeterCLIOptions(command: .usage, format: .json, fresh: true))
        XCTAssertEqual(output.exitCode, 0)
        XCTAssertTrue(output.stderr.isEmpty)
        let decoded = try SnapshotCache.makeDecoder().decode(
            CLIUsagePayload.self,
            from: Data(output.stdout.utf8)
        )
        XCTAssertEqual(decoded.today.tokens, freshSnapshot.today.tokens)
    }

    func testCLIInstallerCreatesReplacesAndFallsBackWhenPrimaryUnwritable() throws {
        let dir = try makeTempDir()
        let source = dir.appending(path: "ZMeter.app/Contents/MacOS/zmeter")
        try FileManager.default.createDirectory(
            at: source.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: source)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: source.path(percentEncoded: false)
        )

        let primaryDir = dir.appending(component: "primary")
        let fallbackDir = dir.appending(component: "fallback")
        try FileManager.default.createDirectory(at: primaryDir, withIntermediateDirectories: true)

        // First install into writable primary directory
        let first = try CLIInstaller.install(
            sourceURL: source,
            primaryDir: primaryDir,
            fallbackDir: fallbackDir
        )
        XCTAssertFalse(first.usedFallbackDirectory)
        XCTAssertEqual(
            first.destinationPath,
            primaryDir.appending(component: "zmeter").path(percentEncoded: false)
        )
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: first.destinationPath),
            source.standardizedFileURL.path(percentEncoded: false)
        )

        // Reinstall replaces existing symlink cleanly
        let second = try CLIInstaller.install(
            sourceURL: source,
            primaryDir: primaryDir,
            fallbackDir: fallbackDir
        )
        XCTAssertEqual(second.destinationPath, first.destinationPath)

        // Unwritable primary directory falls back to fallback directory
        let readOnlyDir = dir.appending(component: "readonly")
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        let readOnlyPath = readOnlyDir.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyPath)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyPath)
        }

        let fallbackResult = try CLIInstaller.install(
            sourceURL: source,
            primaryDir: readOnlyDir,
            fallbackDir: fallbackDir
        )
        XCTAssertTrue(fallbackResult.usedFallbackDirectory)
        XCTAssertEqual(
            fallbackResult.destinationPath,
            fallbackDir.appending(component: "zmeter").path(percentEncoded: false)
        )

        // Non-symlink regular file conflict throws conflictWithNonSymlink
        let conflictDir = dir.appending(component: "conflict")
        try FileManager.default.createDirectory(at: conflictDir, withIntermediateDirectories: true)
        let existingFile = conflictDir.appending(component: "zmeter")
        try Data("binary".utf8).write(to: existingFile)
        XCTAssertThrowsError(
            try CLIInstaller.install(
                sourceURL: source,
                primaryDir: conflictDir,
                fallbackDir: fallbackDir
            )
        ) { error in
            XCTAssertEqual(
                error as? CLIInstallError,
                .conflictWithNonSymlink(path: existingFile.path(percentEncoded: false))
            )
        }
    }

    func testCLIInstallerIsDirectoryOnPATH() {
        let home = URL(filePath: "/Users/alice", directoryHint: .isDirectory)
        let localBin = URL(filePath: "/Users/alice/.local/bin", directoryHint: .isDirectory)
        let localBinTrailing = URL(filePath: "/Users/alice/.local/bin/", directoryHint: .isDirectory)

        let presentCases = [
            "/usr/local/bin:/Users/alice/.local/bin:/usr/bin",
            "/usr/bin:/Users/alice/.local/bin/",
            "~/.local/bin:/usr/bin",
            "$HOME/.local/bin/:/usr/bin",
            "${HOME}/.local/bin:/usr/bin"
        ]
        for pathEnv in presentCases {
            XCTAssertTrue(
                CLIInstaller.isDirectoryOnPATH(localBin, pathEnvironment: pathEnv, homeDirectory: home),
                "Expected PATH '\(pathEnv)' to contain \(localBin.path(percentEncoded: false))"
            )
        }
        XCTAssertTrue(
            CLIInstaller.isDirectoryOnPATH(
                localBinTrailing,
                pathEnvironment: "/usr/bin:/Users/alice/.local/bin",
                homeDirectory: home
            )
        )
        XCTAssertFalse(
            CLIInstaller.isDirectoryOnPATH(
                localBin,
                pathEnvironment: "/usr/local/bin:/usr/bin:/bin",
                homeDirectory: home
            )
        )
        XCTAssertFalse(CLIInstaller.isDirectoryOnPATH(localBin, pathEnvironment: "", homeDirectory: home))
        XCTAssertFalse(CLIInstaller.isDirectoryOnPATH(localBin, pathEnvironment: nil, homeDirectory: home))
    }

    func testCLIInstallerPathExportSnippetAndFallbackHelpers() {
        let home = URL(filePath: "/Users/alice", directoryHint: .isDirectory)
        let localBin = URL(filePath: "/Users/alice/.local/bin", directoryHint: .isDirectory)
        let externalBin = URL(filePath: "/opt/zmeter/bin/", directoryHint: .isDirectory)

        XCTAssertEqual(CLIInstaller.quickStartCommand, "zmeter statusline")
        XCTAssertEqual(
            CLIInstaller.pathExportSnippet(for: localBin, homeDirectory: home),
            "export PATH=\"$HOME/.local/bin:$PATH\""
        )
        XCTAssertEqual(
            CLIInstaller.pathExportSnippet(for: home, homeDirectory: home),
            "export PATH=\"$HOME:$PATH\""
        )
        XCTAssertEqual(
            CLIInstaller.pathExportSnippet(for: externalBin, homeDirectory: home),
            "export PATH=\"/opt/zmeter/bin:$PATH\""
        )

        XCTAssertFalse(CLIInstaller.isFallbackInstallPath(nil, fallbackDir: localBin))
        XCTAssertFalse(CLIInstaller.isFallbackInstallPath("/usr/local/bin/zmeter", fallbackDir: localBin))
        XCTAssertTrue(CLIInstaller.isFallbackInstallPath("/Users/alice/.local/bin/zmeter", fallbackDir: localBin))
    }
}
