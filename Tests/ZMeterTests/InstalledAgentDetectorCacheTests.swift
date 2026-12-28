import Foundation
import XCTest
@testable import ZMeter

private final class LockedCallCounter {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func record(_ key: String) {
        lock.withLock { counts[key, default: 0] += 1 }
    }

    func count(for key: String) -> Int {
        lock.withLock { counts[key, default: 0] }
    }

    var total: Int {
        lock.withLock { counts.values.reduce(0, +) }
    }
}

private enum DetectorCacheTestFixtures {
    static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterDetectorCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func makeDir(_ parent: URL, _ name: String) throws -> URL {
        let url = parent.appending(component: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func makeFakeAppBundle(in parentDir: URL, name: String, bundleID: String) throws -> URL {
        let appURL = parentDir.appending(component: "\(name).app", directoryHint: .isDirectory)
        let contentsDir = try makeDir(appURL, "Contents")
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": bundleID],
            format: .xml,
            options: 0
        )
        try plistData.write(to: contentsDir.appending(component: "Info.plist"))
        return appURL
    }

    static func writeExecutableBinary(at url: URL) throws {
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
        try setPermissions(0o755, for: url)
    }

    static func setPermissions(_ perms: Int, for url: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: perms],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    static func setMtime(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    struct BenchmarkWorkspace {
        let appsDir: URL
        let pathDirs: [String]
        let extDirs: [URL]
    }

    static func makeBenchmarkWorkspace(root: URL) throws -> BenchmarkWorkspace {
        let appsDir = try makeDir(root, "Applications")
        for index in 0 ..< 20 {
            _ = try makeFakeAppBundle(in: appsDir, name: "SampleApp\(index)", bundleID: "com.example.sample\(index)")
        }
        var pathDirs: [String] = []
        for index in 0 ..< 15 {
            try pathDirs.append(makeDir(root, "path-\(index)").path(percentEncoded: false))
        }
        try writeExecutableBinary(at: URL(filePath: pathDirs[14]).appending(component: "claude"))

        var extDirs: [URL] = []
        for index in 0 ..< 7 {
            try extDirs.append(makeDir(root, "ext-\(index)"))
        }
        _ = try makeDir(extDirs[6], "openai.chatgpt-1.0.0")
        return BenchmarkWorkspace(appsDir: appsDir, pathDirs: pathDirs, extDirs: extDirs)
    }
}

final class AgentDetectorDirectoryCacheTests: XCTestCase {
    func testExtensionDirectoryCacheGatedByMtimeAndPrunesRemovedDirectory() throws {
        let root = try DetectorCacheTestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let ext1 = try DetectorCacheTestFixtures.makeDir(root, "ext1")
        let ext2 = try DetectorCacheTestFixtures.makeDir(root, "ext2")
        let extMissing = root.appending(component: "ext-missing", directoryHint: .isDirectory)
        _ = try DetectorCacheTestFixtures.makeDir(ext1, "anthropic.claude-code-1.0.0")

        let reads = LockedCallCounter()
        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [],
            extensionDirs: [ext1, ext2, extMissing],
            useLoginShellPATH: false,
            useLaunchServices: false,
            onExtensionDirectoryRead: { reads.record($0.lastPathComponent) }
        )

        let first = detector.scanSync(now: Date(timeIntervalSince1970: 1_750_000_000))
        XCTAssertTrue(first.isInstalled("claude"))
        XCTAssertFalse(first.isInstalled("codex"))
        XCTAssertEqual(reads.count(for: "ext1"), 1)
        XCTAssertEqual(reads.count(for: "ext2"), 1)
        XCTAssertEqual(reads.count(for: "ext-missing"), 0)

        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            XCTAssertEqual(detector.scanSync(), first)
        }
        XCTAssertEqual(reads.total, 2)

        _ = try DetectorCacheTestFixtures.makeDir(ext2, "openai.chatgpt-0.1.0")
        try DetectorCacheTestFixtures.setMtime(Date().addingTimeInterval(2), for: ext2)

        let afterAdd = detector.scanSync()
        XCTAssertTrue(afterAdd.isInstalled("claude"))
        XCTAssertTrue(afterAdd.isInstalled("codex"))
        XCTAssertEqual(reads.count(for: "ext1"), 1)
        XCTAssertEqual(reads.count(for: "ext2"), 2)

        try FileManager.default.removeItem(at: ext1)
        let afterDelete = detector.scanSync()
        XCTAssertFalse(afterDelete.isInstalled("claude"))
        XCTAssertTrue(afterDelete.isInstalled("codex"))
        XCTAssertFalse(detector.cachedExtensionDirectoryKeys.contains(ext1.path(percentEncoded: false)))
    }

    func testPathDirectoryCachePreservesExecutableChecksEdgeCasesAndPruning() throws {
        let root = try DetectorCacheTestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let bin1 = try DetectorCacheTestFixtures.makeDir(root, "bin1")
        let bin2 = try DetectorCacheTestFixtures.makeDir(root, "bin2")
        let targets = try DetectorCacheTestFixtures.makeDir(root, "targets")
        let execOnly = try DetectorCacheTestFixtures.makeDir(root, "exec-only")
        let missingDir = root.appending(component: "missing-dir", directoryHint: .isDirectory)

        let codexURL = bin1.appending(component: "codex")
        try Data("#!/bin/sh\n".utf8).write(to: codexURL)
        try DetectorCacheTestFixtures.setPermissions(0o644, for: codexURL)

        let geminiTarget = targets.appending(component: "gemini-real")
        try FileManager.default.createSymbolicLink(
            at: bin1.appending(component: "gemini"), withDestinationURL: geminiTarget
        )
        try DetectorCacheTestFixtures.writeExecutableBinary(at: bin1.appending(component: "mycustomcli"))
        try DetectorCacheTestFixtures.writeExecutableBinary(at: execOnly.appending(component: "grok"))
        try DetectorCacheTestFixtures.setPermissions(0o111, for: execOnly)
        defer { try? DetectorCacheTestFixtures.setPermissions(0o755, for: execOnly) }

        let reads = LockedCallCounter()
        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [missingDir, bin1, bin2, execOnly].map { $0.path(percentEncoded: false) },
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: false,
            onPathDirectoryRead: { reads.record(URL(filePath: $0).lastPathComponent) }
        )

        let first = detector.scanSync()
        XCTAssertFalse(first.isInstalled("codex") || first.isInstalled("gemini"))
        XCTAssertTrue(first.isInstalled("grok"))
        XCTAssertEqual([reads.count(for: "bin1"), reads.count(for: "bin2"), reads.count(for: "missing-dir")], [1, 1, 0])

        try DetectorCacheTestFixtures.setPermissions(0o755, for: codexURL)
        try DetectorCacheTestFixtures.writeExecutableBinary(at: geminiTarget)

        let second = detector.scanSync(additionalClientIDs: ["mycustomcli"])
        XCTAssertTrue(second.isInstalled("codex") && second.isInstalled("gemini"))
        XCTAssertTrue(second.isInstalled("mycustomcli") && second.isInstalled("grok"))
        XCTAssertEqual([reads.count(for: "bin1"), reads.count(for: "bin2")], [1, 1])

        try DetectorCacheTestFixtures.writeExecutableBinary(at: bin2.appending(component: "claude"))
        try DetectorCacheTestFixtures.setMtime(Date().addingTimeInterval(2), for: bin2)
        XCTAssertTrue(detector.scanSync().isInstalled("claude"))
        XCTAssertEqual(reads.count(for: "bin1"), 1)
        XCTAssertEqual(reads.count(for: "bin2"), 2)

        try FileManager.default.removeItem(at: bin2)
        XCTAssertFalse(detector.scanSync().isInstalled("claude"))
        XCTAssertFalse(detector.cachedPathDirectoryKeys.contains(bin2.path(percentEncoded: false)))
    }
}

final class AgentDetectorNegativeCacheTests: XCTestCase {
    func testLaunchServicesCacheTTLAppDirInvalidationAndPositiveRevalidation() throws {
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

        let lsLock = NSLock()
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
                if bundleID == "dev.zed.Zed" { return lsLock.withLock { zedURL } }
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
        let initialTotal = queries.total
        XCTAssertEqual(queries.count(for: "com.anthropic.claudefordesktop"), 1)

        // Within TTL with unchanged mtimes: zero additional LaunchServices queries.
        XCTAssertEqual(detector.scanSync(now: baseTime.addingTimeInterval(300)), first)
        XCTAssertEqual(queries.total, initialTotal)

        // Deleting external positive app invalidates that cached positive hit via isValidAppLocation.
        try FileManager.default.removeItem(at: externalZed)
        lsLock.withLock { zedURL = nil }
        XCTAssertFalse(detector.scanSync(now: baseTime.addingTimeInterval(600)).isInstalled("zed"))
        XCTAssertEqual(queries.count(for: "dev.zed.Zed"), 2)
        XCTAssertEqual(queries.count(for: "com.anthropic.claudefordesktop"), 1)

        // Updating Applications directory mtime immediately invalidates cached negative outcomes.
        try DetectorCacheTestFixtures.setMtime(Date().addingTimeInterval(2), for: appsDir)
        _ = detector.scanSync(now: baseTime.addingTimeInterval(610))
        XCTAssertEqual(queries.count(for: "com.anthropic.claudefordesktop"), 2)

        // Advancing past TTL re-queries even without Applications mtime changes.
        _ = detector.scanSync(now: baseTime.addingTimeInterval(610 + 1801))
        XCTAssertEqual(queries.count(for: "com.anthropic.claudefordesktop"), 3)
    }

    func testLoginShellFailureCooldownAndRecovery() throws {
        let root = try DetectorCacheTestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let loginBin = try DetectorCacheTestFixtures.makeDir(root, "login-bin")
        try DetectorCacheTestFixtures.writeExecutableBinary(at: loginBin.appending(component: "claude"))

        let shellLock = NSLock()
        var shellCallCount = 0
        var shellOutput: Data?

        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [],
            extensionDirs: [],
            useLoginShellPATH: true,
            useLaunchServices: false,
            loginShellRunner: { _, _ in
                shellLock.withLock {
                    shellCallCount += 1
                    return shellOutput
                }
            },
            loginShellFailureCooldown: 1800
        )

        let baseTime = Date(timeIntervalSince1970: 1_750_000_000)
        XCTAssertFalse(detector.scanSync(now: baseTime).isInstalled("claude"))
        XCTAssertEqual(shellLock.withLock { shellCallCount }, 1)

        XCTAssertFalse(detector.scanSync(now: baseTime.addingTimeInterval(300)).isInstalled("claude"))
        XCTAssertFalse(detector.scanSync(now: baseTime.addingTimeInterval(1799)).isInstalled("claude"))
        XCTAssertEqual(shellLock.withLock { shellCallCount }, 1)

        shellLock.withLock { shellOutput = Data(loginBin.path(percentEncoded: false).utf8) }
        XCTAssertTrue(detector.scanSync(now: baseTime.addingTimeInterval(1800)).isInstalled("claude"))
        XCTAssertEqual(shellLock.withLock { shellCallCount }, 2)

        XCTAssertTrue(detector.scanSync(now: baseTime.addingTimeInterval(3600)).isInstalled("claude"))
        XCTAssertEqual(shellLock.withLock { shellCallCount }, 2)
    }

    func testSteadyStateScanBenchmarkAcrossAllCaches() throws {
        let root = try DetectorCacheTestFixtures.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = try DetectorCacheTestFixtures.makeBenchmarkWorkspace(root: root)
        let plistReads = LockedCallCounter()
        let extReads = LockedCallCounter()
        let pathReads = LockedCallCounter()
        let lsQueries = LockedCallCounter()
        let baseTime = Date(timeIntervalSince1970: 1_750_000_000)

        let cachedDetector = InstalledAgentDetector(
            appDirs: [fixture.appsDir],
            extraPathDirs: fixture.pathDirs,
            extensionDirs: fixture.extDirs,
            useLoginShellPATH: false,
            useLaunchServices: true,
            launchServicesResolver: { bundleID in
                lsQueries.record(bundleID)
                return nil
            },
            onPlistRead: { plistReads.record($0.lastPathComponent) },
            onExtensionDirectoryRead: { extReads.record($0.lastPathComponent) },
            onPathDirectoryRead: { pathReads.record($0) }
        )

        let iterations = 10
        let coldStart = CFAbsoluteTimeGetCurrent()
        for _ in 0 ..< iterations {
            let fresh = InstalledAgentDetector(
                appDirs: [fixture.appsDir],
                extraPathDirs: fixture.pathDirs,
                extensionDirs: fixture.extDirs,
                useLoginShellPATH: false,
                useLaunchServices: true,
                launchServicesResolver: { _ in nil }
            )
            let inv = fresh.scanSync(now: baseTime)
            XCTAssertTrue(inv.isInstalled("claude"))
            XCTAssertTrue(inv.isInstalled("codex"))
        }
        let uncachedElapsed = CFAbsoluteTimeGetCurrent() - coldStart

        let primed = cachedDetector.scanSync(now: baseTime)
        let primedCounts = [plistReads.total, extReads.total, pathReads.total, lsQueries.total]

        let cachedStart = CFAbsoluteTimeGetCurrent()
        for offset in 1 ... iterations {
            let scanned = cachedDetector.scanSync(now: baseTime.addingTimeInterval(TimeInterval(offset)))
            XCTAssertEqual(scanned, primed)
        }
        let cachedElapsed = CFAbsoluteTimeGetCurrent() - cachedStart

        XCTAssertEqual([plistReads.total, extReads.total, pathReads.total, lsQueries.total], primedCounts)
        XCTAssertLessThan(cachedElapsed, uncachedElapsed)
    }
}
