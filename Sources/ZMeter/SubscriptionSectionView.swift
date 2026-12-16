import AppKit
import SwiftUI

/// Period-aware subscription cost/rental card and inline quick-add composer
/// for the compact 368pt menu bar popover. Full annual heatmap bookkeeping
/// opens in the detached `SubscriptionLedgerWindowView`.
struct SubscriptionSectionView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let snapshot: UsageSnapshot
    let period: PeriodSnapshot
    var onOpenLedger: (() -> Void)? = nil

    @State private var showQuickAdd: Bool
    @State private var quickAddInitialAgentID: String?

    init(
        snapshot: UsageSnapshot,
        period: PeriodSnapshot,
        initialEditing: Bool = false,
        initialQuickAdd: Bool = false,
        initialDraftAgentID: String? = nil,
        onOpenLedger: (() -> Void)? = nil
    ) {
        self.snapshot = snapshot
        self.period = period
        self.onOpenLedger = onOpenLedger
        _ = initialEditing
        _showQuickAdd = State(initialValue: initialQuickAdd)
        _quickAddInitialAgentID = State(initialValue: initialDraftAgentID)
    }

    static let popularAgents = [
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

        VStack(alignment: .leading, spacing: 9) {
            cardHeader
            displayModeContent(
                activeEntries: activeEntries,
                allocatedItems: allocatedItems,
                periodTotal: periodTotal,
                dailyAvg: dailyAvg
            )
        }
        .cardSurface()
    }

    // MARK: - Card Header

    private var cardHeader: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(L("SUBSCRIPTIONS"))
                .font(ZType.section)
                .tracking(ZType.sectionTracking)
                .foregroundColor(.secondary)
            Text(periodHeaderLabel)
                .font(ZType.micro.monospacedDigit())
                .foregroundColor(.secondary.opacity(0.85))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                if let onOpenLedger {
                    onOpenLedger()
                } else {
                    store.openSubscriptionLedger(year: activePeriodYear)
                }
            } label: {
                Text(L("Open Ledger"))
                    .font(ZType.microMedium)
                    .foregroundColor(.primary.opacity(0.86))
            }
            .buttonStyle(HoverPillButtonStyle(horizontalPadding: 8, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.065))
            .help(L("Open annual subscription ledger window"))
            .accessibilityLabel(L("Open Ledger"))
        }
    }

    // MARK: - Display Mode + Bottom Quick-Add

    @ViewBuilder
    private func displayModeContent(
        activeEntries: [(key: String, items: [AllocatedSubscription])],
        allocatedItems: [AllocatedSubscription],
        periodTotal: String?,
        dailyAvg: String?
    ) -> some View {
        if store.subscriptions.isEmpty {
            if showQuickAdd {
                quickAddComposer
            } else {
                Button {
                    openQuickAdd()
                } label: {
                    HStack(alignment: .center, spacing: 7) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 13))
                            .foregroundColor(.accentColor)
                        Text(L("Set subscriptions per agent"))
                            .font(ZType.rowTitle)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverPillButtonStyle(horizontalPadding: 9, verticalPadding: 7, cornerRadius: 8, baseOpacity: 0.05))
            }
        } else {
            if activeEntries.isEmpty {
                MetricWell(horizontalPadding: 11, verticalPadding: 12, cornerRadius: 9) {
                    HStack(alignment: .center, spacing: 9) {
                        ZStack {
                            Circle()
                                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                                .frame(width: 24, height: 24)
                            Image(systemName: "creditcard")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(L("No subscriptions in this period"))
                                .font(ZType.rowTitle)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Text(periodHeaderLabel)
                                .font(ZType.micro.monospacedDigit())
                                .foregroundColor(.secondary.opacity(0.75))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
            } else {
                if let periodTotal {
                    let isNetIncome = SubscriptionFmt.isNetIncome(for: allocatedItems)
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

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(periodTotal)
                                .font(ZType.cardHero)
                                .foregroundColor(isNetIncome ? ZColor.positive(for: colorScheme) : .primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Spacer(minLength: 4)
                            if period.period != .day, let dailyAvg {
                                Text("\(L("Daily avg")) \(dailyAvg)")
                                    .font(ZType.microMedium.monospacedDigit())
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        HStack(alignment: .center, spacing: 6) {
                            Text("\(countLabel) · \(usageLabel)")
                                .font(ZType.micro.monospacedDigit())
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if unusedPaidCount > 0 {
                                Text(prefersChinese
                                     ? "\(unusedPaidCount) 项\(L("unused"))"
                                     : "\(unusedPaidCount) \(L("unused"))")
                                    .font(ZType.microSemibold.monospacedDigit())
                                    .foregroundColor(ZColor.warning(for: colorScheme).opacity(0.92))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                    }
                    CardHairline()
                }

                VStack(spacing: 0) {
                    ForEach(Array(activeEntries.enumerated()), id: \.element.key) { groupIndex, entry in
                        let id = entry.key
                        let items = entry.items
                        let periodTokens = period.agentSegment(for: id)?.tokens ?? 0

                        if groupIndex > 0 {
                            CardHairline(leadingInset: 26)
                                .padding(.vertical, 6)
                        }

                        Group {
                            if items.count > 1 {
                                subscriptionMultiGroup(
                                    id: id,
                                    items: items,
                                    periodTokens: periodTokens
                                )
                            } else if let allocated = items.first {
                                subscriptionSingleRow(
                                    id: id,
                                    item: allocated,
                                    periodTokens: periodTokens
                                )
                            }
                        }
                        .hoverRowHighlight()
                        .help(subscriptionTooltip(id: id, items: items, periodTokens: periodTokens))
                    }
                }
            }

            CardHairline()

            if showQuickAdd {
                quickAddComposer
            } else {
                bottomQuickAddButton
            }
        }
    }

    private var quickAddComposer: some View {
        SubscriptionEntryComposerView(
            mode: .quickAdd,
            calendar: snapshot.calendar,
            referenceDate: snapshot.generatedAt,
            initialAgentID: quickAddInitialAgentID ?? preferredDefaultAgent(),
            initialDateKey: defaultStartDateKey,
            onCancel: { closeQuickAdd() },
            onSaved: { _ in closeQuickAdd() }
        )
    }

    private var bottomQuickAddButton: some View {
        Button {
            openQuickAdd()
        } label: {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.accentColor)
                Text(L("Add subscription / rental"))
                    .font(ZType.captionMedium)
                    .foregroundColor(.primary.opacity(0.88))
                Spacer(minLength: 0)
                Text(L("Quick record"))
                    .font(ZType.micro)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverPillButtonStyle(horizontalPadding: 9, verticalPadding: 6, cornerRadius: 8, baseOpacity: 0.045))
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

    private func preferredDefaultAgent() -> String {
        if let firstActive = snapshot.agents.first(where: { store.isAgentInstalled($0.id) })?.id {
            return firstActive
        }
        if let firstSub = store.subscriptions.keys.sorted().first {
            return firstSub
        }
        return "claude"
    }

    private func openQuickAdd() {
        quickAddInitialAgentID = preferredDefaultAgent()
        let show = { showQuickAdd = true }
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim, show)
        } else {
            show()
        }
    }

    private func closeQuickAdd() {
        let hide = { showQuickAdd = false }
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim, hide)
        } else {
            hide()
        }
    }

    // MARK: - Display Rows & Tooltips

    private func subscriptionUsageSubtitle(
        periodTokens: Int,
        hasPaidCost: Bool
    ) -> (text: String, color: Color) {
        if periodTokens > 0 {
            return ("\(Fmt.tokens(periodTokens)) \(L("tok"))", .secondary.opacity(0.88))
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
        periodTokens: Int
    ) -> some View {
        let sub = item.subscription
        let incomeColor = ZColor.positive(for: colorScheme)
        let usage = subscriptionUsageSubtitle(
            periodTokens: periodTokens,
            hasPaidCost: item.allocatedAmount >= 0.005
        )
        let allocatedText = SubscriptionFmt.amount(item.allocatedAmount, currency: sub.currency)
        let isProrated = abs(item.allocatedAmount - sub.amount) >= 0.01
        let metaLine = subscriptionMetaLine(for: sub, isProrated: isProrated)

        return HStack(alignment: .center, spacing: 8) {
            AgentIconView(
                clientID: id,
                size: 18,
                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
            )
            VStack(alignment: .leading, spacing: 1.5) {
                Text(AgentStyle.displayName(for: id))
                    .font(ZType.rowTitleBold)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text(usage.text)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundColor(usage.color)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 1) {
                Text(isProrated ? allocatedText : sub.formatted)
                    .font(ZType.rowMetric)
                    .foregroundColor(item.allocatedAmount < -0.005 ? incomeColor : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if !metaLine.isEmpty {
                    Text(metaLine)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundColor(sub.isIncome && !isProrated ? incomeColor.opacity(0.9) : .secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func subscriptionMultiGroup(
        id: String,
        items: [AllocatedSubscription],
        periodTokens: Int
    ) -> some View {
        let incomeColor = ZColor.positive(for: colorScheme)
        let isNetIncome = SubscriptionFmt.isNetIncome(for: items)
        let hasPaidCost = SubscriptionFmt.hasPositiveNetCost(for: items)
        let netPeriodTotal = SubscriptionFmt.periodTotal(for: items) ?? ""
        let slotCountLabel = prefersChinese ? "\(items.count) 项" : "\(items.count) plans"
        let usage = subscriptionUsageSubtitle(
            periodTokens: periodTokens,
            hasPaidCost: hasPaidCost
        )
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
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text(slotCountLabel)
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 0.5)
                            .background(
                                Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
                            )
                            .fixedSize()
                    }
                    Text(usage.text)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundColor(usage.color)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(netPeriodTotal)
                        .font(ZType.rowMetric)
                        .foregroundColor(isNetIncome ? incomeColor : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    if isNetIncome {
                        Text(L("Net income"))
                            .font(ZType.microMedium)
                            .foregroundColor(incomeColor.opacity(0.9))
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
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                                )
                            if let dateText = sub.formattedStartDate(referenceYear: refYear, calendar: snapshot.calendar) {
                                Text(dateText)
                                    .font(ZType.micro.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                            if sub.isIncome {
                                Text(L("Rental income"))
                                    .font(ZType.microMedium)
                                    .foregroundColor(incomeColor)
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
                                        .foregroundColor(.secondary.opacity(0.85))
                                }
                                Text(isProrated ? allocText : sub.formatted)
                                    .font(ZType.captionMedium.monospacedDigit())
                                    .foregroundColor(sub.isIncome ? incomeColor : .primary.opacity(0.76))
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

    private func subscriptionTooltip(id: String, items: [AllocatedSubscription], periodTokens: Int) -> String {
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
        return lines.joined(separator: "\n")
    }
}

// MARK: - Shared Inline Entry Composer

enum SubscriptionEntryComposerMode: Hashable {
    case quickAdd
    case ledgerAdd
    case ledgerEdit(originalAgentID: String, originalID: UUID)

    var isEditingExisting: Bool {
        if case .ledgerEdit = self { return true }
        return false
    }
}

struct SubscriptionEntryComposerView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let mode: SubscriptionEntryComposerMode
    let calendar: Calendar
    let referenceDate: Date
    let onCancel: () -> Void
    let onSaved: (_ resolvedDate: String?) -> Void

    @State private var draftAgentID: String
    @State private var draftIsIncome: Bool
    @State private var draftAmount: String
    @State private var draftCurrency: SubscriptionCurrency
    @State private var draftCycle: BillingCycle
    @State private var draftDateText: String
    @State private var lastValidDraftDate: String?
    @State private var showComposerDatePicker = false
    @State private var showCustomAgentField = false
    @State private var customAgentInput = ""

    init(
        mode: SubscriptionEntryComposerMode,
        calendar: Calendar,
        referenceDate: Date,
        initialAgentID: String,
        initialIsIncome: Bool = false,
        initialAmount: String = "",
        initialCurrency: SubscriptionCurrency = .defaultForLocale,
        initialCycle: BillingCycle = .monthly,
        initialDateKey: String? = nil,
        onCancel: @escaping () -> Void,
        onSaved: @escaping (_ resolvedDate: String?) -> Void
    ) {
        self.mode = mode
        self.calendar = calendar
        self.referenceDate = referenceDate
        self.onCancel = onCancel
        self.onSaved = onSaved
        _draftAgentID = State(initialValue: initialAgentID)
        _draftIsIncome = State(initialValue: initialIsIncome)
        _draftAmount = State(initialValue: initialAmount)
        _draftCurrency = State(initialValue: initialCurrency)
        _draftCycle = State(initialValue: initialCycle)
        _draftDateText = State(initialValue: initialDateKey ?? "")
        _lastValidDraftDate = State(initialValue: initialDateKey)
    }

    var body: some View {
        let trimmedDate = draftDateText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedDate = trimmedDate.isEmpty ? nil : SubscriptionFmt.parseDateKey(trimmedDate, calendar: calendar)
        let isDateInvalid = !trimmedDate.isEmpty && parsedDate == nil
        let parsedAmount = SubscriptionFmt.parseAmount(draftAmount)
        let canSave = parsedAmount != nil && !isDateInvalid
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

        MetricWell(horizontalPadding: 9, verticalPadding: 9, cornerRadius: 9) {
            VStack(alignment: .leading, spacing: 7) {
                // Row 1: Type toggle (Subscription vs Rental) + Agent selector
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
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundColor(.secondary)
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
                                .foregroundColor(showComposerDatePicker ? .accentColor : .secondary)
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("Pick date"))

                        TextField("YYYY-MM-DD", text: draftDateBinding)
                            .textFieldStyle(.plain)
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundColor(isDateInvalid ? ZColor.warning(for: colorScheme) : .primary)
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
                                .foregroundColor(.secondary)
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("Switch currency"))

                        TextField("0", text: draftAmountBinding)
                            .textFieldStyle(.plain)
                            .font(ZType.rowTitle.monospacedDigit())
                            .foregroundColor(
                                draftIsIncome
                                    ? SubscriptionHeatmapColor.rentalAccent(for: colorScheme)
                                    : .primary
                            )
                            .multilineTextAlignment(.trailing)
                            .frame(width: 54, height: 22)
                            .onSubmit {
                                if canSave { saveComposer() }
                            }

                        NativeMenuPill(items: cycleMenuItems) { hovering in
                            HStack(spacing: 3) {
                                Text(draftCycle.shortUnit)
                                    .font(ZType.microMedium)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 6.5, weight: .bold))
                                    .opacity(0.75)
                            }
                            .foregroundColor(.secondary)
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
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10), lineWidth: 0.5)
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
                    if isDateInvalid {
                        Text(L("Invalid date"))
                            .font(ZType.micro)
                            .foregroundColor(ZColor.warning(for: colorScheme))
                    } else {
                        Text(mode.isEditingExisting ? L("Update entry") : L("Record entry"))
                            .font(ZType.micro)
                            .foregroundColor(.secondary.opacity(0.8))
                    }
                    Spacer(minLength: 4)
                    Button(L("Cancel")) {
                        onCancel()
                    }
                    .font(ZType.microMedium)
                    .foregroundColor(.secondary)
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 5, baseOpacity: 0.06))

                    Button {
                        saveComposer()
                    } label: {
                        Text(L("Save"))
                            .font(ZType.microSemibold)
                            .foregroundColor(.white)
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
        .onExitCommand { onCancel() }
    }

    private var draftDateBinding: Binding<String> {
        Binding(
            get: { draftDateText },
            set: { newValue in
                draftDateText = newValue
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    lastValidDraftDate = nil
                } else if let parsed = SubscriptionFmt.parseDateKey(trimmed, calendar: calendar) {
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
                if let key = SubscriptionFmt.parseDateKey(draftDateText, calendar: calendar)
                    ?? lastValidDraftDate,
                   let date = SubscriptionFmt.date(from: key, calendar: calendar) {
                    return date
                }
                return referenceDate
            },
            set: { newDate in
                let key = SubscriptionFmt.dateKey(from: newDate, calendar: calendar)
                draftDateText = key
                lastValidDraftDate = key
                showComposerDatePicker = false
            }
        )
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
        for agent in store.snapshot?.agents ?? [] where store.isAgentInstalled(agent.id) { appendIfNew(agent.id) }
        for agent in store.liveAgents where store.isAgentInstalled(agent.id) { appendIfNew(agent.id) }
        for id in SubscriptionSectionView.extraAgentSuggestions(excluding: seen, inventory: store.installedAgentInventory) {
            appendIfNew(id)
        }
        for id in SubscriptionSectionView.popularAgents { appendIfNew(id) }
        return ordered
    }

    private func applyCustomAgentInput() {
        let normalized = customAgentInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        draftAgentID = normalized
        customAgentInput = ""
        showCustomAgentField = false
    }

    private func saveComposer() {
        guard let rawValue = SubscriptionFmt.parseAmount(draftAmount) else { return }
        let trimmedDate = draftDateText.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDate: String? = trimmedDate.isEmpty
            ? nil
            : SubscriptionFmt.parseDateKey(trimmedDate, calendar: calendar)
        if !trimmedDate.isEmpty && resolvedDate == nil { return }

        let signedAmount = draftIsIncome ? -abs(rawValue) : abs(rawValue)
        let agentID = draftAgentID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !agentID.isEmpty else { return }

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

        onSaved(resolvedDate)
    }
}

/// Activates the accessory app and promotes the host window to key so
/// TextFields inside edit mode accept keyboard input immediately.
struct KeyWindowActivator: NSViewRepresentable {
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

struct NativeMenuItem {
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
struct NativeMenuPill<Label: View>: View {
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
