import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

#if canImport(AppIntents)
    @available(macOS 14.0, *)
    struct ZMeterProviderSwitcherWidgetEntryView: View {
        let entry: ZMeterWidgetEntry

        @Environment(\.widgetFamily) private var family

        var body: some View {
            Group {
                if let snapshot = entry.snapshot {
                    ZMeterProviderSwitcherWidgetView(
                        snapshot: snapshot,
                        now: entry.date,
                        isMedium: family == .systemMedium
                    )
                } else {
                    ZMeterEmptyWidgetView(isCompact: family == .systemSmall)
                }
            }
            .widgetURL(WidgetDeepLink.dashboardURL)
            .zmeterWidgetBackground()
        }
    }

    @available(macOS 14.0, *)
    struct ZMeterProviderSwitcherWidgetView: View {
        let snapshot: WidgetSnapshot
        let now: Date
        let isMedium: Bool

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.widgetRenderingMode) private var renderingMode

        var body: some View {
            let selection = WidgetProviderSwitcherStore.shared.resolveSelection(from: snapshot)
            VStack(alignment: .leading, spacing: isMedium ? 10 : 8) {
                headerRow(selection: selection)

                if let selection {
                    if isMedium {
                        ZMeterMediumSingleProviderView(
                            item: selection.item,
                            isStale: snapshot.isStale(now: now),
                            orientation: snapshot.displaySettings.quotaOrientation,
                            resetTimeDisplayStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                            paceSchedule: snapshot.displaySettings.paceSchedule,
                            now: now
                        )
                    } else {
                        smallProviderContent(selection: selection)
                    }
                } else {
                    ZMeterEmptyQuotaStateView(
                        placeholderStyle: snapshot.displaySettings.defaultProviderStyle,
                        isStale: snapshot.isStale(now: now),
                        orientation: snapshot.displaySettings.quotaOrientation,
                        now: now,
                        gaugeScale: 1.2,
                        gaugeFrameSize: 24,
                        fontSize: 11.5
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }

        private func headerRow(selection: WidgetProviderSwitcherSelection?) -> some View {
            HStack(alignment: .center, spacing: 6) {
                Text(widgetL("Provider Switcher", zh: "提供商切换"))
                    .font(.system(size: isMedium ? 14 : 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if isMedium, let selection, selection.total > 1 {
                    Text("\(selection.index + 1)/\(selection.total)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    switcherButton(
                        systemImage: "chevron.left",
                        step: -1,
                        label: widgetL("Previous provider", zh: "上一个提供商")
                    )
                    switcherButton(systemImage: "chevron.right", step: 1, label: widgetL("Next provider", zh: "下一个提供商"))
                }
            }
        }

        private func switcherButton(systemImage: String, step: Int, label: String) -> some View {
            let isFullColor = renderingMode.isFullColor
            let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.10 : 0.06) : 0.14
            let strokeOpacity: Double = isFullColor ? 0.12 : 0.30
            return Button(intent: SwitchWidgetProviderIntent(step: step)) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isFullColor ? .secondary : .primary)
                    .frame(width: 22, height: 22)
                    .background {
                        Circle().fill(Color.primary.opacity(fillOpacity))
                    }
                    .overlay {
                        Circle().stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.75)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
        }

        private func smallProviderContent(selection: WidgetProviderSwitcherSelection) -> some View {
            let item = selection.item
            let quota = item.quota
            let orientation = snapshot.displaySettings.quotaOrientation
            let nextReset = WidgetResetFormatter.nextResetDate(for: quota, after: now)

            return VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)

                HStack(alignment: .center, spacing: 10) {
                    ZMeterWidgetSingleProviderGauge(
                        item: item,
                        isStale: snapshot.isStale(now: now),
                        orientation: orientation,
                        paceSchedule: snapshot.displaySettings.paceSchedule,
                        now: now,
                        scale: 2.0,
                        frameSize: 44
                    )
                    smallProviderMetrics(quota: quota, orientation: orientation)
                    Spacer(minLength: 0)
                }

                Spacer(minLength: 0)

                Divider()
                    .opacity(0.35)
                    .padding(.bottom, 5)

                smallProviderFooter(nextReset: nextReset, selection: selection)
            }
        }

        private func smallProviderMetrics(
            quota: ProviderQuota,
            orientation: StatusBarQuotaOrientation
        ) -> some View {
            let isFullColor = renderingMode.isFullColor
            let sessionColor = isFullColor ? SharedQuotaColors.positive(for: colorScheme) : .primary
            let weeklyColor = isFullColor ? SharedQuotaColors.maintenance(for: colorScheme) : .primary
            let compactPlan = SharedPlanFormatter.compactLabel(quota.plan)
            let identityText = compactPlan.isEmpty ? quota.displayTitle : "\(quota.displayTitle) · \(compactPlan)"

            return VStack(alignment: .leading, spacing: 2.5) {
                Text(identityText)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let session = quota.sessionRemainingPercent {
                    let formatted = QuotaOrientationFormatter.percentText(
                        fromRemaining: session,
                        orientation: orientation
                    ) ?? "—"
                    Text("\(L("5h")) \(formatted)")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(sessionColor)
                        .zmeterWidgetAccentable()
                        .lineLimit(1)
                }

                if let weekly = quota.weeklyRemainingPercent {
                    let formatted = QuotaOrientationFormatter.percentText(
                        fromRemaining: weekly,
                        orientation: orientation
                    ) ?? "—"
                    Text("\(L("Wk")) \(formatted)")
                        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(weeklyColor)
                        .lineLimit(1)
                }
            }
        }

        private func smallProviderFooter(
            nextReset: Date?,
            selection: WidgetProviderSwitcherSelection
        ) -> some View {
            HStack(spacing: 4) {
                if let nextReset {
                    Text(
                        WidgetResetFormatter.resetsLabel(
                            for: nextReset,
                            now: now,
                            style: snapshot.displaySettings.resetTimeDisplayStyle
                        )
                    )
                    .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                } else {
                    Text("\(selection.index + 1)/\(selection.total)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }
#endif
