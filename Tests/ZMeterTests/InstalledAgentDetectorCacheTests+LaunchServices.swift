import Foundation
import XCTest
@testable import ZMeter

private final class LockedConcurrencyTracker {
    private let lock = NSLock()
    private var active = 0
    private var peakValue = 0

    func enter() {
        lock.withLock {
            active += 1
            if active > peakValue {
                peakValue = active
            }
        }
    }

    func leave() {
        lock.withLock { active -= 1 }
    }

    var peak: Int {
        lock.withLock { peakValue }
    }
}

extension AgentDetectorNegativeCacheTests {
    func testLocalMatchesSkipLaunchServicesOnColdStartAndAfterAppDirMtimeChange() throws {
        let root = try DetectorCacheTestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let appsDir = try DetectorCacheTestFixtures.makeDir(root, "Applications")
        let binDir = try DetectorCacheTestFixtures.makeDir(root, "bin")
        let extDir = try DetectorCacheTestFixtures.makeDir(root, "extensions")

        // App name match only (bundle ID does not match Cursor's spec bundle ID).
        _ = try DetectorCacheTestFixtures.makeFakeAppBundle(
            in: appsDir,
            name: "Cursor",
            bundleID: "com.example.unrelated-cursor"
        )
        // CLI binary match for Claude.
        try DetectorCacheTestFixtures.writeExecutableBinary(at: binDir.appending(component: "claude"))
        // IDE extension match for Codex.
        _ = try DetectorCacheTestFixtures.makeDir(extDir, "openai.chatgpt-1.0.0")

        let queries = LockedCallCounter()
        let detector = InstalledAgentDetector(
            appDirs: [appsDir],
            extraPathDirs: [binDir.path(percentEncoded: false)],
            extensionDirs: [extDir],
            useLoginShellPATH: false,
            useLaunchServices: true,
            launchServicesResolver: { bundleID in
                queries.record(bundleID)
                return nil
            },
            launchServicesTTL: 1800
        )

        let baseTime = Date(timeIntervalSince1970: 1_750_000_000)
        let first = detector.scanSync(now: baseTime)
        XCTAssertTrue(first.isInstalled("cursor"))
        XCTAssertTrue(first.isInstalled("claude"))
        XCTAssertTrue(first.isInstalled("codex"))
        XCTAssertFalse(first.isInstalled("zed"))
        XCTAssertEqual(queries.count(for: "com.todesktop.230313mzl4w4u92"), 0)
        XCTAssertEqual(queries.count(for: "com.anthropic.claudefordesktop"), 0)
        XCTAssertEqual(queries.count(for: "com.openai.codex"), 0)
        XCTAssertEqual(queries.count(for: "dev.zed.Zed"), 1)

        try DetectorCacheTestFixtures.setMtime(Date().addingTimeInterval(2), for: appsDir)
        let afterMtime = detector.scanSync(now: baseTime.addingTimeInterval(10))
        XCTAssertTrue(afterMtime.isInstalled("cursor"))
        XCTAssertTrue(afterMtime.isInstalled("claude"))
        XCTAssertTrue(afterMtime.isInstalled("codex"))
        XCTAssertEqual(queries.count(for: "com.todesktop.230313mzl4w4u92"), 0)
        XCTAssertEqual(queries.count(for: "com.anthropic.claudefordesktop"), 0)
        XCTAssertEqual(queries.count(for: "com.openai.codex"), 0)
        XCTAssertEqual(queries.count(for: "dev.zed.Zed"), 2)
    }

    func testPositiveLaunchServicesCacheSurvivesAppDirMtimeChangeWhileNegativeInvalidates() throws {
        let root = try DetectorCacheTestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let appsDir = try DetectorCacheTestFixtures.makeDir(root, "Applications")
        let externalDir = try DetectorCacheTestFixtures.makeDir(root, "External")
        let externalZed = try DetectorCacheTestFixtures.makeFakeAppBundle(
            in: externalDir,
            name: "Zed",
            bundleID: "dev.zed.Zed"
        )
        let excludedCursor = URL(filePath: "/Volumes/Installer/Cursor.app")

        let stateLock = NSLock()
        var zedURL: URL? = externalZed
        let queries = LockedCallCounter()

        let detector = InstalledAgentDetector(
            appDirs: [appsDir],
            extraPathDirs: [],
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: true,
            launchServicesResolver: { bundleID in
                queries.record(bundleID)
                if bundleID == "dev.zed.Zed" { return stateLock.withLock { zedURL } }
                if bundleID == "com.todesktop.230313mzl4w4u92" { return excludedCursor }
                return nil
            },
            launchServicesTTL: 1800
        )

        let baseTime = Date(timeIntervalSince1970: 1_750_000_000)
        let first = detector.scanSync(now: baseTime)
        XCTAssertTrue(first.isInstalled("zed"))
        XCTAssertFalse(first.isInstalled("cursor"))
        XCTAssertFalse(first.isInstalled("claude"))
        XCTAssertEqual(queries.count(for: "dev.zed.Zed"), 1)
        XCTAssertEqual(queries.count(for: "dev.zed.Zed-Preview"), 0)
        XCTAssertEqual(queries.count(for: "com.anthropic.claudefordesktop"), 1)

        // Updating appsDir mtime invalidates negative entries immediately while preserving positive hits.
        try DetectorCacheTestFixtures.setMtime(Date().addingTimeInterval(2), for: appsDir)
        let afterMtime = detector.scanSync(now: baseTime.addingTimeInterval(10))
        XCTAssertTrue(afterMtime.isInstalled("zed"))
        XCTAssertFalse(afterMtime.isInstalled("cursor"))
        XCTAssertFalse(afterMtime.isInstalled("claude"))
        XCTAssertEqual(queries.count(for: "dev.zed.Zed"), 1)
        XCTAssertEqual(queries.count(for: "dev.zed.Zed-Preview"), 0)
        XCTAssertEqual(queries.count(for: "com.anthropic.claudefordesktop"), 2)
        XCTAssertEqual(queries.count(for: "com.todesktop.230313mzl4w4u92"), 2)

        // Deleting the external app invalidates the surviving positive hit via isValidAppLocation.
        try FileManager.default.removeItem(at: externalZed)
        stateLock.withLock { zedURL = nil }
        let afterDelete = detector.scanSync(now: baseTime.addingTimeInterval(20))
        XCTAssertFalse(afterDelete.isInstalled("zed"))
        XCTAssertEqual(queries.count(for: "dev.zed.Zed"), 2)
        XCTAssertEqual(queries.count(for: "dev.zed.Zed-Preview"), 1)
    }

    private func makeColdStartBenchmarkWorkspace(root: URL) throws -> DetectorCacheTestFixtures.BenchmarkWorkspace {
        let appsDir = try DetectorCacheTestFixtures.makeDir(root, "Applications")
        let binDir = try DetectorCacheTestFixtures.makeDir(root, "bin")
        let extDir = try DetectorCacheTestFixtures.makeDir(root, "extensions")

        _ = try DetectorCacheTestFixtures.makeFakeAppBundle(
            in: appsDir,
            name: "Cursor",
            bundleID: "com.example.unrelated-cursor"
        )
        _ = try DetectorCacheTestFixtures.makeFakeAppBundle(
            in: appsDir,
            name: "Warp",
            bundleID: "com.example.unrelated-warp"
        )
        for binary in ["claude", "ollama", "zed"] {
            try DetectorCacheTestFixtures.writeExecutableBinary(at: binDir.appending(component: binary))
        }
        _ = try DetectorCacheTestFixtures.makeDir(extDir, "openai.chatgpt-1.0.0")
        _ = try DetectorCacheTestFixtures.makeDir(extDir, "tencent.codebuddy-1.0.0")
        return DetectorCacheTestFixtures.BenchmarkWorkspace(
            appsDir: appsDir,
            pathDirs: [binDir.path(percentEncoded: false)],
            extDirs: [extDir]
        )
    }

    func testColdStartLaunchServicesLatencyAndCallCountBenchmark() throws {
        let root = try DetectorCacheTestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = try makeColdStartBenchmarkWorkspace(root: root)
        let locallyMatchedIDs = ["cursor", "warp", "claude", "ollama", "zed", "codex", "codebuddy"]
        let skippedBundleIDs = locallyMatchedIDs.flatMap { InstalledAgentDetector.knownSpecs[$0]?.bundleIDs ?? [] }
        let baselineCallCount = InstalledAgentDetector.knownSpecs.values.reduce(0) { $0 + $1.bundleIDs.count }
        let perCallDelay: TimeInterval = 0.005
        let baselineSerialElapsed = TimeInterval(baselineCallCount) * perCallDelay

        let queries = LockedCallCounter()
        let concurrency = LockedConcurrencyTracker()
        let detector = InstalledAgentDetector(
            appDirs: [fixture.appsDir],
            extraPathDirs: fixture.pathDirs,
            extensionDirs: fixture.extDirs,
            useLoginShellPATH: false,
            useLaunchServices: true,
            launchServicesResolver: { bundleID in
                concurrency.enter()
                defer { concurrency.leave() }
                queries.record(bundleID)
                Thread.sleep(forTimeInterval: perCallDelay)
                return nil
            }
        )

        let baseTime = Date(timeIntervalSince1970: 1_750_000_000)
        let start = CFAbsoluteTimeGetCurrent()
        let inventory = detector.scanSync(now: baseTime)
        let postFixElapsed = CFAbsoluteTimeGetCurrent() - start

        for agentID in locallyMatchedIDs { XCTAssertTrue(inventory.isInstalled(agentID)) }
        for skippedBundleID in skippedBundleIDs { XCTAssertEqual(queries.count(for: skippedBundleID), 0) }
        XCTAssertEqual(queries.total, baselineCallCount - skippedBundleIDs.count)
        XCTAssertLessThan(queries.total, baselineCallCount)
        XCTAssertLessThanOrEqual(concurrency.peak, InstalledAgentDetector.launchServicesMaxConcurrency)
        if ProcessInfo.processInfo.activeProcessorCount > 1 { XCTAssertGreaterThan(concurrency.peak, 1) }
        XCTAssertLessThan(postFixElapsed, baselineSerialElapsed)

        let coldTotal = queries.total
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            XCTAssertEqual(detector.scanSync(now: baseTime.addingTimeInterval(30)), inventory)
        }
        XCTAssertEqual(queries.total, coldTotal)
    }
}
