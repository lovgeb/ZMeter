import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class ProjectBreakdownCodexBranchTests: XCTestCase {
    func testBranchSanitizerStripsControlCharsAndRejectsRawPaths() {
        XCTAssertEqual(ProjectPathSanitizer.sanitizeBranch("main"), "main")
        XCTAssertEqual(ProjectPathSanitizer.sanitizeBranch("  feat/codex-branch\n\t "), "feat/codex-branch")
        XCTAssertEqual(ProjectPathSanitizer.sanitizeBranch("fix/a\u{0007}b"), "fix/ab")
        XCTAssertNil(ProjectPathSanitizer.sanitizeBranch(nil))
        XCTAssertNil(ProjectPathSanitizer.sanitizeBranch("   "))
        XCTAssertNil(ProjectPathSanitizer.sanitizeBranch("/Users/alice/code/ZMeter"))
        XCTAssertNil(ProjectPathSanitizer.sanitizeBranch("~/code/ZMeter"))
        XCTAssertNil(ProjectPathSanitizer.sanitizeBranch("C:\\Users\\alice\\ZMeter"))
        XCTAssertNil(ProjectPathSanitizer.sanitizeBranch("feat/../secret"))
        XCTAssertNil(ProjectPathSanitizer.sanitizeBranch("file:///Users/alice"))
    }

    func testProjectSessionScannerCodexTurnContextTailAppendBranchesAndZeroPII() throws {
        XCTAssertEqual(ProjectSessionScanner.defaultCacheName, "project-sessions-v2.json")

        let fixture = try makeScannerFixture()
        let scanner = ProjectSessionScanner(
            claudeRoots: [fixture.claudeRoot],
            ompRoots: [fixture.ompRoot],
            codexRoots: [fixture.codexBase],
            cacheName: ProjectSessionScanner.defaultCacheName,
            cacheDir: fixture.cacheDir
        )
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let first = scanner.summarySync()
        let zmeterID = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/alice_secret/dev/ZMeter"))
        XCTAssertEqual(first.daily["2026-04-10"]?[zmeterID.projectKey]?["claude"]?["claude-sonnet-4-6"]?.tokens, 1000)
        XCTAssertEqual(first.daily["2026-04-10"]?[zmeterID.projectKey]?["codex"]?["gpt-5.4-codex"]?.tokens, 1000)
        XCTAssertEqual(
            first.dailyByBranch["2026-04-10"]?[zmeterID.projectKey]?["feat/codex-scan"]?["codex"]?["gpt-5.4-codex"]?
                .tokens,
            1000
        )

        let appendCodexLine = """
        {"timestamp":"2026-04-10T11:05:00Z","type":"event_msg",\
        "payload":{"info":{"last_token_usage":{"input_tokens":400,"output_tokens":100}}}}
        """
        try appendText(appendCodexLine + "\n", to: fixture.codexFile)

        let second = scanner.summarySync()
        XCTAssertEqual(scanner.lastScanStats.tailAppends, 1)
        XCTAssertEqual(second.daily["2026-04-10"]?[zmeterID.projectKey]?["codex"]?["gpt-5.4-codex"]?.tokens, 1500)
        XCTAssertEqual(
            second.dailyByBranch["2026-04-10"]?[zmeterID.projectKey]?["feat/codex-scan"]?["codex"]?["gpt-5.4-codex"]?
                .tokens,
            1500
        )

        let persistedFiles = try FileManager.default
            .contentsOfDirectory(at: fixture.cacheDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertFalse(persistedFiles.isEmpty)
        let cacheText = try persistedFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        XCTAssertFalse(cacheText.contains("alice_secret"))
        XCTAssertFalse(cacheText.contains("/Users/"))
        XCTAssertFalse(cacheText.contains("rollout-1.jsonl"))
    }

    func testCodexCamelCaseTokensAndNestedCostParityBetweenScanners() throws {
        let root = try makeTempDir()
        let codexBase = root.appending(path: "codex", directoryHint: .isDirectory)
        let codexDayDir = codexBase.appending(path: "2026/04/11", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: codexDayDir, withIntermediateDirectories: true)

        let codexLines = [
            "{\"timestamp\":\"2026-04-11T09:00:00Z\",\"type\":\"session_meta\","
                + "\"payload\":{\"cwd\":\"/Users/alice/dev/ZMeter\",\"git\":{\"branch\":\"feat/parity\"}}}",
            "{\"timestamp\":\"2026-04-11T09:00:05Z\",\"type\":\"turn_context\","
                + "\"payload\":{\"model\":\"gpt-5.4-codex\"}}",
            "{\"timestamp\":\"2026-04-11T09:01:00Z\",\"type\":\"event_msg\","
                + "\"payload\":{\"info\":{\"last_token_usage\":{\"inputTokens\":1200,\"outputTokens\":300,"
                + "\"cacheReadInputTokens\":4500,\"cacheCreationInputTokens\":600,"
                + "\"reasoningTokens\":250,\"cost\":{\"total\":0.48}}}}}"
        ].joined(separator: "\n") + "\n"
        try Data(codexLines.utf8).write(to: codexDayDir.appending(component: "rollout-camel.jsonl"))

        let utc = TimeZone(identifier: "UTC") ?? .current
        let projectScanner = ProjectSessionScanner(
            claudeRoots: [], ompRoots: [], codexRoots: [codexBase], cacheName: nil
        )
        projectScanner.timeZoneProvider = { utc }

        let missingT3 = T3Reader(dbURL: root.appending(component: "missing.sqlite"), cacheName: nil)
        let sessionScanner = SessionIndexScanner(
            claudeRoots: [], ompRoots: [], codexRoots: [codexBase], t3Reader: missingT3, cacheName: nil
        )
        sessionScanner.timeZoneProvider = { utc }

        let zmeterID = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/alice/dev/ZMeter"))
        let projectUsage = try XCTUnwrap(
            projectScanner.summarySync().daily["2026-04-11"]?[zmeterID.projectKey]?["codex"]?["gpt-5.4-codex"]
        )
        let indexed = try XCTUnwrap(sessionScanner.scanSync().first { $0.agentID == "codex" })

        XCTAssertEqual(projectUsage.input, 1200)
        XCTAssertEqual(projectUsage.output, 300)
        XCTAssertEqual(projectUsage.cacheRead, 4500)
        XCTAssertEqual(projectUsage.cacheWrite, 600)
        XCTAssertEqual(projectUsage.reasoning, 250)
        XCTAssertEqual(projectUsage.tokens, 6850)
        XCTAssertEqual(projectUsage.explicitCostUSD, 0.48, accuracy: 0.0001)
        XCTAssertEqual(projectUsage.explicitPricedTokens, 6850)

        XCTAssertEqual(indexed.inputTokens, projectUsage.input)
        XCTAssertEqual(indexed.outputTokens, projectUsage.output)
        XCTAssertEqual(indexed.cacheReadTokens, projectUsage.cacheRead)
        XCTAssertEqual(indexed.cacheWriteTokens, projectUsage.cacheWrite)
        XCTAssertEqual(indexed.reasoningTokens, projectUsage.reasoning)
        XCTAssertEqual(indexed.totalTokens, projectUsage.tokens)
        XCTAssertEqual(indexed.estimatedCostUSD, projectUsage.explicitCostUSD, accuracy: 0.0001)
        XCTAssertEqual(indexed.projectKey, zmeterID.projectKey)
        XCTAssertEqual(indexed.gitBranch, "feat/parity")
    }

    func testAggregatorPopulatesCodexBranchesAndResidualUnattributedBreakdown() throws {
        let (projectUsage, days) = try makeAggregatorFixture()
        let todayBucket = Bucket(tokens: 2500, messages: 3, input: 1600, output: 900, estimatedCostUSD: 25.0)
        let todayRows = ProjectPeriodAggregator.aggregate(
            projectUsage: projectUsage,
            days: days,
            periodBucket: todayBucket,
            includesDate: { $0 == "2026-04-10" }
        )

        XCTAssertEqual(todayRows.count, 2)
        let zmeter = todayRows[0]
        XCTAssertEqual(zmeter.name, "ZMeter")
        XCTAssertEqual(zmeter.tokens, 1500)
        XCTAssertEqual(zmeter.estimatedCostUSD, 15.0, accuracy: 0.001)
        XCTAssertEqual(zmeter.branchBreakdown.count, 2)
        XCTAssertEqual(zmeter.branchBreakdown[0].branch, "feat/codex-scan")
        XCTAssertEqual(zmeter.branchBreakdown[0].tokens, 1000)
        XCTAssertEqual(zmeter.branchBreakdown[0].estimatedCostUSD, 10.0, accuracy: 0.001)
        XCTAssertEqual(zmeter.branchBreakdown[0].share, 1000.0 / 1500.0, accuracy: 0.001)
        XCTAssertEqual(zmeter.branchBreakdown[1].branch, "main")
        XCTAssertEqual(zmeter.branchBreakdown[1].tokens, 500)

        let unattributed = todayRows[1]
        XCTAssertTrue(unattributed.isUnattributed)
        XCTAssertEqual(unattributed.tokens, 1000)
        XCTAssertEqual(unattributed.breakdown.count, 1)
        XCTAssertEqual(unattributed.breakdown[0].client, "cursor")
        XCTAssertEqual(unattributed.breakdown[0].model, "claude-sonnet-4-6")
        XCTAssertEqual(unattributed.breakdown[0].tokens, 1000)
        XCTAssertEqual(unattributed.breakdown[0].estimatedCostUSD, 10.0, accuracy: 0.001)
    }

    func testUnattributedOnlyDisplayModelHasZeroAttributedAndPopulatedBreakdown() throws {
        let (projectUsage, days) = try makeAggregatorFixture()
        let unattributedOnlyBucket = Bucket(tokens: 900, messages: 1, input: 600, output: 300, estimatedCostUSD: 9.0)
        let unattributedOnlyRows = ProjectPeriodAggregator.aggregate(
            projectUsage: projectUsage,
            days: days,
            periodBucket: unattributedOnlyBucket,
            includesDate: { $0 == "2026-04-09" }
        )
        let displayModel = ProjectCardDisplayModel.build(from: unattributedOnlyRows)
        XCTAssertEqual(displayModel.attributedCount, 0)
        XCTAssertEqual(displayModel.unattributed?.breakdown.first?.client, "cursor")
        XCTAssertEqual(displayModel.unattributed?.breakdown.first?.model, "gemini-2.5-pro")
    }

    func testDisambiguatorSplitLegacyDecodeAndLocalization() throws {
        let split1 = ProjectCardDisplayModel.splitDisambiguator(from: "api-gateway (4a2f)")
        XCTAssertEqual(split1.base, "api-gateway")
        XCTAssertEqual(split1.suffix, " (4a2f)")

        let split2 = ProjectCardDisplayModel.splitDisambiguator(from: "very-long-service (a1b2c3d4)")
        XCTAssertEqual(split2.base, "very-long-service")
        XCTAssertEqual(split2.suffix, " (a1b2c3d4)")

        let splitPlain = ProjectCardDisplayModel.splitDisambiguator(from: "ZMeter")
        XCTAssertEqual(splitPlain.base, "ZMeter")
        XCTAssertNil(splitPlain.suffix)

        let splitOther = ProjectCardDisplayModel.splitDisambiguator(from: "Other (3)")
        XCTAssertEqual(splitOther.base, "Other (3)")
        XCTAssertNil(splitOther.suffix)

        let legacyJSON = """
        {
          "id": "ZMeter#12345678",
          "name": "ZMeter",
          "isUnattributed": false,
          "tokens": 1000,
          "input": 600,
          "output": 400,
          "cacheRead": 0,
          "cacheWrite": 0,
          "reasoning": 0,
          "estimatedCostUSD": 1.25,
          "pricedTokens": 1000,
          "share": 0.5,
          "breakdown": []
        }
        """
        let decoded = try JSONDecoder().decode(ProjectPeriodUsage.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decoded.branchBreakdown.isEmpty)

        for key in [
            "No project directories matched",
            "Agents without local directory logs appear here.",
            "Usage from agents that do not write local project directory logs.",
            "Agents & Models",
            "Branches",
            "View sessions",
            "Clear project filter"
        ] {
            XCTAssertNotEqual(L(key, chinese: false), L(key, chinese: true))
        }
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-codex-branch-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func appendText(_ text: String, to fileURL: URL) throws {
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
}

private extension ProjectBreakdownCodexBranchTests {
    struct ScannerFixture {
        let claudeRoot: URL
        let ompRoot: URL
        let codexBase: URL
        let codexFile: URL
        let cacheDir: URL
    }

    func makeScannerFixture() throws -> ScannerFixture {
        let root = try makeTempDir()
        let claudeRoot = root.appending(path: "claude", directoryHint: .isDirectory)
        let ompRoot = root.appending(path: "omp", directoryHint: .isDirectory)
        let codexBase = root.appending(path: "codex", directoryHint: .isDirectory)
        let codexRoot = codexBase.appending(path: "2026/04/10", directoryHint: .isDirectory)
        let cacheDir = root.appending(component: "cache", directoryHint: .isDirectory)
        for dir in [claudeRoot, ompRoot, codexRoot, cacheDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let claudeFile = claudeRoot.appending(component: "claude-branch.jsonl")
        let claudeLine = """
        {"timestamp":"2026-04-10T10:00:00Z","cwd":"/Users/alice_secret/dev/ZMeter","gitBranch":"feat/breakdown",\
        "message":{"role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":800,"output_tokens":200}}}
        """
        try Data((claudeLine + "\n").utf8).write(to: claudeFile)

        let codexFile = codexRoot.appending(component: "rollout-1.jsonl")
        let codexLines = [
            """
            {"timestamp":"2026-04-10T11:00:00Z","type":"session_meta",\
            "payload":{"cwd":"/Users/alice_secret/dev/ZMeter","git":{"branch":"feat/codex-scan"}}}
            """,
            """
            {"timestamp":"2026-04-10T11:00:05Z","type":"turn_context",\
            "payload":{"model":"gpt-5.4-codex"}}
            """,
            """
            {"timestamp":"2026-04-10T11:01:00Z","type":"event_msg",\
            "payload":{"info":{"last_token_usage":{"input_tokens":500,"output_tokens":300,"cached_input_tokens":200}}}}
            """
        ].joined(separator: "\n") + "\n"
        try Data(codexLines.utf8).write(to: codexFile)

        return ScannerFixture(
            claudeRoot: claudeRoot,
            ompRoot: ompRoot,
            codexBase: codexBase,
            codexFile: codexFile,
            cacheDir: cacheDir
        )
    }

    func makeAggregatorFixture() throws -> (ProjectUsageSummary, [NormalizedDay]) {
        let zmeterID = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/code/ZMeter"))
        var projectUsage = ProjectUsageSummary()
        projectUsage.record(
            identity: zmeterID,
            date: "2026-04-10",
            client: "codex",
            model: "gpt-5-codex",
            branch: "feat/codex-scan",
            usage: ProjectDayUsage(input: 600, output: 400)
        )
        projectUsage.record(
            identity: zmeterID,
            date: "2026-04-10",
            client: "claude",
            model: "claude-sonnet-4-6",
            branch: "main",
            usage: ProjectDayUsage(input: 300, output: 200)
        )
        let days: [NormalizedDay] = [
            NormalizedDay(
                date: "2026-04-10",
                totals: GraphJSON.Totals(tokens: 2500, messages: 3, cost: 25.0),
                rows: [
                    makeRow(
                        client: "codex", model: "gpt-5-codex", provider: "openai",
                        tokens: (input: 600, output: 400), cost: 10
                    ),
                    makeRow(
                        client: "claude", model: "claude-sonnet-4-6", provider: "anthropic",
                        tokens: (input: 300, output: 200), cost: 5
                    ),
                    makeRow(
                        client: "cursor", model: "claude-sonnet-4-6", provider: "anthropic",
                        tokens: (input: 700, output: 300), cost: 10
                    )
                ]
            ),
            NormalizedDay(
                date: "2026-04-09",
                totals: GraphJSON.Totals(tokens: 900, messages: 1, cost: 9.0),
                rows: [
                    makeRow(
                        client: "cursor", model: "gemini-2.5-pro", provider: "google",
                        tokens: (input: 600, output: 300), cost: 9
                    )
                ]
            )
        ]
        return (projectUsage, days)
    }

    func makeRow(
        client: String,
        model: String,
        provider: String,
        tokens: (input: Int, output: Int),
        cost: Double
    ) -> NormalizedClientRow {
        NormalizedClientRow(
            client: client,
            canonicalModel: model,
            rawModelId: model,
            providerId: provider,
            tokens: GraphJSON.TokenBreakdown(
                input: tokens.input, output: tokens.output, cacheRead: 0, cacheWrite: 0, reasoning: 0
            ),
            cost: cost
        )
    }
}
