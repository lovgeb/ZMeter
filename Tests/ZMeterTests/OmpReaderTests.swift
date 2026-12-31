import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private struct OmpSessionSpec {
    let timestamp: Date
    let model: String
    let input: Int
    let output: Int
    let mtime: Date
}

final class OmpReaderTests: XCTestCase {
    private let anchor = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "OmpReaderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "com.zmeter.tests.omp.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func isoString(for date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    private func sessionLine(timestamp: Date, model: String, input: Int, output: Int) -> String {
        let stamp = isoString(for: timestamp)
        let usage = "\"usage\":{\"input\":\(input),\"output\":\(output)}"
        return "{\"timestamp\":\"\(stamp)\",\"message\":{\"model\":\"\(model)\",\(usage)}}"
    }

    private func writeSession(at url: URL, spec: OmpSessionSpec) throws {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let line = sessionLine(
            timestamp: spec.timestamp,
            model: spec.model,
            input: spec.input,
            output: spec.output
        )
        try Data((line + "\n").utf8).write(to: url)
        try setMtime(spec.mtime, for: url)
    }

    private func setMtime(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    private func waitForOmpScan(_ reader: OmpReader, expectedCount: Int) {
        let settled = expectation(description: "OmpReader scan \(expectedCount)")
        let checkQueue = DispatchQueue.main
        func poll(remaining: Int) {
            if reader.scanCount >= expectedCount || remaining <= 0 {
                settled.fulfill()
                return
            }
            checkQueue.asyncAfter(deadline: .now() + 0.01) {
                poll(remaining: remaining - 1)
            }
        }
        poll(remaining: 200)
        wait(for: [settled], timeout: 3.0)
    }

    func testOmpReaderPrunesOldSubdirectoriesAndBoundsStatCount() throws {
        let root = try makeTempDir()
        let oldTime = anchor.addingTimeInterval(-2 * 86400)
        let recentTime = anchor.addingTimeInterval(-60)

        for index in 0 ..< 200 {
            let dir = root.appending(component: "old-session-\(index)", directoryHint: .isDirectory)
            let file = dir.appending(component: "session.jsonl")
            let spec = OmpSessionSpec(timestamp: oldTime, model: "gpt-old", input: 10, output: 10, mtime: oldTime)
            try writeSession(at: file, spec: spec)
            try setMtime(oldTime, for: dir)
        }

        let activeDir = root.appending(component: "active-session", directoryHint: .isDirectory)
        let activeFile = activeDir.appending(component: "session.jsonl")
        let activeSpec = OmpSessionSpec(
            timestamp: recentTime,
            model: "claude-opus-5",
            input: 100,
            output: 50,
            mtime: recentTime
        )
        try writeSession(at: activeFile, spec: activeSpec)
        try setMtime(recentTime, for: activeDir)

        let reader = OmpReader(sessionRoot: root, now: { self.anchor })
        let summary = reader.summarySync()

        XCTAssertEqual(summary.liveModels, ["claude-opus-5"])
        XCTAssertEqual(reader.lastScanStats.directoriesPruned, 200)
        XCTAssertEqual(reader.lastScanStats.filesStatted, 1)
        XCTAssertEqual(reader.lastScanStats.filesParsed, 1)
    }

    func testOmpReaderZeroTokenRecentSessionDoesNotParseHistoricalFiles() throws {
        let root = try makeTempDir()
        let historicalTime = anchor.addingTimeInterval(-3600)
        let recentTime = anchor.addingTimeInterval(-60)

        for index in 0 ..< 5 {
            let file = root.appending(component: "historical-\(index).jsonl")
            let spec = OmpSessionSpec(
                timestamp: historicalTime,
                model: "claude-old-\(index)",
                input: 50,
                output: 25,
                mtime: historicalTime
            )
            try writeSession(at: file, spec: spec)
        }

        let zeroFile = root.appending(component: "recent-websearch.jsonl")
        let zeroSpec = OmpSessionSpec(timestamp: recentTime, model: "brave", input: 0, output: 0, mtime: recentTime)
        try writeSession(at: zeroFile, spec: zeroSpec)

        let reader = OmpReader(sessionRoot: root, now: { self.anchor })
        let summary = reader.summarySync()

        XCTAssertTrue(summary.liveModels.isEmpty)
        XCTAssertEqual(reader.lastScanStats.filesParsed, 1)
    }

    func testOmpReaderDiscoversNestedSubagentAndAdvisorFolders() throws {
        let root = try makeTempDir()
        let mainDir = root.appending(component: "parent-session", directoryHint: .isDirectory)
        let subDir = mainDir.appending(component: "subagent", directoryHint: .isDirectory)
        let advisorDir = subDir.appending(component: "advisor", directoryHint: .isDirectory)

        let mainTime = anchor.addingTimeInterval(-120)
        let subTime = anchor.addingTimeInterval(-60)
        let advisorTime = anchor.addingTimeInterval(-30)
        try writeSession(
            at: mainDir.appending(component: "main.jsonl"),
            spec: OmpSessionSpec(timestamp: mainTime, model: "claude-opus-5", input: 10, output: 20, mtime: mainTime)
        )
        try writeSession(
            at: subDir.appending(component: "sub.jsonl"),
            spec: OmpSessionSpec(timestamp: subTime, model: "claude-sonnet-4", input: 15, output: 25, mtime: subTime)
        )
        try writeSession(
            at: advisorDir.appending(component: "adv.jsonl"),
            spec: OmpSessionSpec(
                timestamp: advisorTime,
                model: "gemini-4-neon",
                input: 20,
                output: 30,
                mtime: advisorTime
            )
        )
        try setMtime(advisorTime, for: advisorDir)
        try setMtime(advisorTime, for: subDir)
        try setMtime(advisorTime, for: mainDir)

        let reader = OmpReader(sessionRoot: root, now: { self.anchor })
        let summary = reader.summarySync()

        XCTAssertEqual(summary.liveModels, ["gemini-4-neon", "claude-sonnet-4", "claude-opus-5"])
    }

    func testOmpReaderRestatsCachedPathWhenResumedInsideOldDirectory() throws {
        let root = try makeTempDir()
        let sessionDir = root.appending(component: "resumed-session", directoryHint: .isDirectory)
        let sessionFile = sessionDir.appending(component: "session.jsonl")
        let initialTime = anchor.addingTimeInterval(-120)
        let spec = OmpSessionSpec(
            timestamp: initialTime,
            model: "claude-opus-5",
            input: 10,
            output: 20,
            mtime: initialTime
        )
        try writeSession(at: sessionFile, spec: spec)
        try setMtime(initialTime, for: sessionDir)

        let reader = OmpReader(sessionRoot: root, now: { self.anchor })
        XCTAssertEqual(reader.summarySync().liveModels, ["claude-opus-5"])

        // Simulate APFS append: file mtime updates, but parent directory mtime stays older than liveWindow
        let resumedTime = anchor.addingTimeInterval(-10)
        let resumedLine = sessionLine(timestamp: resumedTime, model: "gemini-4-neon", input: 5, output: 15)
        let handle = try FileHandle(forUpdating: sessionFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((resumedLine + "\n").utf8))
        try handle.close()
        try setMtime(resumedTime, for: sessionFile)
        try setMtime(anchor.addingTimeInterval(-3600), for: sessionDir)

        let secondSummary = reader.summarySync()
        XCTAssertEqual(secondSummary.liveModels, ["gemini-4-neon"])
        XCTAssertEqual(reader.lastScanStats.directoriesPruned, 1)
        XCTAssertEqual(reader.lastScanStats.cachedPathsRestatted, 1)
    }
}

@MainActor
extension OmpReaderTests {
    func testStoreGatesIdleOmpRefreshAndUnblocksDebugExport() throws {
        let defaults = try makeIsolatedDefaults()
        let missingRoot = try makeTempDir().appending(component: "nonexistent", directoryHint: .isDirectory)
        let missingReader = OmpReader(sessionRoot: missingRoot, now: { self.anchor })
        let store = Store(defaults: defaults, ompReader: missingReader, now: { self.anchor })

        store.applyAutoClawSummary(AutoClawSummary())
        store.applyDevecoSummary(DevecoSummary())
        store.applyT3Summary(T3Summary())
        store.applyAntigravitySummary(AntigravitySummary())
        store.applyInstalledAgentInventory(
            InstalledAgentInventory(
                installedKnownIDs: ["omp"],
                checkedDynamicIDs: [:],
                installedAppNames: [],
                applicationsDirectoryMtimes: [:],
                scannedAt: anchor
            )
        )
        store.flushUpdates()

        store.refreshOmpIfNeeded()
        let deadline = Date().addingTimeInterval(2.0)
        while !store.isDebugExportReady, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(missingReader.scanCount, 0)
        XCTAssertTrue(store.isDebugExportReady)
    }

    func testStoreSkipsIdleRefreshWhenRootUnchangedAndScansOnChangeOrActivity() throws {
        let defaults = try makeIsolatedDefaults()
        let root = try makeTempDir()
        try setMtime(anchor.addingTimeInterval(-3600), for: root)

        let reader = OmpReader(sessionRoot: root, now: { self.anchor })
        let store = Store(defaults: defaults, ompReader: reader, now: { self.anchor })

        store.refreshOmpIfNeeded()
        waitForOmpScan(reader, expectedCount: 1)
        XCTAssertEqual(reader.scanCount, 1)

        store.refreshOmpIfNeeded()
        XCTAssertEqual(reader.scanCount, 1)

        try setMtime(anchor.addingTimeInterval(-30), for: root)
        store.refreshOmpIfNeeded()
        waitForOmpScan(reader, expectedCount: 2)
        XCTAssertEqual(reader.scanCount, 2)

        store.currentHourByClient[OmpReader.clientID] = HourlyJSON.Entry(
            hour: "2025-10-10 12",
            clients: [OmpReader.clientID],
            models: ["claude-opus-5"],
            input: 60,
            output: 40,
            cacheRead: 0,
            cacheWrite: 0,
            messageCount: 1
        )
        store.refreshOmpIfNeeded()
        waitForOmpScan(reader, expectedCount: 3)
        XCTAssertEqual(reader.scanCount, 3)
    }

    func testStoreBypassesRootMtimeShortcutAfterOmpReadError() throws {
        let defaults = try makeIsolatedDefaults()
        let root = try makeTempDir()
        let sessionFile = root.appending(component: "session.jsonl")
        let recentTime = anchor.addingTimeInterval(-60)
        let spec = OmpSessionSpec(
            timestamp: recentTime,
            model: "claude-opus-5",
            input: 10,
            output: 20,
            mtime: recentTime
        )
        try writeSession(at: sessionFile, spec: spec)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: sessionFile.path(percentEncoded: false)
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644],
                ofItemAtPath: sessionFile.path(percentEncoded: false)
            )
        }
        try setMtime(recentTime, for: root)

        let reader = OmpReader(sessionRoot: root, now: { self.anchor })
        let store = Store(defaults: defaults, ompReader: reader, now: { self.anchor })

        store.refreshOmpIfNeeded()
        waitForOmpScan(reader, expectedCount: 1)
        XCTAssertTrue(reader.hadReadErrorOnLastScan)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: sessionFile.path(percentEncoded: false)
        )
        try setMtime(recentTime, for: root)

        store.refreshOmpIfNeeded()
        waitForOmpScan(reader, expectedCount: 2)
        XCTAssertFalse(reader.hadReadErrorOnLastScan)
    }

    func testStoreRunningModelsFallsBackWhenOmpLiveModelsEmpty() throws {
        let defaults = try makeIsolatedDefaults()
        let store = Store(defaults: defaults, now: { self.anchor })
        store.applyInstalledAgentInventory(
            InstalledAgentInventory(
                installedKnownIDs: [OmpReader.clientID],
                checkedDynamicIDs: [:],
                installedAppNames: [],
                applicationsDirectoryMtimes: [:],
                scannedAt: anchor
            )
        )
        store.snapshot = SnapshotBuilder.build(from: makeOmpFallbackGraph(), now: anchor)
        store.currentHourByClient[OmpReader.clientID] = HourlyJSON.Entry(
            hour: "2025-10-10 12",
            clients: [OmpReader.clientID],
            models: ["gemini-4-neon"],
            input: 100,
            output: 100,
            cacheRead: 0,
            cacheWrite: 0,
            messageCount: 1
        )

        store.applyOmpSummary(OmpSummary(liveModels: []))
        store.recomputeWorking()
        XCTAssertEqual(store.liveAgents.first?.models, ["gemini-4-neon"])

        store.applyOmpSummary(OmpSummary(liveModels: ["claude-opus-5"]))
        store.recomputeWorking()
        XCTAssertEqual(store.liveAgents.first?.models, ["claude-opus-5"])
    }

    private func makeOmpFallbackGraph() -> GraphJSON {
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let todayKey = dayFormatter.string(from: anchor)
        return GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 500),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 500, messages: 2),
                    clients: [
                        GraphJSON.ClientRow(
                            client: OmpReader.clientID,
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 200, output: 100, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        ),
                        GraphJSON.ClientRow(
                            client: OmpReader.clientID,
                            modelId: "gemini-4-neon",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 100, output: 100, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
    }
}
