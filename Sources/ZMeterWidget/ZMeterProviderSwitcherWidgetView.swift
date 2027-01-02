import Foundation
import SwiftUI
import WidgetKit
import ZMeterShared

#if canImport(AppIntents)
    @available(macOS 14.0, *)
    struct ZMeterProviderSwitcherTimelineProvider: AppIntentTimelineProvider {
        private let loader: ZMeterWidgetTimelineLoader

        init(store: WidgetSnapshotStore = .shared) {
            loader = ZMeterWidgetTimelineLoader(store: store)
        }

        func placeholder(in _: Context) -> ZMeterWidgetEntry {
            loader.placeholder(switcherSlot: .defaultSlot)
        }

        func snapshot(
            for configuration: ProviderSwitcherConfigurationIntent,
            in context: Context
        ) async -> ZMeterWidgetEntry {
            loader.snapshotEntry(
                isPreview: context.isPreview,
                switcherSlot: configuration.slot.slot
            )
        }

        func timeline(
            for configuration: ProviderSwitcherConfigurationIntent,
            in context: Context
        ) async -> Timeline<ZMeterWidgetEntry> {
            loader.timeline(
                family: context.family,
                switcherSlot: configuration.slot.slot
            )
        }
    }

    @available(macOS 14.0, *)
    struct ZMeterProviderSwitcherWidget: Widget {
        static let kind = ZMeterWidgetKind.providerSwitcher
        static var displayName: String { widgetL("Provider Switcher", zh: "提供商切换") }
        static var widgetDescription: String {
            widgetL(
                "Cycle through active AI providers directly on your desktop.",
                zh: "在桌面直接点击切换查看各活跃 AI 提供商配额。"
            )
        }

        static let supportedWidgetFamilies: [WidgetFamily] = [.systemSmall, .systemMedium]

        var body: some WidgetConfiguration {
            AppIntentConfiguration(
                kind: Self.kind,
                intent: ProviderSwitcherConfigurationIntent.self,
                provider: ZMeterProviderSwitcherTimelineProvider()
            ) { entry in
                ZMeterProviderSwitcherWidgetEntryView(entry: entry)
            }
            .configurationDisplayName(Self.displayName)
            .description(Self.widgetDescription)
            .supportedFamilies(Self.supportedWidgetFamilies)
        }
    }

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
                        isMedium: family == .systemMedium,
                        slot: entry.switcherSlot
                    )
                } else {
                    ZMeterEmptyWidgetView(isCompact: family == .systemSmall)
                }
            }
            .statusColorPreferences(entry.snapshot?.displaySettings.statusColors ?? .default)
            .widgetURL(WidgetDeepLink.dashboardURL)
            .zmeterWidgetBackground()
        }
    }

    @available(macOS 14.0, *)
    struct ZMeterProviderSwitcherWidgetView: View {
        let snapshot: WidgetSnapshot
        let now: Date
        let isMedium: Bool
        var slot: WidgetProviderSwitcherSlot = .defaultSlot

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var colorSchemeContrast
        @Environment(\.statusColorPreferences) private var statusColorPreferences
        @Environment(\.widgetRenderingMode) private var renderingMode

        var body: some View {
            let selection = WidgetProviderSwitcherStore.shared.resolveSelection(from: snapshot, slot: slot)
            VStack(alignment: .leading, spacing: isMedium ? 10 : 8) {
                headerRow(selection: selection)

                if let selection {
                    if isMedium {
                        ZMeterSingleProviderView(
                            item: selection.item,
                            allQuotas: snapshot.quotas,
                            hidePersonalInfo: snapshot.displaySettings.hidePersonalInfo,
                            isStale: snapshot.isStale(now: now),
                            orientation: snapshot.displaySettings.quotaOrientation,
                            resetTimeDisplayStyle: snapshot.displaySettings.resetTimeDisplayStyle,
                            paceSchedule: snapshot.displaySettings.paceSchedule,
                            now: now,
                            layout: .medium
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
            let showChevrons = (selection?.total ?? 0) > 1
            return HStack(alignment: .center, spacing: isMedium ? 6 : 4) {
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

                if snapshot.isStale(now: now) {
                    ZMeterWidgetStaleBadge(
                        snapshot: snapshot,
                        now: now,
                        isFullColor: renderingMode.isFullColor,
                        colorScheme: colorScheme
                    )
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    if showChevrons {
                        switcherButton(
                            systemImage: "chevron.left",
                            step: -1,
                            label: widgetL("Previous provider", zh: "上一个提供商")
                        )
                        switcherButton(
                            systemImage: "chevron.right",
                            step: 1,
                            label: widgetL("Next provider", zh: "下一个提供商")
                        )
                    }
                    ZMeterWidgetRefreshButton()
                }
            }
        }

        private func switcherButton(systemImage: String, step: Int, label: String) -> some View {
            let isFullColor = renderingMode.isFullColor
            let fillOpacity: Double = isFullColor ? (colorScheme == .dark ? 0.10 : 0.06) : 0.14
            let strokeOpacity: Double = isFullColor ? 0.12 : 0.30
            return Button(intent: SwitchWidgetProviderIntent(step: step, slot: slot)) {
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

        private func metricColor(for quota: ProviderQuota, isWeekly: Bool) -> Color {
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

        private func smallProviderMetrics(
            quota: ProviderQuota,
            orientation: StatusBarQuotaOrientation
        ) -> some View {
            let sessionColor = metricColor(for: quota, isWeekly: false)
            let weeklyColor = metricColor(for: quota, isWeekly: true)
            let hidePersonalInfo = snapshot.displaySettings.hidePersonalInfo
            let displayTitle = PersonalInfoRedaction.displayTitle(
                for: quota,
                in: snapshot.quotas,
                hidePersonalInfo: hidePersonalInfo
            )
            let visiblePlan = PersonalInfoRedaction.visiblePlan(
                for: quota,
                hidePersonalInfo: hidePersonalInfo
            ) ?? ""
            let compactPlan = SharedPlanFormatter.compactLabel(visiblePlan)
            let identityText = compactPlan.isEmpty ? displayTitle : "\(displayTitle) · \(compactPlan)"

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
                    Text("\(primaryMetricLabel(for: quota)) \(formatted)")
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
                    Text("7d \(formatted)")
                        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(weeklyColor)
                        .zmeterWidgetAccentable()
                        .lineLimit(1)
                }
            }
        }

        private func primaryMetricLabel(for quota: ProviderQuota) -> String {
            switch quota.metrics.first?.label.lowercased() {
            case "daily":
                widgetL("Daily", zh: "每日")
            case "monthly":
                widgetL("Monthly", zh: "月度")
            default:
                L("5h")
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
                    .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                if selection.total > 1 {
                    Text("\(selection.index + 1)/\(selection.total)")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
#endif
