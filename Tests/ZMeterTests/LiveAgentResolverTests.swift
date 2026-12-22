import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private struct SnapshotRow {
    let client: String
    let model: String
    let tokens: Int
}

final class LiveAgentResolverTests: XCTestCase {
    private let baseNow = Date(timeIntervalSince1970: 1_760_000_000)

    private func makeHourlyEntry(
        hour: String = "2025-10-09 10",
        clients: [String],
        models: [String]? = nil,
        tokens: Int,
        messages: Int? = 1
    ) -> HourlyJSON.Entry {
        HourlyJSON.Entry(
            hour: hour,
            clients: clients,
            models: models,
            input: tokens,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            messageCount: messages
        )
    }

    private func makeSnapshot(
        rows: [SnapshotRow],
        now: Date
    ) -> UsageSnapshot {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let dayKey = formatter.string(from: now)
        let total = rows.reduce(0) { $0 + $1.tokens }
        let clientRows = rows.map { row in
            GraphJSON.ClientRow(
                client: row.client,
                modelId: row.model,
                tokens: GraphJSON.TokenBreakdown(
                    input: row.tokens,
                    output: 0,
                    cacheRead: 0,
                    cacheWrite: 0,
                    reasoning: 0
                )
            )
        }
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: total),
            contributions: [
                GraphJSON.Contribution(
                    date: dayKey,
                    totals: GraphJSON.Totals(tokens: total, messages: rows.count),
                    clients: clientRows
                )
            ]
        )
        return SnapshotBuilder.build(from: graph, now: now)
    }

    func testCurrentHourByClientPreservesFirstWinsMapping() {
        let first = makeHourlyEntry(clients: ["claude", "codex"], tokens: 1200, messages: 4)
        let second = makeHourlyEntry(clients: ["claude", "gemini"], tokens: 900, messages: 2)

        let lookup = LiveAgentResolver.currentHourByClient(from: [first, second])

        XCTAssertEqual(lookup["claude"]?.tokens, 1200)
        XCTAssertEqual(lookup["codex"]?.tokens, 1200)
        XCTAssertEqual(lookup["gemini"]?.tokens, 900)
    }

    func testActiveWindowThresholdsAcrossLocalReaders() {
        let insideWindow = baseNow.addingTimeInterval(-(AutoClawReader.activeWindow - 1))
        let atBoundary = baseNow.addingTimeInterval(-AutoClawReader.activeWindow)

        let activeReaders = LiveAgentResolver.ReaderSummaries(
            autoclaw: AutoClawSummary(lastActivity: atBoundary, lastWrite: insideWindow),
            deveco: DevecoSummary(lastActivity: insideWindow),
            antigravity: AntigravitySummary(lastActivity: insideWindow, lastWrite: atBoundary),
            t3Summary: T3Summary(hosted: [HostedAgent(agentID: "claude", model: nil, lastActivity: insideWindow)]),
            openchamber: OpenChamberSummary(
                hosted: [HostedAgent(agentID: "opencode", model: nil, lastActivity: insideWindow)]
            )
        )
        let activeResult = LiveAgentResolver.resolve(
            snapshot: nil,
            currentHourByClient: [:],
            readers: activeReaders,
            now: baseNow
        )
        XCTAssertTrue(activeResult.hasActiveAgents)
        XCTAssertEqual(
            Set(activeResult.liveAgents.map(\.id)),
            [
                AutoClawReader.clientID,
                DevecoReader.clientID,
                AntigravityReader.clientID,
                T3Reader.clientID,
                OpenChamberReader.clientID
            ]
        )

        let expiredReaders = LiveAgentResolver.ReaderSummaries(
            autoclaw: AutoClawSummary(lastActivity: atBoundary, lastWrite: atBoundary),
            deveco: DevecoSummary(lastActivity: atBoundary),
            antigravity: AntigravitySummary(lastActivity: atBoundary, lastWrite: atBoundary),
            t3Summary: T3Summary(hosted: [HostedAgent(agentID: "claude", model: nil, lastActivity: atBoundary)]),
            openchamber: OpenChamberSummary(
                hosted: [HostedAgent(agentID: "opencode", model: nil, lastActivity: atBoundary)]
            )
        )
        let expiredResult = LiveAgentResolver.resolve(
            snapshot: nil,
            currentHourByClient: [:],
            readers: expiredReaders,
            now: baseNow
        )
        XCTAssertFalse(expiredResult.hasActiveAgents)
        XCTAssertTrue(expiredResult.liveAgents.isEmpty)
    }

    func testIsAgentInstalledFilteringPreservesUnfilteredHasActiveAgents() {
        let entry = makeHourlyEntry(clients: ["codex"], tokens: 500, messages: 2)
        let hourByClient = LiveAgentResolver.currentHourByClient(from: [entry])

        let filteredOut = LiveAgentResolver.resolve(
            snapshot: nil,
            currentHourByClient: hourByClient,
            now: baseNow,
            isAgentInstalled: { _ in false }
        )
        XCTAssertTrue(filteredOut.hasActiveAgents)
        XCTAssertTrue(filteredOut.liveAgents.isEmpty)

        let devecoTime = baseNow.addingTimeInterval(-60)
        let partial = LiveAgentResolver.resolve(
            snapshot: nil,
            currentHourByClient: hourByClient,
            readers: LiveAgentResolver.ReaderSummaries(deveco: DevecoSummary(lastActivity: devecoTime)),
            now: baseNow,
            isAgentInstalled: { $0 == DevecoReader.clientID }
        )
        XCTAssertTrue(partial.hasActiveAgents)
        XCTAssertEqual(partial.liveAgents.map(\.id), [DevecoReader.clientID])
    }

    func testAntigravityAndAutoClawHourStatMergesAndSharedHourGuard() {
        let recent = baseNow.addingTimeInterval(-30)
        let agEntry = makeHourlyEntry(clients: [AntigravityReader.clientID], tokens: 400, messages: 2)
        let sharedEntry = makeHourlyEntry(clients: ["claude", "codex"], tokens: 1000, messages: 5)
        let hourByClient = LiveAgentResolver.currentHourByClient(from: [agEntry, sharedEntry])

        let readers = LiveAgentResolver.ReaderSummaries(
            autoclaw: AutoClawSummary(
                lastWrite: recent,
                currentHour: ReaderHourStats(tokens: 750, messages: 3)
            ),
            antigravity: AntigravitySummary(
                lastActivity: recent,
                currentHour: ReaderHourStats(tokens: 600, messages: 4)
            )
        )
        let result = LiveAgentResolver.resolve(
            snapshot: nil,
            currentHourByClient: hourByClient,
            readers: readers,
            now: baseNow
        )
        let byID = Dictionary(uniqueKeysWithValues: result.liveAgents.map { ($0.id, $0) })

        XCTAssertEqual(byID[AntigravityReader.clientID]?.hour, LiveAgent.HourStat(tokens: 1000, messages: 6))
        XCTAssertEqual(byID[AutoClawReader.clientID]?.hour, LiveAgent.HourStat(tokens: 750, messages: 3))
        XCTAssertNil(byID["claude"]?.hour)
        XCTAssertNil(byID["codex"]?.hour)
    }

    func testHostedAgentLabelsForT3AndOpenChamber() {
        let recent = baseNow.addingTimeInterval(-45)
        let readers = LiveAgentResolver.ReaderSummaries(
            t3Summary: T3Summary(
                hosted: [
                    HostedAgent(agentID: "antigravity", model: "gemini-2.5-pro", lastActivity: recent),
                    HostedAgent(agentID: "claude", model: nil, lastActivity: recent)
                ]
            ),
            openchamber: OpenChamberSummary(
                hosted: [
                    HostedAgent(agentID: "opencode", model: "claude-opus-4-6-20260101", lastActivity: recent)
                ]
            )
        )

        let result = LiveAgentResolver.resolve(
            snapshot: nil,
            currentHourByClient: [:],
            readers: readers,
            now: baseNow
        )
        let byID = Dictionary(uniqueKeysWithValues: result.liveAgents.map { ($0.id, $0) })

        XCTAssertEqual(
            byID[T3Reader.clientID]?.models,
            ["Antigravity · gemini-2.5-pro", "Claude Code"]
        )
        XCTAssertEqual(
            byID[OpenChamberReader.clientID]?.models,
            ["OpenCode · \(ModelName.canonical("claude-opus-4-6-20260101"))"]
        )
    }

    func testRunningModelRankingForOmpAntigravityHourAndFallback() {
        let snapshot = makeSnapshot(
            rows: [
                SnapshotRow(client: OmpReader.clientID, model: "claude-opus-4-6", tokens: 5000),
                SnapshotRow(client: OmpReader.clientID, model: "gpt-5.4", tokens: 3000),
                SnapshotRow(client: OmpReader.clientID, model: "brave", tokens: 0),
                SnapshotRow(client: AntigravityReader.clientID, model: "gemini-2.5-pro", tokens: 4000),
                SnapshotRow(client: "claude", model: "claude-opus-4-6", tokens: 6000),
                SnapshotRow(client: "claude", model: "claude-sonnet-4-5", tokens: 2000),
                SnapshotRow(client: "claude", model: "claude-haiku-4-5", tokens: 1000)
            ],
            now: baseNow
        )

        let ompModels = LiveAgentResolver.runningModels(
            id: OmpReader.clientID,
            agent: snapshot.agentByID[OmpReader.clientID],
            hourModels: nil,
            readers: LiveAgentResolver.ReaderSummaries(
                omp: OmpSummary(liveModels: ["zeta-live", "gpt-5.4", "alpha-live"])
            )
        )
        XCTAssertEqual(ompModels, ["gpt-5.4", "alpha-live"])

        let agModels = LiveAgentResolver.runningModels(
            id: AntigravityReader.clientID,
            agent: snapshot.agentByID[AntigravityReader.clientID],
            hourModels: nil,
            readers: LiveAgentResolver.ReaderSummaries(
                antigravity: AntigravitySummary(liveModels: ["new-model", "gemini-2.5-pro"])
            )
        )
        XCTAssertEqual(agModels, ["gemini-2.5-pro", "new-model"])

        let claudeHour = LiveAgentResolver.runningModels(
            id: "claude",
            agent: snapshot.agentByID["claude"],
            hourModels: ["claude-sonnet-4-5", "claude-haiku-4-5"]
        )
        XCTAssertEqual(claudeHour, ["claude-sonnet-4-5", "claude-haiku-4-5"])

        let claudeFallback = LiveAgentResolver.runningModels(
            id: "claude",
            agent: snapshot.agentByID["claude"],
            hourModels: ["unmatched-model"]
        )
        XCTAssertEqual(claudeFallback, ["claude-opus-4-6", "claude-sonnet-4-5"])
    }

    func testSortingByTodayTokensDescendingThenDisplayName() {
        let snapshot = makeSnapshot(
            rows: [
                SnapshotRow(client: "codex", model: "gpt-5.4", tokens: 2000),
                SnapshotRow(client: "claude", model: "claude-opus-4-6", tokens: 2000),
                SnapshotRow(client: "gemini", model: "gemini-2.5-pro", tokens: 5000)
            ],
            now: baseNow
        )
        let entry = makeHourlyEntry(clients: ["codex", "claude", "gemini"], tokens: 100, messages: 1)
        let result = LiveAgentResolver.resolve(
            snapshot: snapshot,
            currentHourByClient: LiveAgentResolver.currentHourByClient(from: [entry]),
            now: baseNow
        )

        XCTAssertEqual(result.liveAgents.map(\.id), ["gemini", "claude", "codex"])
    }
}

final class StoreRecomputeWorkingTests: XCTestCase {
    @MainActor
    func testStoreRecomputeWorkingUsesInjectableClockAndPreservesLastActiveSeen() throws {
        let suiteName = "com.zmeter.tests.recompute.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        var currentTime = Date(timeIntervalSince1970: 1_700_000_000)
        let store = Store(defaults: defaults, now: { currentTime })
        let initialSeen = store.lastActiveSeen

        // Deliberate alignment: Store.recomputeWorking() checks active windows
        // against its injectable now() clock rather than wall-clock Date().
        currentTime = currentTime.addingTimeInterval(3600)
        let activeStamp = currentTime.addingTimeInterval(-60)
        store.installedAgentInventory = InstalledAgentInventory(
            installedKnownIDs: [],
            checkedDynamicIDs: [AutoClawReader.clientID: false],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: currentTime
        )
        store.applyAutoClawSummary(AutoClawSummary(lastWrite: activeStamp))
        store.recomputeWorking()

        XCTAssertEqual(store.lastActiveSeen, currentTime)
        XCTAssertNotEqual(store.lastActiveSeen, initialSeen)
        XCTAssertTrue(store.liveAgents.isEmpty)

        // Marking AutoClaw installed reveals the active row for the same clock.
        store.installedAgentInventory = InstalledAgentInventory(
            installedKnownIDs: [AutoClawReader.clientID],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: currentTime
        )
        store.recomputeWorking()

        XCTAssertEqual(store.liveAgents.map(\.id), [AutoClawReader.clientID])
    }
}
