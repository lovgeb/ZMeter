import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class SessionExplorerProjectFilterTests: XCTestCase {
    func testQueryEngineFiltersByProjectKeyAndSearchesProjectAndBranch() throws {
        let base = Date(timeIntervalSince1970: 1_798_467_720)
        let zmeterID = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/work/ZMeter"))
        let apiID = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/work/api-gateway"))
        let sessions = [
            IndexedSession(
                id: "s1", agentID: "codex", dayKey: "2026-12-28",
                startedAt: base, endedAt: base.addingTimeInterval(300),
                primaryModel: "gpt-5-codex", modelsUsed: ["gpt-5-codex"],
                inputTokens: 10000, outputTokens: 2000, estimatedCostUSD: 4.50, turnCount: 2,
                projectKey: zmeterID.projectKey, projectName: zmeterID.leafName, gitBranch: "feat/branch-drilldown"
            ),
            IndexedSession(
                id: "s2", agentID: "claude", dayKey: "2026-12-28",
                startedAt: base.addingTimeInterval(-600), endedAt: base.addingTimeInterval(-300),
                primaryModel: "claude-sonnet-4-6", modelsUsed: ["claude-sonnet-4-6"],
                inputTokens: 5000, outputTokens: 1000, estimatedCostUSD: 1.25, turnCount: 1,
                projectKey: apiID.projectKey, projectName: apiID.leafName, gitBranch: "main"
            )
        ]

        let byProject = SessionQueryEngine.filterAndSort(
            sessions: sessions,
            query: SessionQuery(projectFilter: zmeterID.projectKey, sortField: .cost, sortAscending: false)
        )
        XCTAssertEqual(byProject.map(\.id), ["s1"])

        let byBranchSearch = SessionQueryEngine.filterAndSort(
            sessions: sessions,
            query: SessionQuery(searchText: "branch-drilldown")
        )
        XCTAssertEqual(byBranchSearch.map(\.id), ["s1"])

        let byProjectNameSearch = SessionQueryEngine.filterAndSort(
            sessions: sessions,
            query: SessionQuery(searchText: "api-gateway")
        )
        XCTAssertEqual(byProjectNameSearch.map(\.id), ["s2"])
    }

    func testSessionIndexScannerPopulatesSanitizedProjectAndGitBranch() throws {
        XCTAssertEqual(SessionIndexScanner.defaultCacheName, "session-index-v2.json")

        let root = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-session-proj-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let codexDir = root.appending(component: "codex", directoryHint: .isDirectory)
        let cacheDir = root.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let codexLines = [
            "{\"timestamp\":\"2026-12-28T16:40:00Z\",\"type\":\"session_meta\","
                + "\"payload\":{\"cwd\":\"/Users/private_user/repos/ZMeter\","
                + "\"git\":{\"branch\":\"feat/codex-branch\"}}}",
            "{\"timestamp\":\"2026-12-28T16:40:05Z\",\"type\":\"turn_context\","
                + "\"payload\":{\"model\":\"gpt-5-codex\"}}",
            "{\"timestamp\":\"2026-12-28T16:40:20Z\",\"type\":\"event_msg\","
                + "\"payload\":{\"info\":{\"last_token_usage\":"
                + "{\"input_tokens\":5000,\"output_tokens\":1000}}}}"
        ].joined(separator: "\n") + "\n"
        try Data(codexLines.utf8).write(to: codexDir.appending(component: "codex-proj.jsonl"))

        let missingT3 = T3Reader(dbURL: root.appending(component: "missing.sqlite"), cacheName: nil)
        let scanner = SessionIndexScanner(
            claudeRoots: [],
            ompRoots: [],
            codexRoots: [codexDir],
            t3Reader: missingT3,
            cacheName: SessionIndexScanner.defaultCacheName,
            cacheDir: cacheDir
        )
        scanner.timeZoneProvider = { TimeZone(identifier: "UTC") ?? .current }

        let sessions = scanner.scanSync()
        let session = try XCTUnwrap(sessions.first)
        let expectedIdentity = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/private_user/repos/ZMeter"))
        XCTAssertEqual(session.projectKey, expectedIdentity.projectKey)
        XCTAssertEqual(session.projectName, "ZMeter")
        XCTAssertEqual(session.gitBranch, "feat/codex-branch")
        XCTAssertTrue(session.searchableText.contains("zmeter"))
        XCTAssertTrue(session.searchableText.contains("feat/codex-branch"))
        XCTAssertFalse(session.searchableText.contains("private_user"))
    }

    @MainActor
    func testDetachedWindowControllerPreFiltersProjectSortedByCost() {
        let defaultsSuite = "zmeter.test.session-explorer-proj.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }

        let scanner = SessionIndexScanner(claudeRoots: [], ompRoots: [], codexRoots: [], cacheName: nil)
        let store = Store(defaults: defaults, sessionIndexScanner: scanner)
        let controller = SessionExplorerWindowController(store: store)

        controller.show(projectKey: "ZMeter#1234abcd", projectName: "ZMeter (1234)")
        XCTAssertTrue(controller.isRootViewAttached)
        XCTAssertEqual(controller.state.selectedProjectKey, "ZMeter#1234abcd")
        XCTAssertEqual(controller.state.selectedProjectName, "ZMeter (1234)")
        XCTAssertEqual(controller.state.datePreset, .all)
        XCTAssertEqual(controller.state.sortField, .cost)
        XCTAssertFalse(controller.state.sortAscending)

        controller.state.clearProjectFilter()
        XCTAssertNil(controller.state.selectedProjectKey)
        XCTAssertNil(controller.state.selectedProjectName)

        controller.close()
        XCTAssertFalse(controller.isRootViewAttached)
    }
}
