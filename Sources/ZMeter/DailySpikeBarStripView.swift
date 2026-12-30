import SwiftUI
import ZMeterCore

/// Compact, clickable daily activity bar card inside the popover dashboard that lets
/// developers spot spend/token spikes and click any day bar to open the detached
/// Session Explorer pre-filtered to that date and sorted by highest estimated cost.
struct DailySpikeBarStripView: View {
    let days: [DayContribution]
    let onSelectDay: (DayContribution) -> Void
    let onOpenExplorer: () -> Void

    @State private var hoveredDay: DayContribution?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("DAILY ACTIVITY"))
                    .font(ZType.section)
                    .tracking(ZType.sectionTracking)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let hoveredDay {
                    Text("\(Fmt.shortDay(hoveredDay.date)) · \(Fmt.tokens(hoveredDay.totalTokens))")
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                } else {
                    Button(action: onOpenExplorer) {
                        HStack(spacing: 3) {
                            Text(L("Sessions"))
                                .font(ZType.microMedium)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .help(L("Open Session Explorer"))
                }
            }

            StackedBars(
                days: days,
                displayName: { AgentStyle.displayName(for: $0) },
                usesThemeColors: true,
                hoveredDayDate: hoveredDay?.date,
                dateLabel: { Fmt.shortDay($0, includeYear: true) },
                onHoverDay: { hoveredDay = $0 },
                onSelectDay: onSelectDay
            )
            .frame(height: 44)
        }
        .cardSurface(prominence: .quiet)
    }
}
