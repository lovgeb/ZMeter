import AppKit
import SwiftUI

/// Period-aware subscription cost/rental card, quick-add composer,
/// and interactive annual billing heatmap ledger.
struct SubscriptionSectionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let snapshot: UsageSnapshot
    let period: PeriodSnapshot

    private enum ComposerMode: Equatable {
        case quickAdd
        case ledgerAdd
        case ledgerEdit(originalAgentID: String, originalID: UUID)

        var isEditingExisting: Bool {
            if case .ledgerEdit = self { return true }
            return false
        }
    }

    private struct HeatmapYearCacheKey: Equatable {
        let year: Int
        let subscriptions: [String: [AgentSubscription]]
        let calendar: Calendar
    }

    private struct CachedHeatmapYear {
        let key: HeatmapYearCacheKey
        let model: SubscriptionHeatmapYear
    }

    // Debug hook: ZMETER_SUBS=1 opens the subscription card in heatmap edit mode.
    @State private var editingSubscriptions: Bool
    @State private var heatmapYear: Int
    @State private var selectedDayKey: String?
    @State private var cachedHeatmapYear: CachedHeatmapYear?
    @State private var showAllLedgerRows = false

    // Shared inline composer state (used by bottom quick-add and heatmap edit mode)
    @State private var composerMode: ComposerMode?
    @State private var draftAgentID: String = "claude"
    @State private var draftIsIncome: Bool = false
    @State private var draftAmount: String = ""
    @State private var draftCurrency: SubscriptionCurrency = .defaultForLocale
    @State private var draftCycle: BillingCycle = .monthly
    @State private var draftDateText: String = ""
    @State private var lastValidDraftDate: String?
    @State private var showComposerDatePicker = false
    @State private var showCustomAgentField = false
    @State private var customAgentInput = ""

    init(
        snapshot: UsageSnapshot,
        period: PeriodSnapshot,
        initialEditing: Bool = ProcessInfo.processInfo.environment["ZMETER_SUBS"] == "1",
        initialQuickAdd: Bool = false,
        initialDraftAgentID: String? = nil
    ) {
        self.snapshot = snapshot
        self.period = period
        _editingSubscriptions = State(initialValue: initialEditing)
        let cal = snapshot.calendar
        _heatmapYear = State(initialValue: cal.component(.year, from: period.calendarStartDate))
        if initialQuickAdd && !initialEditing {
            _composerMode = State(initialValue: .quickAdd)
            _draftAgentID = State(initialValue: initialDraftAgentID ?? "claude")
            let today = cal.startOfDay(for: snapshot.generatedAt)
            let pStart = cal.startOfDay(for: period.calendarStartDate)
            let pEnd = cal.startOfDay(for: period.calendarEndDate)
            let dateKey = SubscriptionFmt.dateKey(
                from: (today >= pStart && today <= pEnd) ? today : pStart,
                calendar: cal
            )
            _draftDateText = State(initialValue: dateKey)
            _lastValidDraftDate = State(initialValue: dateKey)
        }
    }

    private static let popularAgents = [
        "antigravity", "claude", "codex", "zcode", "cursor", "copilot",
        "kimi", "autoclaw", "deveco", "opencode", "hermes", "omp", "cline",
    ]

    private var periodHeaderLabel: String {
        DashboardView.formatPeriodRangeLabel(
            period,
            referenceDate: snapshot.generatedAt,
            calendar: snapshot.calendar,
            chinese: prefersChinese
        )
    }

    private var activePeriodYear: Int {
        snapshot.calendar.component(.year, from: period.calendarStartDate)
    }

    private func shortDay(_ key: String) -> String {
        DashboardView.formatDayKey(key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            cardHeader

            if editingSubscriptions {
                heatmapLedgerView
                    .onAppear {
                        refreshCachedHeatmapYear()
                    }
                    .onChange(of: heatmapYear) { _ in
                        refreshCachedHeatmapYear()
                    }
                    .onChange(of: store.subscriptions) { _ in
                        refreshCachedHeatmapYear()
                    }
                    .onChange(of: snapshot.calendar) { _ in
                        refreshCachedHeatmapYear()
                    }
                    .onExitCommand {
                        if composerMode != nil {
                            closeComposer()
                        } else {
                            exitEditing()
                        }
                    }
            } else {
                let activeEntries = SubscriptionFmt.activeEntries(
                    store.subscriptions,
                    in: period,
                    calendar: snapshot.calendar
                )
                let allocatedItems = activeEntries.flatMap(\.items)
                let periodTotal = SubscriptionFmt.periodTotal(for: allocatedItems)
                let dailyAvg = SubscriptionFmt.periodDailyAverage(
                    for: allocatedItems,
                    in: period,
                    calendar: snapshot.calendar
                )
                displayModeContent(
                    activeEntries: activeEntries,
                    allocatedItems: allocatedItems,
                    periodTotal: periodTotal,
                    dailyAvg: dailyAvg
                )
            }
        }
        .cardSurface()
    }

    // MARK: - Card Header

    private var cardHeader: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("SUBSCRIPTIONS"))
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundStyle(.secondary)
            Spacer()
            if !editingSubscriptions {
                Text(periodHeaderLabel)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if editingSubscriptions {
                Button {
                    let finish = { exitEditing() }
                    if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                        withAnimation(anim, finish)
                    } else {
                        finish()
                    }
                } label: {
                    Text(L("Done"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule().fill(Color.accentColor.opacity(0.92))
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    let start = { enterEditing() }
                    if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                        withAnimation(anim, start)
                    } else {
                        start()
                    }
                } label: {
                    Text(L("Edit"))
                        .font(ZType.microMedium)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 2.5, cornerRadius: 5, baseOpacity: 0.045))
            }
        }
    }

    static func partialCoverageText(
        for period: PeriodSnapshot,
        chinese: Bool = prefersChinese
    ) -> String? {
        guard period.hasPartialCostCoverage else { return nil }
        let unpriced = period.unpricedAgentCount
        if unpriced > 0 {
            return chinese
                ? "部分估算（\(unpriced) 个本地 Agent 无定价）"
                : "Partial (\(unpriced) local \(unpriced == 1 ? "agent" : "agents") unpriced)"
        }
        return L("Partial API pricing", chinese: chinese)
    }

    // MARK: - Display Mode + Bottom Quick-Add

    @ViewBuilder
    private func displayModeContent(
        activeEntries: [(key: String, items: [AllocatedSubscription])],
        allocatedItems: [AllocatedSubscription],
        periodTotal: String?,
        dailyAvg: String?
    ) -> some View {
        let partialNote = Self.partialCoverageText(for: period, chinese: prefersChinese)

        if store.subscriptions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if period.hasEstimatedCost {
                    MetricWell(horizontalPadding: 10, verticalPadding: 8, cornerRadius: 9) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(L("Est. API Value"))
                                    .font(ZType.microMedium)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if period.bucket.tokens > 0 {
                                    Text("\(Fmt.tokens(period.bucket.tokens)) \(L("tok"))")
                                        .font(ZType.micro.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Text(Fmt.usd(period.estimatedCostUSD))
                                .font(ZType.cardHero)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            if let partialNote {
                                Text(partialNote)
                                    .font(ZType.micro)
                                    .foregroundStyle(Color.secondary.opacity(0.85))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if composerMode == .quickAdd {
                    entryComposer(mode: .quickAdd)
                } else {
                    Button {
                        openQuickAdd(dateKey: defaultStartDateKey)
                    } label: {
                        HStack(alignment: .center, spacing: 7) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.accentColor)
                            Text(L("Set subscriptions per agent"))
                                .font(ZType.rowTitle)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 9, verticalPadding: 7, cornerRadius: 8, baseOpacity: 0.05))
                }
            }
        } else {
            if activeEntries.isEmpty {
                MetricWell(horizontalPadding: 11, verticalPadding: 10, cornerRadius: 9) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 9) {
                            ZStack {
                                Circle()
                                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                                    .frame(width: 24, height: 24)
                                Image(systemName: "creditcard")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(L("No subscriptions in this period"))
                                    .font(ZType.rowTitle)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(periodHeaderLabel)
                                    .font(ZType.micro.monospacedDigit())
                                    .foregroundStyle(Color.secondary.opacity(0.75))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if period.hasEstimatedCost {
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(Fmt.usd(period.estimatedCostUSD))
                                        .font(ZType.subStat)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(L("Est. API"))
                                        .font(ZType.micro)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        if let partialNote {
                            Text(partialNote)
                                .font(ZType.micro)
                                .foregroundStyle(Color.secondary.opacity(0.8))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                }
            } else {
                if let periodTotal {
                    let isNetIncome = SubscriptionFmt.isNetIncome(for: allocatedItems)
                    let roi = SubscriptionROI.evaluate(
                        items: allocatedItems,
                        estimatedAPIUSD: period.estimatedCostUSD
                    )
                    let subscribedPeriodTokens = activeEntries.reduce(0) {
                        $0 + (period.agentSegment(for: $1.key)?.tokens ?? 0)
                    }
                    let totalPlanCount = activeEntries.reduce(0) { $0 + $1.items.count }
                    let unusedPaidCount = activeEntries.filter {
                        (period.agentSegment(for: $0.key)?.tokens ?? 0) == 0
                            && SubscriptionFmt.hasPositiveNetCost(for: $0.items)
                    }.count
                    let agentLabel = prefersChinese
                        ? "\(activeEntries.count) 个 Agent"
                        : "\(activeEntries.count) \(activeEntries.count == 1 ? "agent" : "agents")"
                    let countLabel = totalPlanCount > activeEntries.count
                        ? (prefersChinese ? "\(agentLabel) · \(totalPlanCount) 项" : "\(agentLabel) · \(totalPlanCount) plans")
                        : agentLabel
                    let usageLabel = subscribedPeriodTokens > 0
                        ? "\(Fmt.tokens(subscribedPeriodTokens)) \(L("tok"))"
                        : L("No usage in period")

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            MetricWell(horizontalPadding: 9, verticalPadding: 7, cornerRadius: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(isNetIncome ? L("Net income") : L("Paid"))
                                        .font(ZType.microMedium)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text(periodTotal)
                                        .font(ZType.cardHero)
                                        .foregroundStyle(isNetIncome ? ZColor.positive(for: colorScheme) : Color.primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                    if period.period != .day, let dailyAvg {
                                        Text("\(L("Daily avg")) \(dailyAvg)")
                                            .font(ZType.micro.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.85)
                                    } else {
                                        Text(periodHeaderLabel)
                                            .font(ZType.micro.monospacedDigit())
                                            .foregroundStyle(Color.secondary.opacity(0.85))
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            MetricWell(horizontalPadding: 9, verticalPadding: 7, cornerRadius: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L("Est. API Value"))
                                        .font(ZType.microMedium)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text(period.hasEstimatedCost
                                         ? Fmt.usd(period.estimatedCostUSD)
                                         : (period.bucket.tokens > 0 ? "—" : "$0.00"))
                                        .font(ZType.cardHero)
                                        .foregroundStyle(period.hasEstimatedCost ? Color.primary : Color.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                    if let subtitle = roi.headerSubtitle(chinese: prefersChinese) {
                                        Text(subtitle.text)
                                            .font(ZType.microMedium.monospacedDigit())
                                            .foregroundStyle(subtitle.isPositive ? ZColor.positive(for: colorScheme) : Color.secondary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.82)
                                    } else if period.bucket.tokens > 0 {
                                        Text(L("No API pricing"))
                                            .font(ZType.micro)
                                            .foregroundStyle(Color.secondary.opacity(0.85))
                                            .lineLimit(1)
                                    } else {
                                        Text(L("No usage in period"))
                                            .font(ZType.micro)
                                            .foregroundStyle(Color.secondary.opacity(0.85))
                                            .lineLimit(1)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        HStack(alignment: .center, spacing: 6) {
                            Text("\(countLabel) · \(usageLabel)")
                                .font(ZType.micro.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if unusedPaidCount > 0 {
                                Text(prefersChinese
                                     ? "\(unusedPaidCount) 项\(L("unused"))"
                                     : "\(unusedPaidCount) \(L("unused"))")
                                    .font(ZType.microSemibold.monospacedDigit())
                                    .foregroundStyle(ZColor.warning(for: colorScheme).opacity(0.92))
                                    .lineLimit(1)
                                    .fixedSize()
                            } else if let partialNote {
                                Text(partialNote)
                                    .font(ZType.micro)
                                    .foregroundColor(.secondary.opacity(0.8))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.82)
                            }
                        }

                        if unusedPaidCount > 0, let partialNote {
                            Text(partialNote)
                                .font(ZType.micro)
                                .foregroundColor(.secondary.opacity(0.8))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    CardHairline()
                }

                VStack(spacing: 0) {
                    ForEach(Array(activeEntries.enumerated()), id: \.element.key) { groupIndex, entry in
                        let id = entry.key
                        let items = entry.items
                        let periodTokens = period.agentSegment(for: id)?.tokens ?? 0
                        let agentCostUSD = period.estimatedCostUSD(forAgent: id)

                        if groupIndex > 0 {
                            CardHairline(leadingInset: 26)
                                .padding(.vertical, 6)
                        }

                        Group {
                            if items.count > 1 {
                                subscriptionMultiGroup(
                                    id: id,
                                    items: items,
                                    periodTokens: periodTokens,
                                    agentCostUSD: agentCostUSD
                                )
                            } else if let allocated = items.first {
                                subscriptionSingleRow(
                                    id: id,
                                    item: allocated,
                                    periodTokens: periodTokens,
                                    agentCostUSD: agentCostUSD
                                )
                            }
                        }
                        .hoverRowHighlight()
                        .help(subscriptionTooltip(id: id, items: items, periodTokens: periodTokens, agentCostUSD: agentCostUSD))
                    }
                }
            }

            CardHairline()

            if composerMode == .quickAdd {
                entryComposer(mode: .quickAdd)
            } else {
                bottomQuickAddButton
            }
        }
    }

    private var bottomQuickAddButton: some View {
        Button {
            openQuickAdd(dateKey: defaultStartDateKey)
        } label: {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text(L("Add subscription / rental"))
                    .font(ZType.captionMedium)
                    .foregroundStyle(Color.primary.opacity(0.88))
                Spacer(minLength: 0)
                Text(L("Quick record"))
                    .font(ZType.micro)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverPillButtonStyle(horizontalPadding: 9, verticalPadding: 6, cornerRadius: 8, baseOpacity: 0.045))
    }

    // MARK: - Edit Mode: Annual Heatmap Ledger

    private var currentHeatmapCacheKey: HeatmapYearCacheKey {
        HeatmapYearCacheKey(
            year: heatmapYear,
            subscriptions: store.subscriptions,
            calendar: snapshot.calendar
        )
    }

    private func buildHeatmapYear(for key: HeatmapYearCacheKey) -> SubscriptionHeatmapYear {
        SubscriptionLedgerBuilder.buildYear(
            key.year,
            from: key.subscriptions,
            calendar: key.calendar,
            includeAgentSummaries: false
        )
    }

    private func refreshCachedHeatmapYear() {
        let key = currentHeatmapCacheKey
        if cachedHeatmapYear?.key == key {
            return
        }
        cachedHeatmapYear = CachedHeatmapYear(
            key: key,
            model: buildHeatmapYear(for: key)
        )
    }

    private var heatmapLedgerView: some View {
        let cacheKey = currentHeatmapCacheKey
        let model: SubscriptionHeatmapYear = {
            if let cached = cachedHeatmapYear, cached.key == cacheKey {
                return cached.model
            }
            return buildHeatmapYear(for: cacheKey)
        }()
        let activeDay = selectedDayKey.flatMap { model.dayByKey[$0] }
        let zeroText = SubscriptionFmt.amount(0, currency: .defaultForLocale)
        let expenseColor = SubscriptionHeatmapColor.expenseAccent(for: colorScheme)
        let rentalColor = SubscriptionHeatmapColor.rentalAccent(for: colorScheme)

        return VStack(alignment: .leading, spacing: 9) {
            // Year switcher + Red/Green legend
            HStack(alignment: .center, spacing: 6) {
                HStack(spacing: 4) {
                    Button {
                        shiftHeatmapYear(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 9.5, weight: .semibold))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 0, verticalPadding: 0, cornerRadius: 5, baseOpacity: 0.06))
                    .disabled(heatmapYear <= 2020)

                    Text(prefersChinese ? "\(String(model.year))年" : "\(String(model.year))")
                        .font(ZType.rowMetric)
                        .foregroundStyle(.primary)
                        .frame(minWidth: 42, alignment: .center)

                    Button {
                        shiftHeatmapYear(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 0, verticalPadding: 0, cornerRadius: 5, baseOpacity: 0.06))
                    .disabled(heatmapYear >= 2100)
                }

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    legendChip(color: expenseColor, label: L("Subscription"))
                    legendChip(color: rentalColor, label: L("Rental"))
                }
            }

            // Heatmap Grid Card (isolated hover state)
            SubscriptionHeatmapCardView(
                model: model,
                selectedDayKey: selectedDayKey,
                initialScrollDateKey: selectedDayKey ?? defaultScrollDateKey(for: model),
                onSelectDay: { day in
                    let select = {
                        if selectedDayKey == day.dateKey {
                            selectedDayKey = nil
                        } else {
                            selectedDayKey = day.dateKey
                        }
                    }
                    if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                        withAnimation(anim, select)
                    } else {
                        select()
                    }
                }
            )

            // Bottom Cost Totals Footer (热力图底部显示费用总计)
            MetricWell(horizontalPadding: 10, verticalPadding: 8, cornerRadius: 9) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .top, spacing: 8) {
                        totalColumn(
                            title: L("Subscription expense"),
                            value: model.expenseTotal ?? zeroText,
                            color: model.expenseTotal == nil ? .secondary : expenseColor
                        )
                        Rectangle()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07))
                            .frame(width: 0.5, height: 26)
                        totalColumn(
                            title: L("Rental income"),
                            value: model.rentalTotal ?? zeroText,
                            color: model.rentalTotal == nil ? .secondary : rentalColor
                        )
                        Rectangle()
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.07))
                            .frame(width: 0.5, height: 26)
                        totalColumn(
                            title: L("Total cost"),
                            value: model.netTotal ?? zeroText,
                            color: model.isNetIncome ? rentalColor : .primary
                        )
                    }

                    CardHairline()

                    HStack(alignment: .center, spacing: 6) {
                        Text(prefersChinese
                             ? "\(model.expenseCount) 笔订阅 · \(model.rentalCount) 笔出租"
                             : "\(model.expenseCount) sub · \(model.rentalCount) rental")
                            .font(ZType.micro.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        if !model.entries.isEmpty || !model.undatedEntries.isEmpty {
                            Button {
                                let toggle = { showAllLedgerRows.toggle() }
                                if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                                    withAnimation(anim, toggle)
                                } else {
                                    toggle()
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(showAllLedgerRows ? L("Hide records") : L("All records"))
                                        .font(ZType.microMedium)
                                    Image(systemName: showAllLedgerRows ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 7.5, weight: .bold))
                                }
                                .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(HoverPillButtonStyle(horizontalPadding: 6, verticalPadding: 2, cornerRadius: 4, baseOpacity: 0.06))
                        }
                    }
                }
            }

            // Selected Day Detail Drawer
            if let activeDay {
                selectedDayDrawer(activeDay, expenseColor: expenseColor, rentalColor: rentalColor)
            }

            // Optional All-Records / Undated List
            if showAllLedgerRows {
                allRecordsDrawer(model: model, expenseColor: expenseColor, rentalColor: rentalColor)
            } else if !model.undatedEntries.isEmpty && activeDay == nil {
                HStack(spacing: 6) {
                    Text(prefersChinese
                         ? "另有 \(model.undatedEntries.count) 笔未设日期常驻订阅"
                         : "\(model.undatedEntries.count) undated evergreen entries")
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("View")) {
                        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                            withAnimation(anim) { showAllLedgerRows = true }
                        } else {
                            showAllLedgerRows = true
                        }
                    }
                    .font(ZType.microMedium)
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 2)
            }

            // Inline Add/Edit Composer or Bottom Action Strip
            if let composerMode {
                entryComposer(mode: composerMode)
            } else {
                HStack(alignment: .center, spacing: 6) {
                    Button {
                        openLedgerAdd(dateKey: selectedDayKey ?? defaultDateForHeatmapYear)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 11))
                            Text(L("Add entry"))
                                .font(ZType.microSemibold)
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 4, cornerRadius: 6, baseOpacity: 0.08))

                    Spacer(minLength: 4)

                    if !store.subscriptions.isEmpty {
                        Button {
                            if let url = SubscriptionLedgerExporter.saveImage(
                                year: model.year,
                                subscriptions: store.subscriptions,
                                calendar: snapshot.calendar
                            ) {
                                store.notifyExported(url: url)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "photo")
                                    .font(.system(size: 9.5))
                                Text(L("Export image"))
                                    .font(ZType.microMedium)
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(HoverPillButtonStyle(horizontalPadding: 6, verticalPadding: 4, cornerRadius: 6, baseOpacity: 0.05))

                        Button {
                            if let url = SubscriptionLedgerExporter.saveCSV(
                                year: model.year,
                                subscriptions: store.subscriptions,
                                calendar: snapshot.calendar
                            ) {
                                store.notifyExported(url: url)
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "tablecells")
                                    .font(.system(size: 9.5))
                                Text(L("Export table"))
                                    .font(ZType.microMedium)
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(HoverPillButtonStyle(horizontalPadding: 6, verticalPadding: 4, cornerRadius: 6, baseOpacity: 0.05))
                    }
                }
            }
        }
    }

    private func legendChip(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
        }
    }

    private func totalColumn(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(ZType.subStat)
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selectedDayDrawer(
        _ day: SubscriptionHeatmapDay,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        MetricWell(horizontalPadding: 9, verticalPadding: 8, cornerRadius: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text(day.dateKey)
                        .font(ZType.captionSemibold.monospacedDigit())
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    Button {
                        openLedgerAdd(dateKey: day.dateKey)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 10))
                            Text(prefersChinese ? "在 \(shortDay(day.dateKey)) 记一笔" : "Add on \(shortDay(day.dateKey))")
                                .font(ZType.microMedium)
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 5, verticalPadding: 2, cornerRadius: 4, baseOpacity: 0.06))

                    Button {
                        selectedDayKey = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                }

                if day.entries.isEmpty {
                    Text(L("No entries on this day"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 5) {
                        ForEach(day.entries) { entry in
                            ledgerEntryRow(entry, showDate: false, expenseColor: expenseColor, rentalColor: rentalColor)
                        }
                    }
                }
            }
        }
    }

    private func allRecordsDrawer(
        model: SubscriptionHeatmapYear,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        MetricWell(horizontalPadding: 9, verticalPadding: 8, cornerRadius: 9) {
            VStack(alignment: .leading, spacing: 6) {
                if !model.entries.isEmpty {
                    Text(prefersChinese ? "\(model.year) 年明细 (\(model.entries.count))" : "\(model.year) Entries (\(model.entries.count))")
                        .font(ZType.microSemibold)
                        .foregroundStyle(.secondary)
                    VStack(spacing: 5) {
                        ForEach(model.entries) { entry in
                            ledgerEntryRow(entry, showDate: true, expenseColor: expenseColor, rentalColor: rentalColor)
                        }
                    }
                }

                if !model.undatedEntries.isEmpty {
                    if !model.entries.isEmpty {
                        CardHairline()
                    }
                    Text("\(L("Undated")) (\(model.undatedEntries.count))")
                        .font(ZType.microSemibold)
                        .foregroundStyle(.secondary)
                    VStack(spacing: 5) {
                        ForEach(model.undatedEntries) { entry in
                            ledgerEntryRow(entry, showDate: true, expenseColor: expenseColor, rentalColor: rentalColor)
                        }
                    }
                }
            }
        }
    }

    private func ledgerEntryRow(
        _ entry: SubscriptionLedgerEntry,
        showDate: Bool,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        let sub = entry.subscription
        let badgeColor = sub.isIncome ? rentalColor : expenseColor

        return HStack(alignment: .center, spacing: 6) {
            AgentIconView(
                clientID: entry.agentID,
                size: 14,
                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
            )

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(AgentStyle.displayName(for: entry.agentID))
                        .font(ZType.captionSemibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(sub.isIncome ? L("Rental") : L("Subscription"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 0.5)
                        .background(Capsule().fill(badgeColor.opacity(colorScheme == .dark ? 0.18 : 0.11)))
                }
                if showDate {
                    Text(entry.dateKey ?? L("Undated"))
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            Text(sub.formatted)
                .font(ZType.captionSemibold.monospacedDigit())
                .foregroundStyle(badgeColor)
                .lineLimit(1)

            Button {
                openLedgerEdit(entry)
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Edit"))

            Button {
                deleteLedgerEntry(entry)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.secondary.opacity(0.78))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Remove"))
        }
    }

    // MARK: - Shared Inline Entry Composer

    struct ComposerValidation: Equatable {
        enum Issue: Equatable {
            case invalidDate
            case invalidAmount
            case missingCustomAgent

            var localizationKey: String {
                switch self {
                case .invalidDate: return "Invalid date"
                case .invalidAmount: return "Invalid amount"
                case .missingCustomAgent: return "Enter agent name"
                }
            }
        }

        let resolvedAgentID: String
        let parsedAmount: Double?
        let parsedDate: String?
        let isDateInvalid: Bool
        let isAmountInvalid: Bool
        let isCustomAgentMissing: Bool

        var canSave: Bool {
            parsedAmount != nil && !isDateInvalid && !resolvedAgentID.isEmpty
        }

        var primaryIssue: Issue? {
            if isDateInvalid { return .invalidDate }
            if isAmountInvalid { return .invalidAmount }
            if isCustomAgentMissing { return .missingCustomAgent }
            return nil
        }
    }

    static func resolvedComposerAgentID(
        draftAgentID: String,
        showCustomAgentField: Bool,
        customAgentInput: String
    ) -> String {
        let raw = showCustomAgentField ? customAgentInput : draftAgentID
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func validateComposer(
        draftAgentID: String,
        showCustomAgentField: Bool,
        customAgentInput: String,
        draftAmount: String,
        draftDateText: String,
        calendar: Calendar = .current
    ) -> ComposerValidation {
        let resolvedAgentID = resolvedComposerAgentID(
            draftAgentID: draftAgentID,
            showCustomAgentField: showCustomAgentField,
            customAgentInput: customAgentInput
        )
        let trimmedDate = draftDateText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedDate = trimmedDate.isEmpty ? nil : SubscriptionFmt.parseDateKey(trimmedDate, calendar: calendar)
        let isDateInvalid = !trimmedDate.isEmpty && parsedDate == nil

        let trimmedAmount = draftAmount.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedAmount = SubscriptionFmt.parseAmount(draftAmount)
        let isAmountInvalid = !trimmedAmount.isEmpty && parsedAmount == nil
        let isCustomAgentMissing = showCustomAgentField && resolvedAgentID.isEmpty

        return ComposerValidation(
            resolvedAgentID: resolvedAgentID,
            parsedAmount: parsedAmount,
            parsedDate: parsedDate,
            isDateInvalid: isDateInvalid,
            isAmountInvalid: isAmountInvalid,
            isCustomAgentMissing: isCustomAgentMissing
        )
    }

    private func entryComposer(mode: ComposerMode) -> some View {
        let validation = Self.validateComposer(
            draftAgentID: draftAgentID,
            showCustomAgentField: showCustomAgentField,
            customAgentInput: customAgentInput,
            draftAmount: draftAmount,
            draftDateText: draftDateText,
            calendar: snapshot.calendar
        )
        let isDateInvalid = validation.isDateInvalid
        let isAmountInvalid = validation.isAmountInvalid
        let canSave = validation.canSave
        let agentChoices = availableAgentChoices()

        let agentMenuItems: [NativeMenuItem] = agentChoices.map { agentID in
            NativeMenuItem(
                title: AgentStyle.displayName(for: agentID),
                isSelected: !showCustomAgentField && draftAgentID == agentID
            ) {
                showCustomAgentField = false
                draftAgentID = agentID
            }
        } + [
            .separator,
            NativeMenuItem(
                title: L("Custom agent…"),
                isSelected: showCustomAgentField
            ) {
                customAgentInput = ""
                showCustomAgentField = true
            },
        ]

        let cycleMenuItems: [NativeMenuItem] = BillingCycle.allCases.map { cycle in
            NativeMenuItem(
                title: "\(cycle.label) (\(cycle.shortUnit))",
                isSelected: draftCycle == cycle
            ) {
                draftCycle = cycle
            }
        }

        return MetricWell(horizontalPadding: 9, verticalPadding: 9, cornerRadius: 9) {
            VStack(alignment: .leading, spacing: 7) {
                // Row 1: Type toggle (订阅 vs 出租) + Agent selector
                HStack(alignment: .center, spacing: 6) {
                    CapsuleSegmentedToggle(
                        leftTitle: L("Subscription"),
                        rightTitle: L("Rental"),
                        isRightSelected: $draftIsIncome
                    )
                    .fixedSize()

                    Spacer(minLength: 4)

                    NativeMenuPill(items: agentMenuItems) { hovering in
                        HStack(spacing: 5) {
                            AgentIconView(
                                clientID: draftAgentID,
                                size: 14,
                                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
                            )
                            Text(AgentStyle.displayName(for: draftAgentID))
                                .font(ZType.microSemibold)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 22)
                        .frame(maxWidth: 168)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.primary.opacity(
                                    hovering
                                        ? (colorScheme == .dark ? 0.13 : 0.09)
                                        : (colorScheme == .dark ? 0.08 : 0.055)
                                ))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09), lineWidth: 0.5)
                        )
                    }
                }

                if showCustomAgentField {
                    HStack(spacing: 6) {
                        TextField(L("Agent name"), text: $customAgentInput)
                            .textFieldStyle(.roundedBorder)
                            .font(ZType.caption)
                            .onSubmit { applyCustomAgentInput() }
                        Button(L("Apply")) {
                            applyCustomAgentInput()
                        }
                        .font(ZType.microMedium)
                        .controlSize(.small)
                        .disabled(customAgentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                // Row 2: Date + Amount/Currency/Cycle
                HStack(alignment: .center, spacing: 6) {
                    HStack(alignment: .center, spacing: 3) {
                        Button {
                            let toggle = { showComposerDatePicker.toggle() }
                            if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                                withAnimation(anim, toggle)
                            } else {
                                toggle()
                            }
                        } label: {
                            Image(systemName: "calendar")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(showComposerDatePicker ? Color.accentColor : Color.secondary)
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("Pick date"))

                        TextField("YYYY-MM-DD", text: draftDateBinding)
                            .textFieldStyle(.plain)
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundStyle(isDateInvalid ? ZColor.warning(for: colorScheme) : Color.primary)
                            .frame(width: 72, height: 22)
                            .help(L("Start date"))
                    }
                    .padding(.horizontal, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isDateInvalid
                                    ? ZColor.warning(for: colorScheme).opacity(0.65)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10),
                                lineWidth: 0.5
                            )
                    )

                    Spacer(minLength: 4)

                    HStack(alignment: .center, spacing: 2) {
                        Button {
                            draftCurrency = draftCurrency.toggled
                        } label: {
                            Text(draftCurrency.symbol)
                                .font(ZType.microSemibold)
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("Switch currency"))

                        TextField("0", text: draftAmountBinding)
                            .textFieldStyle(.plain)
                            .font(ZType.rowTitle.monospacedDigit())
                            .foregroundStyle(
                                isAmountInvalid
                                    ? ZColor.warning(for: colorScheme)
                                    : (draftIsIncome
                                        ? SubscriptionHeatmapColor.rentalAccent(for: colorScheme)
                                        : Color.primary)
                            )
                            .multilineTextAlignment(.trailing)
                            .frame(width: 54, height: 22)
                            .onSubmit {
                                if canSave { saveComposer(mode: mode) }
                            }

                        NativeMenuPill(items: cycleMenuItems) { hovering in
                            HStack(spacing: 3) {
                                Text(draftCycle.shortUnit)
                                    .font(ZType.microMedium)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 6.5, weight: .bold))
                                    .opacity(0.75)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 34, minHeight: 18, maxHeight: 18)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.primary.opacity(
                                        hovering
                                            ? (colorScheme == .dark ? 0.14 : 0.10)
                                            : (colorScheme == .dark ? 0.09 : 0.06)
                                    ))
                            )
                        }
                        .padding(.horizontal, 2)
                        .help(L("Cycle"))
                    }
                    .padding(.leading, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isAmountInvalid
                                    ? ZColor.warning(for: colorScheme).opacity(0.65)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10),
                                lineWidth: 0.5
                            )
                    )
                }

                if showComposerDatePicker {
                    DatePicker(
                        "",
                        selection: composerGraphicalDateBinding,
                        displayedComponents: .date
                    )
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .padding(.top, 2)
                }

                // Row 3: Cancel + Save
                HStack(alignment: .center, spacing: 6) {
                    if let issue = validation.primaryIssue {
                        Text(L(issue.localizationKey))
                            .font(ZType.micro)
                            .foregroundStyle(ZColor.warning(for: colorScheme))
                    } else {
                        Text(mode.isEditingExisting ? L("Update entry") : L("Record entry"))
                            .font(ZType.micro)
                            .foregroundStyle(Color.secondary.opacity(0.8))
                    }
                    Spacer(minLength: 4)
                    Button(L("Cancel")) {
                        closeComposer()
                    }
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 5, baseOpacity: 0.06))

                    Button {
                        saveComposer(mode: mode)
                    } label: {
                        Text(L("Save"))
                            .font(ZType.microSemibold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(Color.accentColor.opacity(canSave ? 0.94 : 0.35))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSave)
                }
            }
        }
        .background(KeyWindowActivator())
        .onExitCommand { closeComposer() }
    }

    // MARK: - Composer Bindings & Helpers

    private var draftDateBinding: Binding<String> {
        Binding(
            get: { draftDateText },
            set: { newValue in
                draftDateText = newValue
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    lastValidDraftDate = nil
                } else if let parsed = SubscriptionFmt.parseDateKey(trimmed, calendar: snapshot.calendar) {
                    lastValidDraftDate = parsed
                }
            }
        )
    }

    private var draftAmountBinding: Binding<String> {
        Binding(
            get: { draftAmount },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("-") || trimmed.hasPrefix("−") || trimmed.hasPrefix("－") {
                    draftIsIncome = true
                    draftAmount = String(trimmed.dropFirst())
                } else {
                    draftAmount = newValue
                }
            }
        )
    }

    private var composerGraphicalDateBinding: Binding<Date> {
        Binding(
            get: {
                if let key = SubscriptionFmt.parseDateKey(draftDateText, calendar: snapshot.calendar)
                    ?? lastValidDraftDate,
                   let date = SubscriptionFmt.date(from: key, calendar: snapshot.calendar) {
                    return date
                }
                return snapshot.generatedAt
            },
            set: { newDate in
                let key = SubscriptionFmt.dateKey(from: newDate, calendar: snapshot.calendar)
                draftDateText = key
                lastValidDraftDate = key
                showComposerDatePicker = false
            }
        )
    }

    private var defaultStartDateKey: String {
        let cal = snapshot.calendar
        let today = cal.startOfDay(for: snapshot.generatedAt)
        let pStart = cal.startOfDay(for: period.calendarStartDate)
        let pEnd = cal.startOfDay(for: period.calendarEndDate)
        if today >= pStart && today <= pEnd {
            return SubscriptionFmt.dateKey(from: today, calendar: cal)
        }
        return SubscriptionFmt.dateKey(from: pStart, calendar: cal)
    }

    private var defaultDateForHeatmapYear: String {
        let cal = snapshot.calendar
        let todayYear = cal.component(.year, from: snapshot.generatedAt)
        if heatmapYear == todayYear {
            return SubscriptionFmt.dateKey(from: snapshot.generatedAt, calendar: cal)
        }
        return String(format: "%04d-01-01", heatmapYear)
    }

    private func defaultScrollDateKey(for model: SubscriptionHeatmapYear) -> String {
        let cal = snapshot.calendar
        let todayYear = cal.component(.year, from: snapshot.generatedAt)
        if model.year == todayYear {
            return SubscriptionFmt.dateKey(from: snapshot.generatedAt, calendar: cal)
        }
        return model.entries.first?.dateKey ?? String(format: "%04d-12-31", model.year)
    }

    private func availableAgentChoices() -> [String] {
        var ordered: [String] = []
        var seen: Set<String> = []
        func appendIfNew(_ rawID: String) {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty, seen.insert(id).inserted else { return }
            ordered.append(id)
        }

        appendIfNew(draftAgentID)
        for id in store.subscriptions.keys.sorted() { appendIfNew(id) }
        for agent in snapshot.agents where store.isAgentInstalled(agent.id) { appendIfNew(agent.id) }
        for agent in store.liveAgents where store.isAgentInstalled(agent.id) { appendIfNew(agent.id) }
        for id in Self.extraAgentSuggestions(excluding: seen, inventory: store.installedAgentInventory) {
            appendIfNew(id)
        }
        for id in Self.popularAgents { appendIfNew(id) }
        return ordered
    }

    private func preferredDefaultAgent() -> String {
        if let firstActive = snapshot.agents.first(where: { store.isAgentInstalled($0.id) })?.id {
            return firstActive
        }
        if let firstSub = store.subscriptions.keys.sorted().first {
            return firstSub
        }
        return "claude"
    }

    private func openQuickAdd(dateKey: String) {
        prepareComposer(
            mode: .quickAdd,
            agentID: preferredDefaultAgent(),
            isIncome: false,
            amount: "",
            currency: .defaultForLocale,
            cycle: .monthly,
            dateKey: dateKey
        )
    }

    private func openLedgerAdd(dateKey: String) {
        prepareComposer(
            mode: .ledgerAdd,
            agentID: preferredDefaultAgent(),
            isIncome: false,
            amount: "",
            currency: .defaultForLocale,
            cycle: .monthly,
            dateKey: dateKey
        )
    }

    private func openLedgerEdit(_ entry: SubscriptionLedgerEntry) {
        prepareComposer(
            mode: .ledgerEdit(originalAgentID: entry.agentID, originalID: entry.id),
            agentID: entry.agentID,
            isIncome: entry.subscription.isIncome,
            amount: SubscriptionFmt.plainNumber(abs(entry.subscription.amount)),
            currency: entry.subscription.currency,
            cycle: entry.subscription.cycle,
            dateKey: entry.dateKey
        )
    }

    private func prepareComposer(
        mode: ComposerMode,
        agentID: String,
        isIncome: Bool,
        amount: String,
        currency: SubscriptionCurrency,
        cycle: BillingCycle,
        dateKey: String?
    ) {
        draftAgentID = agentID
        draftIsIncome = isIncome
        draftAmount = amount
        draftCurrency = currency
        draftCycle = cycle
        draftDateText = dateKey ?? ""
        lastValidDraftDate = dateKey
        showComposerDatePicker = false
        showCustomAgentField = false
        customAgentInput = ""
        let show = { composerMode = mode }
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim, show)
        } else {
            show()
        }
    }

    private func closeComposer() {
        let hide = {
            composerMode = nil
            showComposerDatePicker = false
            showCustomAgentField = false
            customAgentInput = ""
        }
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim, hide)
        } else {
            hide()
        }
    }

    private func applyCustomAgentInput() {
        let normalized = customAgentInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        draftAgentID = normalized
        customAgentInput = ""
        showCustomAgentField = false
    }

    private func saveComposer(mode: ComposerMode) {
        let validation = Self.validateComposer(
            draftAgentID: draftAgentID,
            showCustomAgentField: showCustomAgentField,
            customAgentInput: customAgentInput,
            draftAmount: draftAmount,
            draftDateText: draftDateText,
            calendar: snapshot.calendar
        )
        guard validation.canSave,
              let rawValue = validation.parsedAmount else { return }

        let resolvedDate = validation.parsedDate
        let signedAmount = draftIsIncome ? -abs(rawValue) : abs(rawValue)
        let agentID = validation.resolvedAgentID

        switch mode {
        case .quickAdd, .ledgerAdd:
            let item = AgentSubscription(
                amount: signedAmount,
                currency: draftCurrency,
                cycle: draftCycle,
                startDate: resolvedDate
            )
            store.addSubscription(item, for: agentID)
        case .ledgerEdit(let originalAgentID, let originalID):
            let item = AgentSubscription(
                id: originalID,
                amount: signedAmount,
                currency: draftCurrency,
                cycle: draftCycle,
                startDate: resolvedDate
            )
            store.updateSubscription(item, fromAgentID: originalAgentID, toAgentID: agentID)
        }

        if editingSubscriptions, let resolvedDate,
           let date = SubscriptionFmt.date(from: resolvedDate, calendar: snapshot.calendar) {
            heatmapYear = snapshot.calendar.component(.year, from: date)
            selectedDayKey = resolvedDate
        }
        if editingSubscriptions {
            refreshCachedHeatmapYear()
        } else {
            cachedHeatmapYear = nil
        }
        closeComposer()
    }

    private func deleteLedgerEntry(_ entry: SubscriptionLedgerEntry) {
        if case .ledgerEdit(_, let editingID) = composerMode, editingID == entry.id {
            closeComposer()
        }
        store.removeSubscription(id: entry.id, for: entry.agentID)
        if editingSubscriptions {
            refreshCachedHeatmapYear()
        } else {
            cachedHeatmapYear = nil
        }
    }

    private func enterEditing() {
        heatmapYear = activePeriodYear
        composerMode = nil
        showComposerDatePicker = false
        showCustomAgentField = false
        editingSubscriptions = true
        refreshCachedHeatmapYear()
    }

    private func exitEditing() {
        editingSubscriptions = false
        composerMode = nil
        showComposerDatePicker = false
        showCustomAgentField = false
        selectedDayKey = nil
        showAllLedgerRows = false
    }

    private func shiftHeatmapYear(by delta: Int) {
        let next = min(2100, max(2020, heatmapYear + delta))
        guard next != heatmapYear else { return }
        let update = {
            heatmapYear = next
            selectedDayKey = nil
            refreshCachedHeatmapYear()
        }
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim, update)
        } else {
            update()
        }
    }

    // MARK: - Display Rows & Tooltips

    private func subscriptionUsageSubtitle(
        periodTokens: Int,
        agentCostUSD: Double,
        hasPaidCost: Bool
    ) -> (text: String, color: Color) {
        if periodTokens > 0 {
            let tokenPart = "\(Fmt.tokens(periodTokens)) \(L("tok"))"
            if agentCostUSD > 0.0001 {
                return ("\(tokenPart) · \(L("Est. API")) \(Fmt.usd(agentCostUSD))", .secondary.opacity(0.88))
            }
            return (tokenPart, .secondary.opacity(0.88))
        }
        let color = hasPaidCost
            ? ZColor.warning(for: colorScheme).opacity(0.92)
            : .secondary.opacity(0.65)
        return (L("Unused in this period"), color)
    }

    private func subscriptionMetaLine(for sub: AgentSubscription, isProrated: Bool) -> String {
        let refYear = snapshot.calendar.component(.year, from: period.calendarStartDate)
        var parts: [String] = []
        if let dateText = sub.formattedStartDate(referenceYear: refYear, calendar: snapshot.calendar) {
            parts.append(dateText)
        }
        if isProrated {
            parts.append(sub.formatted)
        }
        if sub.isIncome {
            parts.append(L("Rental income"))
        }
        return parts.joined(separator: " · ")
    }

    private func subscriptionSingleRow(
        id: String,
        item: AllocatedSubscription,
        periodTokens: Int,
        agentCostUSD: Double
    ) -> some View {
        let sub = item.subscription
        let incomeColor = ZColor.positive(for: colorScheme)
        let usage = subscriptionUsageSubtitle(
            periodTokens: periodTokens,
            agentCostUSD: agentCostUSD,
            hasPaidCost: item.allocatedAmount >= 0.005
        )
        let allocatedText = SubscriptionFmt.amount(item.allocatedAmount, currency: sub.currency)
        let isProrated = abs(item.allocatedAmount - sub.amount) >= 0.01
        let metaLine = subscriptionMetaLine(for: sub, isProrated: isProrated)
        let rowROI = SubscriptionROI.evaluate(items: [item], estimatedAPIUSD: agentCostUSD)
        let roiDelta = rowROI.rowDeltaLabel(chinese: prefersChinese)

        return HStack(alignment: .center, spacing: 8) {
            AgentIconView(
                clientID: id,
                size: 18,
                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
            )
            VStack(alignment: .leading, spacing: 1.5) {
                Text(AgentStyle.displayName(for: id))
                    .font(ZType.rowTitleBold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(usage.text)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(usage.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 1) {
                Text(isProrated ? allocatedText : sub.formatted)
                    .font(ZType.rowMetric)
                    .foregroundStyle(item.allocatedAmount < -0.005 ? incomeColor : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let roiDelta {
                    Text(roiDelta.text)
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundColor(roiDelta.isPositive ? incomeColor : .secondary)
                        .lineLimit(1)
                } else if !metaLine.isEmpty {
                    Text(metaLine)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(sub.isIncome && !isProrated ? incomeColor.opacity(0.9) : Color.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func subscriptionMultiGroup(
        id: String,
        items: [AllocatedSubscription],
        periodTokens: Int,
        agentCostUSD: Double
    ) -> some View {
        let incomeColor = ZColor.positive(for: colorScheme)
        let isNetIncome = SubscriptionFmt.isNetIncome(for: items)
        let hasPaidCost = SubscriptionFmt.hasPositiveNetCost(for: items)
        let netPeriodTotal = SubscriptionFmt.periodTotal(for: items) ?? ""
        let slotCountLabel = prefersChinese ? "\(items.count) 项" : "\(items.count) plans"
        let usage = subscriptionUsageSubtitle(
            periodTokens: periodTokens,
            agentCostUSD: agentCostUSD,
            hasPaidCost: hasPaidCost
        )
        let groupROI = SubscriptionROI.evaluate(items: items, estimatedAPIUSD: agentCostUSD)
        let roiDelta = groupROI.rowDeltaLabel(chinese: prefersChinese)
        let refYear = snapshot.calendar.component(.year, from: period.calendarStartDate)

        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .center, spacing: 8) {
                AgentIconView(
                    clientID: id,
                    size: 18,
                    ringColor: Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
                )
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(alignment: .center, spacing: 5) {
                        Text(AgentStyle.displayName(for: id))
                            .font(ZType.rowTitleBold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(slotCountLabel)
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 0.5)
                            .background(
                                Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
                            )
                            .fixedSize()
                    }
                    Text(usage.text)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(usage.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(netPeriodTotal)
                        .font(ZType.rowMetric)
                        .foregroundStyle(isNetIncome ? incomeColor : Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    if isNetIncome {
                        Text(L("Net income"))
                            .font(ZType.microMedium)
                            .foregroundStyle(incomeColor.opacity(0.9))
                    } else if let roiDelta {
                        Text(roiDelta.text)
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundStyle(roiDelta.isPositive ? incomeColor : Color.secondary)
                            .lineLimit(1)
                    }
                }
            }

            HStack(alignment: .top, spacing: 8) {
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    .frame(width: 1.5)
                    .padding(.vertical, 2)
                    .frame(width: 18, alignment: .center)

                VStack(spacing: 3) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, allocated in
                        let sub = allocated.subscription
                        let allocText = SubscriptionFmt.amount(allocated.allocatedAmount, currency: sub.currency)
                        let isProrated = abs(allocated.allocatedAmount - sub.amount) >= 0.01

                        HStack(alignment: .center, spacing: 5) {
                            Text("#\(index + 1)")
                                .font(ZType.microMedium.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                                )
                            if let dateText = sub.formattedStartDate(referenceYear: refYear, calendar: snapshot.calendar) {
                                Text(dateText)
                                    .font(ZType.micro.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if sub.isIncome {
                                Text(L("Rental income"))
                                    .font(ZType.microMedium)
                                    .foregroundStyle(incomeColor)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule().fill(Color.green.opacity(colorScheme == .dark ? 0.15 : 0.10))
                                    )
                            }
                            Spacer(minLength: 6)
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                if isProrated {
                                    Text(sub.formatted)
                                        .font(ZType.micro.monospacedDigit())
                                        .foregroundStyle(Color.secondary.opacity(0.85))
                                }
                                Text(isProrated ? allocText : sub.formatted)
                                    .font(ZType.captionMedium.monospacedDigit())
                                    .foregroundStyle(sub.isIncome ? incomeColor : Color.primary.opacity(0.76))
                            }
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func extraAgentSuggestions(
        excluding existing: Set<String>,
        inventory: InstalledAgentInventory?
    ) -> [String] {
        guard let inventory else {
            return popularAgents.filter { !existing.contains($0) }
        }
        let rankByID = Dictionary(uniqueKeysWithValues: popularAgents.enumerated().map { ($1, $0) })
        var candidates: [String] = []
        for id in InstalledAgentDetector.knownSpecs.keys.sorted() {
            guard !existing.contains(id), inventory.isInstalled(id) else { continue }
            if id == "mcode" && (existing.contains("micode") || inventory.isInstalled("micode")) {
                continue
            }
            candidates.append(id)
        }
        return candidates.sorted { lhs, rhs in
            let lRank = rankByID[lhs] ?? Int.max
            let rRank = rankByID[rhs] ?? Int.max
            if lRank != rRank { return lRank < rRank }
            return AgentStyle.displayName(for: lhs) < AgentStyle.displayName(for: rhs)
        }
    }

    private func subscriptionTooltip(
        id: String,
        items: [AllocatedSubscription],
        periodTokens: Int,
        agentCostUSD: Double
    ) -> String {
        var lines = [AgentStyle.displayName(for: id)]
        for (index, allocated) in items.enumerated() {
            let sub = allocated.subscription
            let allocText = SubscriptionFmt.amount(allocated.allocatedAmount, currency: sub.currency)
            var detail = sub.formatted
            if abs(allocated.allocatedAmount - sub.amount) >= 0.01 {
                detail += " (\(periodHeaderLabel): \(allocText))"
            }
            if let cov = sub.coverageRange(calendar: snapshot.calendar) {
                let startLabel = shortDay(SubscriptionFmt.dateKey(from: cov.start, calendar: snapshot.calendar))
                let endLabel = shortDay(SubscriptionFmt.dateKey(from: cov.end, calendar: snapshot.calendar))
                detail += cov.start == cov.end ? " [\(startLabel)]" : " [\(startLabel) – \(endLabel)]"
            }
            if sub.isIncome {
                detail += " · \(L("Rental income"))"
            }
            if items.count > 1 {
                lines.append("#\(index + 1): \(detail)")
            } else {
                lines.append(detail)
            }
        }
        if items.count > 1,
           let total = SubscriptionFmt.periodTotal(for: items) {
            lines.append("\(L("Period total")): \(total)")
        }
        if periodTokens > 0 {
            lines.append("\(Fmt.tokens(periodTokens)) \(L("tok"))")
        } else {
            lines.append(L("Unused in this period"))
        }
        if agentCostUSD > 0.0001 {
            let roi = SubscriptionROI.evaluate(items: items, estimatedAPIUSD: agentCostUSD)
            var apiLine = "\(L("Est. API Value")): \(Fmt.usd(agentCostUSD))"
            if let subtitle = roi.headerSubtitle(chinese: prefersChinese), roi.isPureUSDComparison {
                apiLine += " · \(subtitle.text)"
            }
            lines.append(apiLine)
        }
        return lines.joined(separator: "\n")
    }
}

/// Activates the accessory app and promotes the popover window to key so
/// TextFields inside edit mode accept keyboard input immediately.
private struct KeyWindowActivator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            view.window?.makeKey()
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct NativeMenuItem {
    let title: String
    let isSelected: Bool
    let isSeparator: Bool
    let action: () -> Void

    init(title: String, isSelected: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.isSeparator = false
        self.action = action
    }

    static var separator: NativeMenuItem {
        NativeMenuItem(separator: true)
    }

    private init(separator: Bool) {
        self.title = ""
        self.isSelected = false
        self.isSeparator = separator
        self.action = {}
    }
}

private final class NativeMenuActionTarget: NSObject {
    private let handler: () -> Void

    init(handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func invoke(_ sender: Any?) {
        handler()
    }
}

private final class NativeMenuAnchorBox {
    weak var view: NSView?
    var activeTargets: [NativeMenuActionTarget] = []

    func popUp(items: [NativeMenuItem]) {
        guard let view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        var targets: [NativeMenuActionTarget] = []
        for entry in items {
            if entry.isSeparator {
                menu.addItem(.separator())
                continue
            }
            let target = NativeMenuActionTarget(handler: entry.action)
            targets.append(target)
            let item = NSMenuItem(
                title: entry.title,
                action: #selector(NativeMenuActionTarget.invoke(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.state = entry.isSelected ? .on : .off
            menu.addItem(item)
        }
        activeTargets = targets
        let anchorPoint = NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 2 : -2)
        menu.popUp(positioning: nil, at: anchorPoint, in: view)
        activeTargets.removeAll()
    }
}

private struct NativeMenuAnchorOverlay: NSViewRepresentable {
    let anchorBox: NativeMenuAnchorBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        anchorBox.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchorBox.view = nsView
    }
}

/// Renders a pure-SwiftUI pill label (preserving image sizing & clipping)
/// while opening a native NSMenu on click.
private struct NativeMenuPill<Label: View>: View {
    let items: [NativeMenuItem]
    @ViewBuilder let label: (_ isHovering: Bool) -> Label

    @State private var hovering = false
    @State private var anchorBox = NativeMenuAnchorBox()

    var body: some View {
        Button {
            anchorBox.popUp(items: items)
        } label: {
            label(hovering)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(NativeMenuAnchorOverlay(anchorBox: anchorBox).allowsHitTesting(false))
        .onHover { inside in
            hovering = inside
        }
    }
}

private struct SubscriptionHeatmapCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    let model: SubscriptionHeatmapYear
    let selectedDayKey: String?
    let initialScrollDateKey: String
    let onSelectDay: (SubscriptionHeatmapDay) -> Void

    @State private var hoveredDay: SubscriptionHeatmapDay?

    var body: some View {
        let activeDay = selectedDayKey.flatMap { model.dayByKey[$0] }
        let inspectedDay = hoveredDay.flatMap { model.dayByKey[$0.dateKey] } ?? activeDay
        let expenseColor = SubscriptionHeatmapColor.expenseAccent(for: colorScheme)
        let rentalColor = SubscriptionHeatmapColor.rentalAccent(for: colorScheme)
        let heatmapShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        VStack(alignment: .leading, spacing: 7) {
            SubscriptionHeatmapGridView(
                model: model,
                selectedDateKey: selectedDayKey,
                scrollable: true,
                cellSize: 9.5,
                cellSpacing: 2.5,
                initialScrollDateKey: initialScrollDateKey,
                onHoverDay: { day in
                    hoveredDay = day
                },
                onSelectDay: onSelectDay
            )
            .equatable()

            CardHairline()

            heatmapReadoutStrip(day: inspectedDay, expenseColor: expenseColor, rentalColor: rentalColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            colorScheme == .dark
                ? Color.primary.opacity(0.055)
                : Color.white.opacity(0.92),
            in: heatmapShape
        )
        .overlay(
            heatmapShape.strokeBorder(
                Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.07),
                lineWidth: 0.5
            )
        )
        .onChange(of: model.year) { _ in
            hoveredDay = nil
        }
    }

    private func heatmapReadoutStrip(
        day: SubscriptionHeatmapDay?,
        expenseColor: Color,
        rentalColor: Color
    ) -> some View {
        HStack(spacing: 6) {
            if let day {
                Text(day.dateKey)
                    .font(ZType.microSemibold.monospacedDigit())
                    .foregroundStyle(.primary)
                if let exp = day.expenseTotal {
                    Text("\(L("Subscription")) \(exp)")
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(expenseColor)
                }
                if let rent = day.rentalTotal {
                    Text("\(L("Rental")) \(rent)")
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(rentalColor)
                }
                if !day.hasEntries {
                    Text(L("No entries"))
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(L("Click a cell to view or record"))
                    .font(ZType.micro)
                    .foregroundStyle(Color.secondary.opacity(0.85))
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .frame(height: 14)
    }
}
