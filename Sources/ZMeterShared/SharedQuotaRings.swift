import Foundation

#if canImport(SwiftUI)
    import SwiftUI

    /// Concentric remaining-quota rings:
    /// outer = 5h session, inner = weekly quota rendered as 7-day rainbow segments,
    /// progressive 7-color consumption fill, or classic monochrome arc.
    public struct QuotaRings: View {
        public struct QuotaRingSegmentSpec: Equatable, Sendable {
            public let index: Int
            public let colorIndex: Int
            public let start: Double
            public let end: Double
            public let activeFraction: Double

            public init(index: Int, colorIndex: Int, start: Double, end: Double, activeFraction: Double) {
                self.index = index
                self.colorIndex = colorIndex
                self.start = start
                self.end = end
                self.activeFraction = activeFraction
            }
        }

        public struct ProgressiveRingSpec: Equatable, Sendable {
            public let unusedEnd: Double
            public let segments: [QuotaRingSegmentSpec]

            public init(unusedEnd: Double, segments: [QuotaRingSegmentSpec]) {
                self.unusedEnd = unusedEnd
                self.segments = segments
            }
        }

        public struct RainbowRingMetrics: Equatable, Sendable {
            public let outerInset: CGFloat
            public let outerLineWidth: CGFloat
            public let innerInset: CGFloat
            public let innerLineWidth: CGFloat
            public let segmentGap: Double

            public init(
                outerInset: CGFloat, outerLineWidth: CGFloat,
                innerInset: CGFloat, innerLineWidth: CGFloat, segmentGap: Double
            ) {
                self.outerInset = outerInset
                self.outerLineWidth = outerLineWidth
                self.innerInset = innerInset
                self.innerLineWidth = innerLineWidth
                self.segmentGap = segmentGap
            }

            public func outerInnerEdgeRadius(diameter: CGFloat) -> CGFloat {
                diameter / 2 - outerInset - outerLineWidth / 2
            }

            public func innerOuterEdgeRadius(diameter: CGFloat) -> CGFloat {
                diameter / 2 - innerInset + innerLineWidth / 2
            }

            public func hollowCenterRadius(diameter: CGFloat) -> CGFloat {
                diameter / 2 - innerInset - innerLineWidth / 2
            }

            public func interRingGap(diameter: CGFloat) -> CGFloat {
                outerInnerEdgeRadius(diameter: diameter) - innerOuterEdgeRadius(diameter: diameter)
            }
        }

        public static let dayCount = 7

        public let session: Double?
        public let weekly: Double?
        public var ringStyle: StatusBarRingStyle
        public var compact: Bool
        public var quotaOrientation: StatusBarQuotaOrientation
        public var sessionResetsAt: Date?
        public var sessionWindowDuration: TimeInterval?
        public var weeklyResetsAt: Date?
        public var weeklyWindowDuration: TimeInterval?
        public var now: Date
        public var monogram: String?
        public var paceSchedule: QuotaPaceSchedule?

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        public init(
            session: Double?,
            weekly: Double?,
            ringStyle: StatusBarRingStyle = .rainbowSegments,
            compact: Bool = false,
            quotaOrientation: StatusBarQuotaOrientation = .remaining,
            sessionResetsAt: Date? = nil,
            sessionWindowDuration: TimeInterval? = nil,
            weeklyResetsAt: Date? = nil,
            weeklyWindowDuration: TimeInterval? = nil,
            now: Date = Date(),
            monogram: String? = nil,
            paceSchedule: QuotaPaceSchedule? = nil
        ) {
            self.session = session
            self.weekly = weekly
            self.ringStyle = ringStyle
            self.compact = compact
            self.quotaOrientation = quotaOrientation
            self.sessionResetsAt = sessionResetsAt
            self.sessionWindowDuration = sessionWindowDuration
            self.weeklyResetsAt = weeklyResetsAt
            self.weeklyWindowDuration = weeklyWindowDuration
            self.now = now
            self.monogram = monogram
            self.paceSchedule = paceSchedule
        }

        public var body: some View {
            let metrics = Self.rainbowRingMetrics(compact: compact)
            let sessionPace = QuotaPaceCalculator.evaluate(
                remainingPercent: session,
                resetsAt: sessionResetsAt,
                windowDuration: sessionWindowDuration,
                now: now,
                schedule: paceSchedule
            )
            ZStack {
                ring(
                    inset: metrics.outerInset,
                    lineWidth: metrics.outerLineWidth,
                    percent: quotaOrientation.displayedPercent(fromRemaining: session),
                    elapsedFraction: sessionPace?.hasElapsedMarker == true ? sessionPace?.elapsedFraction : nil
                )
                innerWeeklyRing
                if let monogram, !monogram.isEmpty {
                    Text(monogram)
                        .font(.system(size: compact ? 5.5 : 6.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .allowsHitTesting(false)
                }
            }
        }

        @ViewBuilder
        private var innerWeeklyRing: some View {
            switch ringStyle {
            case .monochrome:
                let weeklyPace = QuotaPaceCalculator.evaluate(
                    remainingPercent: weekly,
                    resetsAt: weeklyResetsAt,
                    windowDuration: weeklyWindowDuration,
                    now: now,
                    schedule: paceSchedule
                )
                ring(
                    inset: compact ? 3.1 : 3.2,
                    lineWidth: compact ? 1.3 : 1.4,
                    percent: quotaOrientation.displayedPercent(fromRemaining: weekly),
                    elapsedFraction: weeklyPace?.hasElapsedMarker == true ? weeklyPace?.elapsedFraction : nil
                )
            case .rainbowSegments:
                rainbowSegmentsRing
            case .progressiveRainbow:
                progressiveRainbowRing
            }
        }

        @ViewBuilder
        private var rainbowSegmentsRing: some View {
            let metrics = Self.rainbowRingMetrics(compact: compact)
            let specs = Self.rainbowSegmentSpecs(
                weeklyPercent: weekly,
                gap: metrics.segmentGap,
                orientation: quotaOrientation
            )
            let hasQuota = weekly != nil
            let dimAlpha = QuotaRingPalette.dimmedOpacity(for: colorScheme)

            ZStack {
                ForEach(specs, id: \.index) { spec in
                    let segmentColor = hasQuota
                        ? QuotaRingPalette.color(at: spec.colorIndex, colorScheme: colorScheme)
                        : Color.secondary
                    let trackOpacity = hasQuota ? dimAlpha : 0.22
                    Circle()
                        .trim(from: spec.start, to: spec.end)
                        .stroke(
                            segmentColor.opacity(trackOpacity),
                            style: StrokeStyle(lineWidth: metrics.innerLineWidth, lineCap: .butt)
                        )
                        .rotationEffect(.degrees(-90))
                    if hasQuota, spec.activeFraction > 0 {
                        let span = (spec.end - spec.start) * spec.activeFraction
                        let activeStart = quotaOrientation == .used ? (spec.end - span) : spec.start
                        let activeEnd = quotaOrientation == .used ? spec.end : (spec.start + span)
                        Circle()
                            .trim(from: activeStart, to: activeEnd)
                            .stroke(
                                segmentColor,
                                style: StrokeStyle(lineWidth: metrics.innerLineWidth, lineCap: .butt)
                            )
                            .rotationEffect(.degrees(-90))
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: weekly)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: quotaOrientation)
            .padding(metrics.innerInset)
        }

        @ViewBuilder
        private var progressiveRainbowRing: some View {
            let metrics = Self.rainbowRingMetrics(compact: compact)
            let segments = Self.progressiveSpecs(weeklyPercent: weekly, orientation: quotaOrientation).segments
            ZStack {
                Color.clear
                ForEach(Array(segments.enumerated()), id: \.element.index) { offset, spec in
                    let drawStart = (quotaOrientation == .remaining && offset > 0)
                        ? max(0.0, spec.start - 0.002)
                        : spec.start
                    let drawEnd = (quotaOrientation == .used && offset > 0)
                        ? min(1.0, spec.end + 0.002)
                        : spec.end
                    Circle()
                        .trim(from: drawStart, to: drawEnd)
                        .stroke(
                            QuotaRingPalette.color(at: spec.colorIndex, colorScheme: colorScheme),
                            style: StrokeStyle(lineWidth: metrics.innerLineWidth, lineCap: .butt)
                        )
                        .rotationEffect(.degrees(-90))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: weekly)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: quotaOrientation)
            .padding(metrics.innerInset)
        }
    }

    extension QuotaRings {
        @ViewBuilder
        private func ring(
            inset: CGFloat,
            lineWidth: CGFloat,
            percent: Double?,
            elapsedFraction: Double? = nil
        ) -> some View {
            let hasQuota = percent != nil
            let fraction = max(0, min(1, (percent ?? 0) / 100))
            let validElapsed: Double? = {
                guard let elapsedFraction,
                      elapsedFraction >= QuotaPaceCalculator.minElapsedFraction,
                      elapsedFraction <= 0.995 else { return nil }
                return elapsedFraction
            }()
            ZStack {
                Circle()
                    .stroke(Color.secondary.opacity(hasQuota ? 0.45 : 0.22), lineWidth: lineWidth)
                if hasQuota {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(Color.primary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: fraction)
                }
                if let elapsed = validElapsed {
                    GeometryReader { geo in
                        let radius = min(geo.size.width, geo.size.height) / 2.0
                        let angle = (elapsed * 2.0 * .pi) - (.pi / 2.0)
                        let tickX = (geo.size.width / 2.0) + cos(angle) * radius
                        let tickY = (geo.size.height / 2.0) + sin(angle) * radius
                        Capsule()
                            .fill(colorScheme == .dark ? Color.white : Color.black)
                            .frame(width: 1.1, height: lineWidth + 1.2)
                            .rotationEffect(.radians(angle + .pi / 2.0))
                            .position(x: tickX, y: tickY)
                    }
                }
            }
            .padding(inset)
        }
    }

    public extension QuotaRings {
        static func rainbowRingMetrics(compact: Bool) -> RainbowRingMetrics {
            if compact {
                return RainbowRingMetrics(
                    outerInset: 0.5, outerLineWidth: 1.5, innerInset: 3.70, innerLineWidth: 2.90, segmentGap: 0.026
                )
            }
            return RainbowRingMetrics(
                outerInset: 0.5, outerLineWidth: 1.6, innerInset: 3.90, innerLineWidth: 3.20, segmentGap: 0.024
            )
        }

        private static func snappedDays(for displayedPercent: Double?) -> Double? {
            let epsilon = 1e-6
            guard let displayedPercent, displayedPercent.isFinite else { return nil }
            let clamped = min(max(displayedPercent / 100.0, 0), 1)
            let days = clamped * Double(dayCount)
            if days < epsilon { return 0 }
            if days > Double(dayCount) - epsilon { return Double(dayCount) }
            return days
        }

        private static func snappedFraction(_ value: Double) -> Double {
            let epsilon = 1e-6
            let clamped = min(max(value, 0), 1)
            if clamped < epsilon { return 0 }
            if clamped > 1.0 - epsilon { return 1.0 }
            return clamped
        }

        static func rainbowSegmentSpecs(
            weeklyPercent: Double?,
            gap: Double = 0.018,
            orientation: StatusBarQuotaOrientation = .remaining
        ) -> [QuotaRingSegmentSpec] {
            let epsilon = 1e-6
            let slot = 1.0 / Double(dayCount)
            let halfGap = min(max(gap, 0), slot * 0.45) / 2.0
            let activeDays = snappedDays(for: orientation.displayedPercent(fromRemaining: weeklyPercent))

            return (0 ..< dayCount).map { dayIndex in
                let start = Double(dayIndex) * slot + halfGap
                let end = Double(dayIndex + 1) * slot - halfGap
                guard let activeDays else {
                    return QuotaRingSegmentSpec(
                        index: dayIndex, colorIndex: dayIndex, start: start, end: end, activeFraction: 0
                    )
                }
                let orderIndex = orientation == .used ? (dayCount - 1) - dayIndex : dayIndex
                var active = snappedFraction(activeDays - Double(orderIndex))
                let isLeadingSlot = orientation == .used ? (dayIndex == dayCount - 1) : (dayIndex == 0)
                if isLeadingSlot, activeDays > epsilon, active < 0.18 {
                    active = 0.18
                }
                return QuotaRingSegmentSpec(
                    index: dayIndex, colorIndex: dayIndex, start: start, end: end, activeFraction: active
                )
            }
        }

        static func progressiveSpecs(
            weeklyPercent: Double?,
            orientation: StatusBarQuotaOrientation
        ) -> ProgressiveRingSpec {
            orientation == .used
                ? progressiveUsedSpecs(weeklyPercent: weeklyPercent)
                : progressiveRemainingSpecs(weeklyPercent: weeklyPercent)
        }

        static func progressiveRemainingSpecs(weeklyPercent: Double?) -> ProgressiveRingSpec {
            let epsilon = 1e-6
            guard let weeklyPercent, weeklyPercent.isFinite else {
                return ProgressiveRingSpec(unusedEnd: 0.0, segments: [])
            }
            let remaining = snappedFraction(weeklyPercent / 100.0)
            guard remaining > epsilon else { return ProgressiveRingSpec(unusedEnd: 0.0, segments: []) }
            let slot = 1.0 / Double(dayCount)
            let remainingDays = remaining * Double(dayCount)
            var specs: [QuotaRingSegmentSpec] = []
            for dayIndex in 0 ..< dayCount {
                let segRemaining = snappedFraction(remainingDays - Double(dayIndex))
                guard segRemaining > epsilon else { continue }
                let slotStart = Double(dayIndex) * slot
                let end = (dayIndex == dayCount - 1 && segRemaining >= 1.0)
                    ? 1.0 : min(1.0, slotStart + segRemaining * slot)
                specs.append(QuotaRingSegmentSpec(
                    index: dayIndex, colorIndex: dayIndex, start: slotStart, end: end, activeFraction: segRemaining
                ))
            }
            return ProgressiveRingSpec(unusedEnd: remaining, segments: specs)
        }

        static func progressiveUsedSpecs(weeklyPercent: Double?) -> ProgressiveRingSpec {
            let epsilon = 1e-6
            guard let weeklyPercent, weeklyPercent.isFinite else {
                return ProgressiveRingSpec(unusedEnd: 1.0, segments: [])
            }
            let remaining = snappedFraction(weeklyPercent / 100.0)
            let used = snappedFraction(1.0 - remaining)
            let slot = 1.0 / Double(dayCount)
            let usedDays = used * Double(dayCount)
            var specs: [QuotaRingSegmentSpec] = []
            for dayIndex in 0 ..< dayCount {
                let segUsed = snappedFraction(usedDays - Double(dayIndex))
                guard segUsed > epsilon else { continue }
                let slotEnd = (dayIndex == 0) ? 1.0 : Double(dayCount - dayIndex) * slot
                let start = (dayIndex == dayCount - 1 && segUsed >= 1.0) ? 0.0 : max(0.0, slotEnd - segUsed * slot)
                let colorIndex = (dayCount - 1) - dayIndex
                specs.append(QuotaRingSegmentSpec(
                    index: dayIndex, colorIndex: colorIndex, start: start, end: slotEnd, activeFraction: segUsed
                ))
            }
            return ProgressiveRingSpec(unusedEnd: 1.0 - used, segments: specs)
        }
    }
#endif
