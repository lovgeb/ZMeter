import CoreGraphics
import Foundation
import XCTest
@testable import ZMeter
import ZMeterCore
import ZMeterShared

final class QuotaBurndownSparklineTests: XCTestCase {
    private func makeSamples(
        start: Date,
        duration: TimeInterval,
        resetsAt: Date
    ) -> [QuotaHistorySample] {
        [
            QuotaHistorySample(
                capturedAt: start.addingTimeInterval(duration * 0.20),
                remainingPercent: 85.0,
                resetsAt: resetsAt,
                windowDuration: duration
            ),
            QuotaHistorySample(
                capturedAt: start.addingTimeInterval(duration * 0.60),
                remainingPercent: 62.0,
                resetsAt: resetsAt,
                windowDuration: duration
            )
        ]
    }

    func testGeometryProjectsRemainingDownwardAndUsedUpward() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let duration = QuotaWindowDuration.session
        let resetsAt = start.addingTimeInterval(duration)
        let samples = makeSamples(start: start, duration: duration, resetsAt: resetsAt)

        let remaining = QuotaBurndownGeometry.make(
            samples: samples,
            resetsAt: resetsAt,
            windowDuration: duration,
            orientation: .remaining
        )
        let used = QuotaBurndownGeometry.make(
            samples: samples,
            resetsAt: resetsAt,
            windowDuration: duration,
            orientation: .used
        )

        XCTAssertEqual(remaining.points.count, 2)
        XCTAssertEqual(used.points.count, 2)
        XCTAssertEqual(remaining.points[0].normalizedY, 0.85, accuracy: 1e-6)
        XCTAssertEqual(remaining.points[1].normalizedY, 0.62, accuracy: 1e-6)
        XCTAssertGreaterThan(remaining.points[0].normalizedY, remaining.points[1].normalizedY)

        XCTAssertEqual(used.points[0].normalizedY, 0.15, accuracy: 1e-6)
        XCTAssertEqual(used.points[1].normalizedY, 0.38, accuracy: 1e-6)
        XCTAssertLessThan(used.points[0].normalizedY, used.points[1].normalizedY)
    }

    func testGeometryFallbackAndSingleSampleRespectOrientation() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let duration = QuotaWindowDuration.session
        let resetsAt = start.addingTimeInterval(duration)
        let samples = makeSamples(start: start, duration: duration, resetsAt: resetsAt)

        let fallbackUsed = QuotaBurndownGeometry.make(
            samples: samples,
            resetsAt: nil,
            windowDuration: nil,
            orientation: .used
        )
        XCTAssertFalse(fallbackUsed.hasEvenUseGuide)
        XCTAssertEqual(fallbackUsed.points[0].normalizedX, 0.0, accuracy: 1e-6)
        XCTAssertEqual(fallbackUsed.points[0].normalizedY, 0.15, accuracy: 1e-6)
        XCTAssertEqual(fallbackUsed.points[1].normalizedX, 1.0, accuracy: 1e-6)
        XCTAssertEqual(fallbackUsed.points[1].normalizedY, 0.38, accuracy: 1e-6)

        let singleRemaining = QuotaBurndownGeometry.make(
            samples: [samples[1]],
            resetsAt: nil,
            windowDuration: nil,
            orientation: .remaining
        )
        let singleUsed = QuotaBurndownGeometry.make(
            samples: [samples[1]],
            resetsAt: nil,
            windowDuration: nil,
            orientation: .used
        )
        XCTAssertEqual(singleRemaining.points[0].normalizedX, 0.5, accuracy: 1e-6)
        XCTAssertEqual(singleRemaining.points[0].normalizedY, 0.62, accuracy: 1e-6)
        XCTAssertEqual(singleUsed.points[0].normalizedX, 0.5, accuracy: 1e-6)
        XCTAssertEqual(singleUsed.points[0].normalizedY, 0.38, accuracy: 1e-6)
    }

    func testInsetAwareScreenAndNormalizedXMapping() {
        let width: CGFloat = 200
        let insetX = QuotaBurndownGeometry.plotInsetX
        XCTAssertEqual(insetX, 4)

        let leftX = QuotaBurndownGeometry.screenX(forNormalizedX: 0, width: width, insetX: insetX)
        let midX = QuotaBurndownGeometry.screenX(forNormalizedX: 0.5, width: width, insetX: insetX)
        let rightX = QuotaBurndownGeometry.screenX(forNormalizedX: 1, width: width, insetX: insetX)

        XCTAssertEqual(leftX, 4, accuracy: 1e-6)
        XCTAssertEqual(midX, 100, accuracy: 1e-6)
        XCTAssertEqual(rightX, 196, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(leftX - 3, 0)
        XCTAssertLessThanOrEqual(rightX + 3, width)

        XCTAssertEqual(
            QuotaBurndownGeometry.normalizedX(forLocationX: 0, width: width, insetX: insetX),
            0.0,
            accuracy: 1e-6
        )
        XCTAssertEqual(
            QuotaBurndownGeometry.normalizedX(forLocationX: 4, width: width, insetX: insetX),
            0.0,
            accuracy: 1e-6
        )
        XCTAssertEqual(
            QuotaBurndownGeometry.normalizedX(forLocationX: 100, width: width, insetX: insetX),
            0.5,
            accuracy: 1e-6
        )
        XCTAssertEqual(
            QuotaBurndownGeometry.normalizedX(forLocationX: 196, width: width, insetX: insetX),
            1.0,
            accuracy: 1e-6
        )
        XCTAssertEqual(
            QuotaBurndownGeometry.normalizedX(forLocationX: 200, width: width, insetX: insetX),
            1.0,
            accuracy: 1e-6
        )
    }

    func testInsetAwareHoverHitTestingAtEdgesAndInvalidInputs() {
        let start = Date(timeIntervalSince1970: 1_760_000_000)
        let duration = QuotaWindowDuration.session
        let resetsAt = start.addingTimeInterval(duration)
        let samples = [
            QuotaHistorySample(capturedAt: start, remainingPercent: 100, resetsAt: resetsAt, windowDuration: duration),
            QuotaHistorySample(
                capturedAt: start.addingTimeInterval(duration * 0.5),
                remainingPercent: 60,
                resetsAt: resetsAt,
                windowDuration: duration
            ),
            QuotaHistorySample(capturedAt: resetsAt, remainingPercent: 20, resetsAt: resetsAt, windowDuration: duration)
        ]

        let geometry = QuotaBurndownGeometry.make(
            samples: samples,
            resetsAt: resetsAt,
            windowDuration: duration,
            orientation: .used
        )

        func hit(_ locationX: CGFloat, width: CGFloat = 200) -> Int? {
            QuotaBurndownGeometry.nearestSampleIndex(
                atLocationX: locationX,
                width: width,
                insetX: QuotaBurndownGeometry.plotInsetX,
                points: geometry.points
            )
        }

        XCTAssertEqual(hit(1), 0)
        XCTAssertEqual(hit(100), 1)
        XCTAssertEqual(hit(199), 2)
        XCTAssertNil(hit(100, width: 0))
        XCTAssertNil(hit(.nan))
    }
}
