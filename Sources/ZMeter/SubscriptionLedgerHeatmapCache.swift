import Foundation
import SwiftUI
import ZMeterCore

/// Bounded, keyed cache for annual `SubscriptionHeatmapYear` models used by
/// `SubscriptionLedgerWindowView`. Keeps hover transitions, day selection, and
/// unrelated `Store` refreshes in O(1) time without rebuilding 365/366 days or
/// unused `agentSummaries`.
final class SubscriptionLedgerHeatmapCache {
    struct Key: Hashable {
        let year: Int
        let subscriptions: [String: [AgentSubscription]]
        let calendarIdentifier: Calendar.Identifier
        let timeZone: TimeZone
        let firstWeekday: Int
        let chinese: Bool
        let currencyContext: CurrencyDisplayContext

        init(
            year: Int,
            subscriptions: [String: [AgentSubscription]],
            calendar: Calendar,
            chinese: Bool,
            currencyContext: CurrencyDisplayContext = .usdFallback
        ) {
            self.year = year
            self.subscriptions = subscriptions
            calendarIdentifier = calendar.identifier
            timeZone = calendar.timeZone
            firstWeekday = calendar.firstWeekday
            self.chinese = chinese
            self.currencyContext = currencyContext
        }
    }

    typealias BuildHandler = (
        Int,
        [String: [AgentSubscription]],
        Calendar
    ) -> SubscriptionHeatmapYear

    typealias CurrencyBuildHandler = (
        Int,
        [String: [AgentSubscription]],
        Calendar,
        CurrencyDisplayContext
    ) -> SubscriptionHeatmapYear

    private let buildHandler: CurrencyBuildHandler
    private let cache: BoundedFIFOCache<Key, SubscriptionHeatmapYear>

    var maxEntries: Int {
        cache.maxEntries
    }

    var hitCount: Int {
        cache.hitCount
    }

    var missCount: Int {
        cache.missCount
    }

    var count: Int {
        cache.count
    }

    init(
        maxEntries: Int = 8,
        build: @escaping CurrencyBuildHandler = { year, subscriptions, calendar, currencyContext in
            SubscriptionLedgerBuilder.buildYear(
                year,
                from: subscriptions,
                calendar: calendar,
                includeAgentSummaries: false,
                currencyContext: currencyContext
            )
        }
    ) {
        cache = BoundedFIFOCache(maxEntries: maxEntries)
        buildHandler = build
    }

    convenience init(
        maxEntries: Int = 8,
        build: @escaping BuildHandler
    ) {
        self.init(maxEntries: maxEntries) { year, subscriptions, calendar, _ in
            build(year, subscriptions, calendar)
        }
    }

    func yearModel(
        year: Int,
        subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) -> SubscriptionHeatmapYear {
        let hasNonFiniteValue = hasNonFiniteSubscriptionAmount(subscriptions)
        return cache.value(
            bypassingCache: hasNonFiniteValue,
            key: {
                Key(
                    year: year,
                    subscriptions: subscriptions,
                    calendar: calendar,
                    chinese: chinese,
                    currencyContext: currencyContext
                )
            },
            compute: {
                buildHandler(year, subscriptions, calendar, currencyContext)
            }
        )
    }

    func invalidate() {
        cache.invalidate()
    }
}

/// Annual heatmap card with isolated hover state so cell hover transitions only
/// update the readout strip without invalidating `SubscriptionLedgerWindowView`
/// or re-diffing the equatable 53x7 `SubscriptionHeatmapGridView`.
struct SubscriptionLedgerHeatmapCardView: View {
    let model: SubscriptionHeatmapYear
    @Binding var selectedDayKey: String?
    let expenseColor: Color
    let rentalColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredDayKey: String?

    var body: some View {
        let activeDay = selectedDayKey.flatMap { model.dayByKey[$0] }
        let hoveredDay = hoveredDayKey.flatMap { model.dayByKey[$0] }
        let inspectedDay = hoveredDay ?? activeDay
        let weekCount = model.weeks.count
        let dayCount = model.dayByKey.count
        let spanLabel = prefersChinese
            ? "\(weekCount) 周 · \(dayCount) 天"
            : "\(weekCount) weeks · \(dayCount) days"

        VStack(alignment: .leading, spacing: 10) {
            SubscriptionHeatmapGridView(
                model: model,
                selectedDateKey: selectedDayKey,
                scrollable: false,
                cellSize: SubscriptionLedgerWindowView.heatmapCellSize,
                cellSpacing: SubscriptionLedgerWindowView.heatmapCellSpacing,
                onHoverDay: { day in
                    hoveredDayKey = day?.dateKey
                },
                onSelectDay: { day in
                    withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                        if selectedDayKey == day.dateKey {
                            selectedDayKey = nil
                        } else {
                            selectedDayKey = day.dateKey
                        }
                    }
                }
            )
            .equatable()
            .frame(maxWidth: .infinity, alignment: .center)

            CardHairline()

            HStack(spacing: 8) {
                readoutSummary(day: inspectedDay)
                Spacer(minLength: 8)
                Text(spanLabel)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(height: 16)
        }
        .cardSurface()
        .onChange(of: model.year) { _ in
            hoveredDayKey = nil
        }
        .onDisappear {
            hoveredDayKey = nil
        }
    }

    private func readoutSummary(day: SubscriptionHeatmapDay?) -> some View {
        HStack(spacing: 6) {
            if let day {
                if day.hasEntries {
                    Circle()
                        .fill(day.expenseCount > 0 ? expenseColor : rentalColor)
                        .frame(width: 6.5, height: 6.5)
                }
                Text(day.dateKey)
                    .font(ZType.captionSemibold.monospacedDigit())
                    .foregroundStyle(.primary)
                if let exp = day.expenseTotal {
                    Text("· \(L("Subscription")) \(exp)")
                        .font(ZType.captionMedium.monospacedDigit())
                        .foregroundStyle(expenseColor)
                }
                if let rent = day.rentalTotal {
                    Text("· \(L("Rental")) \(rent)")
                        .font(ZType.captionMedium.monospacedDigit())
                        .foregroundStyle(rentalColor)
                }
                if !day.hasEntries {
                    Text("· \(L("No entries"))")
                        .font(ZType.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(L("Click a cell to view or record"))
                    .font(ZType.caption)
                    .foregroundStyle(Color.secondary.opacity(0.85))
            }
        }
        .lineLimit(1)
    }
}

/// Leaf delete button for ledger rows with local hover state so pointer hover
/// transitions do not invalidate the parent window view or sibling rows.
struct SubscriptionLedgerDeleteButton: View {
    let criticalColor: Color
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button {
            isHovered = false
            action()
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(isHovered ? criticalColor : Color.secondary.opacity(0.78))
                .frame(width: 22, height: 22)
                .background(
                    isHovered
                        ? criticalColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                        : .clear,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibleIconButton(L("Remove"))
        .onHover { inside in
            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                isHovered = inside
            }
        }
    }
}
