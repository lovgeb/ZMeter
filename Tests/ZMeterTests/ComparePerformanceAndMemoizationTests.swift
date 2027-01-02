import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class ComparePerformanceAndMemoizationTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }

    @MainActor
    func testViewModelMemoizesComparisonAcrossMetricTogglesResizeFiltersAndBatchMutations() throws {
        let fixture = try makeMemoizationFixture()
        let store = fixture.store
        let state = fixture.state
        let viewModel = fixture.viewModel
        let anchorDate = fixture.anchorDate
        defer { fixture.cleanup() }

        XCTAssertEqual(viewModel.comparisonExecutionCount, 0)
        XCTAssertNil(viewModel.comparisonResult)

        state.selectedAgentID = "claude"
        state.searchText = "opus"
        state.sortField = .cost
        XCTAssertEqual(viewModel.comparisonExecutionCount, 0)

        state.configureForCompare(referenceDate: anchorDate, calendar: utcCalendar)
        XCTAssertEqual(viewModel.comparisonExecutionCount, 1)
        let initialResult = try XCTUnwrap(viewModel.comparisonResult)

        let host = NSHostingView(rootView: SessionExplorerWindowView(viewModel: viewModel, state: state))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
        host.layoutSubtreeIfNeeded()
        host.frame = NSRect(x: 0, y: 0, width: 1320, height: 820)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(viewModel.comparisonExecutionCount, 1)

        state.compareMetric = .tokens
        host.layoutSubtreeIfNeeded()
        state.compareMetric = .cost
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(viewModel.comparisonExecutionCount, 1)
        XCTAssertEqual(viewModel.comparisonResult, initialResult)

        state.selectedModelID = "claude-opus-4-6"
        state.sortAscending = true
        XCTAssertEqual(viewModel.comparisonExecutionCount, 1)

        state.applyComparePreset(.last30VsPrior30, referenceDate: anchorDate, calendar: utcCalendar)
        XCTAssertEqual(viewModel.comparisonExecutionCount, 2)
        XCTAssertEqual(viewModel.comparisonResult?.pairedDays.count, 30)

        state.swapCompareRanges()
        XCTAssertEqual(viewModel.comparisonExecutionCount, 3)

        viewModel.unbind()
        store.snapshot = nil
        XCTAssertEqual(viewModel.comparisonExecutionCount, 3)
    }

    func testCompareChartViewScaleAndHoveredDayHelpers() {
        let pairedDays = makePairedDays365()

        let costScale = SessionExplorerCompareChartView.computeScale(pairedDays: pairedDays, metric: .cost)
        XCTAssertEqual(costScale.maxValue, 40.0, accuracy: 1e-9)
        XCTAssertEqual(costScale.yAxisTicks, [40.0, 30.0, 20.0, 10.0, 0.0])

        let tokenScale = SessionExplorerCompareChartView.computeScale(pairedDays: pairedDays, metric: .tokens)
        XCTAssertEqual(tokenScale.maxValue, 200_000.0, accuracy: 1e-9)
        XCTAssertEqual(tokenScale.yAxisTicks, [200_000.0, 150_000.0, 100_000.0, 50000.0, 0.0])

        XCTAssertEqual(SessionExplorerCompareChartView.computeScale(pairedDays: [], metric: .cost).maxValue, 4.0)
        XCTAssertEqual(SessionExplorerCompareChartView.computeScale(pairedDays: [], metric: .tokens).maxValue, 4000.0)

        XCTAssertNil(SessionExplorerCompareChartView.hoveredPair(forDayIndex: nil, in: pairedDays))
        XCTAssertNil(SessionExplorerCompareChartView.hoveredPair(forDayIndex: 0, in: pairedDays))
        XCTAssertNil(SessionExplorerCompareChartView.hoveredPair(forDayIndex: 366, in: pairedDays))
        XCTAssertEqual(SessionExplorerCompareChartView.hoveredPair(forDayIndex: 1, in: pairedDays)?.dayIndex, 1)
        XCTAssertEqual(SessionExplorerCompareChartView.hoveredPair(forDayIndex: 365, in: pairedDays)?.dayIndex, 365)
        XCTAssertEqual(
            SessionExplorerCompareChartView.hoveredPair(forDayIndex: 250, in: pairedDays)?.slotA?.costUSD ?? 0,
            37.5,
            accuracy: 1e-9
        )
    }

    func test365Day20Project10BranchCompareAndDayKeysBenchmark() throws {
        let (graph, projectUsage) = makeSynthetic365DayDataset(dayCount: 365, projectCount: 20, branchesPerProject: 10)
        let anchorDate = try XCTUnwrap(
            utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12))
        )
        let snapshot = SnapshotBuilder.build(from: graph, projectUsage: nil, now: anchorDate, calendar: utcCalendar)
        let rangeA = ComparisonDateRange(startKey: "2026-01-01", endKey: "2026-06-30")
        let rangeB = ComparisonDateRange(startKey: "2026-07-01", endKey: "2026-12-30")

        let fastCompareMs = measureMedianMs(iterations: 5) {
            _ = PeriodComparisonEngine.compare(
                dailyContributions: snapshot.dailyContributions,
                projectUsage: projectUsage,
                rangeA: rangeA,
                rangeB: rangeB,
                calendar: utcCalendar
            )
        }
        let legacyAggregateMs = measureMedianMs(iterations: 5) {
            _ = ProjectPeriodAggregator.aggregate(
                projectUsage: projectUsage,
                days: snapshot.dailyContributions,
                periodBucket: Bucket(),
                includesDate: { rangeA.contains($0) }
            )
            _ = ProjectPeriodAggregator.aggregate(
                projectUsage: projectUsage,
                days: snapshot.dailyContributions,
                periodBucket: Bucket(),
                includesDate: { rangeB.contains($0) }
            )
        }
        let fastDayKeysMs = measureMedianMs(iterations: 25) {
            _ = rangeA.dayKeys(calendar: utcCalendar)
            _ = rangeB.dayKeys(calendar: utcCalendar)
        }
        let legacyDayKeysMs = measureMedianMs(iterations: 25) {
            _ = legacyDayKeys(for: rangeA, calendar: utcCalendar)
            _ = legacyDayKeys(for: rangeB, calendar: utcCalendar)
        }

        XCTAssertEqual(projectUsage.identities.count, 20)
        XCTAssertEqual(snapshot.dailyContributions.count, 365)
        XCTAssertLessThan(
            fastCompareMs,
            legacyAggregateMs,
            "Expected fast compare (\(fastCompareMs)ms) < full branch aggregate (\(legacyAggregateMs)ms)"
        )
        XCTAssertLessThan(
            fastDayKeysMs,
            legacyDayKeysMs,
            "Expected fast dayKeys (\(fastDayKeysMs)ms) < ReaderDateParsers (\(legacyDayKeysMs)ms)"
        )
    }
}

private extension ComparePerformanceAndMemoizationTests {
    struct MemoizationFixture {
        let store: Store
        let state: SessionExplorerWindowState
        let viewModel: SessionExplorerViewModel
        let anchorDate: Date
        let cleanup: @MainActor () -> Void
    }

    @MainActor
    func makeMemoizationFixture() throws -> MemoizationFixture {
        let suite = "zmeter.test.compare-memo.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let scanner = SessionIndexScanner(claudeRoots: [], ompRoots: [], codexRoots: [], cacheName: nil)
        let store = Store(defaults: defaults, sessionIndexScanner: scanner)
        let (graph, projectUsage) = makeSynthetic365DayDataset(dayCount: 45, projectCount: 4, branchesPerProject: 3)
        let anchorDate = try XCTUnwrap(
            utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12))
        )
        store.snapshot = SnapshotBuilder.build(
            from: graph,
            projectUsage: projectUsage,
            now: anchorDate,
            calendar: utcCalendar
        )
        let state = SessionExplorerWindowState(referenceDate: anchorDate, calendar: utcCalendar)
        let viewModel = SessionExplorerViewModel(state: state, searchDebounceInterval: 0)
        viewModel.bind(to: store)
        return MemoizationFixture(
            store: store,
            state: state,
            viewModel: viewModel,
            anchorDate: anchorDate,
            cleanup: {
                viewModel.unbind()
                defaults.removePersistentDomain(forName: suite)
            }
        )
    }

    func makePairedDays365() -> [ComparisonPairedDay] {
        var pairedDays: [ComparisonPairedDay] = []
        pairedDays.reserveCapacity(365)
        for dayIdx in 1 ... 365 {
            let slotA = ComparisonDaySlot(
                dateKey: "2025-01-01",
                costUSD: dayIdx == 250 ? 37.5 : Double(dayIdx % 15),
                tokens: dayIdx == 300 ? 185_000 : dayIdx * 100,
                messages: 10
            )
            let slotB = ComparisonDaySlot(
                dateKey: "2026-01-01",
                costUSD: Double(dayIdx % 12),
                tokens: dayIdx * 80,
                messages: 8
            )
            pairedDays.append(ComparisonPairedDay(dayIndex: dayIdx, slotA: slotA, slotB: slotB))
        }
        return pairedDays
    }

    func measureMedianMs(iterations: Int, _ body: () -> Void) -> Double {
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        for _ in 0 ..< iterations {
            let start = Date()
            body()
            samples.append(Date().timeIntervalSince(start) * 1000.0)
        }
        samples.sort()
        return samples[samples.count / 2]
    }

    func legacyDayKeys(for range: ComparisonDateRange, calendar: Calendar) -> [String] {
        let parsers = ReaderDateParsers()
        parsers.syncTimeZone(calendar.timeZone)
        let parsedStart = parsers.parseISO8601OrDay(range.startKey)
        let parsedEnd = parsers.parseISO8601OrDay(range.endKey)
        guard let startDate = parsedStart, let endDate = parsedEnd else {
            return range.startKey == range.endKey ? [range.startKey] : [range.startKey, range.endKey]
        }
        let startDay = calendar.startOfDay(for: startDate)
        let endDay = calendar.startOfDay(for: endDate)
        let rawDays = calendar.dateComponents([.day], from: startDay, to: endDay).day ?? 0
        let count = max(1, min(rawDays + 1, 3660))
        var keys: [String] = []
        keys.reserveCapacity(count)
        for offset in 0 ..< count {
            if let date = calendar.date(byAdding: .day, value: offset, to: startDay) {
                keys.append(parsers.dayKey(for: date))
            }
        }
        return keys.isEmpty ? [range.startKey] : keys
    }

    func makeSynthetic365DayDataset(
        dayCount: Int,
        projectCount: Int,
        branchesPerProject: Int
    ) -> (GraphJSON, ProjectUsageSummary) {
        let anchorDate = DateComponents(
            calendar: utcCalendar,
            timeZone: utcCalendar.timeZone,
            year: 2026,
            month: 12,
            day: 30,
            hour: 12
        ).date ?? Date(timeIntervalSince1970: 1_798_632_000)

        let projects = (0 ..< projectCount).compactMap { idx in
            ProjectPathSanitizer.sanitize("/Users/dev/work/project-\(idx)")
        }
        let branches = (0 ..< branchesPerProject).map { idx in "feat/branch-\(idx)" }

        var contributions: [GraphJSON.Contribution] = []
        contributions.reserveCapacity(dayCount)
        var projectUsage = ProjectUsageSummary()
        var totalTokens = 0

        for dayOffset in 0 ..< dayCount {
            guard let date = utcCalendar.date(byAdding: .day, value: -dayOffset, to: anchorDate) else { continue }
            let dayKey = ComparisonDateRange.formatDayKey(for: date, calendar: utcCalendar)
            let contribution = makeSyntheticContribution(dayKey: dayKey, dayOffset: dayOffset)
            totalTokens += contribution.totals.tokens
            contributions.append(contribution)
            recordSyntheticProjectUsage(into: &projectUsage, projects: projects, branches: branches, dayKey: dayKey)
        }

        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: totalTokens),
            contributions: contributions
        )
        return (graph, projectUsage)
    }

    func makeSyntheticContribution(dayKey: String, dayOffset: Int) -> GraphJSON.Contribution {
        let tokens = GraphJSON.TokenBreakdown(
            input: 10000 + dayOffset * 10,
            output: 5000,
            cacheRead: 20000,
            cacheWrite: 1000,
            reasoning: 0
        )
        let row = GraphJSON.ClientRow(
            client: "claude",
            modelId: "claude-sonnet-4-6",
            tokens: tokens,
            cost: 12.50
        )
        return GraphJSON.Contribution(
            date: dayKey,
            totals: GraphJSON.Totals(tokens: tokens.total, messages: 25, cost: 12.50),
            clients: [row]
        )
    }

    func recordSyntheticProjectUsage(
        into projectUsage: inout ProjectUsageSummary,
        projects: [ProjectIdentity],
        branches: [String],
        dayKey: String
    ) {
        for proj in projects {
            for branch in branches {
                projectUsage.record(
                    identity: proj,
                    date: dayKey,
                    client: "claude",
                    model: "claude-sonnet-4-6",
                    branch: branch,
                    usage: ProjectDayUsage(input: 400, output: 100)
                )
            }
        }
    }
}
