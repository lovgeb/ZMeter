import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

struct ZMeterBurnDownWidgetEntryView: View {
    let entry: ZMeterWidgetEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if let snapshot = entry.snapshot {
                ZMeterBurnDownWidgetView(
                    snapshot: snapshot,
                    now: entry.date,
                    selectedProviderKey: entry.selectedProviderKey,
                    isLarge: family == .systemLarge
                )
            } else {
                ZMeterEmptyWidgetView(isCompact: false)
            }
        }
        .statusColorPreferences(entry.snapshot?.displaySettings.statusColors ?? .default)
        .widgetURL(WidgetDeepLink.dashboardURL)
        .zmeterWidgetBackground()
    }
}

struct ZMeterBurnDownWidgetView: View {
    let snapshot: WidgetSnapshot
    let now: Date
    let selectedProviderKey: String?
    let isLarge: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let resolution = snapshot.resolveProvider(forProviderKey: selectedProviderKey, uncapped: false)
        if let name = resolution.unavailableProviderName, let reason = resolution.unavailableReason {
            ZMeterPinnedUnavailableView(providerName: name, reason: reason, isCompact: false)
        } else if let primary = resolution.items.first {
            burnDownBody(for: primary)
        } else {
            ZMeterEmptyQuotaStateView(
                placeholderStyle: snapshot.displaySettings.defaultProviderStyle,
                isStale: snapshot.isStale(now: now),
                orientation: snapshot.displaySettings.quotaOrientation,
                now: now,
                gaugeScale: 1.2,
                gaugeFrameSize: 24,
                fontSize: 12
            )
        }
    }

    private func burnDownBody(for item: StatusBarQuotaItem) -> some View {
        let quota = item.quota
        let orientation = snapshot.displaySettings.quotaOrientation
        let sessionSeries = snapshot.burndownSeries(forProviderKey: quota.accountKey, window: .session)
        let weeklySeries = snapshot.burndownSeries(forProviderKey: quota.accountKey, window: .weekly)
        let primaryWindow: QuotaHistoryWindow = (sessionSeries != nil || quota.sessionRemainingPercent != nil)
            ? .session
            : .weekly
        let primarySeries = primaryWindow == .session ? sessionSeries : weeklySeries

        return VStack(alignment: .leading, spacing: isLarge ? 10 : 6) {
            burnDownHeader(quota: quota, window: primaryWindow, orientation: orientation)

            ZMeterBurnDownChartPlot(
                series: primarySeries,
                quota: quota,
                window: primaryWindow,
                orientation: orientation,
                paceSchedule: snapshot.displaySettings.paceSchedule,
                resetStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                now: now
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isLarge, let weeklySeries, primaryWindow == .session {
                let displayTitle = PersonalInfoRedaction.displayTitle(
                    for: quota,
                    in: snapshot.quotas,
                    hidePersonalInfo: snapshot.displaySettings.hidePersonalInfo
                )
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(displayTitle) · 7d")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    ZMeterBurnDownChartPlot(
                        series: weeklySeries,
                        quota: quota,
                        window: .weekly,
                        orientation: orientation,
                        paceSchedule: snapshot.displaySettings.paceSchedule,
                        resetStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                        now: now
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(10)
                .zmeterWidgetCardChrome(cornerRadius: 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func headerHealthColor(for quota: ProviderQuota, window: QuotaHistoryWindow) -> Color {
        let isWeekly = window == .weekly
        let schedule = snapshot.displaySettings.paceSchedule
        let remaining = isWeekly ? quota.weeklyRemainingPercent : quota.sessionRemainingPercent
        let pace = isWeekly
            ? QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: schedule)
            : QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: schedule)
        return SharedQuotaColors.healthColor(
            remainingPercent: remaining,
            pace: pace,
            isWeekly: isWeekly,
            isFullColor: renderingMode.isFullColor,
            colorScheme: colorScheme,
            highContrast: statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast),
            overrides: statusColorPreferences.overrides
        )
    }

    private func burnDownHeader(
        quota: ProviderQuota,
        window: QuotaHistoryWindow,
        orientation: StatusBarQuotaOrientation
    ) -> some View {
        let isFullColor = renderingMode.isFullColor
        let isWeekly = window == .weekly
        let remaining = isWeekly ? quota.weeklyRemainingPercent : quota.sessionRemainingPercent
        let statusColor = headerHealthColor(for: quota, window: window)
        let windowTag = isWeekly ? "7d" : L("5h")
        let displayTitle = PersonalInfoRedaction.displayTitle(
            for: quota,
            in: snapshot.quotas,
            hidePersonalInfo: snapshot.displaySettings.hidePersonalInfo
        )
        let statusLabel: String = remaining.flatMap {
            QuotaOrientationFormatter.labeledPercent(fromRemaining: $0, orientation: orientation)
        } ?? "—"

        return HStack(alignment: .center, spacing: 6) {
            Text(widgetL("Burn Down", zh: "配额燃尽"))
                .font(.system(size: isLarge ? 15 : 14, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Text("\(displayTitle) · \(windowTag)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            if snapshot.isStale(now: now) {
                ZMeterWidgetStaleBadge(
                    snapshot: snapshot,
                    now: now,
                    isFullColor: isFullColor,
                    colorScheme: colorScheme
                )
            }

            Spacer(minLength: 4)

            Text(statusLabel)
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(statusColor)
                .zmeterWidgetAccentable()
                .lineLimit(1)

            ZMeterWidgetRefreshButton()
        }
    }
}

private struct ZMeterBurnDownChartPlot: View {
    let series: WidgetQuotaBurndownSeries?
    let quota: ProviderQuota
    let window: QuotaHistoryWindow
    let orientation: StatusBarQuotaOrientation
    let paceSchedule: QuotaPaceSchedule
    let resetStyle: ResetTimeDisplayStyle
    let now: Date

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.statusColorPreferences) private var statusColorPreferences
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        let resetsAt = window == .session
            ? (quota.sessionResetsAt ?? series?.resetsAt)
            : (quota.weeklyResetsAt ?? series?.resetsAt)
        let windowDuration = window == .session
            ? (quota.sessionWindowDuration ?? series?.windowDuration)
            : (quota.weeklyWindowDuration ?? series?.windowDuration)
        let samples = effectiveSamples(resetsAt: resetsAt, windowDuration: windowDuration)
        let geometry = QuotaBurndownGeometry.make(
            samples: samples,
            resetsAt: resetsAt,
            windowDuration: windowDuration,
            orientation: orientation,
            paceSchedule: paceSchedule
        )

        return VStack(alignment: .leading, spacing: 4) {
            plotCanvas(geometry: geometry)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            axisRow(resetsAt: resetsAt)
        }
    }

    private func effectiveSamples(resetsAt: Date?, windowDuration: TimeInterval?) -> [QuotaHistorySample] {
        if let samples = series?.samples, !samples.isEmpty {
            return samples
        }
        let currentRemaining = window == .session ? quota.sessionRemainingPercent : quota.weeklyRemainingPercent
        guard let currentRemaining else { return [] }
        return [
            QuotaHistorySample(
                capturedAt: now,
                remainingPercent: currentRemaining,
                resetsAt: resetsAt,
                windowDuration: windowDuration
            )
        ]
    }

    private func plotCanvas(geometry: QuotaBurndownGeometry) -> some View {
        let isFullColor = renderingMode.isFullColor
        let isWeekly = window == .weekly
        let remaining = (isWeekly ? quota.weeklyRemainingPercent : quota.sessionRemainingPercent)
            ?? series?.samples.last?.remainingPercent
        let pace = isWeekly
            ? QuotaPaceCalculator.evaluateWeekly(for: quota, now: now, schedule: paceSchedule)
            : QuotaPaceCalculator.evaluateSession(for: quota, now: now, schedule: paceSchedule)
        let accentColor = SharedQuotaColors.healthColor(
            remainingPercent: remaining,
            pace: pace,
            isWeekly: isWeekly,
            isFullColor: isFullColor,
            colorScheme: colorScheme,
            highContrast: statusColorPreferences.effectiveHighContrast(for: colorSchemeContrast),
            overrides: statusColorPreferences.overrides
        )
        let gridOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.08 : 0.07) : 0.16
        let guideColor = Color.secondary.opacity(isFullColor ? 0.45 : 0.55)

        return ZStack(alignment: .bottomTrailing) {
            Canvas { context, size in
                drawGrid(in: context, size: size, opacity: gridOpacity)
                drawGuide(in: context, size: size, geometry: geometry, color: guideColor)
                drawSeries(in: context, size: size, geometry: geometry, accent: accentColor)
            }
            .zmeterWidgetAccentable()

            if geometry.hasEvenUseGuide {
                Text(widgetL("Even use", zh: "均匀消耗"))
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 8)
                    .padding(.bottom, 16)
            }
        }
    }

    private func drawGrid(in context: GraphicsContext, size: CGSize, opacity: Double) {
        let insetY = QuotaBurndownGeometry.plotInsetY
        let usableHeight = max(1, size.height - insetY * 2)
        for level in [0.0, 0.5, 1.0] {
            let yPos = insetY + CGFloat(level) * usableHeight
            var path = Path()
            path.move(to: CGPoint(x: 0, y: yPos))
            path.addLine(to: CGPoint(x: size.width, y: yPos))
            context.stroke(path, with: .color(Color.primary.opacity(opacity)), lineWidth: 0.75)
        }
    }

    private func drawGuide(
        in context: GraphicsContext,
        size: CGSize,
        geometry: QuotaBurndownGeometry,
        color: Color
    ) {
        guard geometry.hasEvenUseGuide, geometry.evenUseGuidePoints.count >= 2 else { return }
        let insetY = QuotaBurndownGeometry.plotInsetY
        let usableHeight = max(1, size.height - insetY * 2)
        var guidePath = Path()
        for (index, point) in geometry.evenUseGuidePoints.enumerated() {
            let screenPoint = CGPoint(
                x: QuotaBurndownGeometry.screenX(forNormalizedX: point.normalizedX, width: size.width),
                y: insetY + CGFloat(1.0 - point.normalizedY) * usableHeight
            )
            if index == 0 {
                guidePath.move(to: screenPoint)
            } else {
                guidePath.addLine(to: screenPoint)
            }
        }
        context.stroke(
            guidePath,
            with: .color(color),
            style: StrokeStyle(lineWidth: 1.25, dash: [4, 4])
        )
    }

    private func drawSeries(
        in context: GraphicsContext,
        size: CGSize,
        geometry: QuotaBurndownGeometry,
        accent: Color
    ) {
        guard !geometry.points.isEmpty else { return }
        let insetY = QuotaBurndownGeometry.plotInsetY
        let usableHeight = max(1, size.height - insetY * 2)
        let baselineY = insetY + usableHeight
        let screenPoints = geometry.points.map { point in
            CGPoint(
                x: QuotaBurndownGeometry.screenX(forNormalizedX: point.normalizedX, width: size.width),
                y: insetY + CGFloat(1.0 - point.normalizedY) * usableHeight
            )
        }

        if screenPoints.count >= 2, let first = screenPoints.first, let last = screenPoints.last {
            var linePath = Path()
            linePath.move(to: first)
            for point in screenPoints.dropFirst() {
                linePath.addLine(to: point)
            }

            var fillPath = linePath
            fillPath.addLine(to: CGPoint(x: last.x, y: baselineY))
            fillPath.addLine(to: CGPoint(x: first.x, y: baselineY))
            fillPath.closeSubpath()

            let gradient = Gradient(colors: [accent.opacity(0.28), accent.opacity(0.0)])
            context.fill(
                fillPath,
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: size.width / 2, y: insetY),
                    endPoint: CGPoint(x: size.width / 2, y: baselineY)
                )
            )
            context.stroke(
                linePath,
                with: .color(accent),
                style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round)
            )
        }

        if let last = screenPoints.last {
            let haloRect = CGRect(x: last.x - 5.5, y: last.y - 5.5, width: 11, height: 11)
            context.fill(Path(ellipseIn: haloRect), with: .color(accent.opacity(0.26)))
            let dotRect = CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)
            context.fill(Path(ellipseIn: dotRect), with: .color(accent))
        }
    }

    private func axisRow(resetsAt: Date?) -> some View {
        let startLabel = orientation == .used ? "0%" : "100%"
        let endLabel = orientation == .used ? "100%" : "0%"

        return HStack {
            Text(startLabel)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let resetsAt {
                Text(WidgetResetFormatter.resetsLabel(for: resetsAt, now: now, style: resetStyle))
                    .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(endLabel)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
