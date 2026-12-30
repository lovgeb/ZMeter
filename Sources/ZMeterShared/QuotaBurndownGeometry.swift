import CoreGraphics
import Foundation

/// Pure normalized coordinate geometry for quota burndown charts shared between
/// the host ZMeter app sparkline and the WidgetKit Burn Down widget, matching
/// the window duration math in `QuotaPaceCalculator`.
public struct QuotaBurndownGeometry: Equatable, Sendable {
    public struct NormalizedPoint: Equatable, Sendable {
        public let normalizedX: Double
        public let normalizedY: Double
        public let sample: QuotaHistorySample

        public init(normalizedX: Double, normalizedY: Double, sample: QuotaHistorySample) {
            self.normalizedX = normalizedX
            self.normalizedY = normalizedY
            self.sample = sample
        }
    }

    public struct EvenUseGuidePoint: Equatable, Sendable {
        public let normalizedX: Double
        public let normalizedY: Double

        public init(normalizedX: Double, normalizedY: Double) {
            self.normalizedX = normalizedX
            self.normalizedY = normalizedY
        }
    }

    public static let plotInsetX: CGFloat = 4
    public static let plotInsetY: CGFloat = 3

    public let windowStart: Date?
    public let windowEnd: Date?
    public let hasEvenUseGuide: Bool
    public let evenUseGuidePoints: [EvenUseGuidePoint]
    public let points: [NormalizedPoint]

    public init(
        windowStart: Date?,
        windowEnd: Date?,
        hasEvenUseGuide: Bool,
        evenUseGuidePoints: [EvenUseGuidePoint],
        points: [NormalizedPoint]
    ) {
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.hasEvenUseGuide = hasEvenUseGuide
        self.evenUseGuidePoints = evenUseGuidePoints
        self.points = points
    }

    public static func make(
        samples: [QuotaHistorySample],
        resetsAt: Date?,
        windowDuration: TimeInterval?,
        orientation: StatusBarQuotaOrientation = .remaining,
        paceSchedule: QuotaPaceSchedule? = nil,
        calendar: Calendar = .current
    ) -> QuotaBurndownGeometry {
        if let resetsAt, let duration = QuotaWindowDuration.sanitized(windowDuration) {
            let start = resetsAt.addingTimeInterval(-duration)
            let guide = buildEvenUseGuidePoints(
                windowStart: start,
                windowEnd: resetsAt,
                orientation: orientation,
                schedule: paceSchedule,
                calendar: calendar
            )
            return QuotaBurndownGeometry(
                windowStart: start,
                windowEnd: resetsAt,
                hasEvenUseGuide: true,
                evenUseGuidePoints: guide,
                points: mapSamples(samples, start: start, span: duration, orientation: orientation)
            )
        }
        if samples.count >= 2, let first = samples.first, let last = samples.last {
            let span = max(1, last.capturedAt.timeIntervalSince(first.capturedAt))
            return QuotaBurndownGeometry(
                windowStart: first.capturedAt,
                windowEnd: last.capturedAt,
                hasEvenUseGuide: false,
                evenUseGuidePoints: [],
                points: mapSamples(samples, start: first.capturedAt, span: span, orientation: orientation)
            )
        }
        if let only = samples.first {
            let clampedY = QuotaOrientationFormatter.barFillFraction(
                fromRemaining: only.remainingPercent,
                orientation: orientation
            ) ?? 0
            return QuotaBurndownGeometry(
                windowStart: only.capturedAt,
                windowEnd: only.capturedAt,
                hasEvenUseGuide: false,
                evenUseGuidePoints: [],
                points: [NormalizedPoint(normalizedX: 0.5, normalizedY: clampedY, sample: only)]
            )
        }
        return QuotaBurndownGeometry(
            windowStart: nil,
            windowEnd: nil,
            hasEvenUseGuide: false,
            evenUseGuidePoints: [],
            points: []
        )
    }

    public static func buildEvenUseGuidePoints(
        windowStart: Date,
        windowEnd: Date,
        orientation: StatusBarQuotaOrientation,
        schedule: QuotaPaceSchedule?,
        calendar: Calendar = .current
    ) -> [EvenUseGuidePoint] {
        let span = windowEnd.timeIntervalSince(windowStart)
        guard span > 0 else { return [] }
        let linearPoints = [
            EvenUseGuidePoint(normalizedX: 0, normalizedY: orientation == .used ? 0 : 1),
            EvenUseGuidePoint(normalizedX: 1, normalizedY: orientation == .used ? 1 : 0)
        ]
        guard let schedule, schedule.applies(toWindowDuration: span) else {
            return linearPoints
        }
        let intervals = QuotaPaceScheduleMath.workingIntervals(
            from: windowStart,
            to: windowEnd,
            schedule: schedule,
            calendar: calendar
        )
        let totalWork = intervals.reduce(0) { $0 + $1.duration }
        guard totalWork > 0 else { return linearPoints }

        var raw: [EvenUseGuidePoint] = []
        let appendPoint: (Double, Double) -> Void = { xVal, elapsedFrac in
            let clampedX = min(max(xVal, 0), 1)
            let clampedFrac = min(max(elapsedFrac, 0), 1)
            let yVal = orientation == .used ? clampedFrac : (1.0 - clampedFrac)
            if let last = raw.last {
                let sameX = abs(last.normalizedX - clampedX) < 1e-9
                let sameY = abs(last.normalizedY - yVal) < 1e-9
                if sameX, sameY { return }
            }
            raw.append(EvenUseGuidePoint(normalizedX: clampedX, normalizedY: yVal))
        }

        appendPoint(0, 0)
        var cumulativeWork: TimeInterval = 0
        for interval in intervals {
            let startX = interval.start.timeIntervalSince(windowStart) / span
            let endX = interval.end.timeIntervalSince(windowStart) / span
            appendPoint(startX, cumulativeWork / totalWork)
            cumulativeWork += interval.duration
            appendPoint(endX, cumulativeWork / totalWork)
        }
        appendPoint(1, 1)
        return raw.count >= 2 ? raw : linearPoints
    }

    private static func mapSamples(
        _ samples: [QuotaHistorySample],
        start: Date,
        span: TimeInterval,
        orientation: StatusBarQuotaOrientation
    ) -> [NormalizedPoint] {
        samples.map { sample in
            let rawX = sample.capturedAt.timeIntervalSince(start) / span
            let normalizedY = QuotaOrientationFormatter.barFillFraction(
                fromRemaining: sample.remainingPercent,
                orientation: orientation
            ) ?? 0
            return NormalizedPoint(
                normalizedX: min(max(rawX, 0), 1),
                normalizedY: normalizedY,
                sample: sample
            )
        }
    }

    public static func effectiveInsetX(forWidth width: CGFloat, insetX: CGFloat = plotInsetX) -> CGFloat {
        min(max(0, insetX), max(0, (width - 1) / 2))
    }

    public static func screenX(
        forNormalizedX normalizedX: Double,
        width: CGFloat,
        insetX: CGFloat = plotInsetX
    ) -> CGFloat {
        let clampedInset = effectiveInsetX(forWidth: width, insetX: insetX)
        let plotWidth = max(1, width - clampedInset * 2)
        return clampedInset + CGFloat(min(max(normalizedX, 0), 1)) * plotWidth
    }

    public static func normalizedX(
        forLocationX locationX: CGFloat,
        width: CGFloat,
        insetX: CGFloat = plotInsetX
    ) -> Double {
        let clampedInset = effectiveInsetX(forWidth: width, insetX: insetX)
        let plotWidth = max(1, width - clampedInset * 2)
        let raw = Double((locationX - clampedInset) / plotWidth)
        return min(max(raw, 0), 1)
    }

    public static func nearestSampleIndex(
        atLocationX locationX: CGFloat,
        width: CGFloat,
        insetX: CGFloat = plotInsetX,
        points: [NormalizedPoint]
    ) -> Int? {
        guard width.isFinite, width > 0, locationX.isFinite else { return nil }
        let targetX = normalizedX(forLocationX: locationX, width: width, insetX: insetX)
        return nearestSampleIndex(atNormalizedX: targetX, points: points)
    }

    public static func nearestSampleIndex(atNormalizedX targetX: Double, points: [NormalizedPoint]) -> Int? {
        guard !points.isEmpty, targetX.isFinite else { return nil }
        let clampedX = min(max(targetX, 0), 1)
        var bestIndex = 0
        var bestDistance = abs(points[0].normalizedX - clampedX)
        for index in points.indices.dropFirst() {
            let distance = abs(points[index].normalizedX - clampedX)
            if distance <= bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }
}
