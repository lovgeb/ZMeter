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
                outerInset: CGFloat,
                outerLineWidth: CGFloat,
                innerInset: CGFloat,
                innerLineWidth: CGFloat,
                segmentGap: Double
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
            now: Date = Date()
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
        }

        public var body: some View {
            let metrics = Self.rainbowRingMetrics(compact: compact)
            let sessionPace = QuotaPaceCalculator.evaluate(
                remainingPercent: session,
                resetsAt: sessionResetsAt,
                windowDuration: sessionWindowDuration,
                now: now
            )
            ZStack {
                ring(
                    inset: metrics.outerInset,
                    lineWidth: metrics.outerLineWidth,
                    percent: quotaOrientation.displayedPercent(fromRemaining: session),
                    elapsedFraction: sessionPace?.hasElapsedMarker == true ? sessionPace?.elapsedFraction : nil
                )
                innerWeeklyRing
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
                    now: now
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
            let specs = Self.rainbowSegmentSpecs(weeklyPercent: weekly, gap: metrics.segmentGap)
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
                        let activeEnd = spec.start + (spec.end - spec.start) * spec.activeFraction
                        Circle()
                            .trim(from: spec.start, to: activeEnd)
                            .stroke(
                                segmentColor,
                                style: StrokeStyle(lineWidth: metrics.innerLineWidth, lineCap: .butt)
                            )
                            .rotationEffect(.degrees(-90))
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: weekly)
            .padding(metrics.innerInset)
        }

        @ViewBuilder
        private var progressiveRainbowRing: some View {
            let metrics = Self.rainbowRingMetrics(compact: compact)
            let segments = Self.progressiveUsedSpecs(weeklyPercent: weekly).segments
            ZStack {
                Color.clear
                ForEach(Array(segments.enumerated()), id: \.element.index) { offset, spec in
                    let drawEnd = (offset > 0) ? min(1.0, spec.end + 0.002) : spec.end
                    Circle()
                        .trim(from: spec.start, to: drawEnd)
                        .stroke(
                            QuotaRingPalette.color(at: spec.colorIndex, colorScheme: colorScheme),
                            style: StrokeStyle(lineWidth: metrics.innerLineWidth, lineCap: .butt)
                        )
                        .rotationEffect(.degrees(-90))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: weekly)
            .padding(metrics.innerInset)
        }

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
                    outerInset: 0.5,
                    outerLineWidth: 1.5,
                    innerInset: 3.70,
                    innerLineWidth: 2.90,
                    segmentGap: 0.026
                )
            }
            return RainbowRingMetrics(
                outerInset: 0.5,
                outerLineWidth: 1.6,
                innerInset: 3.90,
                innerLineWidth: 3.20,
                segmentGap: 0.024
            )
        }

        static func rainbowSegmentSpecs(weeklyPercent: Double?, gap: Double = 0.018) -> [QuotaRingSegmentSpec] {
            let epsilon = 1e-6
            let slot = 1.0 / Double(dayCount)
            let halfGap = min(max(gap, 0), slot * 0.45) / 2.0

            let remainingDays: Double? = {
                guard let weeklyPercent, weeklyPercent.isFinite else { return nil }
                let clamped = min(max(weeklyPercent / 100.0, 0), 1)
                var days = clamped * Double(dayCount)
                if days < epsilon {
                    days = 0
                } else if days > Double(dayCount) - epsilon {
                    days = Double(dayCount)
                }
                return days
            }()

            return (0 ..< dayCount).map { dayIndex in
                let start = Double(dayIndex) * slot + halfGap
                let end = Double(dayIndex + 1) * slot - halfGap
                guard let remainingDays else {
                    return QuotaRingSegmentSpec(
                        index: dayIndex,
                        colorIndex: dayIndex,
                        start: start,
                        end: end,
                        activeFraction: 0
                    )
                }
                var active = min(max(remainingDays - Double(dayIndex), 0), 1)
                if active < epsilon {
                    active = 0
                } else if active > 1.0 - epsilon {
                    active = 1.0
                }
                if dayIndex == 0, remainingDays > epsilon, active < 0.18 {
                    active = 0.18
                }
                return QuotaRingSegmentSpec(
                    index: dayIndex,
                    colorIndex: dayIndex,
                    start: start,
                    end: end,
                    activeFraction: active
                )
            }
        }

        static func progressiveUsedSpecs(weeklyPercent: Double?) -> ProgressiveRingSpec {
            let epsilon = 1e-6
            guard let weeklyPercent, weeklyPercent.isFinite else {
                return ProgressiveRingSpec(unusedEnd: 1.0, segments: [])
            }
            var remaining = min(max(weeklyPercent / 100.0, 0), 1)
            if remaining < epsilon {
                remaining = 0
            } else if remaining > 1.0 - epsilon {
                remaining = 1.0
            }

            var used = 1.0 - remaining
            if used < epsilon {
                used = 0
            } else if used > 1.0 - epsilon {
                used = 1.0
            }
            let unusedEnd = 1.0 - used

            let slot = 1.0 / Double(dayCount)
            let usedDays = used * Double(dayCount)
            var specs: [QuotaRingSegmentSpec] = []
            for dayIndex in 0 ..< dayCount {
                var segUsed = min(max(usedDays - Double(dayIndex), 0), 1)
                if segUsed < epsilon {
                    segUsed = 0
                } else if segUsed > 1.0 - epsilon {
                    segUsed = 1.0
                }
                if segUsed > epsilon {
                    let slotEnd = (dayIndex == 0) ? 1.0 : Double(dayCount - dayIndex) * slot
                    let start = (dayIndex == dayCount - 1 && segUsed >= 1.0)
                        ? 0.0
                        : max(0.0, slotEnd - segUsed * slot)
                    specs.append(
                        QuotaRingSegmentSpec(
                            index: dayIndex,
                            colorIndex: (dayCount - 1) - dayIndex,
                            start: start,
                            end: slotEnd,
                            activeFraction: segUsed
                        )
                    )
                }
            }
            return ProgressiveRingSpec(unusedEnd: unusedEnd, segments: specs)
        }
    }
#endif
