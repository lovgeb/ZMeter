import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
import ZMeterCore

final class StackedBarsHoverIsolationTests: XCTestCase {
    private final class HoverTestModel: ObservableObject {
        @Published var days: [DayContribution]
        @Published var hoveredDayDate: String?
        @Published var highlightedSeries: String?
        @Published var colorScheme: ColorScheme = .dark
        @Published var prefersChinese: Bool = false

        init(days: [DayContribution]) {
            self.days = days
        }
    }

    private struct HoverTestHarness: View {
        @ObservedObject var model: HoverTestModel
        let onLayoutEvaluated: () -> Void

        var body: some View {
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    StackedBarsHoverOverlay(
                        days: model.days,
                        hoveredDayDate: model.hoveredDayDate,
                        colorScheme: model.colorScheme
                    )
                    StackedBarsStaticLayer(
                        days: model.days,
                        height: geo.size.height,
                        usesThemeColors: true,
                        modelColors: nil,
                        highlightedSeries: model.highlightedSeries,
                        colorScheme: model.colorScheme,
                        prefersChinese: model.prefersChinese,
                        displayName: { AgentStyle.displayName(for: $0) },
                        dateLabel: { Fmt.shortDay($0, includeYear: true) },
                        onSelectDay: { _ in },
                        onLayoutEvaluated: onLayoutEvaluated
                    )
                    .equatable()
                }
            }
            .frame(width: 360, height: 44)
        }
    }

    private func makeThirtyDaySeries() -> [DayContribution] {
        let modelNames = [
            "claude", "codex", "cursor", "gemini",
            "opencode", "kimi", "glm", "amp"
        ]
        return (1 ... 30).map { dayNumber in
            let dayString = String(format: "2026-04-%02d", dayNumber)
            let segments = modelNames.enumerated().map { offset, name in
                let tokenCount = (dayNumber * 1750) + ((offset + 1) * 900)
                return ModelSegment(
                    model: name,
                    tokens: tokenCount,
                    input: tokenCount / 2,
                    output: tokenCount / 4,
                    cacheRead: tokenCount / 8,
                    cacheWrite: tokenCount / 8,
                    reasoning: 0
                )
            }
            let total = segments.reduce(0) { $0 + $1.tokens }
            return DayContribution(date: dayString, segments: segments, totalTokens: total)
        }
    }

    @MainActor
    private func pumpLayout(_ hosting: NSHostingView<some View>) {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        hosting.layoutSubtreeIfNeeded()
    }

    func testStaticLayerEquatableIgnoresHoverAndDetectsDataDimensionAndLocale() {
        let days = makeThirtyDaySeries()
        let colors: [String: Color] = ["claude": .orange, "codex": .blue]
        let barsHoverA = StackedBars(
            days: days,
            usesThemeColors: true,
            modelColors: colors,
            hoveredDayDate: "2026-04-01",
            highlightedSeries: "claude",
            onSelectDay: { _ in }
        )
        let barsHoverB = StackedBars(
            days: days,
            usesThemeColors: true,
            modelColors: colors,
            hoveredDayDate: "2026-04-18",
            highlightedSeries: "claude",
            onSelectDay: { _ in }
        )

        let baseline = barsHoverA.makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)
        let otherHover = barsHoverB.makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)
        XCTAssertEqual(baseline, otherHover)

        var modifiedDays = days
        modifiedDays[0] = DayContribution(date: "2026-04-01", segments: days[0].segments, totalTokens: 999_999)
        let differentDays = StackedBars(
            days: modifiedDays,
            usesThemeColors: true,
            modelColors: colors,
            highlightedSeries: "claude",
            onSelectDay: { _ in }
        ).makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)

        XCTAssertNotEqual(baseline, differentDays)
        XCTAssertNotEqual(baseline, barsHoverA.makeStaticLayer(height: 96, colorScheme: .dark, prefersChinese: false))
        XCTAssertNotEqual(baseline, barsHoverA.makeStaticLayer(height: 44, colorScheme: .light, prefersChinese: false))
        XCTAssertNotEqual(baseline, barsHoverA.makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: true))
    }

    func testStaticLayerEquatableDetectsStylingHighlightAndSelectAction() {
        let days = makeThirtyDaySeries()
        let colorsA: [String: Color] = ["claude": .orange, "codex": .blue]
        let colorsB: [String: Color] = ["claude": .green, "codex": .blue]
        let baseline = StackedBars(
            days: days,
            usesThemeColors: true,
            modelColors: colorsA,
            highlightedSeries: "claude",
            onSelectDay: { _ in }
        ).makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)

        let differentTheme = StackedBars(
            days: days,
            usesThemeColors: false,
            modelColors: colorsA,
            highlightedSeries: "claude",
            onSelectDay: { _ in }
        ).makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)
        let differentColors = StackedBars(
            days: days,
            usesThemeColors: true,
            modelColors: colorsB,
            highlightedSeries: "claude",
            onSelectDay: { _ in }
        ).makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)
        let differentHighlight = StackedBars(
            days: days,
            usesThemeColors: true,
            modelColors: colorsA,
            highlightedSeries: "codex",
            onSelectDay: { _ in }
        ).makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)
        let withoutSelect = StackedBars(
            days: days,
            usesThemeColors: true,
            modelColors: colorsA,
            highlightedSeries: "claude",
            onSelectDay: nil
        ).makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)

        XCTAssertNotEqual(baseline, differentTheme)
        XCTAssertNotEqual(baseline, differentColors)
        XCTAssertNotEqual(baseline, differentHighlight)
        XCTAssertNotEqual(baseline, withoutSelect)
    }

    @MainActor
    func testHoverSweepAcrossThirtyBarsDoesNotReevaluateStaticLayout() {
        let days = makeThirtyDaySeries()
        let model = HoverTestModel(days: days)
        var layoutEvalCount = 0

        let hosting = NSHostingView(
            rootView: HoverTestHarness(model: model, onLayoutEvaluated: { layoutEvalCount += 1 })
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 360, height: 44)
        pumpLayout(hosting)
        let initialCount = layoutEvalCount
        XCTAssertGreaterThanOrEqual(initialCount, 1)

        for day in days {
            model.hoveredDayDate = day.date
            pumpLayout(hosting)
        }
        model.hoveredDayDate = nil
        pumpLayout(hosting)
        XCTAssertEqual(
            layoutEvalCount,
            initialCount,
            "Hover sweep across 30 bars must not re-evaluate StackedBarsStaticLayer"
        )

        model.highlightedSeries = "claude"
        pumpLayout(hosting)
        XCTAssertGreaterThan(layoutEvalCount, initialCount)

        let afterHighlight = layoutEvalCount
        model.colorScheme = .light
        pumpLayout(hosting)
        XCTAssertGreaterThan(layoutEvalCount, afterHighlight)

        let afterScheme = layoutEvalCount
        model.prefersChinese = true
        pumpLayout(hosting)
        XCTAssertGreaterThan(layoutEvalCount, afterScheme)
    }

    func testThirtyDayHoverBenchmarkImprovesPerHoverTime() {
        let days = makeThirtyDaySeries()
        let displayName: (String) -> String = { AgentStyle.displayName(for: $0) }
        let dateLabel: (String) -> String = { Fmt.shortDay($0, includeYear: true) }
        let iterations = 60

        let baselineStart = CFAbsoluteTimeGetCurrent()
        var baselineSliceCount = 0
        for step in 0 ..< iterations {
            let hoveredDate = days[step % days.count].date
            let maxTotal = max(days.map(\.totalTokens).max() ?? 0, 1)
            for day in days {
                let barHeight = day.totalTokens > 0
                    ? min(44, max(2, CGFloat(day.totalTokens) / CGFloat(maxTotal) * 44))
                    : 0
                let slices = StackedBars.layoutSegments(day.segments, totalBarHeight: barHeight)
                let tip = StackedBars.tooltip(day, displayName: displayName, dateLabel: dateLabel)
                baselineSliceCount += slices.count + (day.date == hoveredDate ? 1 : 0) + (tip.isEmpty ? 0 : 1)
            }
        }
        let baselineElapsed = CFAbsoluteTimeGetCurrent() - baselineStart

        let referenceLayer = StackedBars(days: days, usesThemeColors: true)
            .makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)
        let isolatedStart = CFAbsoluteTimeGetCurrent()
        var isolatedHits = 0
        for step in 0 ..< iterations {
            let hoveredDate = days[step % days.count].date
            let nextLayer = StackedBars(days: days, usesThemeColors: true, hoveredDayDate: hoveredDate)
                .makeStaticLayer(height: 44, colorScheme: .dark, prefersChinese: false)
            if nextLayer == referenceLayer, days.contains(where: { $0.date == hoveredDate }) {
                isolatedHits += 1
            }
        }
        let isolatedElapsed = CFAbsoluteTimeGetCurrent() - isolatedStart

        XCTAssertGreaterThan(baselineSliceCount, 0)
        XCTAssertEqual(isolatedHits, iterations)
        XCTAssertLessThan(
            isolatedElapsed,
            baselineElapsed,
            "Isolated 30-day hover (\(isolatedElapsed)s) should beat baseline (\(baselineElapsed)s)"
        )
    }
}
