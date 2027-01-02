import Combine
import SwiftUI
import ZMeterCore
import ZMeterShared

/// Shared plot coordinate metrics for `QuotaBurndownStaticPlotLayer` and
/// `QuotaBurndownInteractiveContent` marker projection.
struct QuotaBurndownPlotMetrics: Equatable {
    let width: CGFloat
    let height: CGFloat
    let insetX: CGFloat
    let plotWidth: CGFloat
    let insetY: CGFloat
    let plotHeight: CGFloat

    init(size: CGSize) {
        let clampedWidth = max(1, size.width)
        let clampedHeight = max(1, size.height)
        let resolvedInsetX = QuotaBurndownGeometry.effectiveInsetX(forWidth: clampedWidth)
        let resolvedInsetY = QuotaBurndownGeometry.plotInsetY
        width = clampedWidth
        height = clampedHeight
        insetX = resolvedInsetX
        plotWidth = max(1, clampedWidth - resolvedInsetX * 2)
        insetY = resolvedInsetY
        plotHeight = max(1, clampedHeight - resolvedInsetY * 2)
    }

    func screenPoint(for point: QuotaBurndownGeometry.NormalizedPoint) -> CGPoint {
        CGPoint(
            x: QuotaBurndownGeometry.screenX(
                forNormalizedX: point.normalizedX,
                width: width,
                insetX: insetX
            ),
            y: insetY + CGFloat(1.0 - point.normalizedY) * plotHeight
        )
    }
}

/// Equatable static plot layer for `QuotaBurndownSparkline` containing the
/// reference guides, burndown curve fill/stroke, and full `screenPoints`
/// projection so hover index changes never rebuild static paths.
struct QuotaBurndownStaticPlotLayer: View, Equatable {
    let geometry: QuotaBurndownGeometry
    let size: CGSize
    let accentColor: Color
    let colorScheme: ColorScheme
    var onPlotEvaluated: (() -> Void)?

    static func == (lhs: QuotaBurndownStaticPlotLayer, rhs: QuotaBurndownStaticPlotLayer) -> Bool {
        lhs.geometry == rhs.geometry
            && lhs.size == rhs.size
            && lhs.accentColor == rhs.accentColor
            && lhs.colorScheme == rhs.colorScheme
    }

    static func screenPoints(
        for geometry: QuotaBurndownGeometry,
        metrics: QuotaBurndownPlotMetrics
    ) -> [CGPoint] {
        geometry.points.map { metrics.screenPoint(for: $0) }
    }

    var body: some View {
        let metrics = QuotaBurndownPlotMetrics(size: size)
        let screenPoints = computeScreenPoints(metrics: metrics)

        ZStack {
            referenceGuidesLayer(
                metrics: metrics,
                guidePoints: geometry.hasEvenUseGuide ? geometry.evenUseGuidePoints : []
            )
            burndownCurveLayer(screenPoints: screenPoints, metrics: metrics)
        }
    }

    private func computeScreenPoints(metrics: QuotaBurndownPlotMetrics) -> [CGPoint] {
        onPlotEvaluated?()
        return Self.screenPoints(for: geometry, metrics: metrics)
    }

    private func referenceGuidesLayer(
        metrics: QuotaBurndownPlotMetrics,
        guidePoints: [QuotaBurndownGeometry.EvenUseGuidePoint]
    ) -> some View {
        let guideColor = Color.secondary.opacity(colorScheme == .dark ? 0.42 : 0.36)
        let gridColor = Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06)
        let maxX = metrics.insetX + metrics.plotWidth
        return ZStack {
            Path { path in
                let midY = metrics.insetY + metrics.plotHeight * 0.5
                path.move(to: CGPoint(x: metrics.insetX, y: midY))
                path.addLine(to: CGPoint(x: maxX, y: midY))
            }
            .stroke(gridColor, lineWidth: 0.5)

            if guidePoints.count >= 2 {
                Path { path in
                    for (index, point) in guidePoints.enumerated() {
                        let screenPoint = CGPoint(
                            x: metrics.insetX + CGFloat(point.normalizedX) * metrics.plotWidth,
                            y: metrics.insetY + CGFloat(1.0 - point.normalizedY) * metrics.plotHeight
                        )
                        if index == 0 {
                            path.move(to: screenPoint)
                        } else {
                            path.addLine(to: screenPoint)
                        }
                    }
                }
                .stroke(guideColor, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
    }

    @ViewBuilder
    private func burndownCurveLayer(
        screenPoints: [CGPoint],
        metrics: QuotaBurndownPlotMetrics
    ) -> some View {
        if screenPoints.count >= 2, let firstPt = screenPoints.first, let lastPt = screenPoints.last {
            let fillTopOpacity = colorScheme == .dark ? 0.24 : 0.18
            Path { path in
                path.move(to: CGPoint(x: firstPt.x, y: metrics.insetY + metrics.plotHeight))
                for point in screenPoints {
                    path.addLine(to: point)
                }
                path.addLine(to: CGPoint(x: lastPt.x, y: metrics.insetY + metrics.plotHeight))
                path.closeSubpath()
            }
            .fill(
                LinearGradient(
                    colors: [accentColor.opacity(fillTopOpacity), accentColor.opacity(0.01)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            Path { path in
                path.move(to: firstPt)
                for point in screenPoints.dropFirst() {
                    path.addLine(to: point)
                }
            }
            .stroke(
                accentColor,
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
        }
    }
}

/// Interactive child view below `QuotaBurndownSparkline` that owns transient
/// hover state so scrubbing updates only the header readout and marker overlay
/// without re-running `QuotaBurndownGeometry.make` or rebuilding static paths.
struct QuotaBurndownInteractiveContent: View {
    let geometry: QuotaBurndownGeometry
    let lastCapturedAt: Date?
    let accentColor: Color
    let orientation: StatusBarQuotaOrientation
    let now: Date
    let colorScheme: ColorScheme
    var onStaticPlotEvaluated: (() -> Void)?
    var hoverTestSubject: PassthroughSubject<Int?, Never>?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredIndex: Int?

    var body: some View {
        let activeHoveredPoint: QuotaBurndownGeometry.NormalizedPoint? = hoveredIndex.flatMap { idx in
            geometry.points.indices.contains(idx) ? geometry.points[idx] : nil
        }

        let content = VStack(alignment: .leading, spacing: 4) {
            headerRow(hoveredPoint: activeHoveredPoint)
            if !geometry.points.isEmpty {
                plotArea(hoveredPoint: activeHoveredPoint)
            }
        }

        if let hoverTestSubject {
            content.onReceive(hoverTestSubject) { newIndex in
                hoveredIndex = newIndex
            }
        } else {
            content
        }
    }

    private func headerRow(hoveredPoint: QuotaBurndownGeometry.NormalizedPoint?) -> some View {
        HStack(alignment: .center, spacing: 6) {
            if let hoveredPoint {
                let stamp = QuotaBurndownSparkline.formatTimestamp(hoveredPoint.sample.capturedAt, now: now)
                let pctText = formattedPercent(fromRemaining: hoveredPoint.sample.remainingPercent)
                Text("\(stamp) · \(pctText)")
                    .font(ZType.microSemibold.monospacedDigit())
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
            } else if !geometry.points.isEmpty, let lastCapturedAt {
                let stamp = QuotaBurndownSparkline.formatTimestamp(lastCapturedAt, now: now)
                Text("\(L("Captured")) \(stamp)")
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(L("Waiting for samples"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if geometry.points.count >= 2, geometry.hasEvenUseGuide {
                HStack(alignment: .center, spacing: 3) {
                    Path { path in
                        let startY: CGFloat = orientation == .used ? 3.5 : 0.5
                        let endY: CGFloat = orientation == .used ? 0.5 : 3.5
                        path.move(to: CGPoint(x: 0, y: startY))
                        path.addLine(to: CGPoint(x: 10, y: endY))
                    }
                    .stroke(
                        Color.secondary.opacity(colorScheme == .dark ? 0.65 : 0.55),
                        style: StrokeStyle(lineWidth: 1, dash: [2.5, 2])
                    )
                    .frame(width: 10, height: 4)
                    Text(L("Even pace"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else if geometry.points.count == 1 {
                Text(L("Collecting samples…"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func plotArea(hoveredPoint: QuotaBurndownGeometry.NormalizedPoint?) -> some View {
        GeometryReader { geo in
            let metrics = QuotaBurndownPlotMetrics(size: geo.size)

            ZStack {
                QuotaBurndownStaticPlotLayer(
                    geometry: geometry,
                    size: geo.size,
                    accentColor: accentColor,
                    colorScheme: colorScheme,
                    onPlotEvaluated: onStaticPlotEvaluated
                )
                .equatable()

                sampleMarkersLayer(metrics: metrics, hoveredPoint: hoveredPoint)
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                handleHover(phase: phase, width: metrics.width, insetX: metrics.insetX, points: geometry.points)
            }
        }
        .frame(height: 36)
    }

    @ViewBuilder
    private func sampleMarkersLayer(
        metrics: QuotaBurndownPlotMetrics,
        hoveredPoint: QuotaBurndownGeometry.NormalizedPoint?
    ) -> some View {
        if hoveredPoint == nil, let lastSample = geometry.points.last {
            Circle()
                .fill(accentColor)
                .frame(width: 4.5, height: 4.5)
                .position(metrics.screenPoint(for: lastSample))
        }

        if let hoveredPoint {
            let point = metrics.screenPoint(for: hoveredPoint)
            let hoverLineColor = Color.primary.opacity(colorScheme == .dark ? 0.32 : 0.24)
            Path { path in
                path.move(to: CGPoint(x: point.x, y: metrics.insetY))
                path.addLine(to: CGPoint(x: point.x, y: metrics.insetY + metrics.plotHeight))
            }
            .stroke(hoverLineColor, lineWidth: 0.75)

            Circle()
                .fill(accentColor)
                .frame(width: 6, height: 6)
                .overlay {
                    Circle()
                        .strokeBorder(
                            colorScheme == .dark ? Color.black.opacity(0.65) : Color.white,
                            lineWidth: 1
                        )
                }
                .position(point)
        }
    }

    private func formattedPercent(fromRemaining remainingPercent: Double) -> String {
        QuotaOrientationFormatter.labeledPercent(
            fromRemaining: remainingPercent,
            orientation: orientation
        ) ?? QuotaOrientationFormatter.labeledPercent(
            fromRemaining: 0,
            orientation: orientation
        ) ?? ""
    }

    private func handleHover(
        phase: HoverPhase,
        width: CGFloat,
        insetX: CGFloat,
        points: [QuotaBurndownGeometry.NormalizedPoint]
    ) {
        guard !points.isEmpty else { return }
        let anim = ZMotion.micro(reduceMotion: reduceMotion)
        switch phase {
        case let .active(location):
            let nearest = QuotaBurndownGeometry.nearestSampleIndex(
                atLocationX: location.x,
                width: width,
                insetX: insetX,
                points: points
            )
            if nearest != hoveredIndex {
                withAnimation(anim) {
                    hoveredIndex = nearest
                }
            }
        case .ended:
            if hoveredIndex != nil {
                withAnimation(anim) {
                    hoveredIndex = nil
                }
            }
        }
    }
}
