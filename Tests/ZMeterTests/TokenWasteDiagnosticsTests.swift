import Foundation
import XCTest
@testable import ZMeterCore

final class TokenWasteDiagnosticsTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_798_500_000) // 2026-12-28T23:20:00Z

    func testDetectsRepeatedFileRereadsAndRetryLoopsWithMatchingSessionID() throws {
        let root = try makeTempDir(prefix: "zmeter-opt-transcripts")
        defer { try? FileManager.default.removeItem(at: root) }
        let claudeDir = root.appending(component: "claude", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        let sessionFile = claudeDir.appending(component: "session-waste.jsonl")
        let lines = buildRereadAndRetryLines()
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: sessionFile)

        let scanner = TokenWasteDiagnosticsScanner(
            claudeRoots: [claudeDir],
            ompRoots: [],
            codexRoots: [],
            homeDirectory: root.appending(component: "empty-home", directoryHint: .isDirectory)
        )
        scanner.nowProvider = { self.fixedNow }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let report = scanner.scanSync(timeWindow: .last30Days)
        XCTAssertEqual(report.scannedSessionCount, 1)
        XCTAssertTrue(report.findings.contains { $0.kind == .repeatedFileRereads })
        XCTAssertTrue(report.findings.contains { $0.kind == .turnRetryLoops })
        XCTAssertTrue(report.findings.contains { $0.kind == .junkDirectoryReads })
        XCTAssertGreaterThan(report.totalEstimatedWastedTokens, 0)
        XCTAssertGreaterThan(report.totalEstimatedSavingsUSD, 0)
        XCTAssertLessThan(report.healthScore, 100)

        let rawPath = sessionFile.path(percentEncoded: false)
        let canonicalPath = realpath(rawPath, nil).map { ptr in
            defer { free(ptr) }
            return String(cString: ptr)
        } ?? rawPath
        let canonicalURL = URL(filePath: canonicalPath)
        let expectedID = "claude-\(String(ProjectPathSanitizer.fileCacheKey(for: canonicalURL).prefix(12)))"
        let rereadFinding = try XCTUnwrap(report.findings.first { $0.kind == .repeatedFileRereads })
        XCTAssertEqual(rereadFinding.affectedSessionIDs, [expectedID])
    }

    func testDetectsOversizedClaudeMDUnsedMCPServersAndUncappedBashOutput() throws {
        let root = try makeTempDir(prefix: "zmeter-opt-configs")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appending(component: "home", directoryHint: .isDirectory)
        let claudeHome = home.appending(component: ".claude", directoryHint: .isDirectory)
        let claudeProjects = claudeHome.appending(component: "projects", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeProjects, withIntermediateDirectories: true)

        try writeConfigAuditFixtures(home: home, claudeHome: claudeHome, claudeProjects: claudeProjects)

        let scanner = TokenWasteDiagnosticsScanner(
            claudeRoots: [claudeProjects],
            ompRoots: [],
            codexRoots: [],
            homeDirectory: home
        )
        scanner.nowProvider = { self.fixedNow }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let report = scanner.scanSync(timeWindow: .last30Days)
        let mcpFinding = try XCTUnwrap(report.findings.first { $0.kind == .unusedMCPServers })
        let bashFinding = try XCTUnwrap(report.findings.first { $0.kind == .uncappedBashOutput })
        let claudeMDFinding = try XCTUnwrap(report.findings.first { $0.kind == .oversizedClaudeMD })

        XCTAssertEqual(mcpFinding.affectedFileBasename, ".mcp.json")
        XCTAssertTrue(mcpFinding.impactSubtitle.contains(String(format: L("%d idle servers"), 2)))
        XCTAssertEqual(bashFinding.affectedFileBasename, "settings.json")
        XCTAssertEqual(claudeMDFinding.affectedFileBasename, "CLAUDE.md")
        XCTAssertTrue(claudeMDFinding.impactSubtitle.contains("KB"))

        let encoded = try JSONEncoder().encode(report)
        let jsonText = try XCTUnwrap(String(bytes: encoded, encoding: .utf8))
        for forbidden in [
            "sk-secret-linear-9999",
            "ghp_superSecretToken12345",
            "hunter2-secret-password",
            "secret-env-value-xyz",
            "Never leak prompt secret",
            root.path(percentEncoded: false)
        ] {
            XCTAssertFalse(jsonText.contains(forbidden), "Report leaked forbidden token: \(forbidden)")
        }
        for finding in report.findings {
            XCTAssertFalse(finding.copyableGuidanceText.contains(root.path(percentEncoded: false)))
        }
    }

    func testZeroPIINoPromptTextOrAbsolutePathsInTranscriptFindings() throws {
        let root = try makeTempDir(prefix: "zmeter-opt-pii")
        defer { try? FileManager.default.removeItem(at: root) }
        let claudeDir = root.appending(component: "claude", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        let secretPrompt = "MY_PRIVATE_PROMPT_BODY_42_CONFIDENTIAL"
        let absoluteFile = "/Users/alice_private/secret-repo/Sources/SecretFile.swift"
        var lines: [String] = [
            #"{"timestamp":"2026-12-28T20:00:00Z","type":"user","message":{"role":"user","content":""#
                + secretPrompt + #""}}"#
        ]
        for idx in 0 ..< 5 {
            lines.append(
                #"{"timestamp":"2026-12-28T20:0\#(idx):00Z","type":"assistant","message":"#
                    + #"{"role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":4000,"#
                    + #""output_tokens":300},"content":[{"type":"tool_use","name":"Read","#
                    + #""input":{"file_path":""# + absoluteFile + #""}}]}}"#
            )
        }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: claudeDir.appending(component: "pii.jsonl"))

        let scanner = TokenWasteDiagnosticsScanner(
            claudeRoots: [claudeDir],
            ompRoots: [],
            codexRoots: [],
            homeDirectory: root.appending(component: "empty-home", directoryHint: .isDirectory)
        )
        scanner.nowProvider = { self.fixedNow }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let report = scanner.scanSync(timeWindow: .allTime)
        XCTAssertTrue(report.findings.contains { $0.kind == .repeatedFileRereads })

        let encoded = try JSONEncoder().encode(report)
        let jsonText = try XCTUnwrap(String(bytes: encoded, encoding: .utf8))
        XCTAssertFalse(jsonText.contains(secretPrompt))
        XCTAssertFalse(jsonText.contains("/Users/alice_private"))
        XCTAssertFalse(jsonText.contains("SecretFile.swift"))
    }

    func testMalformedConfigsDegradeGracefullyAndKeepTranscriptFindingsIntact() throws {
        let root = try makeTempDir(prefix: "zmeter-opt-malformed")
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appending(component: "home", directoryHint: .isDirectory)
        let claudeHome = home.appending(component: ".claude", directoryHint: .isDirectory)
        let claudeProjects = claudeHome.appending(component: "projects", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeProjects, withIntermediateDirectories: true)

        // Write malformed settings.json and malformed .mcp.json
        try Data("{ invalid json !!!".utf8).write(to: claudeHome.appending(component: "settings.json"))
        try Data("[not-an-object]".utf8).write(to: home.appending(component: ".mcp.json"))

        // Write valid transcript with repeated reads
        let lines = buildRereadAndRetryLines()
        try Data((lines.joined(separator: "\n") + "\n").utf8)
            .write(to: claudeProjects.appending(component: "valid.jsonl"))

        let scanner = TokenWasteDiagnosticsScanner(
            claudeRoots: [claudeProjects],
            ompRoots: [],
            codexRoots: [],
            homeDirectory: home
        )
        scanner.nowProvider = { self.fixedNow }
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let report = scanner.scanSync(timeWindow: .last30Days)
        XCTAssertTrue(report.isPartialCoverage)
        XCTAssertGreaterThanOrEqual(report.coverageNotices.count, 2)
        XCTAssertTrue(report.findings.contains { $0.kind == .repeatedFileRereads })
        XCTAssertTrue(report.findings.contains { $0.kind == .turnRetryLoops })
    }

    func testQueryEngineFiltersBySessionIDsSortedByCostDescending() {
        let base = Date(timeIntervalSince1970: 1_798_467_720)
        let sessions = [
            IndexedSession(
                id: "claude-aaa", agentID: "claude", dayKey: "2026-12-28",
                startedAt: base, endedAt: base.addingTimeInterval(60),
                primaryModel: "claude-sonnet-4-6", modelsUsed: ["claude-sonnet-4-6"],
                inputTokens: 1000, outputTokens: 200, estimatedCostUSD: 1.50, turnCount: 2
            ),
            IndexedSession(
                id: "claude-bbb", agentID: "claude", dayKey: "2026-12-28",
                startedAt: base.addingTimeInterval(100), endedAt: base.addingTimeInterval(200),
                primaryModel: "claude-sonnet-4-6", modelsUsed: ["claude-sonnet-4-6"],
                inputTokens: 9000, outputTokens: 1000, estimatedCostUSD: 9.25, turnCount: 6
            ),
            IndexedSession(
                id: "claude-ccc", agentID: "claude", dayKey: "2026-12-28",
                startedAt: base.addingTimeInterval(300), endedAt: base.addingTimeInterval(400),
                primaryModel: "claude-sonnet-4-6", modelsUsed: ["claude-sonnet-4-6"],
                inputTokens: 4000, outputTokens: 500, estimatedCostUSD: 4.10, turnCount: 3
            )
        ]

        let filtered = SessionQueryEngine.filterAndSort(
            sessions: sessions,
            query: SessionQuery(
                sessionIDsFilter: ["claude-aaa", "claude-bbb"],
                sortField: .cost,
                sortAscending: false
            )
        )
        XCTAssertEqual(filtered.map(\.id), ["claude-bbb", "claude-aaa"])
    }

    func testAsyncScanCompletesOnBackgroundQueue() throws {
        let root = try makeTempDir(prefix: "zmeter-opt-async")
        defer { try? FileManager.default.removeItem(at: root) }
        let scanner = TokenWasteDiagnosticsScanner(
            claudeRoots: [],
            ompRoots: [],
            codexRoots: [],
            homeDirectory: root
        )
        scanner.nowProvider = { self.fixedNow }

        let expectation = expectation(description: "Background diagnostics scan completes")
        scanner.scan(timeWindow: .last7Days) { report in
            XCTAssertEqual(report.timeWindow, .last7Days)
            XCTAssertEqual(report.healthGrade, .gradeAPlus)
            XCTAssertEqual(report.findings.count, 0)
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 5.0)
    }

    private func writeConfigAuditFixtures(home: URL, claudeHome: URL, claudeProjects: URL) throws {
        let transcriptLine = #"{"timestamp":"2026-12-28T20:00:00Z","type":"assistant","message":"#
            + #"{"role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":5000,"output_tokens":500},"#
            + #""content":[{"type":"tool_use","name":"mcp__linear__list_issues","input":{}}]}}"#
        try Data((transcriptLine + "\n").utf8).write(to: claudeProjects.appending(component: "run.jsonl"))

        let mcpJSON = """
        {
          "mcpServers": {
            "linear": { "command": "npx", "env": { "API_TOKEN": "sk-secret-linear-9999" } },
            "github": { "command": "npx", "env": { "GITHUB_TOKEN": "ghp_superSecretToken12345" } },
            "postgres": { "command": "npx", "env": { "DB_PASS": "hunter2-secret-password" } }
          }
        }
        """
        try Data(mcpJSON.utf8).write(to: home.appending(component: ".mcp.json"))

        let settingsJSON = #"{"theme":"dark","env":{"CUSTOM_KEY":"secret-env-value-xyz"}}"#
        try Data(settingsJSON.utf8).write(to: claudeHome.appending(component: "settings.json"))

        let oversizedContent = String(repeating: "# Rule: Never leak prompt secret\n", count: 450)
        try Data(oversizedContent.utf8).write(to: claudeHome.appending(component: "CLAUDE.md"))
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(component: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func buildRereadAndRetryLines() -> [String] {
        var lines: [String] = []
        // 5 repeated reads of the same file (triggers repeatedFileRereads + consecutive retry loop)
        for idx in 0 ..< 5 {
            lines.append(
                #"{"timestamp":"2026-12-28T21:0\#(idx):00Z","type":"assistant","message":"#
                    + #"{"role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":8000,"#
                    + #""output_tokens":400,"cache_read_input_tokens":12000},"content":[{"type":"tool_use","#
                    + #""name":"Read","input":{"file_path":"/workspace/app/Sources/Main.swift"}}]}}"#
            )
        }
        // Junk directory read
        lines.append(
            #"{"timestamp":"2026-12-28T21:10:00Z","type":"assistant","message":"#
                + #"{"role":"assistant","model":"claude-sonnet-4-6","usage":{"input_tokens":4000,"#
                + #""output_tokens":200},"content":[{"type":"tool_use","name":"Read","#
                + #""input":{"file_path":"/workspace/app/node_modules/pkg/index.js"}}]}}"#
        )
        return lines
    }
}
