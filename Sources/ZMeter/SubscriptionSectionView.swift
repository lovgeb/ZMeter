import AppKit
import SwiftUI
import ZMeterCore

/// Period-aware subscription cost/rental card and inline quick-add composer
/// for the compact 368pt menu bar popover. Full annual heatmap bookkeeping
/// opens in the detached `SubscriptionLedgerWindowView`.
struct SubscriptionSectionView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var subscriptionStore: SubscriptionStore
    @EnvironmentObject var usageStore: UsageStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    let snapshot: UsageSnapshot
    let period: PeriodSnapshot
    let periodSummary: PeriodSubscriptionSummary?
    var onOpenLedger: (() -> Void)?

    private let initialQuickAdd: Bool
    private let initialDraftAgentID: String?

    init(
        snapshot: UsageSnapshot,
        period: PeriodSnapshot,
        initialEditing: Bool = false,
        initialQuickAdd: Bool = false,
        initialDraftAgentID: String? = nil,
        periodSummary: PeriodSubscriptionSummary? = nil,
        onOpenLedger: (() -> Void)? = nil
    ) {
        self.snapshot = snapshot
        self.period = period
        self.periodSummary = periodSummary
        self.onOpenLedger = onOpenLedger
        _ = initialEditing
        self.initialQuickAdd = initialQuickAdd
        self.initialDraftAgentID = initialDraftAgentID
    }

    static let popularAgents = [
        "antigravity", "claude", "codex", "zcode", "cursor", "copilot",
        "kimi", "autoclaw", "deveco", "opencode", "hermes", "omp", "cline"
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

    var body: some View {
        let summary = periodSummary ?? store.periodSubscriptionSummary(
            for: period,
            referenceDate: snapshot.generatedAt,
            calendar: snapshot.calendar,
            chinese: prefersChinese
        )
        VStack(alignment: .leading, spacing: 9) {
            cardHeader
            displayModeContent(summary: summary)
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
            Text(periodHeaderLabel)
                .font(ZType.micro.monospacedDigit())
                .foregroundStyle(Color.secondary.opacity(0.85))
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
                    .foregroundStyle(Color.primary.opacity(0.86))
            }
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 8,
                verticalPadding: 3,
                cornerRadius: 999,
                baseOpacity: 0.065
            ))
            .help(L("Open annual subscription ledger window"))
            .accessibilityLabel(L("Open Ledger"))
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

    static func cacheSavingsSubline(
        for period: PeriodSnapshot,
        compact: Bool = false,
        currencyContext: CurrencyDisplayContext = .usdFallback,
        chinese: Bool = prefersChinese
    ) -> String? {
        CacheEfficiencyFormatter.subscriptionSavingsLine(
            for: period,
            compact: compact,
            currencyContext: currencyContext,
            chinese: chinese
        )
    }

    // MARK: - Display Mode + Bottom Quick-Add

    @ViewBuilder
    private func displayModeContent(
        summary: PeriodSubscriptionSummary
    ) -> some View {
        let activeEntries = summary.activeEntries
        let periodTotal = summary.periodTotal
        let dailyAvg = summary.dailyAvg
        let partialNote = Self.partialCoverageText(for: period, chinese: prefersChinese)
        let currencyContext = store.currencyDisplayContext
        let displayCurrency = currencyContext.currency
        let exchangeRates = currencyContext.exchangeRates
        let cacheSavingsLine = Self.cacheSavingsSubline(
            for: period,
            currencyContext: currencyContext,
            chinese: prefersChinese
        )
        let compactCacheSavingsLine = Self.cacheSavingsSubline(
            for: period,
            compact: true,
            currencyContext: currencyContext,
            chinese: prefersChinese
        )
        let periodBudget = SpendBudgetEvaluator.evaluatePeriod(
            period,
            settings: store.quotaSettings,
            referenceDate: snapshot.generatedAt,
            calendar: snapshot.calendar
        )

        if store.subscriptions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if period.hasEstimatedCost || period.hasPricedUsage {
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
                            Text(Fmt.currency(
                                period.estimatedCostUSD,
                                currency: displayCurrency,
                                exchangeRates: exchangeRates
                            ))
                            .font(ZType.cardHero)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            CacheSavingsSublineView(text: cacheSavingsLine)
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

                periodBudgetSection(periodBudget)

                standaloneCappedAgentsList(excluding: [])

                SubscriptionQuickAddFooterView(
                    snapshot: snapshot,
                    period: period,
                    isEmptyState: true,
                    initialQuickAdd: initialQuickAdd,
                    initialDraftAgentID: initialDraftAgentID
                )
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
                            if period.hasEstimatedCost || period.hasPricedUsage {
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(Fmt.currency(
                                        period.estimatedCostUSD,
                                        currency: displayCurrency,
                                        exchangeRates: exchangeRates
                                    ))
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
                        CacheSavingsSublineView(text: cacheSavingsLine)
                        if let partialNote {
                            Text(partialNote)
                                .font(ZType.micro)
                                .foregroundStyle(Color.secondary.opacity(0.8))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                }

                periodBudgetSection(periodBudget)

                standaloneCappedAgentsList(excluding: [])
            } else {
                if let periodTotal {
                    let isNetIncome = summary.isNetIncome
                    let roi = summary.roi
                    let subscribedPeriodTokens = Self.deduplicatedAttributedTokens(
                        for: activeEntries.map(\.key),
                        in: period
                    )
                    let totalPlanCount = activeEntries.reduce(0) { $0 + $1.items.count }
                    let unusedPaidCount = activeEntries.filter {
                        period.subscription(for: $0.key).bucket.tokens == 0
                            && SubscriptionFmt.hasPositiveNetCost(for: $0.items)
                    }.count
                    let agentLabel = prefersChinese
                        ? "\(activeEntries.count) 个 Agent"
                        : "\(activeEntries.count) \(activeEntries.count == 1 ? "agent" : "agents")"
                    let countLabel = totalPlanCount > activeEntries.count
                        ?
                        (prefersChinese ? "\(agentLabel) · \(totalPlanCount) 项" :
                            "\(agentLabel) · \(totalPlanCount) plans")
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
                                        .foregroundStyle(isNetIncome ? ZColor.positive(for: colorScheme) : Color
                                            .primary)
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
                                let hasPricedAPI = period.hasEstimatedCost || period.hasPricedUsage
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L("Est. API Value"))
                                        .font(ZType.microMedium)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Text(hasPricedAPI
                                        ? Fmt.currency(
                                            period.estimatedCostUSD,
                                            currency: displayCurrency,
                                            exchangeRates: exchangeRates
                                        )
                                        : (period.bucket.tokens > 0
                                            ? "—"
                                            : Fmt.amount(0, currency: displayCurrency)))
                                        .font(ZType.cardHero)
                                        .foregroundStyle(hasPricedAPI ? Color.primary : Color.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                    if let subtitle = roi.headerSubtitle(
                                        currency: displayCurrency,
                                        exchangeRates: exchangeRates,
                                        chinese: prefersChinese
                                    ) {
                                        Text(subtitle.text)
                                            .font(ZType.microMedium.monospacedDigit())
                                            .foregroundStyle(subtitle.isPositive ? ZColor
                                                .positive(for: colorScheme) : Color.secondary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.82)
                                    } else if period.hasPricedUsage {
                                        Text(L("Local $0 pricing"))
                                            .font(ZType.micro)
                                            .foregroundStyle(Color.secondary.opacity(0.85))
                                            .lineLimit(1)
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
                                    CacheSavingsSublineView(text: compactCacheSavingsLine, minimumScaleFactor: 0.8)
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
                                    .foregroundStyle(Color.secondary.opacity(0.8))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.82)
                            }
                        }

                        if unusedPaidCount > 0, let partialNote {
                            Text(partialNote)
                                .font(ZType.micro)
                                .foregroundStyle(Color.secondary.opacity(0.8))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }

                        if period.bucket.tokens > 0 {
                            attributionCoverageBar(
                                trackedTokens: subscribedPeriodTokens,
                                totalTokens: period.bucket.tokens
                            )
                        }

                        periodBudgetSection(periodBudget)
                    }
                    CardHairline()
                }

                VStack(spacing: 0) {
                    ForEach(Array(activeEntries.enumerated()), id: \.element.key) { groupIndex, entry in
                        let id = entry.key
                        let items = entry.items
                        let attributedUsage = period.subscription(for: id)
                        let agentCostUSD = attributedUsage.bucket.estimatedCostUSD > 0
                            ? attributedUsage.bucket.estimatedCostUSD
                            : period.estimatedCostUSD(forAgent: id)

                        if groupIndex > 0 {
                            CardHairline(leadingInset: 26)
                                .padding(.vertical, 6)
                        }

                        Group {
                            if items.count > 1 {
                                subscriptionMultiGroup(
                                    id: id,
                                    items: items,
                                    usage: attributedUsage,
                                    agentCostUSD: agentCostUSD
                                )
                            } else if let allocated = items.first {
                                subscriptionSingleRow(
                                    id: id,
                                    item: allocated,
                                    usage: attributedUsage,
                                    agentCostUSD: agentCostUSD
                                )
                            }
                        }
                        .hoverRowHighlight()
                        .help(subscriptionTooltip(
                            id: id,
                            items: items,
                            usage: attributedUsage,
                            agentCostUSD: agentCostUSD
                        ))
                    }
                }

                standaloneCappedAgentsList(excluding: activeEntries.map(\.key))
            }

            CardHairline()

            SubscriptionQuickAddFooterView(
                snapshot: snapshot,
                period: period,
                isEmptyState: false,
                initialQuickAdd: initialQuickAdd,
                initialDraftAgentID: initialDraftAgentID
            )
        }
    }

    struct ComposerValidation: Equatable {
        enum Issue: Equatable {
            case invalidDate
            case invalidAmount
            case missingCustomAgent

            var localizationKey: String {
                switch self {
                case .invalidDate: "Invalid date"
                case .invalidAmount: "Invalid amount"
                case .missingCustomAgent: "Enter agent name"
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

    // MARK: - Display Rows & Tooltips

    /// Sums attributed tokens across unique canonical provider keys so multiple
    /// subscriptions mapped to the same provider never double-count tokens.
    static func deduplicatedAttributedTokens(
        for subscriptionKeys: [String],
        in period: PeriodSnapshot
    ) -> Int {
        var seenCanonicalKeys = Set<String>()
        var total = 0
        for rawKey in subscriptionKeys {
            let canonical = SubscriptionAttribution.canonicalKey(for: rawKey)
            guard !canonical.isEmpty, seenCanonicalKeys.insert(canonical).inserted else { continue }
            total = total.addingSaturating(period.subscription(for: canonical).bucket.tokens)
        }
        return total
    }

    static func contributingAgentsSummary(
        for subscriptionID: String,
        usage: SubscriptionSourceUsage
    ) -> String? {
        guard usage.bucket.tokens > 0, !usage.agents.isEmpty else { return nil }
        if usage.agents.count > 1 {
            let names = usage.agents.map { AgentStyle.shortName(for: $0.model) }
            if names.count <= 3 {
                return names.joined(separator: ", ")
            }
            let head = names.prefix(2).joined(separator: ", ")
            return "\(head) +\(names.count - 2)"
        }
        if let onlyAgent = usage.agents.first?.model,
           onlyAgent.lowercased() != subscriptionID.lowercased()
        {
            return AgentStyle.shortName(for: onlyAgent)
        }
        return nil
    }

    @ViewBuilder
    private func attributionCoverageBar(trackedTokens: Int, totalTokens: Int) -> some View {
        let clampedTracked = min(max(0, trackedTokens), totalTokens)
        let untrackedTokens = max(0, totalTokens - clampedTracked)
        let ratio = totalTokens > 0 ? Double(clampedTracked) / Double(totalTokens) : 0
        let pct = Int((ratio * 100.0).rounded())
        let trackedCaption = prefersChinese
            ? "\(L("Tracked share")) · \(pct)%"
            : "\(L("Tracked share")) · \(pct)% \(L("covered"))"
        let untrackedCaption = "\(L("Untracked")) · \(Fmt.tokens(untrackedTokens)) \(L("tok"))"

        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                    if ratio > 0 {
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [Color.accentColor, ZColor.positive(for: colorScheme)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(4, geo.size.width * CGFloat(ratio)))
                    }
                }
            }
            .frame(height: 5)

            HStack(alignment: .center, spacing: 6) {
                Text(trackedCaption)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.88))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(untrackedCaption)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary.opacity(0.88))
                    .lineLimit(1)
            }
        }
        .padding(.top, 2)
    }

    private func subscriptionUsageSubtitle(
        subscriptionID: String,
        usage: SubscriptionSourceUsage,
        agentCostUSD: Double,
        hasPaidCost: Bool
    ) -> (text: String, color: Color) {
        let periodTokens = usage.bucket.tokens
        if periodTokens > 0 {
            var parts = ["\(Fmt.tokens(periodTokens)) \(L("tok"))"]
            if let agentSummary = Self.contributingAgentsSummary(for: subscriptionID, usage: usage) {
                parts.append(agentSummary)
            }
            if agentCostUSD > 0.0001 {
                let formattedAPI = Fmt.currency(
                    agentCostUSD,
                    currency: store.activeDisplayCurrency,
                    exchangeRates: store.exchangeRates
                )
                parts.append("\(L("Est. API")) \(formattedAPI)")
            }
            return (parts.joined(separator: " · "), .secondary.opacity(0.88))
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

    private func subscriptionRowHeader(
        _ config: SubscriptionRowHeaderConfig,
        @ViewBuilder trailingSubtitle: () -> some View
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            AgentIconView(
                clientID: config.clientID,
                size: 18,
                ringColor: Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.14)
            )
            VStack(alignment: .leading, spacing: 1.5) {
                if let badgeText = config.badgeText {
                    HStack(alignment: .center, spacing: 5) {
                        Text(AgentStyle.displayName(for: config.clientID))
                            .font(ZType.rowTitleBold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(badgeText)
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 0.5)
                            .background(
                                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                                in: Capsule()
                            )
                            .fixedSize()
                    }
                } else {
                    Text(AgentStyle.displayName(for: config.clientID))
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Text(config.usageText)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(config.usageColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.85)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: config.trailingSpacing) {
                Text(config.metricText)
                    .font(ZType.rowMetric)
                    .foregroundStyle(config.metricColor)
                    .lineLimit(1)
                    .minimumScaleFactor(config.metricMinScaleFactor)
                trailingSubtitle()
            }
        }
    }

    private func subscriptionSingleRow(
        id: String,
        item: AllocatedSubscription,
        usage: SubscriptionSourceUsage,
        agentCostUSD: Double
    ) -> some View {
        let sub = item.subscription
        let incomeColor = ZColor.positive(for: colorScheme)
        let usageLabel = subscriptionUsageSubtitle(
            subscriptionID: id,
            usage: usage,
            agentCostUSD: agentCostUSD,
            hasPaidCost: item.allocatedAmount >= 0.005
        )
        let allocatedText = SubscriptionFmt.amount(item.allocatedAmount, currency: sub.currency)
        let isProrated = abs(item.allocatedAmount - sub.amount) >= 0.01
        let metaLine = subscriptionMetaLine(for: sub, isProrated: isProrated)
        let rowROI = SubscriptionROI.evaluate(
            items: [item], estimatedAPIUSD: agentCostUSD, exchangeRates: store.exchangeRates
        )
        let roiDelta = rowROI.rowDeltaLabel(
            currency: store.activeDisplayCurrency, exchangeRates: store.exchangeRates, chinese: prefersChinese
        )
        let agentBudget = SpendBudgetEvaluator.evaluateAgent(id, in: period, settings: store.quotaSettings)

        return VStack(alignment: .leading, spacing: 0) {
            subscriptionRowHeader(
                SubscriptionRowHeaderConfig(
                    clientID: id,
                    badgeText: nil,
                    usageText: usageLabel.text,
                    usageColor: usageLabel.color,
                    metricText: isProrated ? allocatedText : sub.formatted,
                    metricColor: item.allocatedAmount < -0.005 ? incomeColor : Color.primary,
                    trailingSpacing: 1,
                    metricMinScaleFactor: 0.85
                )
            ) {
                if let roiDelta {
                    Text(roiDelta.text)
                        .font(ZType.microMedium.monospacedDigit())
                        .foregroundStyle(roiDelta.isPositive ? incomeColor : Color.secondary)
                        .lineLimit(1)
                } else if !metaLine.isEmpty {
                    Text(metaLine)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(sub.isIncome && !isProrated ? incomeColor.opacity(0.9) : Color.secondary)
                        .lineLimit(1)
                }
            }
            if let agentBudget {
                AgentSpendBudgetSubbarView(
                    evaluation: agentBudget,
                    currencyContext: store.currencyDisplayContext
                )
            }
        }
    }

    private func subscriptionMultiGroup(
        id: String,
        items: [AllocatedSubscription],
        usage: SubscriptionSourceUsage,
        agentCostUSD: Double
    ) -> some View {
        let incomeColor = ZColor.positive(for: colorScheme)
        let isNetIncome = SubscriptionFmt.isNetIncome(for: items)
        let hasPaidCost = SubscriptionFmt.hasPositiveNetCost(for: items)
        let netPeriodTotal = SubscriptionFmt.periodTotal(
            for: items, preferredCurrency: store.activeDisplayCurrency
        ) ?? ""
        let slotCountLabel = prefersChinese ? "\(items.count) 项" : "\(items.count) plans"
        let usageLabel = subscriptionUsageSubtitle(
            subscriptionID: id, usage: usage, agentCostUSD: agentCostUSD, hasPaidCost: hasPaidCost
        )
        let groupROI = SubscriptionROI.evaluate(
            items: items, estimatedAPIUSD: agentCostUSD, exchangeRates: store.exchangeRates
        )
        let roiDelta = groupROI.rowDeltaLabel(
            currency: store.activeDisplayCurrency, exchangeRates: store.exchangeRates, chinese: prefersChinese
        )
        let agentBudget = SpendBudgetEvaluator.evaluateAgent(id, in: period, settings: store.quotaSettings)
        let refYear = snapshot.calendar.component(.year, from: period.calendarStartDate)

        return VStack(alignment: .leading, spacing: 7) {
            subscriptionRowHeader(
                SubscriptionRowHeaderConfig(
                    clientID: id,
                    badgeText: slotCountLabel,
                    usageText: usageLabel.text,
                    usageColor: usageLabel.color,
                    metricText: netPeriodTotal,
                    metricColor: isNetIncome ? incomeColor : Color.primary,
                    trailingSpacing: 2,
                    metricMinScaleFactor: 0.82
                )
            ) {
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
            if let agentBudget {
                AgentSpendBudgetSubbarView(evaluation: agentBudget, currencyContext: store.currencyDisplayContext)
                    .padding(.top, -4)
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
                        let dateText = sub.formattedStartDate(referenceYear: refYear, calendar: snapshot.calendar)

                        HStack(alignment: .center, spacing: 5) {
                            Text("#\(index + 1)")
                                .font(ZType.microMedium.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06), in: Capsule())
                            if let dateText {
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
                                        Color.green.opacity(colorScheme == .dark ? 0.15 : 0.10),
                                        in: Capsule()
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
            if id == "mcode", existing.contains("micode") || inventory.isInstalled("micode") {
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
        usage: SubscriptionSourceUsage,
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
                let startLabel = Fmt.shortDay(SubscriptionFmt.dateKey(from: cov.start, calendar: snapshot.calendar))
                let endLabel = Fmt.shortDay(SubscriptionFmt.dateKey(from: cov.end, calendar: snapshot.calendar))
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
           let total = SubscriptionFmt.periodTotal(
               for: items,
               preferredCurrency: store.activeDisplayCurrency
           )
        {
            lines.append("\(L("Period total")): \(total)")
        }
        let periodTokens = usage.bucket.tokens
        if periodTokens > 0 {
            lines.append("\(Fmt.tokens(periodTokens)) \(L("tok"))")
            let showBreakdown = usage.agents.count > 1
                || (usage.agents.count == 1 && usage.agents[0].model.lowercased() != id.lowercased())
            if showBreakdown {
                lines.append("\(L("Contributing agents")):")
                for agent in usage.agents {
                    let name = AgentStyle.displayName(for: agent.model)
                    lines.append("  \(name): \(Fmt.tokens(agent.tokens)) \(L("tok"))")
                }
            }
        } else {
            lines.append(L("Unused in this period"))
        }
        if agentCostUSD > 0.0001 {
            let displayCurrency = store.activeDisplayCurrency
            let exchangeRates = store.exchangeRates
            let roi = SubscriptionROI.evaluate(
                items: items,
                estimatedAPIUSD: agentCostUSD,
                exchangeRates: exchangeRates
            )
            let formattedAPI = Fmt.currency(
                agentCostUSD,
                currency: displayCurrency,
                exchangeRates: exchangeRates
            )
            var apiLine = "\(L("Est. API Value")): \(formattedAPI)"
            if let subtitle = roi.headerSubtitle(
                currency: displayCurrency,
                exchangeRates: exchangeRates,
                chinese: prefersChinese
            ), roi.isComparable {
                apiLine += " · \(subtitle.text)"
            }
            lines.append(apiLine)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Row Header Configuration

private struct SubscriptionRowHeaderConfig {
    let clientID: String
    let badgeText: String?
    let usageText: String
    let usageColor: Color
    let metricText: String
    let metricColor: Color
    let trailingSpacing: CGFloat
    let metricMinScaleFactor: CGFloat
}

// MARK: - Isolated Quick-Add Footer

private struct SubscriptionQuickAddFooterView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var subscriptionStore: SubscriptionStore
    @EnvironmentObject var usageStore: UsageStore
    @EnvironmentObject var quotaStore: QuotaStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let snapshot: UsageSnapshot
    let period: PeriodSnapshot
    let isEmptyState: Bool

    @State private var showQuickAdd: Bool
    @State private var quickAddInitialAgentID: String?

    init(
        snapshot: UsageSnapshot,
        period: PeriodSnapshot,
        isEmptyState: Bool,
        initialQuickAdd: Bool,
        initialDraftAgentID: String?
    ) {
        self.snapshot = snapshot
        self.period = period
        self.isEmptyState = isEmptyState
        _showQuickAdd = State(initialValue: initialQuickAdd)
        _quickAddInitialAgentID = State(initialValue: initialDraftAgentID)
    }

    var body: some View {
        if showQuickAdd {
            SubscriptionEntryComposerView(
                mode: .quickAdd,
                calendar: snapshot.calendar,
                referenceDate: snapshot.generatedAt,
                initialAgentID: quickAddInitialAgentID ?? preferredDefaultAgent(),
                initialDateKey: defaultStartDateKey,
                onCancel: { closeQuickAdd() },
                onSaved: { _ in closeQuickAdd() }
            )
        } else if isEmptyState {
            Button {
                openQuickAdd()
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
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 9,
                verticalPadding: 7,
                cornerRadius: 8,
                baseOpacity: 0.05
            ))
        } else {
            Button {
                openQuickAdd()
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
            .buttonStyle(HoverPillButtonStyle(
                horizontalPadding: 9,
                verticalPadding: 6,
                cornerRadius: 8,
                baseOpacity: 0.045
            ))
        }
    }

    private var defaultStartDateKey: String {
        let cal = snapshot.calendar
        let today = cal.startOfDay(for: snapshot.generatedAt)
        let pStart = cal.startOfDay(for: period.calendarStartDate)
        let pEnd = cal.startOfDay(for: period.calendarEndDate)
        if today >= pStart, today <= pEnd {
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
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            showQuickAdd = true
        }
    }

    private func closeQuickAdd() {
        withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
            showQuickAdd = false
        }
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
    @EnvironmentObject var subscriptionStore: SubscriptionStore
    @EnvironmentObject var usageStore: UsageStore
    @EnvironmentObject var quotaStore: QuotaStore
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
        let validation = currentComposerValidation()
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
            }
        ]

        let currencyMenuItems: [NativeMenuItem] = SubscriptionCurrency.allCases.map { currency in
            NativeMenuItem(
                title: currency.menuLabel,
                isSelected: draftCurrency == currency
            ) {
                draftCurrency = currency
            }
        }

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

                    NativeMenuPill(
                        items: agentMenuItems,
                        accessibilityLabel: L("Agent"),
                        accessibilityValue: AgentStyle.displayName(for: draftAgentID)
                    ) { hovering in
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
                            Color.primary.opacity(
                                hovering
                                    ? (colorScheme == .dark ? 0.13 : 0.09)
                                    : (colorScheme == .dark ? 0.08 : 0.055)
                            ),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09), lineWidth: 0.5)
                        }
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
                            withAnimation(ZMotion.micro(reduceMotion: reduceMotion)) {
                                showComposerDatePicker.toggle()
                            }
                        } label: {
                            Image(systemName: "calendar")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(showComposerDatePicker ? Color.accentColor : Color.secondary)
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibleIconButton(L("Pick date"))

                        TextField("YYYY-MM-DD", text: draftDateBinding)
                            .textFieldStyle(.plain)
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundStyle(isDateInvalid ? ZColor.warning(for: colorScheme) : Color.primary)
                            .frame(width: 72, height: 22)
                            .help(L("Start date"))
                    }
                    .padding(.horizontal, 4)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isDateInvalid
                                    ? ZColor.warning(for: colorScheme).opacity(0.65)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10),
                                lineWidth: 0.5
                            )
                    }

                    Spacer(minLength: 4)

                    HStack(alignment: .center, spacing: 2) {
                        NativeMenuPill(
                            items: currencyMenuItems,
                            accessibilityLabel: L("Currency"),
                            accessibilityValue: draftCurrency.menuLabel
                        ) { hovering in
                            HStack(spacing: 2.5) {
                                Text(draftCurrency.pillLabel)
                                    .font(ZType.microSemibold.monospacedDigit())
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 6.5, weight: .bold))
                                    .opacity(0.75)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .frame(minHeight: 18, maxHeight: 18)
                            .background(
                                Color.primary.opacity(
                                    hovering
                                        ? (colorScheme == .dark ? 0.14 : 0.10)
                                        : (colorScheme == .dark ? 0.09 : 0.06)
                                ),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                        }
                        .padding(.horizontal, 2)
                        .help(L("Currency"))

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
                                if canSave { saveComposer() }
                            }

                        NativeMenuPill(
                            items: cycleMenuItems,
                            accessibilityLabel: L("Cycle"),
                            accessibilityValue: "\(draftCycle.label) (\(draftCycle.shortUnit))"
                        ) { hovering in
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
                                Color.primary.opacity(
                                    hovering
                                        ? (colorScheme == .dark ? 0.14 : 0.10)
                                        : (colorScheme == .dark ? 0.09 : 0.06)
                                ),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                        }
                        .padding(.horizontal, 2)
                        .help(L("Cycle"))
                    }
                    .padding(.leading, 2)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.075 : 0.05),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                isAmountInvalid
                                    ? ZColor.warning(for: colorScheme).opacity(0.65)
                                    : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.10),
                                lineWidth: 0.5
                            )
                    }
                }

                if showComposerDatePicker {
                    DatePicker(
                        "",
                        selection: composerGraphicalDateBinding,
                        displayedComponents: .date
                    )
                    .datePickerStyle(.graphical)
                    .accessibleLabeledControl(L("Date"))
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
                        onCancel()
                    }
                    .font(ZType.microMedium)
                    .foregroundStyle(.secondary)
                    .buttonStyle(HoverPillButtonStyle(
                        horizontalPadding: 7,
                        verticalPadding: 3,
                        cornerRadius: 5,
                        baseOpacity: 0.06
                    ))

                    Button {
                        saveComposer()
                    } label: {
                        Text(L("Save"))
                            .font(ZType.microSemibold)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3.5)
                            .background(
                                Color.accentColor.opacity(canSave ? 0.94 : 0.35),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSave)
                }
            }
        }
        .background { KeyWindowActivator() }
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
                   let date = SubscriptionFmt.date(from: key, calendar: calendar)
                {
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
        for id in SubscriptionSectionView.extraAgentSuggestions(
            excluding: seen,
            inventory: store.installedAgentInventory
        ) {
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

    func currentComposerValidation() -> SubscriptionSectionView.ComposerValidation {
        SubscriptionSectionView.validateComposer(
            draftAgentID: draftAgentID,
            showCustomAgentField: showCustomAgentField,
            customAgentInput: customAgentInput,
            draftAmount: draftAmount,
            draftDateText: draftDateText,
            calendar: calendar
        )
    }

    private func saveComposer() {
        let validation = currentComposerValidation()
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
        case let .ledgerEdit(originalAgentID, originalID):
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
    func makeNSView(context _: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            view.window?.makeKey()
        }
        return view
    }

    func updateNSView(_: NSView, context _: Context) {}
}
