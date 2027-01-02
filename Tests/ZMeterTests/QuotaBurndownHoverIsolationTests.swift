import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

private struct BurndownFixture {
    let series: QuotaWindowSeries
    let resetsAt: Date
    let duration: TimeInterval
    let now: Date
}

private final class BurndownTestModel: ObservableObject {
    @Published var series: QuotaWindowSeries
    @Published var orientation: StatusBarQuotaOrientation = .remaining
    @Published var paceSchedule: QuotaPaceSchedule = .nineToFive
    @Published var colorScheme: ColorScheme = .dark
    @Published var width: CGFloat = 320

    init(series: QuotaWindowSeries) {
        self.series = series
    }
}

private struct BurndownTestHarness: View {
    @ObservedObject var model: BurndownTestModel
    let resetsAt: Date
    let windowDuration: TimeInterval
    let now: Date
    let hoverSubject: PassthroughSubject<Int?, Never>
    let onGeometryEvaluated: () -> Void
    let onStaticPlotEvaluated: () -> Void

    var body: some View {
        let geometry = computeGeometry()
        QuotaBurndownInteractiveContent(
            geometry: geometry,
            lastCapturedAt: model.series.lastCapturedAt,
            accentColor: .blue,
            orientation: model.orientation,
            now: now,
            colorScheme: model.colorScheme,
            onStaticPlotEvaluated: onStaticPlotEvaluated,
            hoverTestSubject: hoverSubject
        )
        .frame(width: model.width)
    }

    private func computeGeometry() -> QuotaBurndownGeometry {
        onGeometryEvaluated()
        return QuotaBurndownGeometry.make(
            samples: model.series.activeSamples,
            resetsAt: resetsAt,
            windowDuration: windowDuration,
            orientation: model.orientation,
            paceSchedule: model.paceSchedule
        )
    }
}

final class QuotaBurndownHoverIsolationTests: XCTestCase {
    private func makeScheduledBurndownFixture() -> BurndownFixture {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let duration: TimeInterval = 7 * 86400
        let resetsAt = start.addingTimeInterval(duration)
        let sampleCount = 240
        let samples: [QuotaHistorySample] = (0 ..< sampleCount).map { index in
            let fraction = Double(index) / Double(sampleCount - 1)
            let capturedAt = start.addingTimeInterval(duration * fraction * 0.92)
            let remaining = max(5.0, 100.0 - fraction * 78.0)
            return QuotaHistorySample(
                capturedAt: capturedAt,
                remainingPercent: remaining,
                resetsAt: resetsAt,
                windowDuration: duration
            )
        }
        let lastCaptured = samples.last?.capturedAt ?? start
        let cycle = QuotaHistoryCycle(
            startedAt: start,
            resetsAt: resetsAt,
            windowDuration: duration,
            samples: samples,
            lastCapturedAt: lastCaptured
        )
        return BurndownFixture(
            series: QuotaWindowSeries(activeCycle: cycle),
            resetsAt: resetsAt,
            duration: duration,
            now: lastCaptured
        )
    }

    private func makeGeometry(
        fixture: BurndownFixture,
        orientation: StatusBarQuotaOrientation = .remaining,
        paceSchedule: QuotaPaceSchedule = .nineToFive
    ) -> QuotaBurndownGeometry {
        QuotaBurndownGeometry.make(
            samples: fixture.series.activeSamples,
            resetsAt: fixture.resetsAt,
            windowDuration: fixture.duration,
            orientation: orientation,
            paceSchedule: paceSchedule
        )
    }

    @MainActor
    private func pumpLayout(_ hosting: NSHostingView<some View>) {
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        hosting.layoutSubtreeIfNeeded()
    }

    func testStaticPlotLayerEquatableDetectsGeometryChanges() {
        let fixture = makeScheduledBurndownFixture()
        let plotSize = CGSize(width: 320, height: 36)
        let baseGeometry = makeGeometry(fixture: fixture)
        let usedGeometry = makeGeometry(fixture: fixture, orientation: .used)
        let unscheduledGeometry = makeGeometry(fixture: fixture, paceSchedule: .default)

        let layerA = QuotaBurndownStaticPlotLayer(
            geometry: baseGeometry,
            size: plotSize,
            accentColor: .blue,
            colorScheme: .dark,
            onPlotEvaluated: {}
        )
        let layerB = QuotaBurndownStaticPlotLayer(
            geometry: baseGeometry,
            size: plotSize,
            accentColor: .blue,
            colorScheme: .dark,
            onPlotEvaluated: nil
        )
        XCTAssertEqual(layerA, layerB)
        XCTAssertNotEqual(
            layerA,
            QuotaBurndownStaticPlotLayer(geometry: usedGeometry, size: plotSize, accentColor: .blue, colorScheme: .dark)
        )
        XCTAssertNotEqual(
            layerA,
            QuotaBurndownStaticPlotLayer(
                geometry: unscheduledGeometry,
                size: plotSize,
                accentColor: .blue,
                colorScheme: .dark
            )
        )
    }

    func testStaticPlotLayerEquatableDetectsSizeAccentAndColorScheme() {
        let fixture = makeScheduledBurndownFixture()
        let plotSize = CGSize(width: 320, height: 36)
        let geometry = makeGeometry(fixture: fixture)
        let baseline = QuotaBurndownStaticPlotLayer(
            geometry: geometry,
            size: plotSize,
            accentColor: .blue,
            colorScheme: .dark
        )

        XCTAssertNotEqual(
            baseline,
            QuotaBurndownStaticPlotLayer(
                geometry: geometry,
                size: CGSize(width: 280, height: 36),
                accentColor: .blue,
                colorScheme: .dark
            )
        )
        XCTAssertNotEqual(
            baseline,
            QuotaBurndownStaticPlotLayer(geometry: geometry, size: plotSize, accentColor: .red, colorScheme: .dark)
        )
        XCTAssertNotEqual(
            baseline,
            QuotaBurndownStaticPlotLayer(geometry: geometry, size: plotSize, accentColor: .blue, colorScheme: .light)
        )
    }

    @MainActor
    func testHoverSweepDoesNotRecomputeGeometryOrStaticPlot() {
        let fixture = makeScheduledBurndownFixture()
        let model = BurndownTestModel(series: fixture.series)
        let hoverSubject = PassthroughSubject<Int?, Never>()
        var geometryEvalCount = 0
        var staticPlotEvalCount = 0

        let hosting = NSHostingView(
            rootView: BurndownTestHarness(
                model: model,
                resetsAt: fixture.resetsAt,
                windowDuration: fixture.duration,
                now: fixture.now,
                hoverSubject: hoverSubject,
                onGeometryEvaluated: { geometryEvalCount += 1 },
                onStaticPlotEvaluated: { staticPlotEvalCount += 1 }
            )
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 64)
        pumpLayout(hosting)
        let initialGeometryCount = geometryEvalCount
        let initialPlotCount = staticPlotEvalCount
        XCTAssertGreaterThanOrEqual(initialGeometryCount, 1)
        XCTAssertGreaterThanOrEqual(initialPlotCount, 1)

        for sampleIndex in stride(from: 0, to: fixture.series.activeSamples.count, by: 12) {
            hoverSubject.send(sampleIndex)
            pumpLayout(hosting)
        }
        hoverSubject.send(nil)
        pumpLayout(hosting)

        XCTAssertEqual(geometryEvalCount, initialGeometryCount)
        XCTAssertEqual(staticPlotEvalCount, initialPlotCount)

        model.orientation = .used
        pumpLayout(hosting)
        XCTAssertGreaterThan(geometryEvalCount, initialGeometryCount)
        XCTAssertGreaterThan(staticPlotEvalCount, initialPlotCount)

        let afterOrientationPlot = staticPlotEvalCount
        model.colorScheme = .light
        pumpLayout(hosting)
        XCTAssertGreaterThan(staticPlotEvalCount, afterOrientationPlot)
    }

    func testPlotMetricsSinglePointMatchesFullProjection() {
        let fixture = makeScheduledBurndownFixture()
        let geometry = makeGeometry(fixture: fixture)
        let metrics = QuotaBurndownPlotMetrics(size: CGSize(width: 318, height: 36))
        let allPoints = QuotaBurndownStaticPlotLayer.screenPoints(for: geometry, metrics: metrics)
        XCTAssertEqual(allPoints.count, geometry.points.count)

        for (index, normalized) in geometry.points.enumerated() {
            let single = metrics.screenPoint(for: normalized)
            XCTAssertEqual(single.x, allPoints[index].x, accuracy: 1e-6)
            XCTAssertEqual(single.y, allPoints[index].y, accuracy: 1e-6)
        }
    }

    func testTwoHundredFortySampleHoverBenchmarkImprovesPerHoverTime() {
        let fixture = makeScheduledBurndownFixture()
        let plotSize = CGSize(width: 320, height: 36)
        let metrics = QuotaBurndownPlotMetrics(size: plotSize)
        let iterations = 60

        let baseline = measureBaselineBurndownHover(
            fixture: fixture,
            metrics: metrics,
            iterations: iterations
        )
        let isolated = measureIsolatedBurndownHover(
            fixture: fixture,
            plotSize: plotSize,
            metrics: metrics,
            iterations: iterations
        )

        XCTAssertGreaterThan(baseline.count, 0)
        XCTAssertEqual(isolated.count, iterations)
        XCTAssertLessThan(
            isolated.elapsed,
            baseline.elapsed,
            "Isolated 240-sample hover (\(isolated.elapsed)s) should beat baseline (\(baseline.elapsed)s)"
        )
    }

    private func measureBaselineBurndownHover(
        fixture: BurndownFixture,
        metrics: QuotaBurndownPlotMetrics,
        iterations: Int
    ) -> (elapsed: TimeInterval, count: Int) {
        let start = CFAbsoluteTimeGetCurrent()
        var pointCount = 0
        for step in 0 ..< iterations {
            let geometry = makeGeometry(fixture: fixture)
            let screenPoints = QuotaBurndownStaticPlotLayer.screenPoints(for: geometry, metrics: metrics)
            let locationX = CGFloat(step) / CGFloat(iterations) * metrics.width
            let nearest = QuotaBurndownGeometry.nearestSampleIndex(
                atLocationX: locationX,
                width: metrics.width,
                insetX: metrics.insetX,
                points: geometry.points
            )
            pointCount += screenPoints.count + (nearest ?? 0)
        }
        return (CFAbsoluteTimeGetCurrent() - start, pointCount)
    }

    private func measureIsolatedBurndownHover(
        fixture: BurndownFixture,
        plotSize: CGSize,
        metrics: QuotaBurndownPlotMetrics,
        iterations: Int
    ) -> (elapsed: TimeInterval, count: Int) {
        let cachedGeometry = makeGeometry(fixture: fixture)
        let referencePlotLayer = QuotaBurndownStaticPlotLayer(
            geometry: cachedGeometry,
            size: plotSize,
            accentColor: .blue,
            colorScheme: .dark
        )
        let start = CFAbsoluteTimeGetCurrent()
        var markerCount = 0
        for step in 0 ..< iterations {
            let nextPlotLayer = QuotaBurndownStaticPlotLayer(
                geometry: cachedGeometry,
                size: plotSize,
                accentColor: .blue,
                colorScheme: .dark
            )
            let locationX = CGFloat(step) / CGFloat(iterations) * metrics.width
            if nextPlotLayer == referencePlotLayer,
               let nearest = QuotaBurndownGeometry.nearestSampleIndex(
                   atLocationX: locationX,
                   width: metrics.width,
                   insetX: metrics.insetX,
                   points: cachedGeometry.points
               ),
               metrics.screenPoint(for: cachedGeometry.points[nearest]).x.isFinite
            {
                markerCount += 1
            }
        }
        return (CFAbsoluteTimeGetCurrent() - start, markerCount)
    }
}
