import AppKit
import SwiftUI

struct DashboardView: View {
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    // Debug hook: ZMETER_PERIOD=day|week|month|year selects the initial time period.
    @State private var selectedPeriod: TimePeriod
    @State private var periodOffset: Int
    @State private var selectedModelAgent: String?
    @State private var scrollContentHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var scrollToAgentTrigger: Int = 0
    @State private var scrollToSubscriptionsTrigger: Int = 0

    private let unclipped: Bool
    private let isSnapshot: Bool
    private let overrideLiveAgents: [LiveAgent]?
    private let overrideQuotas: [ProviderQuota]?
    private let initialEditingSubs: Bool
    private let showSettingsOverride: Bool?
    private let previewHoveredTimeModel: String?

    init(
        unclipped: Bool = ProcessInfo.processInfo.environment["ZMETER_UNCLIPPED"] == "1",
        isSnapshot: Bool = false,
        initialPeriod: TimePeriod = TimePeriod.fromEnv(ProcessInfo.processInfo.environment["ZMETER_PERIOD"]),
        initialPeriodOffset: Int = 0,
        initialSelectedAgent: String? = {
            let raw = ProcessInfo.processInfo.environment["ZMETER_AGENT"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (raw?.isEmpty == false) ? raw : nil
        }(),
        overrideLiveAgents: [LiveAgent]? = nil,
        overrideQuotas: [ProviderQuota]? = nil,
        initialEditingSubs: Bool = ProcessInfo.processInfo.environment["ZMETER_SUBS"] == "1",
        showSettingsOverride: Bool? = nil,
        previewHoveredTimeModel: String? = nil
    ) {
        _selectedPeriod = State(initialValue: initialPeriod)
        _periodOffset = State(initialValue: min(0, initialPeriodOffset))
        _selectedModelAgent = State(initialValue: initialSelectedAgent)
        self.unclipped = unclipped
        self.isSnapshot = isSnapshot
        self.overrideLiveAgents = overrideLiveAgents
        self.overrideQuotas = overrideQuotas
        self.initialEditingSubs = initialEditingSubs
        self.showSettingsOverride = showSettingsOverride
        self.previewHoveredTimeModel = previewHoveredTimeModel
    }

    static let resetTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let resetDayTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d HH:mm"
        return formatter
    }()

    private static let isoDayInputFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let shortDayOutputFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter
    }()

    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        return formatter
    }()

    static func countString(_ value: Int) -> String {
        integerFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func shareText(_ part: Int, of total: Int) -> String {
        guard total > 0, part > 0 else { return "0%" }
        let pct = Double(part) / Double(total) * 100
        return pct < 1 ? "<1%" : "\(Int(pct.rounded()))%"
    }

    var body: some View {
        let extraQuotas = resolvedExtraQuotas
        let activePeriod = activePeriodSnapshot
        let pinnedHeaderHeight: CGFloat = headerHeight > 0 ? ceil(headerHeight + 0.5) : 0
        let pinnedFooterHeight: CGFloat = footerHeight > 0 ? ceil(footerHeight + 0.5) : 0
        let pinnedHeight = pinnedHeaderHeight + pinnedFooterHeight

        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if !extraQuotas.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(extraQuotas) { other in
                            otherQuotaRow(other)
                        }
                    }
                    .padding(.horizontal, ZMetrics.contentPadding)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                    CardHairline()
                }
                topPeriodNavigator(period: activePeriod, extraTopEmpty: extraQuotas.isEmpty)
            }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: HeaderHeightKey.self, value: geo.size.height)
                }
            }
            CardHairline()

            if isSnapshot && unclipped {
                scrollableBody(period: activePeriod)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            Color.clear
                                .frame(height: 0)
                                .id("dashboard-top")
                            scrollableBody(period: activePeriod)
                        }
                        .background {
                            GeometryReader { geo in
                                Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                            }
                        }
                    }
                    .onChange(of: store.showQuotaSettings) { shown in
                        guard shown else { return }
                        if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                            withAnimation(anim) {
                                scrollProxy.scrollTo("dashboard-top", anchor: .top)
                            }
                        } else {
                            scrollProxy.scrollTo("dashboard-top", anchor: .top)
                        }
                    }
                    .onChange(of: scrollToAgentTrigger) { _ in
                        if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                            withAnimation(anim) {
                                scrollProxy.scrollTo("card-by-agent", anchor: .top)
                            }
                        } else {
                            scrollProxy.scrollTo("card-by-agent", anchor: .top)
                        }
                    }
                    .onChange(of: scrollToSubscriptionsTrigger) { _ in
                        if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                            withAnimation(anim) {
                                scrollProxy.scrollTo("card-subscriptions", anchor: .top)
                            }
                        } else {
                            scrollProxy.scrollTo("card-subscriptions", anchor: .top)
                        }
                    }
                }
            }

            CardHairline()
            BottomDockBarView(
                activePeriod: activePeriod,
                selectedPeriod: selectedPeriod,
                periodOffset: periodOffset,
                selectedModelAgent: selectedModelAgent,
                overrideLiveAgents: overrideLiveAgents,
                effectiveShowSettings: effectiveShowSettings,
                onFocusAgentFromLive: { agentID, target in
                    focusAgentFromLive(agentID, target: target)
                },
                onScrollToSubscriptions: {
                    scrollToSubscriptionsTrigger += 1
                }
            )
            .background {
                GeometryReader { geo in
                    Color.clear.preference(key: FooterHeightKey.self, value: geo.size.height)
                }
            }
            .zIndex(10)
        }
        .frame(width: ZMetrics.popoverWidth)
        .frame(
            height: (isSnapshot && unclipped)
                ? nil
                : (min(max(scrollContentHeight, 108), ZMetrics.maxScrollHeight) + pinnedHeight)
        )
        .onPreferenceChange(ContentHeightKey.self) { scrollContentHeight = $0 }
        .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
        .onPreferenceChange(FooterHeightKey.self) { footerHeight = $0 }
        .onChange(of: selectedPeriod) { newPeriod in
            resetSelectionsAfterPeriodChange(period: newPeriod, offset: periodOffset)
        }
        .onChange(of: periodOffset) { newOffset in
            resetSelectionsAfterPeriodChange(period: selectedPeriod, offset: newOffset)
        }
        .onChange(of: store.installedAgentInventory) { inventory in
            if let agent = selectedModelAgent,
               let inventory,
               !inventory.isInstalled(agent) {
                selectedModelAgent = nil
            }
        }
    }

    private func resetSelectionsAfterPeriodChange(period: TimePeriod, offset: Int) {
        if let agent = selectedModelAgent,
           let snapshot = store.snapshot,
           snapshot.period(period, offset: offset).modelsByAgent[agent] == nil {
            selectedModelAgent = nil
        }
    }

    private var effectiveShowSettings: Bool {
        showSettingsOverride ?? store.showQuotaSettings
    }

    private var activePeriodSnapshot: PeriodSnapshot {
        if let snapshot = store.snapshot {
            return snapshot.period(selectedPeriod, offset: periodOffset)
        }
        return SnapshotBuilder.buildPeriodSnapshot(period: selectedPeriod, offset: periodOffset, days: [])
    }

    private func topPeriodNavigator(period: PeriodSnapshot, extraTopEmpty: Bool) -> some View {
        let canGoBack = canStepBackward(from: period)
        let canGoForward = periodOffset < 0

        return HStack(alignment: .center, spacing: 6) {
            Button {
                stepPeriod(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(ChromeIconButtonStyle())
            .disabled(!canGoBack)
            .opacity(canGoBack ? 1.0 : 0.28)
            .help(L("Previous period"))
            .accessibilityLabel(L("Previous period"))

            CapsuleSegmentedPicker(
                options: TimePeriod.allCases,
                title: \.shortLabel,
                selection: $selectedPeriod,
                expandEqually: true,
                onSelect: { _ in
                    jumpToCurrentPeriod()
                }
            )

            Button {
                stepPeriod(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .buttonStyle(ChromeIconButtonStyle())
            .disabled(!canGoForward)
            .opacity(canGoForward ? 1.0 : 0.28)
            .help(L("Next period"))
            .accessibilityLabel(L("Next period"))
        }
        .padding(.horizontal, ZMetrics.contentPadding)
        .padding(.top, extraTopEmpty ? 9 : 7)
        .padding(.bottom, 8)
    }

    private func canStepBackward(from period: PeriodSnapshot) -> Bool {
        let cal = store.snapshot?.calendar ?? .current
        let minYear = 2020
        let prevStart: Date? = switch period.period {
        case .day: cal.date(byAdding: .day, value: -1, to: period.calendarStartDate)
        case .week: cal.date(byAdding: .day, value: -7, to: period.calendarStartDate)
        case .month: cal.date(byAdding: .month, value: -1, to: period.calendarStartDate)
        case .year: cal.date(byAdding: .year, value: -1, to: period.calendarStartDate)
        }
        guard let prevStart else { return false }
        return cal.component(.year, from: prevStart) >= minYear
    }

    private func stepPeriod(_ delta: Int) {
        let next = min(0, periodOffset + delta)
        guard next != periodOffset else { return }
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim) { periodOffset = next }
        } else {
            periodOffset = next
        }
    }

    private func jumpToCurrentPeriod() {
        guard periodOffset != 0 else { return }
        if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
            withAnimation(anim) { periodOffset = 0 }
        } else {
            periodOffset = 0
        }
    }

    private func scrollableBody(period: PeriodSnapshot) -> some View {
        VStack(spacing: 0) {
            cardStack(period: period)
                .padding(.horizontal, ZMetrics.contentPadding)
                .padding(.top, 9)
                .padding(.bottom, 10)
        }
    }

    private func cardStack(period: PeriodSnapshot) -> some View {
        VStack(spacing: ZMetrics.sectionSpacing) {
            if let notice = store.exportNotice {
                exportSuccessBanner(notice)
            }
            if store.isBinaryMissing {
                SetupCardView()
            } else if store.snapshot != nil, let error = store.lastError {
                CachedErrorBanner(
                    error: error,
                    loading: store.loading,
                    onRetry: { store.refresh(force: true) },
                    onDismiss: { store.dismissError() }
                )
            }
            if store.quotaHealth.isDegraded && !store.quotaHealth.isDismissed {
                quotaHealthBanner()
            }
            if effectiveShowSettings {
                QuotaSettingsView(onDone: showSettingsOverride != nil ? nil : {
                    store.showQuotaSettings = false
                })
            }
            if let snapshot = store.snapshot {
                ModelUsageCardView(
                    snapshot: snapshot,
                    period: period,
                    previewHoveredTimeModel: previewHoveredTimeModel,
                    selectedModelAgent: selectedModelAgent,
                    onJumpToCurrentPeriod: { jumpToCurrentPeriod() }
                )
                AgentUsageCardView(
                    snapshot: snapshot,
                    period: period,
                    installedAgentInventory: store.installedAgentInventory,
                    selectedModelAgent: $selectedModelAgent
                )
                .id("card-by-agent")
                SubscriptionSectionView(
                    snapshot: snapshot,
                    period: period,
                    initialEditing: initialEditingSubs
                )
                .id("card-subscriptions")
            } else if !store.isBinaryMissing, let error = store.lastError {
                InitialLoadRecoveryCard(
                    error: error,
                    loading: store.loading,
                    onRetry: { store.refresh(force: true) }
                )
            } else if store.loading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("Scanning agent sessions…"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else if !store.isBinaryMissing {
                IdleEmptyStateCard(onScan: { store.refresh(force: true) })
            }
        }
    }

    // MARK: - Bottom Dock Cost & Activity Formatting Helpers

    struct DockPeriodCostSummary {
        let tag: String
        let amount: String
        let isNetIncome: Bool
        let isZero: Bool
        let isEstimatedAPI: Bool
        let estimatedCostUSD: Double
        let hasPartialCostCoverage: Bool
        let entries: [(key: String, items: [AllocatedSubscription])]
        let dailyAvg: String?
    }

    private static let shortEnglishMonths = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    static func dockCostPeriodTag(
        for period: PeriodSnapshot,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> String {
        if period.offset == 0 {
            switch period.period {
            case .day: return chinese ? "今日" : "Today"
            case .week: return chinese ? "本周" : "Wk"
            case .month: return chinese ? "本月" : "Mo"
            case .year: return chinese ? "今年" : "Yr"
            }
        }
        switch period.period {
        case .day:
            return formatDayKey(period.endKey, includeYear: false)
        case .week:
            return chinese ? "当周" : "Wk"
        case .month:
            let month = calendar.component(.month, from: period.calendarStartDate)
            return chinese ? "\(month)月" : shortEnglishMonths[max(0, min(11, month - 1))]
        case .year:
            return "\(calendar.component(.year, from: period.calendarStartDate))"
        }
    }

    static func fallbackZeroCurrency(
        for subscriptions: [String: [AgentSubscription]]
    ) -> SubscriptionCurrency {
        let currencies = Set(subscriptions.values.joined().filter(\.isValid).map(\.currency))
        if currencies.count == 1, let only = currencies.first {
            return only
        }
        return .defaultForLocale
    }

    static func dockPeriodCostSummary(
        _ subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> DockPeriodCostSummary {
        let entries = SubscriptionFmt.activeEntries(subscriptions, in: period, calendar: calendar)
        let allocated = entries.flatMap(\.items)
        let tag = dockCostPeriodTag(for: period, calendar: calendar, chinese: chinese)
        if let total = SubscriptionFmt.periodTotal(for: allocated) {
            return DockPeriodCostSummary(
                tag: tag,
                amount: total,
                isNetIncome: SubscriptionFmt.isNetIncome(for: allocated),
                isZero: false,
                isEstimatedAPI: false,
                estimatedCostUSD: period.estimatedCostUSD,
                hasPartialCostCoverage: period.hasPartialCostCoverage,
                entries: entries,
                dailyAvg: period.period == .day
                    ? nil
                    : SubscriptionFmt.periodDailyAverage(for: allocated, in: period, calendar: calendar)
            )
        }
        if period.hasEstimatedCost {
            return DockPeriodCostSummary(
                tag: tag,
                amount: Fmt.usd(period.estimatedCostUSD),
                isNetIncome: false,
                isZero: false,
                isEstimatedAPI: true,
                estimatedCostUSD: period.estimatedCostUSD,
                hasPartialCostCoverage: period.hasPartialCostCoverage,
                entries: [],
                dailyAvg: nil
            )
        }
        return DockPeriodCostSummary(
            tag: tag,
            amount: SubscriptionFmt.amount(0, currency: fallbackZeroCurrency(for: subscriptions)),
            isNetIncome: false,
            isZero: true,
            isEstimatedAPI: false,
            estimatedCostUSD: 0,
            hasPartialCostCoverage: false,
            entries: [],
            dailyAvg: nil
        )
    }

    static func formatDockCostTooltip(
        _ summary: DockPeriodCostSummary,
        activePeriod: PeriodSnapshot,
        rangeLabel: String,
        chinese: Bool = prefersChinese
    ) -> String {
        var lines = ["\(L("Subscriptions", chinese: chinese)) · \(rangeLabel)"]
        if summary.isEstimatedAPI {
            var apiLine = "\(L("Est. API Value", chinese: chinese)) \(summary.amount)"
            if let partial = SubscriptionSectionView.partialCoverageText(for: activePeriod, chinese: chinese) {
                apiLine += " · \(partial)"
            }
            lines.append(apiLine)
            lines.append(L("No subscriptions in this period", chinese: chinese))
        } else if summary.isZero {
            lines.append(L("No subscriptions in this period", chinese: chinese))
        } else {
            let kindLabel = summary.isNetIncome
                ? L("Net income", chinese: chinese)
                : L("Total cost", chinese: chinese)
            var totalLine = "\(kindLabel) \(summary.amount)"
            if let dailyAvg = summary.dailyAvg {
                totalLine += " · \(L("Daily avg", chinese: chinese)) \(dailyAvg)"
            }
            lines.append(totalLine)
            if summary.estimatedCostUSD > 0.0001 {
                let allocated = summary.entries.flatMap(\.items)
                let roi = SubscriptionROI.evaluate(
                    items: allocated,
                    estimatedAPIUSD: summary.estimatedCostUSD
                )
                var apiLine = "\(L("Est. API Value", chinese: chinese)) \(Fmt.usd(summary.estimatedCostUSD))"
                if roi.isPureUSDComparison, let subtitle = roi.headerSubtitle(chinese: chinese) {
                    apiLine += " · \(subtitle.text)"
                }
                if let partial = SubscriptionSectionView.partialCoverageText(for: activePeriod, chinese: chinese) {
                    apiLine += " · \(partial)"
                }
                lines.append(apiLine)
            }
            if !summary.entries.isEmpty {
                let agentLines = summary.entries.prefix(6).compactMap { entry -> String? in
                    guard let total = SubscriptionFmt.periodTotal(for: entry.items) else { return nil }
                    return "\(AgentStyle.displayName(for: entry.key)) \(total)"
                }
                if !agentLines.isEmpty {
                    lines.append(agentLines.joined(separator: " · "))
                }
            }
        }
        lines.append(L("Click to view Subscriptions", chinese: chinese))
        return lines.joined(separator: "\n")
    }
    private func focusAgentFromLive(_ agentID: String, target: (TimePeriod, Int)) {
        let apply = {
            selectedPeriod = target.0
            periodOffset = target.1
            selectedModelAgent = agentID
            scrollToAgentTrigger += 1
        }
        if let anim = ZMotion.state(reduceMotion: reduceMotion) {
            withAnimation(anim, apply)
        } else {
            apply()
        }
    }

    private func liveTooltip(_ live: LiveAgent, todayTotal: Int, clickable: Bool) -> String {
        Self.liveTooltip(live, todayTotal: todayTotal, clickable: clickable, chinese: prefersChinese)
    }

    static func liveTooltip(
        _ live: LiveAgent,
        todayTotal: Int,
        clickable: Bool,
        chinese: Bool = prefersChinese,
        now: Date = Date()
    ) -> String {
        var lines = [AgentStyle.displayName(for: live.id)]
        var todayLine = "\(L("today", chinese: chinese)) \(Fmt.tokens(live.today.tokens))"
        if todayTotal > 0 && live.today.tokens > 0 {
            let share = Self.shareText(live.today.tokens, of: todayTotal)
            todayLine += chinese ? "（占今日 \(share)）" : " (\(share) of today)"
        }
        lines.append(todayLine)
        if let hour = live.hour {
            lines.append("\(L("this hour", chinese: chinese)) \(Fmt.tokens(hour.tokens)) · \(hour.messages) \(L("msgs", chinese: chinese))")
        }
        if let last = live.lastActivity {
            lines.append(Self.activityAge(last, now: now, chinese: chinese))
        }
        if !live.models.isEmpty {
            lines.append(live.models.joined(separator: " · "))
        }
        if clickable {
            lines.append(L("Click to inspect in By Agent", chinese: chinese))
        } else {
            lines.append(L("No recorded usage in available periods", chinese: chinese))
        }
        return lines.joined(separator: "\n")
    }
    static func activityAge(_ date: Date, now: Date = Date(), chinese: Bool = prefersChinese) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return chinese ? "刚刚活跃" : "active just now" }
        return chinese ? "\(minutes) 分钟前活跃" : "active \(minutes) min ago"
    }

    static func compactActivityAge(_ date: Date, now: Date = Date(), chinese: Bool = prefersChinese) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return chinese ? "刚刚" : "now" }
        return chinese ? "\(minutes)m前" : "\(minutes)m ago"
    }

    private var resolvedExtraQuotas: [ProviderQuota] {
        if let overrideQuotas {
            let shownKeys = Set(store.statusBarQuotas.map(\.canonicalKey))
            return overrideQuotas.filter { !shownKeys.contains($0.canonicalKey) && !$0.metrics.isEmpty }
        }
        return store.todayCardQuotas
    }
    private func exportSuccessBanner(_ notice: Store.ExportNotice) -> some View {
        let positiveColor = ZColor.positive(for: colorScheme)
        return HStack(alignment: .center, spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(positiveColor)
            Text("\(L("Saved")) \(notice.url.lastPathComponent)")
                .font(ZType.captionMedium)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button(L("Reveal in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([notice.url])
            }
            .font(ZType.microSemibold)
            .foregroundStyle(Color.accentColor)
            .buttonStyle(HoverPillButtonStyle(horizontalPadding: 6, verticalPadding: 2, cornerRadius: 4, baseOpacity: 0.08))
            Button {
                store.dismissExportNotice()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(HoverPillButtonStyle(horizontalPadding: 0, verticalPadding: 0, cornerRadius: 4, baseOpacity: 0))
            .help(L("Dismiss"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(positiveColor.opacity(colorScheme == .dark ? 0.12 : 0.09), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(positiveColor.opacity(colorScheme == .dark ? 0.28 : 0.22), lineWidth: 0.5)
        }
    }

    private func quotaHealthBanner() -> some View {
        let title: String = {
            let base = L("Quota stale")
            if let age = QuotaHealthState.staleAgeLabel(since: store.lastSuccessfulQuotaFetch) {
                return "\(base) · \(age)"
            }
            return base
        }()
        return healthBanner(
            title: title,
            detail: store.quotaHealth.failureSummary(),
            onRetry: { store.refresh(force: true) },
            onDismiss: { store.dismissQuotaWarning() }
        )
    }

    private func healthBanner(
        title: String,
        detail: String,
        onRetry: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) -> some View {
        let warningColor = ZColor.warning(for: colorScheme)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(warningColor)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(ZType.captionSemibold.monospacedDigit())
                        .foregroundStyle(warningColor)
                        .lineLimit(1)
                    Text(detail)
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(HoverPillButtonStyle(horizontalPadding: 0, verticalPadding: 0, cornerRadius: 4, baseOpacity: 0))
                .help(L("Dismiss"))
                .accessibilityLabel(L("Dismiss"))
            }

            HStack(spacing: 6) {
                Button(action: onRetry) {
                    Text(L("Retry"))
                        .font(ZType.microSemibold)
                        .foregroundStyle(warningColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            warningColor.opacity(colorScheme == .dark ? 0.20 : 0.14),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule().strokeBorder(warningColor.opacity(colorScheme == .dark ? 0.36 : 0.30), lineWidth: 0.5)
                        }
                }
                .buttonStyle(.plain)

                Button {
                    store.openLogs()
                } label: {
                    Text(L("Open Log"))
                        .font(ZType.microMedium)
                        .foregroundStyle(Color.primary.opacity(0.86))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule().strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.5)
                        }
                }
                .buttonStyle(.plain)

                Button {
                    store.openTroubleshootingGuide()
                } label: {
                    Text(L("Help"))
                        .font(ZType.microMedium)
                        .foregroundStyle(Color.primary.opacity(0.86))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule().strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.5)
                        }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
            .padding(.leading, 19)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(warningColor.opacity(colorScheme == .dark ? 0.11 : 0.09), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(warningColor.opacity(colorScheme == .dark ? 0.30 : 0.24), lineWidth: 0.5)
        }
    }

    private struct ErrorLogHeightKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
        }
    }

    private struct ErrorLogWell: View {
        let text: String
        var maxHeight: CGFloat = 160
        @State private var measuredHeight: CGFloat = 0
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            let resolvedHeight: CGFloat? = measuredHeight > 0 ? min(measuredHeight, maxHeight) : nil
            ScrollView(.vertical, showsIndicators: true) {
                Text(text)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.88 : 0.84))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: ErrorLogHeightKey.self, value: geo.size.height)
                        }
                    }
            }
            .frame(height: resolvedHeight)
            .frame(maxHeight: maxHeight)
            .onPreferenceChange(ErrorLogHeightKey.self) { height in
                if abs(measuredHeight - height) > 0.5 {
                    measuredHeight = height
                }
            }
            .background(
                (colorScheme == .dark ? Color.black.opacity(0.36) : Color.black.opacity(0.045)),
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                    lineWidth: 0.5
                )
            }
        }
    }

    private struct CopyPillButton: View {
        let copied: Bool
        let action: () -> Void
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            Button(action: action) {
                HStack(spacing: 3.5) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(copied ? L("Copied") : L("Copy"))
                        .font(ZType.microSemibold)
                }
                .foregroundStyle(copied ? ZColor.positive(for: colorScheme) : Color.primary)
            }
            .buttonStyle(HoverPillButtonStyle(horizontalPadding: 7, verticalPadding: 3, cornerRadius: 999, baseOpacity: 0.10))
            .accessibilityLabel(copied ? L("Copied") : L("Copy"))
        }
    }

    private struct InitialLoadRecoveryCard: View {
        let error: ScanError
        let loading: Bool
        let onRetry: () -> Void

        @State private var detailsExpanded: Bool
        @State private var copiedDetails = false
        @State private var copiedCommand = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        init(
            error: ScanError,
            loading: Bool,
            initialDetailsExpanded: Bool = false,
            onRetry: @escaping () -> Void
        ) {
            self.error = error
            self.loading = loading
            self._detailsExpanded = State(initialValue: initialDetailsExpanded)
            self.onRetry = onRetry
        }

        var body: some View {
            let warningColor = ZColor.warning(for: colorScheme)
            let badgeShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            let buttonShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            let commandShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        badgeShape
                            .fill(warningColor.opacity(colorScheme == .dark ? 0.16 : 0.12))
                        badgeShape
                            .strokeBorder(warningColor.opacity(0.32), lineWidth: 0.75)
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(warningColor)
                    }
                    .frame(width: 28, height: 28)
                    .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(error.title)
                            .font(ZType.title)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(error.summary)
                            .font(ZType.rowTitle)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let command = error.remediationCommand, !command.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 6) {
                            Text(L("Install command"))
                                .font(ZType.captionMedium)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            CopyPillButton(copied: copiedCommand) {
                                DashboardView.copyToPasteboard(command)
                                copiedCommand = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    copiedCommand = false
                                }
                            }
                        }

                        Text(command)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.92 : 0.88))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                (colorScheme == .dark ? Color.black.opacity(0.36) : Color.black.opacity(0.045)),
                                in: commandShape
                            )
                            .overlay {
                                commandShape.strokeBorder(
                                    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                                    lineWidth: 0.5
                                )
                            }
                    }
                }

                if let details = error.technicalDetails, !details.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 6) {
                            Button {
                                let toggle = { detailsExpanded.toggle() }
                                if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                                    withAnimation(anim, toggle)
                                } else {
                                    toggle()
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .rotationEffect(.degrees(detailsExpanded ? 0 : -90))
                                    Text(L("Technical details"))
                                        .font(ZType.captionMedium)
                                }
                                .foregroundStyle(.secondary)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("Technical details"))

                            Spacer(minLength: 4)

                            CopyPillButton(copied: copiedDetails) {
                                DashboardView.copyToPasteboard(details)
                                copiedDetails = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    copiedDetails = false
                                }
                            }
                        }

                        if detailsExpanded {
                            ErrorLogWell(text: details, maxHeight: 160)
                                .transition(.opacity)
                        }
                    }
                }

                Button(action: onRetry) {
                    HStack(spacing: 6) {
                        if loading {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                            Text(L("Scanning…"))
                                .font(ZType.rowTitleBold)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                            Text(L("Retry scan"))
                                .font(ZType.rowTitleBold)
                        }
                    }
                    .foregroundStyle(colorScheme == .dark ? Color(red: 0.17, green: 0.09, blue: 0.0) : .white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        warningColor.opacity(loading ? 0.65 : 1.0),
                        in: buttonShape
                    )
                    .contentShape(buttonShape)
                }
                .buttonStyle(.plain)
                .disabled(loading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
            .onChange(of: error) { _ in
                copiedDetails = false
                copiedCommand = false
            }
        }
    }

    private struct CachedErrorBanner: View {
        let error: ScanError
        let loading: Bool
        let onRetry: () -> Void
        let onDismiss: () -> Void

        @State private var detailsExpanded = false
        @State private var copiedDetails = false
        @State private var copiedCommand = false
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var hasExpandableContent: Bool {
            let hasDetails = error.technicalDetails.map { !$0.isEmpty } ?? false
            let hasCommand = error.remediationCommand.map { !$0.isEmpty } ?? false
            return hasDetails || hasCommand
        }

        var body: some View {
            let warningColor = ZColor.warning(for: colorScheme)
            let commandShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(warningColor)

                    Text(error.summary)
                        .font(ZType.captionMedium)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    if hasExpandableContent {
                        Button {
                            let toggle = { detailsExpanded.toggle() }
                            if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                                withAnimation(anim, toggle)
                            } else {
                                toggle()
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(detailsExpanded ? 0 : -90))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(HoverPillButtonStyle(horizontalPadding: 0, verticalPadding: 0, cornerRadius: 4, baseOpacity: 0))
                        .help(detailsExpanded ? L("Hide details") : L("Show details"))
                        .accessibilityLabel(detailsExpanded ? L("Hide details") : L("Show details"))
                    }

                    Button(action: onRetry) {
                        if loading {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(L("Scanning…"))
                            }
                        } else {
                            Text(L("Retry"))
                        }
                    }
                    .font(ZType.microSemibold)
                    .foregroundStyle(warningColor)
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 6, verticalPadding: 2, cornerRadius: 4, baseOpacity: 0.10))
                    .disabled(loading)

                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(HoverPillButtonStyle(horizontalPadding: 0, verticalPadding: 0, cornerRadius: 4, baseOpacity: 0))
                    .help(L("Dismiss"))
                    .accessibilityLabel(L("Dismiss"))
                }

                if detailsExpanded {
                    if let command = error.remediationCommand, !command.isEmpty {
                        HStack(alignment: .center, spacing: 6) {
                            Text(command)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color.primary.opacity(colorScheme == .dark ? 0.90 : 0.85))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    (colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.045)),
                                    in: commandShape
                                )
                            CopyPillButton(copied: copiedCommand) {
                                DashboardView.copyToPasteboard(command)
                                copiedCommand = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    copiedCommand = false
                                }
                            }
                        }
                    }

                    if let details = error.technicalDetails, !details.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .center, spacing: 6) {
                                Text(L("Technical details"))
                                    .font(ZType.microMedium)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                CopyPillButton(copied: copiedDetails) {
                                    DashboardView.copyToPasteboard(details)
                                    copiedDetails = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                        copiedDetails = false
                                    }
                                }
                            }
                            ErrorLogWell(text: details, maxHeight: 120)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(warningColor.opacity(colorScheme == .dark ? 0.14 : 0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(warningColor.opacity(colorScheme == .dark ? 0.28 : 0.24), lineWidth: 0.5)
            }
            .onChange(of: error) { _ in
                copiedDetails = false
                copiedCommand = false
            }
        }
    }

    private struct IdleEmptyStateCard: View {
        let onScan: () -> Void

        var body: some View {
            VStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                VStack(spacing: 3) {
                    Text(L("No usage data yet"))
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                    Text(L("Run a scan to inspect your local agent sessions."))
                        .font(ZType.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Button(action: onScan) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L("Scan now"))
                            .font(ZType.captionSemibold)
                    }
                    .foregroundStyle(.primary)
                }
                .buttonStyle(HoverPillButtonStyle(horizontalPadding: 12, verticalPadding: 5, cornerRadius: 6, baseOpacity: 0.12))
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .cardSurface()
        }
    }

    private static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }


    private struct QuotaRowMetricItem {
        let label: String
        let value: String
        let percent: Double?
        let resetsAt: Date?
        let pace: QuotaPaceAssessment?
    }

    @ViewBuilder
    private func otherQuotaRow(_ quota: ProviderQuota) -> some View {
        let now = Date()
        let items: [QuotaRowMetricItem] = quota.metrics.prefix(3).compactMap { metric in
            let pace = QuotaPaceCalculator.evaluate(metric: metric, now: now)
            if let pct = metric.remainingPercent.flatMap(SafeNumerics.clampedPercent),
               let roundedPct = SafeNumerics.safeRoundedInt(pct) {
                return QuotaRowMetricItem(
                    label: metric.label,
                    value: "\(roundedPct)%",
                    percent: pct,
                    resetsAt: metric.resetsAt,
                    pace: pace
                )
            }
            if let label = metric.remainingLabel, !label.isEmpty {
                return QuotaRowMetricItem(
                    label: metric.label,
                    value: label,
                    percent: nil,
                    resetsAt: metric.resetsAt,
                    pace: nil
                )
            }
            return nil
        }
        if !items.isEmpty {
            let hasWindowBar = items.contains { $0.percent != nil && ($0.pace != nil || $0.resetsAt != nil) }
            if hasWindowBar {
                windowQuotaPaceStrip(quota: quota, items: items, now: now)
                    .help(Self.otherQuotaTooltip(quota, now: now))
            } else {
                compactQuotaRow(quota: quota, items: items)
                    .help(Self.otherQuotaTooltip(quota, now: now))
            }
        }
    }

    private func windowQuotaPaceStrip(
        quota: ProviderQuota,
        items: [QuotaRowMetricItem],
        now: Date
    ) -> some View {
        let dominantTier = QuotaPaceCalculator.dominantTier(for: quota, now: now)
        return VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 6) {
                    Text(quota.provider)
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                        .fixedSize()
                    Spacer(minLength: 6)
                    if let dominantTier {
                        quotaPaceBadge(dominantTier)
                            .fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(quota.provider)
                        .font(ZType.rowTitleBold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let dominantTier {
                        quotaPaceBadge(dominantTier)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    windowQuotaMetricRow(item)
                }
            }
        }
    }

    @ViewBuilder
    private func windowQuotaMetricRow(_ item: QuotaRowMetricItem) -> some View {
        let healthColor = quotaHealthColor(percent: item.percent, pace: item.pace)
        if let pct = item.percent, let roundedPct = SafeNumerics.clampedRoundedPercent(pct) {
            let remainingText = prefersChinese
                ? "剩 \(roundedPct)%"
                : "\(roundedPct)% \(L("left"))"
            let subtitle = quotaMetricSubtitle(item)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 8) {
                    Text(item.label)
                        .font(ZType.microMedium)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: 46, alignment: .leading)
                    quotaPaceBar(percent: pct, pace: item.pace, healthColor: healthColor)
                    Text(remainingText)
                        .font(ZType.microSemibold.monospacedDigit())
                        .foregroundColor(isQuotaLow(item.percent, pace: item.pace) ? healthColor : .primary.opacity(0.88))
                        .lineLimit(1)
                        .fixedSize()
                }
                if let subtitle {
                    Text(subtitle)
                        .font(ZType.micro.monospacedDigit())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 54)
                }
            }
        } else {
            HStack(alignment: .center, spacing: 6) {
                Circle()
                    .fill(healthColor)
                    .frame(width: 5, height: 5)
                Text(item.label)
                    .font(ZType.micro)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(item.value)
                    .font(ZType.microSemibold.monospacedDigit())
                    .foregroundColor(.primary.opacity(0.85))
                    .lineLimit(1)
            }
        }
    }

    private func quotaPaceBar(
        percent: Double,
        pace: QuotaPaceAssessment?,
        healthColor: Color
    ) -> some View {
        let fillFraction = min(max(percent / 100.0, 0), 1)
        let trackFill = Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        let tickFill = colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.78)
        return GeometryReader { geo in
            let width = max(0, geo.size.width)
            let fillWidth = fillFraction > 0 ? min(width, max(3, width * CGFloat(fillFraction))) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackFill)
                    .frame(height: 5)
                if fillWidth > 0 {
                    Capsule()
                        .fill(healthColor)
                        .frame(width: fillWidth, height: 5)
                }
                if let pace, pace.hasElapsedMarker, width > 2 {
                    let tickX = min(max(1, width * CGFloat(pace.elapsedFraction)), width - 1)
                    Capsule()
                        .fill(tickFill)
                        .frame(width: 1.5, height: 9)
                        .offset(x: tickX - 0.75)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 10)
    }

    private func quotaPaceBadge(_ tier: QuotaPaceTier) -> some View {
        let tone = paceTierColor(tier)
        return HStack(alignment: .center, spacing: 4) {
            Circle()
                .fill(tone)
                .frame(width: 5, height: 5)
            Text(tier.label())
                .font(ZType.microSemibold)
                .foregroundColor(tone)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(
            tone.opacity(colorScheme == .dark ? 0.16 : 0.11),
            in: Capsule()
        )
        .overlay {
            Capsule().strokeBorder(tone.opacity(colorScheme == .dark ? 0.34 : 0.24), lineWidth: 0.5)
        }
    }

    private func quotaMetricSubtitle(_ item: QuotaRowMetricItem) -> String? {
        var parts: [String] = []
        if let pace = item.pace, let forecast = QuotaPaceFormatter.forecastLine(for: pace) {
            parts.append(forecast)
        }
        if let resetsAt = item.resetsAt {
            let stamp = Self.resetStamp(resetsAt)
            parts.append(prefersChinese ? "\(stamp) \(L("Resets"))" : "\(L("Resets")) \(stamp)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func compactQuotaRow(quota: ProviderQuota, items: [QuotaRowMetricItem]) -> some View {
        let hasPct = items.contains { $0.percent != nil }
        let providerTitle = hasPct
            ? "\(quota.provider) · \(prefersChinese ? "剩余" : "left")"
            : quota.provider
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                Text(providerTitle)
                    .font(ZType.microSemibold)
                    .foregroundColor(.secondary)
                    .fixedSize()
                Spacer(minLength: 8)
                quotaMetricsCluster(items)
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(providerTitle)
                    .font(ZType.microSemibold)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                quotaMetricsCluster(items)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(providerTitle)
                    .font(ZType.microSemibold)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                VStack(alignment: .leading, spacing: 2.5) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        let healthColor = quotaHealthColor(percent: item.percent, pace: item.pace)
                        HStack(alignment: .center, spacing: 6) {
                            HStack(alignment: .center, spacing: 4) {
                                Circle()
                                    .fill(healthColor)
                                    .frame(width: 5, height: 5)
                                Text(item.label)
                                    .font(ZType.micro)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 6)
                            Text(item.value)
                                .font(ZType.microSemibold.monospacedDigit())
                                .foregroundColor(isQuotaLow(item.percent, pace: item.pace) ? healthColor : .primary.opacity(0.85))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func quotaMetricsCluster(_ items: [QuotaRowMetricItem]) -> some View {
        HStack(alignment: .center, spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let healthColor = quotaHealthColor(percent: item.percent, pace: item.pace)
                HStack(alignment: .center, spacing: 3.5) {
                    Circle()
                        .fill(healthColor)
                        .frame(width: 5, height: 5)
                    Text(item.label)
                        .font(ZType.micro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(item.value)
                        .font(ZType.microSemibold.monospacedDigit())
                        .foregroundStyle(isQuotaLow(item.percent, pace: item.pace) ? healthColor : Color.primary.opacity(0.85))
                        .lineLimit(1)
                }
                .fixedSize()
            }
        }
    }

    private func isQuotaLow(_ percent: Double?, pace: QuotaPaceAssessment? = nil) -> Bool {
        if let tier = pace?.tier {
            return tier == .runningHot
        }
        guard let percent else { return false }
        return percent < 15
    }

    private func paceTierColor(_ tier: QuotaPaceTier) -> Color {
        switch tier {
        case .runningHot:
            return ZColor.critical(for: colorScheme)
        case .onTrack:
            return ZColor.positiveSubtle(for: colorScheme)
        case .roomToSpare:
            return ZColor.positive(for: colorScheme)
        }
    }

    private func quotaHealthColor(percent: Double?, pace: QuotaPaceAssessment? = nil) -> Color {
        if let pace, let tier = pace.tier {
            switch tier {
            case .runningHot:
                return ZColor.critical(for: colorScheme)
            case .onTrack:
                if let ratio = pace.paceRatio, ratio > 1.0 {
                    return ZColor.warning(for: colorScheme)
                }
                return ZColor.positive(for: colorScheme)
            case .roomToSpare:
                return ZColor.positive(for: colorScheme)
            }
        }
        guard let percent else { return .secondary }
        if percent < 15 { return ZColor.critical(for: colorScheme) }
        if percent < 45 { return ZColor.warning(for: colorScheme) }
        return ZColor.positive(for: colorScheme)
    }

    static func otherQuotaTooltip(
        _ quota: ProviderQuota,
        now: Date = Date(),
        chinese: Bool = prefersChinese,
        calendar: Calendar = .current
    ) -> String {
        var lines = [quota.plan.isEmpty ? quota.provider : "\(quota.provider) · \(quota.plan)"]
        for metric in quota.metrics {
            var pieces: [String] = [metric.label]
            if let pct = metric.remainingPercent.flatMap(SafeNumerics.clampedRoundedPercent) {
                pieces.append("\(pct)%")
            }
            if let label = metric.remainingLabel, !label.isEmpty {
                pieces.append("(\(label))")
            }
            if let pace = QuotaPaceCalculator.evaluate(metric: metric, now: now),
               let summary = QuotaPaceFormatter.summaryFragment(for: pace, chinese: chinese) {
                pieces.append("· \(summary)")
            }
            if let resetsAt = metric.resetsAt {
                pieces.append("· \(L("resets", chinese: chinese)) \(resetStamp(resetsAt, calendar: calendar))")
            }
            lines.append(pieces.joined(separator: " "))
        }
        return lines.joined(separator: "\n")
    }

    private static func resetStamp(_ date: Date?, calendar: Calendar = .current) -> String {
        guard let date else { return "—" }
        let formatter = calendar.isDateInToday(date)
            ? Self.resetTimeFormatter
            : Self.resetDayTimeFormatter
        return formatter.string(from: date)
    }

    struct TimeFooterMetrics: Equatable {
        struct Stat: Equatable {
            let label: String
            let value: String
        }

        let leading: Stat
        let trailing: Stat?
        let secondaryHint: String
        let secondaryTrailing: String?
    }

    static func modelClientDetail(clients: [String], chinese: Bool) -> String? {
        if clients.count == 1, let only = clients.first {
            return AgentStyle.shortName(for: only)
        }
        if clients.count > 1 {
            return chinese ? "\(clients.count) Agent" : "\(clients.count) agents"
        }
        return nil
    }

    static func resolvedBreakdown(for tile: TreemapTile, in period: PeriodSnapshot) -> TreemapTokenBreakdown {
        if !tile.item.isTail,
           let liveSeg = period.modelTotals.first(where: { $0.model == tile.id }) {
            return TreemapTokenBreakdown(segment: liveSeg)
        }
        return tile.item.breakdown ?? .zero
    }

    static func timeIdleFooterMetrics(
        period: PeriodSnapshot,
        snapshot: UsageSnapshot,
        shortDay: (String) -> String,
        chinese: Bool
    ) -> TimeFooterMetrics {
        let hint = L("Hover or select model for cache/in/out", chinese: chinese)
        if period.period == .day {
            if period.offset < 0 {
                let prevLabel = L("Prev day", chinese: chinese)
                if period.previousTokens > 0 {
                    let topTrailing = period.modelTotals.first.map {
                        TimeFooterMetrics.Stat(
                            label: L("Top model", chinese: chinese),
                            value: "\($0.model) (\(shareText($0.tokens, of: period.bucket.tokens)))"
                        )
                    }
                    return TimeFooterMetrics(
                        leading: .init(label: prevLabel, value: Fmt.tokens(period.previousTokens)),
                        trailing: topTrailing,
                        secondaryHint: hint,
                        secondaryTrailing: period.bucket.messages > 0
                            ? "\(countString(period.bucket.messages)) \(L("msgs", chinese: chinese))"
                            : nil
                    )
                }
                let leading: TimeFooterMetrics.Stat = period.modelTotals.first.map {
                    .init(
                        label: L("Top model", chinese: chinese),
                        value: "\($0.model) (\(shareText($0.tokens, of: period.bucket.tokens)))"
                    )
                } ?? .init(label: shortDay(period.startKey), value: Fmt.tokens(period.bucket.tokens))
                return TimeFooterMetrics(
                    leading: leading,
                    trailing: nil,
                    secondaryHint: hint,
                    secondaryTrailing: period.bucket.messages > 0
                        ? "\(countString(period.bucket.messages)) \(L("msgs", chinese: chinese))"
                        : nil
                )
            }

            let avg30d = snapshot.recent30DailyAverageTokens
            let peak30d = snapshot.recent30PeakDay
            let leading: TimeFooterMetrics.Stat
            let trailing: TimeFooterMetrics.Stat?

            if period.previousTokens > 0 && avg30d > 0 {
                leading = .init(label: L("Yesterday", chinese: chinese), value: Fmt.tokens(period.previousTokens))
                trailing = .init(label: L("30D avg", chinese: chinese), value: Fmt.tokens(avg30d))
            } else if avg30d > 0 {
                leading = .init(label: L("30D avg", chinese: chinese), value: Fmt.tokens(avg30d))
                trailing = peak30d.map {
                    .init(label: L("30D peak", chinese: chinese), value: "\(Fmt.tokens($0.tokens)) (\(shortDay($0.date)))")
                }
            } else if period.previousTokens > 0 {
                leading = .init(label: L("Yesterday", chinese: chinese), value: Fmt.tokens(period.previousTokens))
                trailing = nil
            } else if let top = period.modelTotals.first {
                leading = .init(
                    label: L("Top model", chinese: chinese),
                    value: "\(top.model) (\(shareText(top.tokens, of: period.bucket.tokens)))"
                )
                trailing = nil
            } else {
                leading = .init(label: L("Today", chinese: chinese), value: Fmt.tokens(period.bucket.tokens))
                trailing = nil
            }
            return TimeFooterMetrics(
                leading: leading,
                trailing: trailing,
                secondaryHint: hint,
                secondaryTrailing: nil
            )
        }

        let leading = TimeFooterMetrics.Stat(
            label: L("Daily avg", chinese: chinese),
            value: Fmt.tokens(period.dailyAverageTokens)
        )
        let trailing = period.peakDay.map {
            TimeFooterMetrics.Stat(
                label: L("Peak", chinese: chinese),
                value: "\(Fmt.tokens($0.tokens)) (\(shortDay($0.date)))"
            )
        }
        let secondaryTrailing = period.bucket.messages > 0
            ? "\(countString(period.bucket.messages)) \(L("msgs", chinese: chinese))"
            : nil
        return TimeFooterMetrics(
            leading: leading,
            trailing: trailing,
            secondaryHint: hint,
            secondaryTrailing: secondaryTrailing
        )
    }

    private static let enShortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func formattedMonthLabel(year: Int, month: Int, chinese: Bool) -> String {
        if chinese {
            return "\(year)年\(month)月"
        }
        let mName = (1...12).contains(month) ? enShortMonths[month - 1] : "\(month)"
        return "\(mName) \(year)"
    }

    static func formatDayKey(_ key: String, includeYear: Bool = false) -> String {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 3,
           let year = Int(parts[0]),
           let month = Int(parts[1]),
           let day = Int(parts[2]) {
            return includeYear ? "\(year)/\(month)/\(day)" : "\(month)/\(day)"
        }
        guard let parsed = isoDayInputFormatter.date(from: key) else { return key }
        return shortDayOutputFormatter.string(from: parsed)
    }

    static func formatPeriodRangeLabel(
        _ period: PeriodSnapshot,
        referenceDate: Date,
        calendar: Calendar,
        chinese: Bool
    ) -> String {
        let currentYear = calendar.component(.year, from: referenceDate)
        let targetYear = calendar.component(.year, from: period.calendarStartDate)
        let targetMonth = calendar.component(.month, from: period.calendarStartDate)

        switch period.period {
        case .day:
            return formatDayKey(period.endKey, includeYear: targetYear != currentYear)
        case .week:
            if period.startKey == period.endKey {
                return formatDayKey(period.startKey, includeYear: targetYear != currentYear)
            }
            let endYear = calendar.component(.year, from: period.calendarEndDate)
            let startText = formatDayKey(period.startKey, includeYear: targetYear != currentYear)
            let endText = formatDayKey(period.endKey, includeYear: endYear != currentYear && endYear != targetYear)
            return "\(startText) – \(endText)"
        case .month:
            if period.offset < 0 {
                return formattedMonthLabel(year: targetYear, month: targetMonth, chinese: chinese)
            }
            if period.startKey == period.endKey {
                return formatDayKey(period.startKey, includeYear: false)
            }
            return "\(formatDayKey(period.startKey, includeYear: false)) – \(formatDayKey(period.endKey, includeYear: false))"
        case .year:
            if period.offset < 0 {
                return chinese ? "\(targetYear)年" : "\(targetYear)"
            }
            if period.startKey == period.endKey {
                return formatDayKey(period.startKey, includeYear: false)
            }
            return "\(formatDayKey(period.startKey, includeYear: false)) – \(formatDayKey(period.endKey, includeYear: false))"
        }
    }

    static func formatTokenBreakdownTooltip(
        total: Int,
        input: Int,
        output: Int,
        cacheRead: Int,
        cacheWrite: Int,
        reasoning: Int,
        chinese: Bool
    ) -> String {
        guard total > 0 else {
            return "\(Fmt.tokens(0)) \(L("tok", chinese: chinese))"
        }
        var lines = ["\(Fmt.tokens(total)) \(L("tok", chinese: chinese))"]
        var primaryParts = [
            "\(L("cache", chinese: chinese)) \(Fmt.tokens(cacheRead)) (\(shareText(cacheRead, of: total)))",
            "\(L("in", chinese: chinese)) \(Fmt.tokens(input)) (\(shareText(input, of: total)))",
        ]
        if reasoning > 0 {
            primaryParts.append("\(L("reason (legend)", chinese: chinese)) \(Fmt.tokens(reasoning)) (\(shareText(reasoning, of: total)))")
        }
        primaryParts.append("\(L("out", chinese: chinese)) \(Fmt.tokens(output)) (\(shareText(output, of: total)))")
        lines.append(primaryParts.joined(separator: " · "))
        if cacheWrite > 0 {
            lines.append("\(L("cacheW (legend)", chinese: chinese)) \(Fmt.tokens(cacheWrite)) (\(shareText(cacheWrite, of: total)))")
        }
        return lines.joined(separator: "\n")
    }

    static func periodDeltaPrefix(_ period: PeriodSnapshot, chinese: Bool = prefersChinese) -> String {
        let isCurrent = period.offset == 0
        switch period.period {
        case .day: return isCurrent ? L("vs yest", chinese: chinese) : L("vs prev day", chinese: chinese)
        case .week: return isCurrent ? L("vs last wk", chinese: chinese) : L("vs prev wk", chinese: chinese)
        case .month: return isCurrent ? L("vs last mo", chinese: chinese) : L("vs prev mo", chinese: chinese)
        case .year: return isCurrent ? L("vs last yr", chinese: chinese) : L("vs prev yr", chinese: chinese)
        }
    }

    static func formatPeriodDeltaTooltip(
        prefix: String,
        range: String,
        previousTokens: Int,
        currentTokens: Int,
        deltaText: String,
        chinese: Bool
    ) -> String {
        let transition = "\(Fmt.tokens(previousTokens)) → \(Fmt.tokens(currentTokens))"
        if chinese {
            return "\(prefix)（\(range)）：\(transition)（\(deltaText)）"
        }
        return "\(prefix) (\(range)): \(transition) (\(deltaText))"
    }

    static func shortDay(_ date: String) -> String {
        guard let parsed = isoDayInputFormatter.date(from: date) else { return date }
        return shortDayOutputFormatter.string(from: parsed)
    }

    static func modelTileTooltip(
        _ segment: ModelSegment,
        clients: [String],
        totalTokens: Int,
        chinese: Bool = prefersChinese
    ) -> String {
        let shareText = shareText(segment.tokens, of: totalTokens)
        var lines = ["\(segment.model) · \(shareText)"]
        lines.append(formatModelTooltip(segment, clients: clients, chinese: chinese))
        return lines.joined(separator: "\n")
    }

    static func formatModelTooltip(_ segment: ModelSegment, clients: [String], chinese: Bool) -> String {
        var lines: [String] = []
        if !clients.isEmpty {
            lines.append(clients.map { AgentStyle.displayName(for: $0) }.joined(separator: " · "))
        }
        lines.append("\(Fmt.tokens(segment.tokens)) \(L("tok", chinese: chinese))")
        let cacheShare = shareText(segment.cacheRead, of: segment.tokens)
        let inShare = shareText(segment.input, of: segment.tokens)
        let outShare = shareText(segment.output, of: segment.tokens)
        var primaryParts = [
            "\(L("cache", chinese: chinese)) \(Fmt.tokens(segment.cacheRead)) (\(cacheShare))",
            "\(L("in", chinese: chinese)) \(Fmt.tokens(segment.input)) (\(inShare))",
        ]
        if segment.reasoning > 0 {
            let reasonShare = shareText(segment.reasoning, of: segment.tokens)
            primaryParts.append("\(L("reason (legend)", chinese: chinese)) \(Fmt.tokens(segment.reasoning)) (\(reasonShare))")
        }
        primaryParts.append("\(L("out", chinese: chinese)) \(Fmt.tokens(segment.output)) (\(outShare))")
        lines.append(primaryParts.joined(separator: " · "))
        if segment.cacheWrite > 0 {
            let cwShare = shareText(segment.cacheWrite, of: segment.tokens)
            lines.append("\(L("cacheW (legend)", chinese: chinese)) \(Fmt.tokens(segment.cacheWrite)) (\(cwShare))")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Card 1: By Model (Isolated Hover State)

private struct TreemapUnpinButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2.5) {
                Text(L("Unpin"))
                    .font(ZType.microMedium)
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(HoverPillButtonStyle(horizontalPadding: 5, verticalPadding: 1.5, cornerRadius: 4, baseOpacity: 0.09))
        .fixedSize()
        .accessibilityLabel(L("Unpin"))
    }
}

struct ModelUsageCardView: View {
    let snapshot: UsageSnapshot
    let period: PeriodSnapshot
    let previewHoveredTimeModel: String?
    var selectedModelAgent: String? = nil
    let onJumpToCurrentPeriod: () -> Void

    @State private var timeTileSelection = TreemapSelectionState<TreemapTile>()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let modelColors = ModelColor.assign(period.modelTotals.map(\.model))

        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("BY MODEL"))
                    .font(ZType.section)
                    .tracking(ZType.sectionTracking)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                let rangeText = periodRangeLabel(period)
                let countPrefix = period.bucket.tokens > 0
                    ? "\(period.modelTotals.count) \(prefersChinese ? "个模型" : (period.modelTotals.count == 1 ? "model" : "models")) · "
                    : ""
                if period.offset < 0 {
                    HStack(alignment: .center, spacing: 0) {
                        if !countPrefix.isEmpty {
                            Text(countPrefix)
                                .font(ZType.micro.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Button {
                            onJumpToCurrentPeriod()
                        } label: {
                            HStack(spacing: 3) {
                                Text(rangeText)
                                    .font(ZType.microMedium.monospacedDigit())
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .foregroundStyle(Color.accentColor)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("Jump to current period"))
                        .accessibilityLabel(L("Jump to current period"))
                    }
                    .lineLimit(1)
                    .fixedSize()
                } else {
                    Text("\(countPrefix)\(rangeText)")
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            HStack(alignment: .center, spacing: 6) {
                Text(Fmt.tokens(period.bucket.tokens))
                    .font(ZType.cardHero)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let deltaText = period.formattedDeltaPercent, let pct = period.deltaPercent {
                    periodDeltaBadge(period: period, deltaText: deltaText, pct: pct)
                }
                Spacer(minLength: 4)
                periodSubLabelView(period)
                    .help(periodSubLabelTooltip(period))
            }

            if period.bucket.tokens == 0 {
                EmptyPeriodWellView(
                    icon: "chart.bar.xaxis",
                    title: L("No usage in this period"),
                    subtitle: periodRangeLabel(period)
                )
            } else {
                let items = period.modelTotals.map { seg in
                    TreemapItem(
                        id: seg.model,
                        label: seg.model,
                        tokens: seg.tokens,
                        color: modelColors[seg.model] ?? ModelColor.color(for: seg.model),
                        iconClientID: ModelColor.iconClientID(for: seg.model),
                        detail: DashboardView.modelClientDetail(
                            clients: period.modelClients[seg.model] ?? [],
                            chinese: prefersChinese
                        ),
                        tooltip: DashboardView.modelTileTooltip(
                            seg,
                            clients: period.modelClients[seg.model] ?? [],
                            totalTokens: period.bucket.tokens
                        ),
                        breakdown: TreemapTokenBreakdown(segment: seg)
                    )
                }
                let previewTile: TreemapTile? = previewHoveredTimeModel.flatMap { modelID -> TreemapTile? in
                    guard period.bucket.tokens > 0,
                          let item = items.first(where: { $0.id == modelID }) else { return nil }
                    return TreemapTile(
                        item: item,
                        rect: .zero,
                        share: Double(item.tokens) / Double(period.bucket.tokens)
                    )
                }
                let effectiveHoveredTile: TreemapTile? = timeTileSelection.hovered ?? previewTile
                let activeTimeTile: TreemapTile? = effectiveHoveredTile ?? timeTileSelection.pinned
                let showingPinnedTimeTile = timeTileSelection.isShowingPinned(activeTimeTile)
                TreemapGrid(
                    items: items,
                    highlightedID: effectiveHoveredTile?.id,
                    pinnedID: timeTileSelection.pinned?.id,
                    tapHint: L("Pin token breakdown"),
                    pinnedHint: L("Unpin token breakdown"),
                    allowsTailTap: true,
                    onHoverTile: { timeTileSelection.hover($0) },
                    onTapTile: { timeTileSelection.togglePin($0) }
                )
                .frame(height: 140)
                timeTreemapFooter(
                    period: period,
                    snapshot: snapshot,
                    hovered: activeTimeTile,
                    isPinned: showingPinnedTimeTile,
                    onUnpin: { timeTileSelection.unpin() }
                )
            }
        }
        .cardSurface()
        .onChange(of: period.period) { _ in
            timeTileSelection.clear()
        }
        .onChange(of: period.offset) { _ in
            timeTileSelection.clear()
        }
        .onChange(of: selectedModelAgent) { _ in
            timeTileSelection.unpin()
        }
    }

    private func periodRangeLabel(_ period: PeriodSnapshot) -> String {
        DashboardView.formatPeriodRangeLabel(
            period,
            referenceDate: snapshot.generatedAt,
            calendar: snapshot.calendar,
            chinese: prefersChinese
        )
    }

    @ViewBuilder
    private func periodSubLabelView(_ period: PeriodSnapshot) -> some View {
        if period.period == .day && !period.agentTotals.isEmpty {
            let msgsText = "\(DashboardView.countString(period.bucket.messages)) " + L("msgs")
            let agentCount = period.agentTotals.count
            let richText = prefersChinese
                ? "\(msgsText) · \(agentCount) Agent"
                : "\(msgsText) · \(agentCount) \(agentCount == 1 ? "agent" : "agents")"
            ViewThatFits(in: .horizontal) {
                Text(richText)
                    .font(ZType.microMedium.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Text(msgsText)
                    .font(ZType.microMedium.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)
                    .allowsTightening(true)
            }
        } else {
            Text(periodSubLabel(period))
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.80)
                .allowsTightening(true)
        }
    }

    private func periodSubLabel(_ period: PeriodSnapshot) -> String {
        switch period.period {
        case .day:
            return "\(DashboardView.countString(period.bucket.messages)) " + L("msgs")
        case .week, .month, .year:
            return "\(period.activeDays)/\(period.spanDays) " + L("active days")
        }
    }

    private func periodSubLabelTooltip(_ period: PeriodSnapshot) -> String {
        if period.period == .day {
            return "\(DashboardView.countString(period.bucket.messages)) \(L("msgs"))"
        }
        var parts = ["\(DashboardView.countString(period.bucket.messages)) \(L("msgs"))"]
        if period.dailyAverageTokens > 0 {
            parts.append("\(L("Daily avg")) \(Fmt.tokens(period.dailyAverageTokens))")
        }
        return parts.joined(separator: " · ")
    }

    private func periodDeltaBadge(period: PeriodSnapshot, deltaText: String, pct: Double) -> some View {
        let isFlat = period.bucket.tokens == period.previousTokens
        let fg: Color = isFlat
            ? .secondary
            : (pct > 0
               ? ZColor.positive(for: colorScheme)
               : ZColor.declineForeground(for: colorScheme))
        let bg: Color = isFlat
            ? Color.primary.opacity(0.07)
            : (pct > 0
               ? Color.green.opacity(colorScheme == .dark ? 0.16 : 0.11)
               : ZColor.declineBackground(for: colorScheme))
        return Text("\(DashboardView.periodDeltaPrefix(period)) \(deltaText)")
            .font(ZType.microSemibold.monospacedDigit())
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(bg, in: Capsule())
            .help(periodDeltaTooltip(period, deltaText: deltaText))
    }

    private func periodDeltaTooltip(_ period: PeriodSnapshot, deltaText: String) -> String {
        let cal = snapshot.calendar
        let currentYear = cal.component(.year, from: snapshot.generatedAt)
        let prevStartYear = yearFromDayKey(period.previousStartKey)
        let prevEndYear = yearFromDayKey(period.previousEndKey)
        let includeStartYear = prevStartYear != nil && prevStartYear != currentYear
        let includeEndYear = prevEndYear != nil && prevEndYear != currentYear && prevEndYear != prevStartYear
        let range = period.previousStartKey == period.previousEndKey
            ? DashboardView.formatDayKey(period.previousStartKey, includeYear: includeStartYear)
            : "\(DashboardView.formatDayKey(period.previousStartKey, includeYear: includeStartYear)) – \(DashboardView.formatDayKey(period.previousEndKey, includeYear: includeEndYear))"
        return DashboardView.formatPeriodDeltaTooltip(
            prefix: DashboardView.periodDeltaPrefix(period),
            range: range,
            previousTokens: period.previousTokens,
            currentTokens: period.bucket.tokens,
            deltaText: deltaText,
            chinese: prefersChinese
        )
    }

    private func yearFromDayKey(_ key: String) -> Int? {
        let prefix = key.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first
        return prefix.flatMap { Int($0) }
    }

    private func timeTreemapFooter(
        period: PeriodSnapshot,
        snapshot: UsageSnapshot,
        hovered: TreemapTile?,
        isPinned: Bool = false,
        onUnpin: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 6) {
            CardHairline()
            Group {
                if let tile = hovered {
                    let breakdown = DashboardView.resolvedBreakdown(for: tile, in: period)
                    let effectiveOther = TokenCompositionBar.effectiveOther(
                        total: tile.item.tokens,
                        input: breakdown.input,
                        output: breakdown.output,
                        cacheRead: breakdown.cacheRead,
                        reasoning: breakdown.reasoning
                    )
                    let pctText = TreemapGrid.sharePercentText(for: tile.share)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .center, spacing: 5) {
                            TreemapHoverIconView(item: tile.item)
                            Text(tile.item.label)
                                .font(ZType.microSemibold)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .layoutPriority(1)
                            if let detail = tile.item.detail, !detail.isEmpty {
                                Text("· \(detail)")
                                    .font(ZType.micro.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            Spacer(minLength: 4)
                            Text(Fmt.tokens(tile.item.tokens))
                                .font(ZType.microSemibold.monospacedDigit())
                                .foregroundStyle(.primary)
                                .fixedSize()
                            Text(pctText)
                                .font(ZType.microMedium.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), in: Capsule())
                                .fixedSize()
                            if isPinned, let onUnpin {
                                TreemapUnpinButton(action: onUnpin)
                            }
                        }
                        .frame(height: 15)

                        TokenCompositionBar(
                            input: breakdown.input,
                            output: breakdown.output,
                            cacheRead: breakdown.cacheRead,
                            reasoning: breakdown.reasoning,
                            other: effectiveOther,
                            height: 4
                        )

                        TokenBreakdownStripView(
                            total: tile.item.tokens,
                            input: breakdown.input,
                            output: breakdown.output,
                            cacheRead: breakdown.cacheRead,
                            reasoning: breakdown.reasoning,
                            other: effectiveOther
                        )
                        .frame(height: 15)
                    }
                    .help(DashboardView.formatTokenBreakdownTooltip(
                        total: tile.item.tokens,
                        input: breakdown.input,
                        output: breakdown.output,
                        cacheRead: breakdown.cacheRead,
                        cacheWrite: breakdown.cacheWrite,
                        reasoning: breakdown.reasoning,
                        chinese: prefersChinese
                    ))
                    .transaction { $0.animation = nil }
                } else {
                    let metrics = DashboardView.timeIdleFooterMetrics(
                        period: period,
                        snapshot: snapshot,
                        shortDay: DashboardView.shortDay,
                        chinese: prefersChinese
                    )
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 6) {
                            timeFooterStat(metrics.leading)
                            Spacer(minLength: 6)
                            if let trailing = metrics.trailing {
                                timeFooterStat(trailing)
                            }
                        }
                        .frame(height: 15)

                        HStack(alignment: .center, spacing: 5) {
                            HStack(spacing: 2.5) {
                                Circle().fill(ModelColor.cacheRead.opacity(0.78)).frame(width: 4.5, height: 4.5)
                                Circle().fill(ModelColor.input.opacity(0.78)).frame(width: 4.5, height: 4.5)
                                Circle().fill(ModelColor.output.opacity(0.78)).frame(width: 4.5, height: 4.5)
                            }
                            Text(metrics.secondaryHint)
                                .font(ZType.micro)
                                .foregroundStyle(Color.secondary.opacity(0.88))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            if let secondaryTrailing = metrics.secondaryTrailing {
                                Text(secondaryTrailing)
                                    .font(ZType.micro.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        .frame(height: 15)
                    }
                }
            }
            .frame(height: 44, alignment: .center)
        }
    }

    private func timeFooterStat(_ stat: DashboardView.TimeFooterMetrics.Stat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(stat.label)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(stat.value)
                .font(ZType.microMedium.monospacedDigit())
                .foregroundStyle(Color.primary.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

// MARK: - Card 2: By Agent (Isolated Hover State)

struct AgentUsageCardView: View {
    let snapshot: UsageSnapshot
    let period: PeriodSnapshot
    let installedAgentInventory: InstalledAgentInventory?
    @Binding var selectedModelAgent: String?

    @State private var agentTileSelection = TreemapSelectionState<TreemapTile>()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func isAgentInstalled(_ clientID: String) -> Bool {
        installedAgentInventory?.isInstalled(clientID) ?? true
    }

    var body: some View {
        let visibleAgentTotals = period.agentTotals.filter { isAgentInstalled($0.model) }
        let activeAgent = selectedModelAgent.flatMap { id in
            (isAgentInstalled(id) && period.modelsByAgent[id] != nil) ? id : nil
        }
        let models = activeAgent.flatMap { period.modelsByAgent[$0] } ?? period.modelTotals
        let scopeTokens = activeAgent == nil
            ? visibleAgentTotals.reduce(0) { $0 + $1.tokens }
            : models.reduce(0) { $0 + $1.tokens }

        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                Text(L("BY AGENT"))
                    .font(ZType.section)
                    .tracking(ZType.sectionTracking)
                    .foregroundStyle(.secondary)
                Spacer()
                if scopeTokens == 0 {
                    Text(periodRangeLabel(period))
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                } else if activeAgent == nil {
                    Text("\(visibleAgentTotals.count) \(prefersChinese ? "个 Agent" : (visibleAgentTotals.count == 1 ? "agent" : "agents")) · \(periodRangeLabel(period))")
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                } else {
                    Text("\(models.count) \(prefersChinese ? "个模型" : (models.count == 1 ? "model" : "models")) · \(periodRangeLabel(period))")
                        .font(ZType.micro.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }

            if !visibleAgentTotals.isEmpty {
                agentFilterBar(period: period, agentTotals: visibleAgentTotals, activeAgent: activeAgent)
            }

            if let agent = activeAgent {
                let allPeriodTokens = visibleAgentTotals.reduce(0) { $0 + $1.tokens }
                let seg = period.agentSegment(for: agent)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 6) {
                        AgentIconView(
                            clientID: agent,
                            size: 16,
                            ringColor: Color.primary.opacity(colorScheme == .dark ? 0.20 : 0.14)
                        )
                        Text(Fmt.tokens(scopeTokens))
                            .font(ZType.stat)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if allPeriodTokens > 0 {
                            Text("\(L("of period")) \(DashboardView.shareText(scopeTokens, of: allPeriodTokens))")
                                .font(ZType.microMedium.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055),
                                    in: Capsule()
                                )
                                .lineLimit(1)
                                .fixedSize()
                        }
                        Spacer(minLength: 4)
                        Button {
                            selectAgentFilter(nil)
                        } label: {
                            HStack(spacing: 3) {
                                Text(L("Reset filter"))
                                    .font(ZType.microMedium)
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(HoverPillButtonStyle(horizontalPadding: 6, verticalPadding: 2, cornerRadius: 4, baseOpacity: 0.09))
                    }

                    if let seg, seg.tokens > 0 {
                        let effOther = TokenCompositionBar.effectiveOther(
                            total: seg.tokens,
                            input: seg.input,
                            output: seg.output,
                            cacheRead: seg.cacheRead,
                            reasoning: seg.reasoning
                        )
                        TokenCompositionBar(
                            input: seg.input,
                            output: seg.output,
                            cacheRead: seg.cacheRead,
                            reasoning: seg.reasoning,
                            other: effOther,
                            height: 4
                        )
                        TokenBreakdownStripView(
                            total: seg.tokens,
                            input: seg.input,
                            output: seg.output,
                            cacheRead: seg.cacheRead,
                            reasoning: seg.reasoning,
                            other: effOther
                        )
                        if period.period != .day {
                            let activeDays = period.activeDays(forAgent: agent)
                            let ratioText = seg.cacheRead > 0
                                ? "\(L("Cache share")) \(DashboardView.shareText(seg.cacheRead, of: seg.tokens))"
                                : "\(L("Output share")) \(DashboardView.shareText(seg.output, of: seg.tokens))"
                            HStack(alignment: .center, spacing: 6) {
                                Text("\(activeDays)/\(period.spanDays) \(L("active days"))")
                                    .font(ZType.micro.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(ratioText)
                                    .font(ZType.microMedium.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .padding(.vertical, 1)
                .help(seg.map {
                    DashboardView.formatTokenBreakdownTooltip(
                        total: $0.tokens,
                        input: $0.input,
                        output: $0.output,
                        cacheRead: $0.cacheRead,
                        cacheWrite: $0.cacheWrite,
                        reasoning: $0.reasoning,
                        chinese: prefersChinese
                    )
                } ?? "")
            }

            if (activeAgent == nil && visibleAgentTotals.isEmpty) || (activeAgent != nil && models.isEmpty) {
                EmptyPeriodWellView(
                    icon: "square.grid.2x2",
                    title: L("No usage in this period"),
                    subtitle: activeAgent.map { AgentStyle.displayName(for: $0) } ?? periodRangeLabel(period)
                )
            } else {
                agentCompositionChart(
                    period: period,
                    agentTotals: visibleAgentTotals,
                    activeAgent: activeAgent,
                    models: models
                )
            }
        }
        .cardSurface()
        .onChange(of: period.period) { _ in
            agentTileSelection.clear()
        }
        .onChange(of: period.offset) { _ in
            agentTileSelection.clear()
        }
        .onChange(of: selectedModelAgent) { _ in
            agentTileSelection.clear()
        }
    }

    private func periodRangeLabel(_ period: PeriodSnapshot) -> String {
        DashboardView.formatPeriodRangeLabel(
            period,
            referenceDate: snapshot.generatedAt,
            calendar: snapshot.calendar,
            chinese: prefersChinese
        )
    }

    /// Overflow-safe agent filter rail: displays only whole, unclipped pills
    /// and tucks remaining agents into a `+N` menu button so pills never chop mid-word.
    @ViewBuilder
    private func agentFilterBar(
        period: PeriodSnapshot,
        agentTotals: [ModelSegment],
        activeAgent: String?
    ) -> some View {
        let ordered: [ModelSegment] = {
            guard let active = activeAgent,
                  let idx = agentTotals.firstIndex(where: { $0.model == active }),
                  idx >= 3 else {
                return agentTotals
            }
            var reordered = agentTotals
            let chosen = reordered.remove(at: idx)
            reordered.insert(chosen, at: 0)
            return reordered
        }()

        ViewThatFits(in: .horizontal) {
            if ordered.count <= 4 {
                agentFilterRow(period: period, allAgentTotals: agentTotals, visible: ordered, overflow: [], activeAgent: activeAgent)
            }
            if ordered.count > 4 {
                agentFilterRow(period: period, allAgentTotals: agentTotals, visible: Array(ordered.prefix(4)), overflow: Array(ordered.dropFirst(4)), activeAgent: activeAgent)
            }
            if ordered.count > 3 {
                agentFilterRow(period: period, allAgentTotals: agentTotals, visible: Array(ordered.prefix(3)), overflow: Array(ordered.dropFirst(3)), activeAgent: activeAgent)
            }
            if ordered.count > 2 {
                agentFilterRow(period: period, allAgentTotals: agentTotals, visible: Array(ordered.prefix(2)), overflow: Array(ordered.dropFirst(2)), activeAgent: activeAgent)
            }
            if ordered.count > 1 {
                agentFilterRow(period: period, allAgentTotals: agentTotals, visible: Array(ordered.prefix(1)), overflow: Array(ordered.dropFirst(1)), activeAgent: activeAgent)
            }
            agentFilterRow(period: period, allAgentTotals: agentTotals, visible: [], overflow: ordered, activeAgent: activeAgent)
        }
        .padding(.vertical, 1)
    }

    private func agentFilterRow(
        period: PeriodSnapshot,
        allAgentTotals: [ModelSegment],
        visible: [ModelSegment],
        overflow: [ModelSegment],
        activeAgent: String?
    ) -> some View {
        HStack(alignment: .center, spacing: 5) {
            Button {
                selectAgentFilter(nil)
            } label: {
                Text(L("All"))
                    .font(activeAgent == nil ? ZType.microSemibold : ZType.microMedium)
                    .lineLimit(1)
            }
            .buttonStyle(FilterPillButtonStyle(isSelected: activeAgent == nil))
            .fixedSize()

            let allAgentTokens = allAgentTotals.reduce(0) { $0 + $1.tokens }
            ForEach(visible) { agentSeg in
                let isSelected = activeAgent == agentSeg.model
                let modelCount = period.modelsByAgent[agentSeg.model]?.count ?? 0
                Button {
                    selectAgentFilter((activeAgent == agentSeg.model) ? nil : agentSeg.model)
                } label: {
                    HStack(alignment: .center, spacing: 4) {
                        AgentIconView(
                            clientID: agentSeg.model,
                            size: 12,
                            ringColor: Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12)
                        )
                        Text(AgentStyle.displayName(for: agentSeg.model))
                            .font(isSelected ? ZType.microSemibold : ZType.microMedium)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(FilterPillButtonStyle(isSelected: isSelected))
                .fixedSize()
                .help("\(AgentStyle.displayName(for: agentSeg.model)) · \(Fmt.tokens(agentSeg.tokens)) (\(DashboardView.shareText(agentSeg.tokens, of: allAgentTokens))) · \(modelCount) \(prefersChinese ? "个模型" : (modelCount == 1 ? "model" : "models"))")
            }

            if !overflow.isEmpty {
                let overflowActive = activeAgent.map { id in overflow.contains(where: { $0.model == id }) } ?? false
                Menu {
                    if activeAgent != nil {
                        Button {
                            selectAgentFilter(nil)
                        } label: {
                            Text(L("All"))
                        }
                        Divider()
                    }
                    ForEach(overflow) { agentSeg in
                        Button {
                            selectAgentFilter(agentSeg.model)
                        } label: {
                            if activeAgent == agentSeg.model {
                                Label("\(AgentStyle.displayName(for: agentSeg.model)) · \(Fmt.tokens(agentSeg.tokens))", systemImage: "checkmark")
                            } else {
                                Text("\(AgentStyle.displayName(for: agentSeg.model)) · \(Fmt.tokens(agentSeg.tokens))")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("+\(overflow.count)")
                            .font(ZType.microMedium.monospacedDigit())
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .semibold))
                    }
                    .foregroundStyle(overflowActive ? Color.white : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        overflowActive
                            ? Color.accentColor.opacity(0.92)
                            : (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule().strokeBorder(
                            Color.primary.opacity(overflowActive ? 0.25 : 0.08),
                            lineWidth: 0.5
                        )
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(overflow.map { AgentStyle.displayName(for: $0.model) }.joined(separator: " · "))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func agentCompositionChart(
        period: PeriodSnapshot,
        agentTotals: [ModelSegment],
        activeAgent: String?,
        models: [ModelSegment]
    ) -> some View {
        if let agent = activeAgent {
            let modelColors = ModelColor.assign(models.map(\.model))
            let total = models.reduce(0) { $0 + $1.tokens }
            let items = models.map { seg in
                let detail = seg.cacheRead > 0
                    ? "\(L("cache")) \(DashboardView.shareText(seg.cacheRead, of: seg.tokens))"
                    : (seg.output > 0 ? "\(L("out")) \(DashboardView.shareText(seg.output, of: seg.tokens))" : nil)
                return TreemapItem(
                    id: seg.model,
                    label: seg.model,
                    tokens: seg.tokens,
                    color: modelColors[seg.model] ?? ModelColor.color(for: seg.model),
                    iconClientID: ModelColor.iconClientID(for: seg.model),
                    detail: detail,
                    tooltip: DashboardView.modelTileTooltip(seg, clients: [agent], totalTokens: total)
                )
            }
            let activeAgentTile = agentTileSelection.active
            let showingPinnedAgentTile = agentTileSelection.isShowingPinned(activeAgentTile)
            TreemapGrid(
                items: items,
                highlightedID: agentTileSelection.hovered?.id,
                pinnedID: agentTileSelection.pinned?.id,
                tapHint: L("Pin model details"),
                pinnedHint: L("Unpin model details"),
                allowsTailTap: true,
                onHoverTile: { agentTileSelection.hover($0) },
                onTapTile: { agentTileSelection.togglePin($0) }
            )
            .frame(height: 126)
            let idleLeading: String = period.period == .day
                ? L("Model detail")
                : "\(L("Daily avg")) \(Fmt.tokens(period.dailyAverageTokens(forAgent: agent)))"
            let idleTrailing: String? = period.period == .day
                ? "\(models.count) \(prefersChinese ? "个模型" : (models.count == 1 ? "model" : "models"))"
                : period.peakDay(forAgent: agent).map { "\(L("Peak")) \(Fmt.tokens($0.tokens)) (\(DashboardView.shortDay($0.date)))" }
            treemapFooterStrip(
                hovered: activeAgentTile,
                idleLeading: idleLeading,
                idleTrailing: idleTrailing,
                isPinned: showingPinnedAgentTile,
                onUnpin: { agentTileSelection.unpin() }
            )
        } else {
            let total = agentTotals.reduce(0) { $0 + $1.tokens }
            let items = agentTotals.map { seg in
                let topModels = period.modelsByAgent[seg.model] ?? []
                let detail: String? = {
                    guard let first = topModels.first else { return nil }
                    if topModels.count == 1 { return first.model }
                    return "\(first.model) · +\(topModels.count - 1)"
                }()
                return TreemapItem(
                    id: seg.model,
                    label: AgentStyle.displayName(for: seg.model),
                    shortLabel: AgentStyle.shortName(for: seg.model),
                    tokens: seg.tokens,
                    color: AgentStyle.color(for: seg.model),
                    iconClientID: seg.model,
                    detail: detail,
                    tooltip: agentTileTooltip(
                        seg,
                        topModels: topModels,
                        totalTokens: total
                    )
                )
            }
            TreemapGrid(
                items: items,
                highlightedID: agentTileSelection.hovered?.id,
                tapHint: L("Filter by agent"),
                onHoverTile: { agentTileSelection.hover($0) },
                onTapTile: { tile in
                    if !tile.item.isTail {
                        selectAgentFilter(tile.id)
                    }
                }
            )
            .frame(height: 126)
            let modelCount = period.modelTotals.count
            treemapFooterStrip(
                hovered: agentTileSelection.hovered,
                idleLeading: L("Click tile to filter"),
                idleTrailing: "\(Fmt.tokens(total)) · \(modelCount) \(prefersChinese ? "模型" : (modelCount == 1 ? "model" : "models"))"
            )
        }
    }

    private func treemapFooterStrip(
        hovered: TreemapTile?,
        idleLeading: String,
        idleTrailing: String?,
        isPinned: Bool = false,
        onUnpin: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 6) {
            CardHairline()
            Group {
                if let tile = hovered {
                    let pctText = TreemapGrid.sharePercentText(for: tile.share)
                    HStack(alignment: .center, spacing: 5) {
                        TreemapHoverIconView(item: tile.item)
                        Text(tile.item.label)
                            .font(ZType.microSemibold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                        if let detail = tile.item.detail, !detail.isEmpty {
                            Text("· \(detail)")
                                .font(ZType.micro.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        Text(Fmt.tokens(tile.item.tokens))
                            .font(ZType.microSemibold.monospacedDigit())
                            .foregroundStyle(.primary)
                            .fixedSize()
                        Text(pctText)
                            .font(ZType.microMedium.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), in: Capsule())
                            .fixedSize()
                        if isPinned, let onUnpin {
                            TreemapUnpinButton(action: onUnpin)
                        }
                    }
                    .transaction { $0.animation = nil }
                } else {
                    HStack(alignment: .center, spacing: 6) {
                        Text(idleLeading)
                            .font(ZType.micro.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let idleTrailing, !idleTrailing.isEmpty {
                            Text(idleTrailing)
                                .font(ZType.microMedium.monospacedDigit())
                                .foregroundStyle(Color.primary.opacity(0.82))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
            }
            .frame(height: 15)
        }
    }

    private func agentTileTooltip(_ segment: ModelSegment, topModels: [ModelSegment], totalTokens: Int) -> String {
        let shareText = DashboardView.shareText(segment.tokens, of: totalTokens)
        var lines = ["\(AgentStyle.displayName(for: segment.model)) · \(shareText)"]
        let topNames = topModels.prefix(4).map { "\($0.model) \(Fmt.tokens($0.tokens))" }
        if !topNames.isEmpty {
            lines.append(topNames.joined(separator: " · "))
        }
        lines.append(DashboardView.formatModelTooltip(segment, clients: [], chinese: prefersChinese))
        return lines.joined(separator: "\n")
    }

    private func selectAgentFilter(_ id: String?) {
        if let anim = ZMotion.state(reduceMotion: reduceMotion) {
            withAnimation(anim) { selectedModelAgent = id }
        } else {
            selectedModelAgent = id
        }
    }
}

// MARK: - Bottom Dock Bar (Isolated Hover State)

struct BottomDockBarView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let activePeriod: PeriodSnapshot
    let selectedPeriod: TimePeriod
    let periodOffset: Int
    let selectedModelAgent: String?
    let overrideLiveAgents: [LiveAgent]?
    let effectiveShowSettings: Bool
    let onFocusAgentFromLive: (String, (TimePeriod, Int)) -> Void
    let onScrollToSubscriptions: () -> Void

    @State private var hoveredDockAgent: LiveAgent?

    var body: some View {
        let live = overrideLiveAgents ?? store.liveAgents
        let snapshot = store.snapshot
        let calendar = snapshot?.calendar ?? .current
        let costSummary = DashboardView.dockPeriodCostSummary(
            store.subscriptions,
            in: activePeriod,
            calendar: calendar,
            chinese: prefersChinese
        )
        let todayActiveAgents = snapshot?.agents.filter { $0.isActiveToday && store.isAgentInstalled($0.id) } ?? []
        let maxIcons = costSummary.amount.count > 9 ? 4 : 5
        let shownLive = Array(live.prefix(maxIcons))
        let overflowLive = Array(live.dropFirst(maxIcons))
        let activeHoverAgent = hoveredDockAgent.flatMap { hovered in
            live.first(where: { $0.id == hovered.id })
        }
        let trayFill = Color.primary.opacity(colorScheme == .dark ? 0.065 : 0.045)
        let trayBorder = Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07)

        HStack(alignment: .center, spacing: 6) {
            if live.isEmpty {
                HStack(alignment: .center, spacing: 0) {
                    Image(systemName: "moon.zzz.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.secondary.opacity(0.68))
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.038),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06),
                        lineWidth: 0.5
                    )
                }
                .help(idleLiveTooltip(snapshot: snapshot, activeAgents: todayActiveAgents))
                .accessibilityLabel(L("All agents idle"))
            } else {
                HStack(alignment: .center, spacing: 5) {
                    LiveDot(active: store.isPopoverOpen, reduceMotion: reduceMotion)
                        .help(liveSummaryTooltip(live))

                    Rectangle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.11))
                        .frame(width: 0.5, height: 11)

                    HStack(alignment: .center, spacing: 4) {
                        ForEach(shownLive) { agent in
                            let target = snapshot.flatMap {
                                resolveAgentTarget(for: agent.id, snapshot: $0, activePeriod: activePeriod)
                            }
                            DockAgentLogoButton(
                                clientID: agent.id,
                                isSelected: selectedModelAgent == agent.id,
                                isClickable: target != nil,
                                tooltip: liveTooltip(agent, todayTotal: snapshot?.today.tokens ?? 0, clickable: target != nil),
                                onTap: target.map { resolved in
                                    { onFocusAgentFromLive(agent.id, resolved) }
                                },
                                onHoverChanged: { inside in
                                    let apply = {
                                        if inside {
                                            hoveredDockAgent = agent
                                        } else if hoveredDockAgent?.id == agent.id {
                                            hoveredDockAgent = nil
                                        }
                                    }
                                    if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                                        withAnimation(anim, apply)
                                    } else {
                                        apply()
                                    }
                                }
                            )
                        }
                    }

                    if !overflowLive.isEmpty {
                        dockOverflowMenu(
                            overflow: overflowLive,
                            snapshot: snapshot,
                            activePeriod: activePeriod
                        )
                    }
                }
                .padding(.leading, 6.5)
                .padding(.trailing, 4.5)
                .frame(height: 26)
                .background(trayFill, in: Capsule())
                .overlay { Capsule().strokeBorder(trayBorder, lineWidth: 0.5) }
                .overlay(alignment: .topLeading) {
                    if let hovered = activeHoverAgent {
                        dockHoverCallout(for: hovered)
                            .offset(y: -30)
                            .allowsHitTesting(false)
                            .transition(
                                ZMotion.shouldReduce(reduceMotion)
                                    ? .identity
                                    : .opacity.combined(with: .offset(y: 3))
                            )
                    }
                }
            }

            Spacer(minLength: 4)

            DockPeriodCostButton(
                summary: costSummary,
                tooltip: dockCostTooltip(costSummary, activePeriod: activePeriod),
                onTap: onScrollToSubscriptions
            )
            .layoutPriority(1)

            if let snapshot {
                exportMenu(snapshot, activePeriod: activePeriod)
            }
            Button {
                let toggle = { store.showQuotaSettings.toggle() }
                if let anim = ZMotion.state(reduceMotion: reduceMotion) {
                    withAnimation(anim, toggle)
                } else {
                    toggle()
                }
            } label: {
                Image(systemName: effectiveShowSettings ? "gearshape.fill" : "gearshape")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(ChromeIconButtonStyle(isActive: effectiveShowSettings))
            .help(L("Settings"))
            .accessibilityLabel(L("Settings"))
        }
        .padding(.horizontal, ZMetrics.contentPadding)
        .padding(.vertical, 6.5)
    }

    private func dockOverflowMenu(
        overflow: [LiveAgent],
        snapshot: UsageSnapshot?,
        activePeriod: PeriodSnapshot
    ) -> some View {
        let overflowSelected = selectedModelAgent.map { id in
            overflow.contains(where: { $0.id == id })
        } ?? false

        return Menu {
            ForEach(overflow) { agent in
                let target = snapshot.flatMap {
                    resolveAgentTarget(for: agent.id, snapshot: $0, activePeriod: activePeriod)
                }
                let name = AgentStyle.displayName(for: agent.id)
                let label = agent.today.tokens > 0
                    ? "\(name) · \(Fmt.tokens(agent.today.tokens))"
                    : name
                Button {
                    if let target {
                        onFocusAgentFromLive(agent.id, target)
                    }
                } label: {
                    if selectedModelAgent == agent.id {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
                .disabled(target == nil)
            }
        } label: {
            HStack(spacing: 2) {
                Text("+\(overflow.count)")
                    .font(ZType.microMedium.monospacedDigit())
                Image(systemName: "chevron.down")
                    .font(.system(size: 6.5, weight: .bold))
                    .opacity(0.75)
            }
            .foregroundStyle(overflowSelected ? Color.white : Color.secondary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(
                overflowSelected
                    ? Color.accentColor.opacity(0.92)
                    : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.065),
                in: Capsule()
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(overflow.map { AgentStyle.displayName(for: $0.id) }.joined(separator: " · "))
    }

    private func liveSummaryTooltip(_ live: [LiveAgent]) -> String {
        let activeText = prefersChinese ? "\(live.count) 个活跃" : "\(live.count) \(L("active"))"
        let hourTokens = live.compactMap(\.hour?.tokens).reduce(0, +)
        if hourTokens > 0 {
            return "\(L("WORKING NOW")) · \(activeText) · \(L("this hour")) \(Fmt.tokens(hourTokens))"
        }
        return "\(L("WORKING NOW")) · \(activeText)"
    }

    private func dockCostTooltip(
        _ summary: DashboardView.DockPeriodCostSummary,
        activePeriod: PeriodSnapshot
    ) -> String {
        let range = DashboardView.formatPeriodRangeLabel(
            activePeriod,
            referenceDate: store.snapshot?.generatedAt ?? Date(),
            calendar: store.snapshot?.calendar ?? .current,
            chinese: prefersChinese
        )
        return DashboardView.formatDockCostTooltip(
            summary,
            activePeriod: activePeriod,
            rangeLabel: range,
            chinese: prefersChinese
        )
    }

    private func idleLiveTooltip(snapshot: UsageSnapshot?, activeAgents: [AgentUsage]) -> String {
        var lines: [String] = [L("All agents idle")]
        if let lastRefresh = store.lastRefresh {
            lines.append("\(L("Last refreshed")) \(DashboardView.resetTimeFormatter.string(from: lastRefresh))")
        }
        if !activeAgents.isEmpty {
            let names = activeAgents.prefix(6).map { "\(AgentStyle.displayName(for: $0.id)) \(Fmt.tokens($0.today.tokens))" }
            lines.append(names.joined(separator: " · "))
        } else if let snapshot, snapshot.today.tokens > 0 {
            lines.append("\(L("today")) \(Fmt.tokens(snapshot.today.tokens))")
        } else {
            lines.append(L("No usage today"))
        }
        return lines.joined(separator: "\n")
    }

    private func resolveAgentTarget(
        for agentID: String,
        snapshot: UsageSnapshot,
        activePeriod: PeriodSnapshot
    ) -> (TimePeriod, Int)? {
        if activePeriod.modelsByAgent[agentID] != nil {
            return (selectedPeriod, periodOffset)
        }
        for period in TimePeriod.allCases where snapshot.period(period, offset: 0).modelsByAgent[agentID] != nil {
            return (period, 0)
        }
        return nil
    }

    private func dockHoverCallout(for hovered: LiveAgent) -> some View {
        let fill: Color = colorScheme == .dark
            ? Color(nsColor: .windowBackgroundColor).opacity(0.96)
            : Color.white.opacity(0.97)
        let border: Color = Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.12)

        return HStack(alignment: .center, spacing: 4) {
            Text(AgentStyle.displayName(for: hovered.id))
                .font(ZType.microSemibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if hovered.today.tokens > 0 {
                Text("· \(Fmt.tokens(hovered.today.tokens))")
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(fill, in: Capsule())
        .overlay { Capsule().strokeBorder(border, lineWidth: 0.6) }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 6, y: 2)
        .fixedSize()
    }

    private func liveTooltip(_ live: LiveAgent, todayTotal: Int, clickable: Bool) -> String {
        DashboardView.liveTooltip(live, todayTotal: todayTotal, clickable: clickable, chinese: prefersChinese)
    }

    private func exportMenu(_ snapshot: UsageSnapshot, activePeriod: PeriodSnapshot) -> some View {
        let activeYear = snapshot.calendar.component(.year, from: activePeriod.calendarStartDate)
        return ChromeIconMenuContainer { isHovering in
            Menu {
                Section(L("Monthly image")) {
                    ForEach(Array(snapshot.months.prefix(12))) { month in
                        Button(month.title) {
                            if let url = ReportExporter.saveImage(month, subscriptions: store.subscriptions) {
                                store.notifyExported(url: url)
                            }
                        }
                    }
                }
                Section(L("Yearly image")) {
                    ForEach(Array(snapshot.years.prefix(5))) { year in
                        Button(year.title) {
                            if let url = ReportExporter.saveImage(year, subscriptions: store.subscriptions) {
                                store.notifyExported(url: url)
                            }
                        }
                    }
                }
                Section(L("CSV detail")) {
                    Button(L("All months")) {
                        if let url = ReportExporter.saveCSV(snapshot.months, subscriptions: store.subscriptions) {
                            store.notifyExported(url: url)
                        }
                    }
                    Button(L("All years")) {
                        if let url = ReportExporter.saveYearCSV(snapshot.years, subscriptions: store.subscriptions) {
                            store.notifyExported(url: url)
                        }
                    }
                }
                if !store.subscriptions.isEmpty {
                    Section(L("Subscription ledger")) {
                        Button(prefersChinese ? "\(activeYear)年 " + L("Cost heatmap image (PNG)") : "\(activeYear) " + L("Cost heatmap image (PNG)")) {
                            if let url = SubscriptionLedgerExporter.saveImage(
                                year: activeYear,
                                subscriptions: store.subscriptions,
                                calendar: snapshot.calendar
                            ) {
                                store.notifyExported(url: url)
                            }
                        }
                        Button(L("Cost table (CSV)")) {
                            if let url = SubscriptionLedgerExporter.saveCSV(
                                year: nil,
                                subscriptions: store.subscriptions,
                                calendar: snapshot.calendar
                            ) {
                                store.notifyExported(url: url)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 2.5) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 11.5, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6.5, weight: .bold))
                        .opacity(0.8)
                }
                .foregroundStyle(isHovering ? .primary : .secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(L("Export reports"))
            .accessibilityLabel(L("Export reports"))
            .disabled(snapshot.months.isEmpty && store.subscriptions.isEmpty)
        }
    }
}

// MARK: - Shared Card Helper Views

private struct TokenBreakdownStripView: View {
    let total: Int
    let input: Int
    let output: Int
    let cacheRead: Int
    var reasoning: Int = 0
    let other: Int

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let cacheShare = total > 0 ? DashboardView.shareText(cacheRead, of: total) : nil
        let inShare = total > 0 ? DashboardView.shareText(input, of: total) : nil
        let reasonShare = (total > 0 && reasoning > 0) ? DashboardView.shareText(reasoning, of: total) : nil
        let outShare = total > 0 ? DashboardView.shareText(output, of: total) : nil
        let otherShare = (total > 0 && other > 0) ? DashboardView.shareText(other, of: total) : nil
        let otherColor = Color.secondary.opacity(colorScheme == .dark ? 0.55 : 0.45)

        let allKinds: [(id: String, color: Color, label: String, value: String, share: String?)] = {
            var list: [(id: String, color: Color, label: String, value: String, share: String?)] = [
                ("cache", ModelColor.cacheRead, L("cache"), Fmt.tokens(cacheRead), cacheShare),
                ("in", ModelColor.input, L("in"), Fmt.tokens(input), inShare),
            ]
            if reasoning > 0 {
                list.append(("reason", ModelColor.reasoning, L("reason (legend)"), Fmt.tokens(reasoning), reasonShare))
            }
            list.append(("out", ModelColor.output, L("out"), Fmt.tokens(output), outShare))
            if other > 0 {
                list.append(("other", otherColor, L("other (legend)"), Fmt.tokens(other), otherShare))
            }
            return list
        }()

        let coreKinds: [(id: String, color: Color, label: String, value: String, share: String?)] = {
            var list: [(id: String, color: Color, label: String, value: String, share: String?)] = [
                ("cache", ModelColor.cacheRead, L("cache"), Fmt.tokens(cacheRead), cacheShare),
                ("in", ModelColor.input, L("in"), Fmt.tokens(input), inShare),
            ]
            if reasoning > 0 {
                list.append(("reason", ModelColor.reasoning, L("reason (legend)"), Fmt.tokens(reasoning), reasonShare))
            }
            list.append(("out", ModelColor.output, L("out"), Fmt.tokens(output), outShare))
            return list
        }()

        ViewThatFits(in: .horizontal) {
            tokenBreakdownRow(allKinds, showShare: true, spacing: allKinds.count > 3 ? 4 : 6)
            tokenBreakdownRow(allKinds, showShare: false, spacing: allKinds.count > 3 ? 4 : 6)
            if other > 0 {
                tokenBreakdownRow(coreKinds, showShare: true, spacing: coreKinds.count > 3 ? 4 : 6)
                tokenBreakdownRow(coreKinds, showShare: false, spacing: coreKinds.count > 3 ? 4 : 6)
            }
        }
    }

    private func tokenBreakdownRow(
        _ items: [(id: String, color: Color, label: String, value: String, share: String?)],
        showShare: Bool,
        spacing: CGFloat
    ) -> some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Spacer(minLength: 3)
                }
                compactTokenKind(item.color, item.label, item.value, share: showShare ? item.share : nil)
            }
        }
    }

    private func compactTokenKind(_ color: Color, _ label: String, _ value: String, share: String? = nil) -> some View {
        HStack(alignment: .center, spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
            Text(label)
                .font(ZType.micro)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(ZType.captionSemibold.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let share {
                Text(share)
                    .font(ZType.micro.monospacedDigit())
                    .foregroundStyle(Color.secondary.opacity(0.88))
                    .lineLimit(1)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct TreemapHoverIconView: View {
    let item: TreemapItem

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let ring = Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)
        if item.isTail {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09))
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 13, height: 13)
        } else if let iconID = item.iconClientID {
            AgentIconView(clientID: iconID, size: 13, ringColor: ring)
        } else {
            ZStack {
                Circle()
                    .fill(item.color)
                Image(systemName: "sparkles")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(hoverBadgeGlyphColor(for: item.color))
                Circle()
                    .strokeBorder(ring, lineWidth: 0.5)
            }
            .frame(width: 13, height: 13)
        }
    }

    private func hoverBadgeGlyphColor(for color: Color) -> Color {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return .white }
        let lum = 0.299 * Double(rgb.redComponent)
            + 0.587 * Double(rgb.greenComponent)
            + 0.114 * Double(rgb.blueComponent)
        return lum > 0.60 ? Color.black.opacity(0.84) : .white
    }
}

private struct EmptyPeriodWellView: View {
    let icon: String
    let title: String
    var subtitle: String? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        MetricWell(horizontalPadding: 11, verticalPadding: 12, cornerRadius: 9) {
            HStack(alignment: .center, spacing: 9) {
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                        .frame(width: 24, height: 24)
                    Image(systemName: icon)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(ZType.rowTitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(ZType.micro.monospacedDigit())
                            .foregroundStyle(Color.secondary.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct DockAgentLogoButton: View {
    let clientID: String
    let isSelected: Bool
    let isClickable: Bool
    let tooltip: String
    let onTap: (() -> Void)?
    let onHoverChanged: (Bool) -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ringColor = Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.14)
        let hoverRing = Color.primary.opacity(colorScheme == .dark ? 0.42 : 0.26)
        let disabledBorder = Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.34 : 0.22)
                : (hovering ? 0.28 : 0.18)
        )
        let shouldScale = hovering && isClickable && !ZMotion.shouldReduce(reduceMotion)
        let badge = ZStack {
            AgentIconView(clientID: clientID, size: 18, ringColor: isClickable ? ringColor : nil)
                .opacity(isClickable ? 1.0 : 0.45)
                .shadow(
                    color: isClickable ? .black.opacity(colorScheme == .dark ? 0.28 : 0.10) : .clear,
                    radius: 1.2,
                    y: 0.5
                )

            if !isClickable {
                Circle()
                    .strokeBorder(
                        disabledBorder,
                        style: StrokeStyle(lineWidth: 1.0, dash: [2.5, 2.0])
                    )
                    .frame(width: 20, height: 20)
            } else if isSelected {
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 1.4)
                    .frame(width: 20, height: 20)
            } else if hovering {
                Circle()
                    .strokeBorder(hoverRing, lineWidth: 1.1)
                    .frame(width: 20, height: 20)
            }
        }
        .frame(width: 20, height: 20)
        .scaleEffect(shouldScale ? 1.09 : 1.0)
        .contentShape(Circle())
        .onHover { inside in
            if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                withAnimation(anim) { hovering = inside }
            } else {
                hovering = inside
            }
            onHoverChanged(inside)
        }

        Group {
            if let onTap, isClickable {
                Button(action: onTap) {
                    badge
                }
                .buttonStyle(.plain)
            } else {
                badge
            }
        }
        .help(tooltip)
        .accessibilityLabel(AgentStyle.displayName(for: clientID))
    }
}

private struct DockPeriodCostButton: View {
    let summary: DashboardView.DockPeriodCostSummary
    let tooltip: String
    let onTap: () -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fill = Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.11 : 0.065)
                : (hovering ? 0.08 : 0.045)
        )
        let border = Color.primary.opacity(
            colorScheme == .dark
                ? (hovering ? 0.16 : 0.10)
                : (hovering ? 0.12 : 0.07)
        )
        let amountColor: Color = summary.isZero
            ? .secondary
            : (summary.isNetIncome ? ZColor.positive(for: colorScheme) : .primary.opacity(0.9))

        return Button(action: onTap) {
            Group {
                if summary.isEstimatedAPI {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 3.5) {
                            Text("\(summary.tag) API")
                                .font(ZType.micro)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                            Text(summary.amount)
                                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(amountColor)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text("API")
                                .font(ZType.micro)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                            Text(summary.amount)
                                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(amountColor)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        Text(summary.amount)
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(amountColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .allowsTightening(true)
                    }
                } else if !summary.isZero && summary.estimatedCostUSD >= 0.005 {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 3.5) {
                            Text(summary.tag)
                                .font(ZType.micro)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                            Text(summary.amount)
                                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(amountColor)
                                .lineLimit(1)
                                .fixedSize()
                            Text("· API \(Fmt.usdCompact(summary.estimatedCostUSD))")
                                .font(ZType.micro.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 3.5) {
                            Text(summary.tag)
                                .font(ZType.micro)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                            Text(summary.amount)
                                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(amountColor)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        Text(summary.amount)
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(amountColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .allowsTightening(true)
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 3.5) {
                            Text(summary.tag)
                                .font(ZType.micro)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                            Text(summary.amount)
                                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(amountColor)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        Text(summary.amount)
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(amountColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .allowsTightening(true)
                    }
                }
            }
            .padding(.horizontal, 7.5)
            .frame(height: 22)
            .background(fill, in: Capsule())
            .overlay { Capsule().strokeBorder(border, lineWidth: 0.5) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if let anim = ZMotion.micro(reduceMotion: reduceMotion) {
                withAnimation(anim) { hovering = inside }
            } else {
                hovering = inside
            }
        }
        .help(tooltip)
        .accessibilityLabel(
            summary.isEstimatedAPI
                ? "\(L("Est. API Value")) \(summary.tag) \(summary.amount)"
                : "\(L("Total cost")) \(summary.tag) \(summary.amount)"
        )
    }
}

struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct HeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct FooterHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Pulsing "activity now" beacon for the working-now card: a green dot
/// with a CoreAnimation ring that expands and fades only while the popover
/// is visible and Reduce Motion is off.
struct LiveDot: View {
    var active: Bool
    var reduceMotion: Bool = false

    var body: some View {
        let shouldPulse = active && !reduceMotion && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        ZStack {
            if shouldPulse {
                CoreAnimationPulseRing()
            } else if active {
                Circle()
                    .fill(Color.green.opacity(0.22))
                    .frame(width: 12, height: 12)
            }
            Circle()
                .fill(Color.green)
                .frame(width: 7, height: 7)
        }
        .frame(width: 13, height: 13)
    }
}

private struct CoreAnimationPulseRing: NSViewRepresentable {
    func makeNSView(context: Context) -> PulseRingNSView {
        PulseRingNSView(frame: NSRect(x: 0, y: 0, width: 13, height: 13))
    }

    func updateNSView(_ nsView: PulseRingNSView, context: Context) {
        nsView.startAnimatingIfNeeded()
    }

    static func dismantleNSView(_ nsView: PulseRingNSView, coordinator: ()) {
        nsView.stopAnimating()
    }
}

private final class PulseRingNSView: NSView {
    private let ringLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        let size: CGFloat = 7
        ringLayer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        ringLayer.position = CGPoint(x: frameRect.width / 2, y: frameRect.height / 2)
        ringLayer.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: size, height: size), transform: nil)
        ringLayer.fillColor = nil
        ringLayer.strokeColor = NSColor.systemGreen.cgColor
        ringLayer.lineWidth = 1.5
        ringLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer?.addSublayer(ringLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        ringLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        ringLayer.strokeColor = NSColor.systemGreen.cgColor
    }

    func startAnimatingIfNeeded() {
        guard ringLayer.animation(forKey: "pulse") == nil else { return }
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.0
        scale.toValue = 2.1

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.7
        fade.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 1.4
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = false
        ringLayer.add(group, forKey: "pulse")
    }

    func stopAnimating() {
        ringLayer.removeAllAnimations()
    }
}
