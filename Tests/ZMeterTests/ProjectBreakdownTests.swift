import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class ProjectBreakdownTests: XCTestCase {
    func testPathSanitizerNormalizesAndDisambiguatesCollisions() throws {
        let primary = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/secretuser/work/alpha/../ZMeter/"))
        let identical = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/secretuser/work/ZMeter"))
        let colliding = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/secretuser/personal/ZMeter"))
        let unique = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/secretuser/code/api-gateway"))

        XCTAssertEqual(primary.leafName, "ZMeter")
        XCTAssertEqual(primary.projectKey, identical.projectKey)
        XCTAssertNotEqual(primary.projectKey, colliding.projectKey)
        XCTAssertFalse(primary.projectKey.contains("secretuser"))
        XCTAssertFalse(primary.projectKey.contains("work"))
        XCTAssertNil(ProjectPathSanitizer.sanitize("/"))
        XCTAssertNil(ProjectPathSanitizer.sanitize("   "))

        let names = ProjectPathSanitizer.displayNames(for: [primary, colliding, unique])
        XCTAssertEqual(names[unique.projectKey], "api-gateway")
        XCTAssertEqual(names[primary.projectKey], "ZMeter (\(primary.shortHash))")
        XCTAssertEqual(names[colliding.projectKey], "ZMeter (\(colliding.shortHash))")
    }

    func testProjectSessionScannerIncrementalAppendAndZeroPIIPersistence() throws {
        let fixture = try makeScannerFixture()
        let first = fixture.scanner.summarySync()
        XCTAssertEqual(first.identities.count, 2)
        XCTAssertEqual(fixture.scanner.lastScanStats.filesParsed, 2)
        XCTAssertEqual(fixture.scanner.lastScanStats.cacheHits, 0)

        let second = fixture.scanner.summarySync()
        XCTAssertEqual(second, first)
        XCTAssertEqual(fixture.scanner.lastScanStats.filesParsed, 0)
        XCTAssertEqual(fixture.scanner.lastScanStats.cacheHits, 2)

        let appendLine = """
        {"timestamp":"2026-04-10T12:15:00Z",\
        "message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":300,"output_tokens":200}}}
        """
        try appendText(appendLine + "\n", to: fixture.claudeFile)

        let third = fixture.scanner.summarySync()
        XCTAssertEqual(fixture.scanner.lastScanStats.tailAppends, 1)
        let zmeterID = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/alice_private/src/ZMeter"))
        let zmeterTokens = third.daily["2026-04-10"]?[zmeterID.projectKey]?.values
            .reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.tokens } }
        XCTAssertEqual(zmeterTokens, 2000)

        let persistedFiles = try FileManager.default
            .contentsOfDirectory(at: fixture.cacheDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertFalse(persistedFiles.isEmpty)
        let cacheText = try persistedFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        XCTAssertFalse(cacheText.contains("alice_private"))
        XCTAssertFalse(cacheText.contains("/Users/"))
        XCTAssertFalse(cacheText.contains("session-a.jsonl"))
    }

    func testSnapshotBuilderAggregatesProjectsAcrossPeriodsAndReconcilesUnattributed() throws {
        let zmeterID = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/code/ZMeter"))
        let apiID = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/code/api-gateway"))
        var projectUsage = ProjectUsageSummary()
        projectUsage.record(
            identity: zmeterID,
            date: "2026-04-10",
            client: "claude",
            model: "claude-sonnet-4-6",
            usage: ProjectDayUsage(input: 600, output: 400)
        )
        projectUsage.record(
            identity: apiID,
            date: "2026-04-09",
            client: "omp",
            model: "gpt-5.4",
            usage: ProjectDayUsage(input: 300, output: 200)
        )

        let baseJSON = try makeGraphJSON(days: [
            DayFixture(day: "2026-04-10", client: "claude", model: "claude-sonnet-4-6", tokens: 1500, cost: 15.0),
            DayFixture(day: "2026-04-09", client: "omp", model: "gpt-5.4", tokens: 500, cost: 5.0)
        ])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let anchorDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 10, hour: 14)))
        let snapshot = SnapshotBuilder.build(
            from: baseJSON,
            projectUsage: projectUsage,
            now: anchorDate,
            calendar: calendar
        )

        let today = snapshot.period(.day, offset: 0)
        XCTAssertEqual(today.projectTotals.count, 2)
        XCTAssertEqual(today.projectTotals[0].name, "ZMeter")
        XCTAssertEqual(today.projectTotals[0].tokens, 1000)
        XCTAssertEqual(today.projectTotals[0].estimatedCostUSD, 10.0, accuracy: 0.001)
        XCTAssertTrue(today.projectTotals[1].isUnattributed)
        XCTAssertEqual(today.projectTotals[1].tokens, 500)
        XCTAssertEqual(today.projectTotals.reduce(0) { $0 + $1.tokens }, today.bucket.tokens)

        let yesterday = snapshot.period(.day, offset: -1)
        XCTAssertEqual(yesterday.projectTotals.first?.name, "api-gateway")
        XCTAssertEqual(yesterday.projectTotals.first?.tokens, 500)
    }

    func testCachedSnapshotRoundTripsProjectTotalsAndDecodesLegacyJSON() throws {
        let project = makeProjectUsage(id: "abcd1234", name: "ZMeter", tokens: 1200, share: 0.75)
        let cached = CachedSnapshot(
            schemaVersion: CachedSnapshot.currentSchemaVersion,
            generatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            quotaUpdatedAt: nil,
            isQuotaStale: false,
            activeDays: 1,
            today: Bucket(tokens: 1200, messages: 1, input: 1200),
            week: Bucket(tokens: 1200, messages: 1, input: 1200),
            month: Bucket(tokens: 1200, messages: 1, input: 1200),
            all: Bucket(tokens: 1200, messages: 1, input: 1200),
            agents: [],
            liveAgents: [],
            quotas: [],
            statusBarProviderKeys: [],
            periodProjects: ["day": [project]]
        )

        let encoded = try SnapshotCache.makeEncoder().encode(cached)
        let jsonString = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(jsonString.contains("/Users/"))

        let decoded = try SnapshotCache.makeDecoder().decode(CachedSnapshot.self, from: encoded)
        XCTAssertEqual(decoded.periodProjects["day"], [project])

        let legacyJSON = """
        {
          "schemaVersion": 1,
          "generatedAt": "2026-04-10T12:00:00Z",
          "isQuotaStale": false,
          "activeDays": 0,
          "today": {},
          "week": {},
          "month": {},
          "all": {},
          "agents": [],
          "liveAgents": [],
          "quotas": [],
          "statusBarProviderKeys": []
        }
        """
        let legacyDecoded = try SnapshotCache.makeDecoder().decode(CachedSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyDecoded.schemaVersion, 1)
        XCTAssertTrue(legacyDecoded.periodProjects.isEmpty)
    }

    func testDisplayModelGroupsTopFiveOtherAndUnattributed() {
        var totals: [ProjectPeriodUsage] = (1 ... 7).map { idx in
            makeProjectUsage(
                id: "proj-\(idx)",
                name: "project-\(idx)",
                tokens: (8 - idx) * 100,
                share: Double(8 - idx) / 30.0
            )
        }
        totals.append(
            makeProjectUsage(
                id: "unattributed",
                name: "Unattributed",
                tokens: 200,
                share: 2.0 / 30.0,
                isUnattributed: true
            )
        )

        let model = ProjectCardDisplayModel.build(from: totals)
        XCTAssertEqual(model.attributedCount, 7)
        XCTAssertEqual(model.primaryProjects.count, 5)
        XCTAssertEqual(model.overflowProjects.count, 2)
        XCTAssertEqual(model.otherSummary?.tokens, 300)
        XCTAssertEqual(model.unattributed?.id, "unattributed")
        XCTAssertEqual(ProjectCardDisplayModel.shareText(0.002), "<1%")
        XCTAssertEqual(ProjectCardDisplayModel.shareText(0.456), "46%")
    }

    func testBatchAggregationMatchesSinglePeriodRunsAcrossCrossYearWindowsAndFallbacks() throws {
        let (projectUsage, graphJSON) = try ProjectAggregationBenchmarkFixtures.makeCrossYearBatchFixture()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let anchorDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12)))

        let built = SnapshotBuilder.build(
            from: graphJSON,
            projectUsage: projectUsage,
            now: anchorDate,
            calendar: calendar
        )
        let attached = SnapshotBuilder.build(
            from: graphJSON,
            projectUsage: nil,
            now: anchorDate,
            calendar: calendar
        ).withProjectUsage(projectUsage)

        let windows = TimePeriod.allCases.map { period -> ProjectPeriodAggregator.PeriodWindow in
            let snap = built.period(period)
            return ProjectPeriodAggregator.PeriodWindow(
                period: period,
                bucket: snap.bucket,
                includesDate: { date in date >= snap.startKey && date <= snap.endKey }
            )
        }
        let batchResult = ProjectPeriodAggregator.aggregate(
            projectUsage: projectUsage,
            days: built.dailyContributions,
            windows: windows
        )

        for window in windows {
            let single = ProjectPeriodAggregator.aggregate(
                projectUsage: projectUsage,
                days: built.dailyContributions,
                periodBucket: window.bucket,
                includesDate: window.includesDate
            )
            XCTAssertEqual(batchResult[window.period], single, "Batch mismatch for \(window.period)")
            XCTAssertEqual(built.period(window.period).projectTotals, single, "Build mismatch for \(window.period)")
            XCTAssertEqual(attached.period(window.period).projectTotals, single, "Attach mismatch for \(window.period)")
        }

        // Cross-year .week (2025-12-29...2026-01-01) must include 2025-12-30 fallback rate while .day/.year must not.
        let weekProjects = try XCTUnwrap(batchResult[.week])
        let yearProjects = try XCTUnwrap(batchResult[.year])
        XCTAssertTrue(weekProjects.contains { $0.isUnattributed && $0.tokens > 0 })
        XCTAssertNotEqual(weekProjects, yearProjects)
        let dayAPI = try XCTUnwrap(batchResult[.day]?.first { $0.name == "api-gateway" })
        let weekAPI = try XCTUnwrap(weekProjects.first { $0.name == "api-gateway" })
        XCTAssertEqual(dayAPI.estimatedCostUSD, 2.5, accuracy: 1e-6)
        XCTAssertEqual(weekAPI.estimatedCostUSD, 20.0, accuracy: 1e-6)
    }

    func testBatchAggregationScansDaysDailyAndBranchesInSinglePass() throws {
        let (projectUsage, graphJSON) = try ProjectAggregationBenchmarkFixtures.makeCrossYearBatchFixture()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let anchorDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12)))
        let snapshot = SnapshotBuilder.build(from: graphJSON, now: anchorDate, calendar: calendar)

        var invocationCounts: [TimePeriod: Int] = [:]
        let windows = TimePeriod.allCases.map { period -> ProjectPeriodAggregator.PeriodWindow in
            let snap = snapshot.period(period)
            return ProjectPeriodAggregator.PeriodWindow(
                period: period,
                bucket: snap.bucket,
                includesDate: { date in
                    invocationCounts[period, default: 0] += 1
                    return date >= snap.startKey && date <= snap.endKey
                }
            )
        }

        _ = ProjectPeriodAggregator.aggregate(
            projectUsage: projectUsage,
            days: snapshot.dailyContributions,
            windows: windows
        )

        let expectedPerWindow = snapshot.dailyContributions.count
            + projectUsage.daily.count
            + projectUsage.dailyByBranch.count
        for period in TimePeriod.allCases {
            XCTAssertEqual(
                invocationCounts[period],
                expectedPerWindow,
                "Expected single-pass predicate count for \(period)"
            )
        }
    }
}

private extension ProjectBreakdownTests {
    struct DayFixture {
        let day: String
        let client: String
        let model: String
        let tokens: Int
        let cost: Double
    }

    struct ScannerFixture {
        let scanner: ProjectSessionScanner
        let claudeFile: URL
        let cacheDir: URL
    }

    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-project-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func makeScannerFixture() throws -> ScannerFixture {
        let root = try makeTempDir()
        let claudeRoot = root.appending(path: "claude/projects", directoryHint: .isDirectory)
        let ompRoot = root.appending(path: "omp/sessions", directoryHint: .isDirectory)
        let cacheDir = root.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ompRoot, withIntermediateDirectories: true)

        let claudeFile = claudeRoot.appending(component: "session-a.jsonl")
        let claudeLine = """
        {"timestamp":"2026-04-10T12:00:00Z","cwd":"/Users/alice_private/src/ZMeter",\
        "message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":1000,"output_tokens":500}}}
        """
        try (claudeLine + "\n").write(to: claudeFile, atomically: true, encoding: .utf8)

        let ompFile = ompRoot.appending(component: "omp-1.jsonl")
        let ompContent = """
        {"type":"session","timestamp":"2026-04-10T13:00:00Z","cwd":"/Users/alice_private/src/api-gateway"}
        {"type":"message","timestamp":"2026-04-10T13:05:00Z",\
        "message":{"model":"gpt-5.4","usage":{"input":400,"output":200,"cost":{"total":0.05}}}}
        """
        try (ompContent + "\n").write(to: ompFile, atomically: true, encoding: .utf8)

        let scanner = ProjectSessionScanner(
            claudeRoots: [claudeRoot],
            ompRoots: [ompRoot],
            cacheName: "project-sessions-v1.json",
            cacheDir: cacheDir
        )
        return ScannerFixture(
            scanner: scanner,
            claudeFile: claudeFile,
            cacheDir: cacheDir
        )
    }

    func appendText(_ text: String, to fileURL: URL) throws {
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    func makeProjectUsage(
        id: String,
        name: String,
        tokens: Int,
        share: Double,
        isUnattributed: Bool = false
    ) -> ProjectPeriodUsage {
        ProjectPeriodUsage(
            id: id,
            name: name,
            isUnattributed: isUnattributed,
            tokens: tokens,
            input: tokens,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            reasoning: 0,
            estimatedCostUSD: Double(tokens) / 1000.0,
            pricedTokens: tokens,
            share: share,
            breakdown: []
        )
    }

    func makeGraphJSON(days: [DayFixture]) throws -> GraphJSON {
        let contributions: [[String: Any]] = days.map { item in
            [
                "date": item.day,
                "totals": ["tokens": item.tokens, "cost": item.cost, "messages": 1],
                "clients": [[
                    "client": item.client,
                    "modelId": item.model,
                    "providerId": "anthropic",
                    "tokens": ["input": item.tokens, "output": 0, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0],
                    "cost": item.cost,
                    "messages": 1
                ]]
            ]
        }
        let totalTokens = days.reduce(0) { $0 + $1.tokens }
        let totalCost = days.reduce(0.0) { $0 + $1.cost }
        let payload: [String: Any] = [
            "summary": ["totalTokens": totalTokens, "totalCost": totalCost],
            "contributions": contributions
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(GraphJSON.self, from: data)
    }
}
