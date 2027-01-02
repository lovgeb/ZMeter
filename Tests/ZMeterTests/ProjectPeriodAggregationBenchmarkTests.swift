import Foundation
import XCTest
@testable import ZMeterCore

private struct ProjectBenchmarkRowSpec {
    let client: String
    let model: String
    let cost: Double?
}

enum ProjectAggregationBenchmarkFixtures {
    static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return cal
    }()

    static var midday: Date {
        DateComponents(
            calendar: calendar,
            timeZone: calendar.timeZone,
            year: 2026,
            month: 12,
            day: 23,
            hour: 12
        ).date ?? Date(timeIntervalSince1970: 1_798_027_200)
    }

    private static let rowSpecs: [ProjectBenchmarkRowSpec] = [
        ProjectBenchmarkRowSpec(client: "claude", model: "anthropic/claude-sonnet-4-20250514", cost: 12.50),
        ProjectBenchmarkRowSpec(client: "claude", model: "claude-opus-4-6", cost: 24.75),
        ProjectBenchmarkRowSpec(client: "codex", model: "openai/gpt-5.4", cost: 5.90),
        ProjectBenchmarkRowSpec(client: "codex", model: "o3-mini", cost: 3.20),
        ProjectBenchmarkRowSpec(client: "gemini", model: "google/gemini-2.5-pro", cost: 4.80),
        ProjectBenchmarkRowSpec(client: "cursor", model: "claude-sonnet-4", cost: 8.10),
        ProjectBenchmarkRowSpec(client: "opencode", model: "z-ai/glm-5.3-flash", cost: 2.00),
        ProjectBenchmarkRowSpec(client: "autoclaw", model: "claude-sonnet-4", cost: nil),
        ProjectBenchmarkRowSpec(client: "codex", model: "gpt-4o", cost: 6.40),
        ProjectBenchmarkRowSpec(client: "gemini", model: "gemini-2.0-flash", cost: 1.10),
        ProjectBenchmarkRowSpec(client: "claude", model: "claude-haiku-4-5", cost: 1.75),
        ProjectBenchmarkRowSpec(client: "cursor", model: "deepseek-v4", cost: 5.00)
    ]

    static func makeCrossYearBatchFixture() throws -> (ProjectUsageSummary, GraphJSON) {
        let workZMeter = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/work/ZMeter"))
        let personalZMeter = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/personal/ZMeter"))
        let apiGateway = try XCTUnwrap(ProjectPathSanitizer.sanitize("/Users/dev/code/api-gateway"))

        var projectUsage = ProjectUsageSummary()
        projectUsage.record(
            identity: workZMeter,
            date: "2026-01-01",
            client: "claude",
            model: "claude-sonnet-4-6",
            branch: "main",
            usage: ProjectDayUsage(input: 600, output: 400, explicitCostUSD: 4.5, explicitPricedTokens: 1000)
        )
        projectUsage.record(
            identity: personalZMeter,
            date: "2026-01-01",
            client: "codex",
            model: "gpt-5.4",
            branch: "feat/ny",
            usage: ProjectDayUsage(input: 600, output: 400)
        )
        projectUsage.record(
            identity: apiGateway,
            date: "2026-01-01",
            client: "cursor",
            model: "claude-sonnet-4-6",
            branch: "main",
            usage: ProjectDayUsage(input: 300, output: 200)
        )
        projectUsage.record(
            identity: apiGateway,
            date: "2025-12-30",
            client: "cursor",
            model: "claude-sonnet-4-6",
            branch: "release/2025",
            usage: ProjectDayUsage(input: 400, output: 100)
        )
        projectUsage.record(
            identity: workZMeter,
            date: "2025-11-15",
            client: "claude",
            model: "claude-sonnet-4-6",
            branch: "old",
            usage: ProjectDayUsage(input: 800, output: 200)
        )

        let contributions = makeCrossYearContributions()
        let totalTokens = contributions.reduce(0) { $0 + $1.totals.tokens }
        let graph = GraphJSON(summary: GraphJSON.Summary(totalTokens: totalTokens), contributions: contributions)
        return (projectUsage, graph)
    }

    private static func makeCrossYearContributions() -> [GraphJSON.Contribution] {
        [
            makeContribution(date: "2026-01-01", rows: [
                makeClientRow(client: "claude", model: "claude-sonnet-4-6", input: 1200, output: 800, cost: 10.0),
                makeClientRow(client: "codex", model: "gpt-5.4", input: 1200, output: 800, cost: 20.0)
            ]),
            makeContribution(date: "2025-12-30", rows: [
                makeClientRow(client: "cursor", model: "claude-sonnet-4-6", input: 600, output: 400, cost: 20.0),
                makeClientRow(client: "claude", model: "claude-sonnet-4-6", input: 600, output: 400, cost: 30.0)
            ]),
            makeContribution(date: "2025-11-15", rows: [
                makeClientRow(client: "claude", model: "claude-sonnet-4-6", input: 600, output: 400, cost: 50.0)
            ])
        ]
    }

    private static func makeContribution(date: String, rows: [GraphJSON.ClientRow]) -> GraphJSON.Contribution {
        let totalTokens = rows.reduce(0) { $0 + $1.tokens.total }
        let totalCost = rows.reduce(0.0) { $0 + ($1.cost ?? 0) }
        return GraphJSON.Contribution(
            date: date,
            totals: GraphJSON.Totals(tokens: totalTokens, messages: rows.count, cost: totalCost),
            clients: rows
        )
    }

    private static func makeClientRow(
        client: String,
        model: String,
        input: Int,
        output: Int,
        cost: Double
    ) -> GraphJSON.ClientRow {
        GraphJSON.ClientRow(
            client: client,
            modelId: model,
            tokens: GraphJSON.TokenBreakdown(input: input, output: output, cacheRead: 0, cacheWrite: 0, reasoning: 0),
            cost: cost
        )
    }

    static func make365DayFixture() -> (GraphJSON, ProjectUsageSummary) {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        let projects = (0 ..< 8).compactMap { idx in
            ProjectPathSanitizer.sanitize("/Users/dev/workspace/project-\(idx)")
        }
        let branches = ["main", "feat/perf", "fix/bug", "release/v2"]

        var contributions: [GraphJSON.Contribution] = []
        contributions.reserveCapacity(365)
        var projectUsage = ProjectUsageSummary()
        var grandTotal = 0

        for dayOffset in 0 ..< 365 {
            guard let dayDate = calendar.date(byAdding: .day, value: -dayOffset, to: midday) else { continue }
            let dateKey = formatter.string(from: dayDate)
            let rows = makeDayRows(
                dayOffset: dayOffset,
                dateKey: dateKey,
                projects: projects,
                branches: branches,
                projectUsage: &projectUsage
            )
            let dayTokens = rows.reduce(0) { $0 + $1.tokens.total }
            grandTotal += dayTokens
            contributions.append(GraphJSON.Contribution(
                date: dateKey,
                totals: GraphJSON.Totals(tokens: dayTokens, messages: 60),
                clients: rows
            ))
        }

        let graph = GraphJSON(summary: GraphJSON.Summary(totalTokens: grandTotal), contributions: contributions)
        return (graph, projectUsage)
    }

    private static func makeDayRows(
        dayOffset: Int,
        dateKey: String,
        projects: [ProjectIdentity],
        branches: [String],
        projectUsage: inout ProjectUsageSummary
    ) -> [GraphJSON.ClientRow] {
        rowSpecs.enumerated().map { index, spec in
            let tokens = GraphJSON.TokenBreakdown(
                input: 100_000 + index * 10000,
                output: 50000 + index * 5000,
                cacheRead: 1_000_000 + index * 100_000,
                cacheWrite: 100_000 + index * 5000,
                reasoning: index.isMultiple(of: 3) ? 10000 : 0
            )
            if index < 9, !projects.isEmpty {
                let project = projects[(dayOffset + index) % projects.count]
                let branch = branches[(dayOffset + index) % branches.count]
                projectUsage.record(
                    identity: project,
                    date: dateKey,
                    client: spec.client,
                    model: spec.model,
                    branch: branch,
                    usage: ProjectDayUsage(
                        input: tokens.input / 2,
                        output: tokens.output / 2,
                        cacheRead: tokens.cacheRead / 2,
                        cacheWrite: tokens.cacheWrite / 2,
                        reasoning: tokens.reasoning / 2
                    )
                )
            }
            return GraphJSON.ClientRow(
                client: spec.client,
                modelId: spec.model,
                tokens: tokens,
                cost: spec.cost
            )
        }
    }
}

final class ProjectPeriodAggregationBenchmarkTests: XCTestCase {
    func testProjectPeriodAggregation365DayBenchmark() throws {
        let (graph, projectUsage) = ProjectAggregationBenchmarkFixtures.make365DayFixture()
        let baseSnapshot = SnapshotBuilder.build(
            from: graph,
            projectUsage: nil,
            now: ProjectAggregationBenchmarkFixtures.midday,
            calendar: ProjectAggregationBenchmarkFixtures.calendar
        )

        var buildSamplesMs: [Double] = []
        var attachSamplesMs: [Double] = []
        var builtSnapshot: UsageSnapshot?
        var attachedSnapshot: UsageSnapshot?

        for _ in 0 ..< 5 {
            let buildStart = Date()
            let built = SnapshotBuilder.build(
                from: graph,
                projectUsage: projectUsage,
                now: ProjectAggregationBenchmarkFixtures.midday,
                calendar: ProjectAggregationBenchmarkFixtures.calendar
            )
            buildSamplesMs.append(Date().timeIntervalSince(buildStart) * 1000)
            builtSnapshot = built

            let attachStart = Date()
            let attached = baseSnapshot.withProjectUsage(projectUsage)
            attachSamplesMs.append(Date().timeIntervalSince(attachStart) * 1000)
            attachedSnapshot = attached
        }

        buildSamplesMs.sort()
        attachSamplesMs.sort()
        let buildMedianMs = buildSamplesMs[buildSamplesMs.count / 2]
        let attachMedianMs = attachSamplesMs[attachSamplesMs.count / 2]

        XCTAssertGreaterThanOrEqual(buildMedianMs, 0)
        XCTAssertGreaterThanOrEqual(attachMedianMs, 0)
        XCTAssertEqual(builtSnapshot?.dailyContributions.count, 365)
        XCTAssertEqual(projectUsage.daily.count, 365)
        XCTAssertEqual(projectUsage.dailyByBranch.count, 365)

        for period in TimePeriod.allCases {
            let builtTotals = try XCTUnwrap(builtSnapshot?.period(period).projectTotals)
            let attachedTotals = try XCTUnwrap(attachedSnapshot?.period(period).projectTotals)
            let singlePeriod = SnapshotBuilder.buildPeriodSnapshot(
                period: period,
                offset: 0,
                days: baseSnapshot.dailyContributions,
                projectUsage: projectUsage,
                now: ProjectAggregationBenchmarkFixtures.midday,
                calendar: ProjectAggregationBenchmarkFixtures.calendar
            ).projectTotals
            assertProjectTotalsEquivalent(builtTotals, singlePeriod, label: "SnapshotBuilder.build \(period)")
            assertProjectTotalsEquivalent(attachedTotals, singlePeriod, label: "withProjectUsage \(period)")
        }
    }

    private func assertProjectTotalsEquivalent(
        _ lhs: [ProjectPeriodUsage],
        _ rhs: [ProjectPeriodUsage],
        label: String
    ) {
        XCTAssertEqual(lhs.count, rhs.count, "Row count mismatch for \(label)")
        for (left, right) in zip(lhs, rhs) {
            XCTAssertEqual(left.id, right.id, "ID mismatch for \(label)")
            XCTAssertEqual(left.name, right.name, "Name mismatch for \(label)")
            XCTAssertEqual(left.isUnattributed, right.isUnattributed, "Unattributed mismatch for \(label)")
            XCTAssertEqual(left.tokens, right.tokens, "Tokens mismatch for \(label)")
            XCTAssertEqual(left.input, right.input, "Input mismatch for \(label)")
            XCTAssertEqual(left.output, right.output, "Output mismatch for \(label)")
            XCTAssertEqual(left.cacheRead, right.cacheRead, "CacheRead mismatch for \(label)")
            XCTAssertEqual(left.cacheWrite, right.cacheWrite, "CacheWrite mismatch for \(label)")
            XCTAssertEqual(left.reasoning, right.reasoning, "Reasoning mismatch for \(label)")
            XCTAssertEqual(left.pricedTokens, right.pricedTokens, "PricedTokens mismatch for \(label)")
            XCTAssertEqual(left.estimatedCostUSD, right.estimatedCostUSD, accuracy: 1e-6, "Cost mismatch for \(label)")
            XCTAssertEqual(left.share, right.share, accuracy: 1e-9, "Share mismatch for \(label)")
            XCTAssertEqual(left.breakdown.count, right.breakdown.count, "Breakdown count mismatch for \(label)")
            for (lPair, rPair) in zip(left.breakdown, right.breakdown) {
                XCTAssertEqual(lPair.client, rPair.client)
                XCTAssertEqual(lPair.model, rPair.model)
                XCTAssertEqual(lPair.tokens, rPair.tokens)
                XCTAssertEqual(lPair.estimatedCostUSD, rPair.estimatedCostUSD, accuracy: 1e-6)
            }
            XCTAssertEqual(
                left.branchBreakdown.count,
                right.branchBreakdown.count,
                "Branch count mismatch for \(label)"
            )
            for (lBranch, rBranch) in zip(left.branchBreakdown, right.branchBreakdown) {
                XCTAssertEqual(lBranch.branch, rBranch.branch)
                XCTAssertEqual(lBranch.tokens, rBranch.tokens)
                XCTAssertEqual(lBranch.estimatedCostUSD, rBranch.estimatedCostUSD, accuracy: 1e-6)
                XCTAssertEqual(lBranch.share, rBranch.share, accuracy: 1e-9)
            }
        }
    }
}
