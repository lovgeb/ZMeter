#if DEBUG
    import AppKit
    import SwiftUI
    import ZMeterCore

    /// Headless visual snapshot harness activated ONLY when `ZMETER_SNAPSHOT_DIR`
    /// is set in the environment so normal launches have zero overhead.
    @MainActor
    enum DebugSnapshot {
        private static var didCapture = false

        static var isRequested: Bool {
            guard let dir = ProcessInfo.processInfo.environment["ZMETER_SNAPSHOT_DIR"] else {
                return false
            }
            return !dir.isEmpty
        }

        static func captureIfRequested(store: Store) {
            guard !didCapture,
                  let dirPath = ProcessInfo.processInfo.environment["ZMETER_SNAPSHOT_DIR"],
                  !dirPath.isEmpty,
                  let snapshot = store.snapshot else { return }

            didCapture = true
            let dir = URL(filePath: dirPath)
            try? FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )

            if ProcessInfo.processInfo.environment["ZMETER_SNAPSHOT_EN_ONLY"] == "1" {
                let enDark = DashboardView(unclipped: true, isSnapshot: true).environmentObjects(from: store)
                render(enDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_en_dark.png"))
                print("[ZMeter] DebugSnapshot EN captured to \(dir.path(percentEncoded: false))")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    fflush(stdout)
                    exit(0)
                }
                return
            }

            // 1. Default clipped popover Dark & Light
            let dashDark = DashboardView(isSnapshot: true).environmentObjects(from: store)
            render(dashDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_dark.png"))

            let dashLight = DashboardView(isSnapshot: true).environmentObjects(from: store)
            render(dashLight, appearance: .aqua, to: dir.appending(component: "dashboard_light.png"))

            // 2. Unclipped full dashboard Dark & Light
            let unclippedDark = DashboardView(unclipped: true, isSnapshot: true).environmentObjects(from: store)
            render(unclippedDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_unclipped_dark.png"))

            let unclippedLight = DashboardView(unclipped: true, isSnapshot: true).environmentObjects(from: store)
            render(unclippedLight, appearance: .aqua, to: dir.appending(component: "dashboard_unclipped_light.png"))

            // 3. Usage Flow Month with top agent selected (Dark & Light)
            let topAgent = snapshot.period(.month).agentTotals
                .first(where: { store.isAgentInstalled($0.model) })?.model
                ?? snapshot.period(.month).agentTotals.first?.model
            let drilldownDark = DashboardView(
                unclipped: true,
                isSnapshot: true,
                initialPeriod: .month,
                initialSelectedAgent: topAgent
            ).environmentObjects(from: store)
            render(drilldownDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_drilldown_dark.png"))

            let drilldownLight = DashboardView(
                unclipped: true,
                isSnapshot: true,
                initialPeriod: .month,
                initialSelectedAgent: topAgent
            ).environmentObjects(from: store)
            render(drilldownLight, appearance: .aqua, to: dir.appending(component: "dashboard_drilldown_light.png"))

            // 3b. Usage Flow hovered model node preview (Dark & Light)
            if let topTimeModel = snapshot.period(.month).modelTotals.first?.model {
                let hoverDark = DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    initialPeriod: .month,
                    previewHoveredTimeModel: topTimeModel
                ).environmentObjects(from: store)
                render(hoverDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_time_hover_dark.png"))

                let hoverLight = DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    initialPeriod: .month,
                    previewHoveredTimeModel: topTimeModel
                ).environmentObjects(from: store)
                render(hoverLight, appearance: .aqua, to: dir.appending(component: "dashboard_time_hover_light.png"))

                if let topAgent {
                    let crossHoverDark = DashboardView(
                        unclipped: true,
                        isSnapshot: true,
                        initialPeriod: .month,
                        initialSelectedAgent: topAgent,
                        previewHoveredTimeModel: topTimeModel
                    ).environmentObjects(from: store)
                    render(
                        crossHoverDark,
                        appearance: .darkAqua,
                        to: dir.appending(component: "usageflow_pinned_hover_other_dark.png")
                    )

                    let crossHoverLight = DashboardView(
                        unclipped: true,
                        isSnapshot: true,
                        initialPeriod: .month,
                        initialSelectedAgent: topAgent,
                        previewHoveredTimeModel: topTimeModel
                    ).environmentObjects(from: store)
                    render(
                        crossHoverLight,
                        appearance: .aqua,
                        to: dir.appending(component: "usageflow_pinned_hover_other_light.png")
                    )
                }
            }

            // 3b2. Direct single-flow ribbon hover preview (Dark & Light)
            let monthPeriod = snapshot.period(.month)
            let flowGraph = SankeyGraphBuilder.build(
                period: monthPeriod,
                options: SankeyGraphBuildOptions(
                    chinese: true,
                    isAgentInstalled: { store.isAgentInstalled($0) }
                )
            )
            if let topFlow = flowGraph.flows.max(by: { $0.tokens < $1.tokens }) {
                let innerWidth = ZMetrics.popoverWidth - ZMetrics.contentPadding * 2 - ZMetrics.cardPadding * 2
                var flowMetrics = SankeyLayoutMetrics.default
                flowMetrics.rightLabelWidth = SankeyFlowCache.adaptiveRightLabelWidth(for: flowGraph)
                let flowLayout = SankeyLayout.compute(graph: flowGraph, width: innerWidth, metrics: flowMetrics)
                let flowColors = ModelColor.assign(
                    flowGraph.models.filter { !$0.isTail }.sorted { $0.tokens > $1.tokens }.map(\.id)
                )
                let flowView = SankeyDiagramView(
                    layout: flowLayout,
                    modelColors: flowColors,
                    activeTarget: .flow(agentID: topFlow.agentID, modelID: topFlow.modelID),
                    pinnedTarget: nil,
                    selectedAgentID: nil,
                    chinese: true,
                    onHover: { _ in },
                    onEndHover: { _ in },
                    onTapAgent: { _ in },
                    onTapModel: { _ in },
                    onTapFlow: { _ in },
                    onTapBackground: {}
                )
                .padding(ZMetrics.cardPadding)
                .cardSurface()
                .padding(ZMetrics.contentPadding)
                render(flowView, appearance: .darkAqua, to: dir.appending(component: "usageflow_flow_hover_dark.png"))
                render(flowView, appearance: .aqua, to: dir.appending(component: "usageflow_flow_hover_light.png"))
            }

            // 3c. Historical period navigation & Year view
            let prevMonthDark = DashboardView(
                unclipped: true,
                isSnapshot: true,
                initialPeriod: .month,
                initialPeriodOffset: -1
            ).environmentObjects(from: store)
            render(prevMonthDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_prev_month_dark.png"))

            let yearDark = DashboardView(
                unclipped: true,
                isSnapshot: true,
                initialPeriod: .year
            ).environmentObjects(from: store)
            render(yearDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_year_dark.png"))

            // 4. Idle & Active Working-Now Card previews (Dark & Light)
            let idleDark = DashboardView(
                unclipped: true,
                isSnapshot: true,
                overrideLiveAgents: []
            ).environmentObjects(from: store)
            render(idleDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_idle_dark.png"))

            let idleLight = DashboardView(
                unclipped: true,
                isSnapshot: true,
                overrideLiveAgents: []
            ).environmentObjects(from: store)
            render(idleLight, appearance: .aqua, to: dir.appending(component: "dashboard_idle_light.png"))

            let sampleLive = buildSampleLiveAgents(from: snapshot)
            if !sampleLive.isEmpty {
                let liveDark = DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    overrideLiveAgents: sampleLive
                ).environmentObjects(from: store)
                render(liveDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_live_dark.png"))

                let liveLight = DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    overrideLiveAgents: sampleLive
                ).environmentObjects(from: store)
                render(liveLight, appearance: .aqua, to: dir.appending(component: "dashboard_live_light.png"))
            }

            // 5. Subscriptions Edit Mode (Dark & Light)
            let subPreviewStore = makeSampleSubscriptionStore(from: store)
            let subsEditDark = DashboardView(
                unclipped: true,
                isSnapshot: true,
                initialEditingSubs: true
            ).environmentObjects(from: subPreviewStore)
            render(subsEditDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_subs_edit_dark.png"))

            let subsEditLight = DashboardView(
                unclipped: true,
                isSnapshot: true,
                initialEditingSubs: true
            ).environmentObjects(from: subPreviewStore)
            render(subsEditLight, appearance: .aqua, to: dir.appending(component: "dashboard_subs_edit_light.png"))

            let ledgerYear = snapshot.calendar.component(.year, from: snapshot.generatedAt)
            if let ledgerPNG = SubscriptionLedgerExporter.imageData(
                year: ledgerYear,
                subscriptions: subPreviewStore.subscriptions,
                calendar: snapshot.calendar
            ) {
                try? ledgerPNG.write(
                    to: dir.appending(component: "subscription_ledger_report.png"),
                    options: .atomic
                )
            }

            let quickAddCard = SubscriptionSectionView(
                snapshot: snapshot,
                period: snapshot.period(.month),
                initialEditing: false,
                initialQuickAdd: true,
                initialDraftAgentID: "antigravity-cli"
            )
            .environmentObjects(from: subPreviewStore)
            .padding(ZMetrics.contentPadding)
            .frame(width: ZMetrics.popoverWidth)
            render(quickAddCard, appearance: .aqua, to: dir.appending(component: "subscription_quick_add_light.png"))
            render(quickAddCard, appearance: .darkAqua, to: dir.appending(component: "subscription_quick_add_dark.png"))

            // 6. Hero Quotas in Chinese Dark Mode (with deterministic fallback if remote quotas haven't arrived)
            let shownIDs = Set(store.statusBarQuotas.map(\.accountKey))
            let existingExtraQuotas = store.quotas.filter { !shownIDs.contains($0.accountKey) && !$0.metrics.isEmpty }
            let zhQuotas = existingExtraQuotas.isEmpty ? sampleExtraQuotas() : store.quotas
            let quotasZhDark = DashboardView(
                unclipped: true,
                isSnapshot: true,
                overrideQuotas: zhQuotas
            ).environmentObjects(from: store)
            render(quotasZhDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_quotas_zh_dark.png"))

            // 7. Quota Display Settings Window (Dark & Light) + StatusBar 1-3 provider style previews
            let settingsStore = makeSampleSettingsStore(from: store)
            let settingsState = SettingsWindowState(selectedTab: .menuBar)
            let settingsDark = SettingsWindowView(state: settingsState)
                .environmentObjects(from: settingsStore)
            render(settingsDark, appearance: .darkAqua, to: dir.appending(component: "dashboard_settings_dark.png"))

            let settingsLight = SettingsWindowView(state: settingsState)
                .environmentObjects(from: settingsStore)
            render(settingsLight, appearance: .aqua, to: dir.appending(component: "dashboard_settings_light.png"))

            let generalState = SettingsWindowState(selectedTab: .general)
            render(
                QuotaSettingsView(selectedTab: generalState.selectedTab)
                    .padding(ZMetrics.contentPadding)
                    .environmentObjects(from: settingsStore)
                    .frame(width: ZMetrics.popoverWidth),
                appearance: .aqua,
                to: dir.appending(component: "settings_general_light.png")
            )
            render(
                QuotaSettingsView(selectedTab: generalState.selectedTab)
                    .padding(ZMetrics.contentPadding)
                    .environmentObjects(from: settingsStore)
                    .frame(width: ZMetrics.popoverWidth),
                appearance: .darkAqua,
                to: dir.appending(component: "settings_general_dark.png")
            )

            let providersState = SettingsWindowState(selectedTab: .providers)
            render(
                QuotaSettingsView(selectedTab: providersState.selectedTab)
                    .padding(ZMetrics.contentPadding)
                    .environmentObjects(from: settingsStore)
                    .frame(width: ZMetrics.popoverWidth),
                appearance: .aqua,
                to: dir.appending(component: "settings_providers_light.png")
            )
            render(
                QuotaSettingsView(selectedTab: providersState.selectedTab)
                    .padding(ZMetrics.contentPadding)
                    .environmentObjects(from: settingsStore)
                    .frame(width: ZMetrics.popoverWidth),
                appearance: .darkAqua,
                to: dir.appending(component: "settings_providers_dark.png")
            )

            let menuBarContentState = SettingsWindowState(selectedTab: .menuBar)
            render(
                QuotaSettingsView(selectedTab: menuBarContentState.selectedTab)
                    .padding(ZMetrics.contentPadding)
                    .environmentObjects(from: settingsStore)
                    .frame(width: ZMetrics.popoverWidth),
                appearance: .aqua,
                to: dir.appending(component: "settings_menubar_light.png")
            )
            render(
                QuotaSettingsView(selectedTab: menuBarContentState.selectedTab)
                    .padding(ZMetrics.contentPadding)
                    .environmentObjects(from: settingsStore)
                    .frame(width: ZMetrics.popoverWidth),
                appearance: .darkAqua,
                to: dir.appending(component: "settings_menubar_dark.png")
            )

            let mixedSettingsStore = makeSampleSettingsStore(from: store)
            mixedSettingsStore.quotaSettings = QuotaDisplaySettings(
                statusBarStyle: .rings,
                ringStyle: .rainbowSegments,
                providerStyles: [
                    "google-one": .bars,
                    "claude": .progressiveRings
                ],
                statusBarProviderKeys: ["z.ai", "google-one", "claude"],
                todayCardProviderKeys: [],
                hasCustomized: true
            )
            let settingsMixedDark = SettingsWindowView(state: settingsState)
                .environmentObjects(from: mixedSettingsStore)
            render(
                settingsMixedDark,
                appearance: .darkAqua,
                to: dir.appending(component: "dashboard_settings_mixed_dark.png")
            )

            let settingsMixedLight = SettingsWindowView(state: settingsState)
                .environmentObjects(from: mixedSettingsStore)
            render(
                settingsMixedLight,
                appearance: .aqua,
                to: dir.appending(component: "dashboard_settings_mixed_light.png")
            )

            let statusBarGrid = statusBarPreviewGrid()
            render(statusBarGrid, appearance: .darkAqua, to: dir.appending(component: "statusbar_styles_dark.png"))
            render(statusBarGrid, appearance: .aqua, to: dir.appending(component: "statusbar_styles_light.png"))

            // 8. Monthly & Yearly Report Cards (ImageRenderer 2x, fixed light)
            if let month = snapshot.months.first {
                renderReport(
                    month,
                    subscriptions: store.subscriptions,
                    to: dir.appending(component: "report_month.png")
                )
            }
            if let year = snapshot.years.first {
                renderReport(year, subscriptions: store.subscriptions, to: dir.appending(component: "report_year.png"))
            }

            print("[ZMeter] DebugSnapshot captured to \(dir.path(percentEncoded: false))")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                fflush(stdout)
                exit(0)
            }
        }

        private static func makeSampleSubscriptionStore(from base: Store) -> Store {
            let hasDatedCurrentYear: Bool = {
                guard let snap = base.snapshot else { return false }
                let year = snap.calendar.component(.year, from: snap.generatedAt)
                return base.subscriptions.values.joined().contains { sub in
                    guard sub.isValid, let key = sub.startDate,
                          let date = SubscriptionFmt.date(from: key, calendar: snap.calendar) else { return false }
                    return snap.calendar.component(.year, from: date) == year
                }
            }()
            if hasDatedCurrentYear {
                return base
            }
            let previewStore = Store()
            previewStore.snapshot = base.snapshot
            previewStore.liveAgents = base.liveAgents
            previewStore.lastRefresh = base.lastRefresh
            let cal = base.snapshot?.calendar ?? .current
            let year = cal.component(.year, from: base.snapshot?.generatedAt ?? Date())
            previewStore.subscriptions = [
                "claude": [
                    AgentSubscription(
                        amount: 140,
                        currency: .cny,
                        cycle: .monthly,
                        startDate: String(format: "%04d-12-01", year)
                    ),
                    AgentSubscription(
                        amount: -220,
                        currency: .cny,
                        cycle: .monthly,
                        startDate: String(format: "%04d-12-07", year)
                    )
                ],
                "antigravity": [
                    AgentSubscription(
                        amount: 20,
                        currency: .usd,
                        cycle: .monthly,
                        startDate: String(format: "%04d-12-10", year)
                    ),
                    AgentSubscription(
                        amount: -180,
                        currency: .cny,
                        cycle: .weekly,
                        startDate: String(format: "%04d-12-10", year)
                    )
                ],
                "codex": [
                    AgentSubscription(
                        amount: -95,
                        currency: .cny,
                        cycle: .daily,
                        startDate: String(format: "%04d-12-14", year)
                    )
                ]
            ]
            return previewStore
        }

        private static func makeSampleSettingsStore(from base: Store) -> Store {
            let previewStore = Store()
            previewStore.snapshot = base.snapshot
            previewStore.liveAgents = base.liveAgents
            previewStore.subscriptions = base.subscriptions
            previewStore.lastRefresh = base.lastRefresh
            previewStore.quotas = [
                ProviderQuota(
                    provider: "Z.ai",
                    plan: "GLM Coding Max",
                    sessionRemainingPercent: 88,
                    sessionResetsAt: nil,
                    weeklyRemainingPercent: 42,
                    weeklyResetsAt: nil,
                    metrics: [
                        QuotaMetricItem(label: "Session", remainingPercent: 88, remainingLabel: nil, resetsAt: nil),
                        QuotaMetricItem(label: "Weekly", remainingPercent: 42, remainingLabel: nil, resetsAt: nil)
                    ]
                ),
                ProviderQuota(
                    provider: "Google One",
                    plan: "AI Ultra",
                    sessionRemainingPercent: 72,
                    sessionResetsAt: nil,
                    weeklyRemainingPercent: 25,
                    weeklyResetsAt: nil,
                    metrics: [
                        QuotaMetricItem(label: "5h", remainingPercent: 72, remainingLabel: nil, resetsAt: nil),
                        QuotaMetricItem(label: "Weekly", remainingPercent: 25, remainingLabel: nil, resetsAt: nil)
                    ]
                ),
                ProviderQuota(
                    provider: "Claude",
                    plan: "Max",
                    sessionRemainingPercent: 60,
                    sessionResetsAt: nil,
                    weeklyRemainingPercent: 90,
                    weeklyResetsAt: nil,
                    metrics: [
                        QuotaMetricItem(label: "5h", remainingPercent: 60, remainingLabel: nil, resetsAt: nil),
                        QuotaMetricItem(label: "7d", remainingPercent: 90, remainingLabel: nil, resetsAt: nil)
                    ]
                ),
                ProviderQuota(
                    provider: "Copilot",
                    plan: "Individual",
                    sessionRemainingPercent: nil,
                    sessionResetsAt: nil,
                    weeklyRemainingPercent: nil,
                    weeklyResetsAt: nil,
                    metrics: [
                        QuotaMetricItem(
                            label: "Chat",
                            remainingPercent: 100,
                            remainingLabel: "200/200 left",
                            resetsAt: nil
                        ),
                        QuotaMetricItem(
                            label: "Completions",
                            remainingPercent: 100,
                            remainingLabel: "2000/2000 left",
                            resetsAt: nil
                        ),
                        QuotaMetricItem(
                            label: "Premium",
                            remainingPercent: 0,
                            remainingLabel: "0/0 left",
                            resetsAt: nil
                        )
                    ]
                )
            ]
            previewStore.unavailableQuotaProviders = []
            previewStore.quotaSettings = QuotaDisplaySettings(
                statusBarStyle: .rings,
                ringStyle: .rainbowSegments,
                statusBarProviderKeys: ["z.ai", "google-one"],
                todayCardProviderKeys: [],
                hasCustomized: true
            )
            return previewStore
        }

        private static func statusBarPreviewGrid() -> some View {
            let samples = [
                ProviderQuota(
                    provider: "Z.ai",
                    plan: "",
                    sessionRemainingPercent: 88,
                    sessionResetsAt: nil,
                    weeklyRemainingPercent: 42,
                    weeklyResetsAt: nil,
                    metrics: []
                ),
                ProviderQuota(
                    provider: "Google One",
                    plan: "",
                    sessionRemainingPercent: 72,
                    sessionResetsAt: nil,
                    weeklyRemainingPercent: 25,
                    weeklyResetsAt: nil,
                    metrics: []
                ),
                ProviderQuota(
                    provider: "Claude",
                    plan: "",
                    sessionRemainingPercent: 54,
                    sessionResetsAt: nil,
                    weeklyRemainingPercent: 80,
                    weeklyResetsAt: nil,
                    metrics: []
                )
            ]
            let milestones: [(label: String, pct: Double?)] = [
                ("100%", 100),
                ("6/7", 600.0 / 7.0),
                ("5/7", 500.0 / 7.0),
                ("4/7", 400.0 / 7.0),
                ("3/7", 300.0 / 7.0),
                ("2/7", 200.0 / 7.0),
                ("1/7", 100.0 / 7.0),
                ("0%", 0),
                ("nil", nil)
            ]
            return VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Providers (1–3) · All Styles")
                        .font(ZType.captionSemibold)
                        .foregroundStyle(.secondary)
                    ForEach(1 ... 3, id: \.self) { count in
                        let slice = Array(samples.prefix(count))
                        HStack(spacing: 10) {
                            Text("\(count) provider\(count > 1 ? "s" : "")")
                                .font(ZType.captionMedium)
                                .frame(width: 72, alignment: .leading)
                            ForEach(StatusBarRingStyle.allCases) { ringStyle in
                                MetricWell(horizontalPadding: 8, verticalPadding: 4, cornerRadius: 6) {
                                    HStack(spacing: 6) {
                                        StatusBarQuotaGauge(
                                            mode: .rings(slice, style: ringStyle, quotaOrientation: .remaining),
                                            quotaOrientation: .remaining
                                        )
                                        Text("1.2M")
                                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                                            .lineLimit(1)
                                            .fixedSize()
                                    }
                                }
                            }
                            MetricWell(horizontalPadding: 8, verticalPadding: 4, cornerRadius: 6) {
                                HStack(spacing: 6) {
                                    StatusBarQuotaGauge(
                                        mode: .bars(slice, quotaOrientation: .remaining),
                                        quotaOrientation: .remaining
                                    )
                                    Text("1.2M")
                                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                                        .lineLimit(1)
                                        .fixedSize()
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Mixed Per-Provider Styles")
                        .font(ZType.captionSemibold)
                        .foregroundStyle(.secondary)
                    let mixedCombinations: [(label: String, mode: StatusBarQuotaMode)] = [
                        (
                            "7-Day + Bars",
                            StatusBarQuotaMode(items: [
                                StatusBarQuotaItem(quota: samples[0], style: .rainbowRings),
                                StatusBarQuotaItem(quota: samples[1], style: .bars)
                            ])
                        ),
                        (
                            "7-Day + 7-Fill + Bars",
                            StatusBarQuotaMode(items: [
                                StatusBarQuotaItem(quota: samples[0], style: .rainbowRings),
                                StatusBarQuotaItem(quota: samples[1], style: .progressiveRings),
                                StatusBarQuotaItem(quota: samples[2], style: .bars)
                            ])
                        ),
                        (
                            "Bars + Classic + 7-Day",
                            StatusBarQuotaMode(items: [
                                StatusBarQuotaItem(quota: samples[0], style: .bars),
                                StatusBarQuotaItem(quota: samples[1], style: .monochromeRings),
                                StatusBarQuotaItem(quota: samples[2], style: .rainbowRings)
                            ])
                        )
                    ]
                    HStack(spacing: 10) {
                        ForEach(mixedCombinations, id: \.label) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                MetricWell(horizontalPadding: 8, verticalPadding: 4, cornerRadius: 6) {
                                    HStack(spacing: 6) {
                                        StatusBarQuotaGauge(
                                            mode: entry.mode,
                                            quotaOrientation: entry.mode.quotaOrientation
                                        )
                                        Text("1.2M")
                                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                                            .lineLimit(1)
                                            .fixedSize()
                                    }
                                }
                                Text(entry.label)
                                    .font(ZType.micro)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("7-Day Weekly Progression (17pt & 34pt)")
                        .font(ZType.captionSemibold)
                        .foregroundStyle(.secondary)
                    ForEach([StatusBarRingStyle.rainbowSegments, .progressiveRainbow], id: \.self) { style in
                        HStack(alignment: .center, spacing: 10) {
                            Text(style == .rainbowSegments ? "Scheme A" : "Scheme B")
                                .font(ZType.captionMedium)
                                .frame(width: 72, alignment: .leading)
                            ForEach(Array(milestones.enumerated()), id: \.offset) { _, step in
                                VStack(spacing: 4) {
                                    QuotaRings(session: 75, weekly: step.pct, ringStyle: style)
                                        .frame(width: 17, height: 17)
                                    QuotaRings(session: 75, weekly: step.pct, ringStyle: style)
                                        .frame(width: 17, height: 17)
                                        .scaleEffect(2)
                                        .frame(width: 34, height: 34)
                                    Text(step.label)
                                        .font(ZType.micro.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 38)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }

        private static func buildSampleLiveAgents(from snapshot: UsageSnapshot) -> [LiveAgent] {
            let sorted = snapshot.agents.sorted {
                if $0.today.tokens != $1.today.tokens { return $0.today.tokens > $1.today.tokens }
                return $0.month.tokens > $1.month.tokens
            }
            return sorted.prefix(2).enumerated().map { idx, agent in
                let models = agent.models.prefix(2).map(\.model)
                return LiveAgent(
                    id: agent.id,
                    hour: idx == 0 && agent.today.tokens > 0
                        ? LiveAgent.HourStat(tokens: agent.today.tokens, messages: max(agent.today.messages, 12))
                        : nil,
                    lastActivity: idx == 0 ? nil : Date().addingTimeInterval(-180),
                    today: agent.today,
                    models: models.isEmpty ? ["glm-5.3-flash"] : models
                )
            }
        }

        private static func sampleExtraQuotas() -> [ProviderQuota] {
            [
                ProviderQuota(
                    provider: "Copilot",
                    plan: "Pro",
                    sessionRemainingPercent: nil,
                    sessionResetsAt: nil,
                    weeklyRemainingPercent: nil,
                    weeklyResetsAt: nil,
                    metrics: [
                        QuotaMetricItem(label: "Chat", remainingPercent: 100, remainingLabel: nil, resetsAt: nil),
                        QuotaMetricItem(
                            label: "Completions",
                            remainingPercent: 100,
                            remainingLabel: nil,
                            resetsAt: nil
                        ),
                        QuotaMetricItem(label: "Premium", remainingPercent: 0, remainingLabel: nil, resetsAt: nil)
                    ]
                )
            ]
        }

        private static func render(
            _ view: some View,
            appearance name: NSAppearance.Name,
            to url: URL
        ) {
            let appearance = NSAppearance(named: name)
            let wrapped = view
                .environment(\.colorScheme, name == .darkAqua ? .dark : .light)
                .background(Color(nsColor: .windowBackgroundColor))

            let hosting = NSHostingView(rootView: wrapped)
            hosting.appearance = appearance
            hosting.wantsLayer = true
            hosting.layoutSubtreeIfNeeded()

            let size = hosting.fittingSize
            let width = max(ceil(size.width), 320)
            let height = max(ceil(size.height), 200)
            let frame = NSRect(x: 0, y: 0, width: width, height: height)

            let window = NSWindow(
                contentRect: frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.isOpaque = true
            window.backgroundColor = NSColor.windowBackgroundColor
            window.contentView = hosting
            hosting.frame = frame
            window.displayIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            hosting.layoutSubtreeIfNeeded()

            let scale: CGFloat = 2.0
            let pixelW = Int(width * scale)
            let pixelH = Int(height * scale)

            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return }
            rep.size = NSSize(width: width, height: height)

            hosting.cacheDisplay(in: hosting.bounds, to: rep)

            if isLikelyBlank(rep), let layer = hosting.layer, let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = ctx
                ctx.cgContext.scaleBy(x: scale, y: scale)
                layer.render(in: ctx.cgContext)
                NSGraphicsContext.restoreGraphicsState()
            }

            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: url, options: .atomic)
            }
            window.close()
        }

        private static func isLikelyBlank(_ rep: NSBitmapImageRep) -> Bool {
            guard let data = rep.bitmapData else { return true }
            let totalBytes = rep.bytesPerRow * rep.pixelsHigh
            var nonZero = 0
            let step = max(1, totalBytes / 4000)
            var i = 0
            while i < totalBytes {
                if data[i] != 0 { nonZero += 1 }
                i += step
            }
            return nonZero < 5
        }

        private static func renderReport(
            _ data: some ReportData,
            subscriptions: [String: [AgentSubscription]],
            to url: URL
        ) {
            let clientIDs = Array(Set(data.agents.map(\.id)).union(subscriptions.keys))
            AgentIcon.prewarmSync(clientIDs: clientIDs)
            guard let png = ExportPipeline.renderPNG(
                ReportCardView(data: data, generatedAt: Date(), subscriptions: subscriptions)
            ) else { return }
            try? png.write(to: url, options: .atomic)
        }
    }
#endif
