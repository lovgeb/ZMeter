import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

extension IncrementalTranscriptReaderTests {
    func testAntigravityWarmIdleRefreshAndAPFSAppendParity() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        let manifestURL = root.appending(component: "manifest.json")
        let missingDB = root.appending(component: "missing.db")
        let coldTime = anchor.addingTimeInterval(-48 * 3600)
        let hotTime = anchor.addingTimeInterval(-120)

        let coldFile = brain.appending(path: "sess-cold/.system_generated/logs/transcript.jsonl")
        let hotFile = brain.appending(path: "sess-hot/.system_generated/logs/transcript.jsonl")
        try writeTranscript(
            at: coldFile, lines: [antigravityLine(at: coldTime, model: "gemini-old", input: 100, output: 50)],
            mtime: coldTime
        )
        try writeTranscript(
            at: hotFile, lines: [antigravityLine(at: hotTime, model: "gemini-live", input: 40, output: 20)],
            mtime: hotTime
        )
        try setMtime(hotTime, for: brain)

        let reader = AntigravityReader(
            brainRoot: brain, manifestURL: manifestURL, summariesDBURL: missingDB,
            cacheName: nil, coldReconciliationInterval: 3600
        )
        reader.nowProvider = { self.anchor }

        let first = reader.summarySync()
        XCTAssertEqual(first.dailyRevision, 1)
        XCTAssertEqual(first.liveModels, ["gemini-live"])
        XCTAssertEqual(first.currentHour?.tokens, 60)

        let idle = reader.summarySync()
        XCTAssertEqual(idle, first)
        XCTAssertEqual(idle.dailyRevision, first.dailyRevision)
        XCTAssertEqual(reader.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(reader.lastScanStats.hotPathsRestatted, 1)
        XCTAssertEqual(reader.lastScanStats.filesStatted, 1)
        XCTAssertEqual(reader.lastScanStats.filesParsed, 0)
        XCTAssertEqual(reader.lastScanStats.summaryMerges, 0)

        let appendTime = anchor.addingTimeInterval(-30)
        try appendLine(
            antigravityLine(at: appendTime, model: "gemini-newest", input: 30, output: 10),
            to: hotFile, mtime: appendTime
        )
        try setMtime(hotTime, for: brain)
        let afterAppend = reader.summarySync()
        XCTAssertEqual(reader.lastScanStats.directoriesVisited, 0)
        XCTAssertEqual(reader.lastScanStats.filesParsed, 1)
        XCTAssertGreaterThan(afterAppend.dailyRevision, first.dailyRevision)
        XCTAssertEqual(afterAppend.liveModels, ["gemini-newest"])
        XCTAssertEqual(
            afterAppend,
            coldStartAntigravity(brain: brain, manifest: manifestURL, summariesDB: missingDB, now: anchor)
        )
    }

    func testAntigravityManifestRolloverAndTimeZoneParity() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        let manifestURL = root.appending(component: "manifest.json")
        let missingDB = root.appending(component: "missing.db")
        var currentNow = anchor
        var currentTimeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        try seedTwoAntigravitySessions(in: brain)

        let reader = AntigravityReader(
            brainRoot: brain, manifestURL: manifestURL, summariesDBURL: missingDB,
            cacheName: nil, coldReconciliationInterval: 7200
        )
        reader.nowProvider = { currentNow }
        reader.timeZoneProvider = { currentTimeZone }
        let first = reader.summarySync()

        let manifestPayload = """
        {"sessions":[{"sessionId":"sess-cold","lastModifiedMs":\(Int64(anchor.timeIntervalSince1970 * 1000))}]}
        """
        try Data(manifestPayload.utf8).write(to: manifestURL)
        let afterManifest = reader.summarySync()
        XCTAssertGreaterThan(afterManifest.dailyRevision, first.dailyRevision)
        XCTAssertEqual(
            afterManifest,
            coldStartAntigravity(
                brain: brain, manifest: manifestURL, summariesDB: missingDB,
                now: currentNow, timeZone: currentTimeZone
            )
        )

        let revBeforeRollover = afterManifest.dailyRevision
        let mergesBeforeRollover = reader.summaryMergeCount
        currentNow = anchor.addingTimeInterval(3600)
        let afterRollover = reader.summarySync()
        XCTAssertNil(afterRollover.currentHour)
        XCTAssertTrue(afterRollover.liveModels.isEmpty)
        XCTAssertEqual(afterRollover.dailyRevision, revBeforeRollover)
        XCTAssertEqual(reader.summaryMergeCount, mergesBeforeRollover)

        currentTimeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let afterTZ = reader.summarySync()
        XCTAssertGreaterThan(afterTZ.dailyRevision, revBeforeRollover)
        XCTAssertEqual(
            afterTZ,
            coldStartAntigravity(
                brain: brain, manifest: manifestURL, summariesDB: missingDB,
                now: currentNow, timeZone: currentTimeZone
            )
        )
    }

    private func seedTwoAntigravitySessions(in brain: URL) throws {
        let coldTime = anchor.addingTimeInterval(-48 * 3600)
        let hotTime = anchor.addingTimeInterval(-120)
        try writeTranscript(
            at: brain.appending(path: "sess-cold/.system_generated/logs/transcript.jsonl"),
            lines: [antigravityLine(at: coldTime, model: "gemini-old", input: 100, output: 50)],
            mtime: coldTime
        )
        try writeTranscript(
            at: brain.appending(path: "sess-hot/.system_generated/logs/transcript.jsonl"),
            lines: [antigravityLine(at: hotTime, model: "gemini-live", input: 40, output: 20)],
            mtime: hotTime
        )
        try setMtime(hotTime, for: brain)
    }

    func testAutoClaw500SessionIdleBenchmark() throws {
        let root = try makeTempDir()
        let tracesDir = root.appending(path: "acc1/runtime/traces", directoryHint: .isDirectory)
        let oldTime = anchor.addingTimeInterval(-72 * 3600)
        let hotTime = anchor.addingTimeInterval(-60)

        for index in 0 ..< 500 {
            let runDir = tracesDir.appending(component: "run-\(index)", directoryHint: .isDirectory)
            let file = runDir.appending(component: "transcript-\(index).jsonl")
            try writeTranscript(at: file, lines: [autoClawLine(at: oldTime, input: 10, output: 5)], mtime: oldTime)
            try setMtime(oldTime, for: runDir)
        }
        let hotRun = tracesDir.appending(component: "run-hot", directoryHint: .isDirectory)
        try writeTranscript(
            at: hotRun.appending(component: "transcript-hot.jsonl"),
            lines: [autoClawLine(at: hotTime, input: 20, output: 10)],
            mtime: hotTime
        )
        try setMtime(hotTime, for: hotRun)
        try setMtime(hotTime, for: tracesDir)
        try setMtime(hotTime, for: root)

        let reader = AutoClawReader(traceRoots: [root], cacheName: nil, coldReconciliationInterval: 3600)
        reader.nowProvider = { self.anchor }

        let coldStart = CFAbsoluteTimeGetCurrent()
        let coldSummary = reader.summarySync()
        let coldElapsed = CFAbsoluteTimeGetCurrent() - coldStart
        let baselineStats = reader.lastScanStats
        XCTAssertGreaterThanOrEqual(baselineStats.filesStatted, 501)
        XCTAssertEqual(baselineStats.summaryMerges, 1)

        let idleStart = CFAbsoluteTimeGetCurrent()
        let idleSummary = reader.summarySync()
        let idleElapsed = CFAbsoluteTimeGetCurrent() - idleStart
        let idleStats = reader.lastScanStats

        XCTAssertEqual(idleSummary, coldSummary)
        XCTAssertEqual(idleSummary.dailyRevision, coldSummary.dailyRevision)
        XCTAssertEqual(idleStats.directoriesVisited, 0)
        XCTAssertEqual(idleStats.filesStatted, 1)
        XCTAssertEqual(idleStats.filesParsed, 0)
        XCTAssertEqual(idleStats.summaryMerges, 0)
        XCTAssertLessThan(Double(idleStats.filesStatted), Double(baselineStats.filesStatted) * 0.1)
        XCTAssertLessThan(idleElapsed, coldElapsed)
    }

    func testAntigravity500SessionIdleBenchmark() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        let oldTime = anchor.addingTimeInterval(-72 * 3600)
        let hotTime = anchor.addingTimeInterval(-60)

        for index in 0 ..< 500 {
            let file = brain.appending(path: "sess-\(index)/.system_generated/logs/transcript.jsonl")
            try writeTranscript(
                at: file,
                lines: [antigravityLine(at: oldTime, model: "gemini-old", input: 10, output: 5)],
                mtime: oldTime
            )
        }
        try writeTranscript(
            at: brain.appending(path: "sess-hot/.system_generated/logs/transcript.jsonl"),
            lines: [antigravityLine(at: hotTime, model: "gemini-live", input: 20, output: 10)],
            mtime: hotTime
        )
        try setMtime(hotTime, for: brain)

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: root.appending(component: "missing-manifest.json"),
            summariesDBURL: root.appending(component: "missing.db"),
            cacheName: nil,
            coldReconciliationInterval: 3600
        )
        reader.nowProvider = { self.anchor }

        let coldStart = CFAbsoluteTimeGetCurrent()
        let coldSummary = reader.summarySync()
        let coldElapsed = CFAbsoluteTimeGetCurrent() - coldStart
        let baselineStats = reader.lastScanStats
        XCTAssertGreaterThanOrEqual(baselineStats.filesStatted, 501)
        XCTAssertEqual(baselineStats.summaryMerges, 1)

        let idleStart = CFAbsoluteTimeGetCurrent()
        let idleSummary = reader.summarySync()
        let idleElapsed = CFAbsoluteTimeGetCurrent() - idleStart
        let idleStats = reader.lastScanStats

        XCTAssertEqual(idleSummary, coldSummary)
        XCTAssertEqual(idleSummary.dailyRevision, coldSummary.dailyRevision)
        XCTAssertEqual(idleStats.directoriesVisited, 0)
        XCTAssertEqual(idleStats.filesStatted, 1)
        XCTAssertEqual(idleStats.filesParsed, 0)
        XCTAssertEqual(idleStats.summaryMerges, 0)
        XCTAssertLessThan(Double(idleStats.filesStatted), Double(baselineStats.filesStatted) * 0.1)
        XCTAssertLessThan(idleElapsed, coldElapsed)
    }
}
