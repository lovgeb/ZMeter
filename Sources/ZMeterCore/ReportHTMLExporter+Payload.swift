import Foundation

extension ReportHTMLExporter {
    static func buildPayload(
        for report: some ReportData,
        options: ReportHTMLOptions
    ) -> HTMLPayload {
        let bounds = ReportPeriodBounds.parse(forReportKey: report.key, calendar: options.calendar)
        let isWeekly = bounds?.period == .week
        let span = ReportProjection.periodSpan(
            for: report.key,
            at: options.generatedAt,
            calendar: options.calendar
        )
        let colorRank = buildColorRank(for: report)
        let agentRows = buildAgentRows(for: report, colorRank: colorRank)
        let modelRows = buildModelRows(for: report)
        let days = buildDayItems(
            for: report,
            bounds: bounds,
            span: span,
            options: options,
            colorRank: colorRank
        )
        return assemblePayload(
            report: report,
            options: options,
            isWeekly: isWeekly,
            days: days,
            rows: (agents: agentRows, models: modelRows)
        )
    }

    private static func assemblePayload(
        report: some ReportData,
        options: ReportHTMLOptions,
        isWeekly: Bool,
        days: [HTMLDayItem],
        rows: (agents: [HTMLAgentRow], models: [HTMLModelRow])
    ) -> HTMLPayload {
        let isChinese = options.chinese
        let peakDay = days.filter { !$0.upcoming && $0.tokens > 0 }.max { $0.tokens < $1.tokens }
        let cachePct = PromptCacheMetrics.hitRate(
            input: report.input,
            cacheRead: report.cacheRead,
            cacheWrite: report.cacheWrite
        ).map { Int(($0 * 100).rounded()) }
        return HTMLPayload(
            lang: isChinese ? "zh-CN" : "en",
            eyebrow: resolveEyebrow(isWeekly: isWeekly, chinese: isChinese),
            title: resolveTitle(for: report, calendar: options.calendar, chinese: isChinese),
            key: report.key,
            isWeekly: isWeekly,
            generatedLabel: formatTimestamp(
                options.generatedAt,
                calendar: options.calendar,
                chinese: isChinese
            ),
            totalTokens: report.tokens,
            totalMessages: report.messages,
            activeDays: report.activeDays,
            cacheRead: report.cacheRead,
            cacheReadPercent: cachePct,
            deltaBadge: options.comparison?.formattedDeltaBadge(chinese: isChinese),
            deltaPositive: options.comparison?.isPositive ?? false,
            deltaNeutral: options.comparison?.isNeutral ?? true,
            topAgentName: rows.agents.first?.name,
            topAgentShare: rows.agents.first.map { Int(($0.share * 100).rounded()) },
            topModelName: rows.models.first?.model,
            peakDayLabel: peakDay?.shortLabel,
            peakDayTokens: peakDay?.tokens ?? 0,
            palette: paletteHex,
            agentNames: Dictionary(
                uniqueKeysWithValues: report.agents.map { ($0.id, AgentNaming.displayName(for: $0.id)) }
            ),
            days: days,
            agents: rows.agents,
            models: rows.models,
            labels: makeLabels(chinese: isChinese)
        )
    }

    private static func resolveEyebrow(isWeekly: Bool, chinese: Bool) -> String {
        if isWeekly {
            return chinese ? "ZMeter · 周度使用报告" : "ZMETER · WEEKLY USAGE REPORT"
        }
        return chinese ? "ZMeter · 月度使用报告" : "ZMETER · MONTHLY USAGE REPORT"
    }

    private static func formatTimestamp(
        _ date: Date,
        calendar: Calendar,
        chinese: Bool
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: chinese ? "zh_Hans_CN" : "en_US")
        formatter.dateFormat = chinese ? "yyyy年M月d日 HH:mm" : "MMM d, yyyy · HH:mm"
        return formatter.string(from: date)
    }

    static func encodePayloadJSON(_ payload: HTMLPayload) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload), let raw = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return escapeScriptJSON(raw)
    }

    private static func resolveTitle(
        for report: some ReportData,
        calendar: Calendar,
        chinese: Bool
    ) -> String {
        if let week = report as? WeekReport {
            return week.formattedTitle(calendar: calendar, chinese: chinese)
        }
        if let month = report as? MonthReport {
            return formatMonthTitle(month.key, chinese: chinese)
        }
        return report.title
    }

    private static func buildColorRank(for report: some ReportData) -> [String: Int] {
        let ordered = report.colorOrder.isEmpty ? report.agents.map(\.id) : report.colorOrder
        var map: [String: Int] = [:]
        for (idx, id) in ordered.enumerated() where map[id] == nil {
            map[id] = idx
        }
        for agent in report.agents where map[agent.id] == nil {
            map[agent.id] = map.count
        }
        return map
    }

    private static func buildAgentRows(
        for report: some ReportData,
        colorRank: [String: Int]
    ) -> [HTMLAgentRow] {
        let total = Double(max(report.tokens, 1))
        return report.agents.enumerated().map { idx, row in
            let rank = colorRank[row.id] ?? idx
            return HTMLAgentRow(
                id: row.id,
                name: AgentNaming.displayName(for: row.id),
                tokens: row.tokens,
                messages: row.messages,
                activeDays: row.activeDays,
                share: report.tokens > 0 ? Double(row.tokens) / total : 0,
                color: paletteHex[rank % paletteHex.count]
            )
        }
    }

    private static func buildModelRows(for report: some ReportData) -> [HTMLModelRow] {
        let total = Double(max(report.tokens, 1))
        return report.models.enumerated().map { idx, seg in
            HTMLModelRow(
                model: seg.model,
                tokens: seg.tokens,
                cacheRead: seg.cacheRead,
                share: report.tokens > 0 ? Double(seg.tokens) / total : 0,
                color: paletteHex[idx % paletteHex.count]
            )
        }
    }

    private static func buildDayItems(
        for report: some ReportData,
        bounds: ReportPeriodBounds?,
        span: ReportPeriodSpan?,
        options: ReportHTMLOptions,
        colorRank: [String: Int]
    ) -> [HTMLDayItem] {
        let normalizedByDate = Dictionary(
            options.dailyContributions.map { ($0.date, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let chartByDate = Dictionary(
            report.chart.map { ($0.date, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let hourlyByDate = buildHourlyMap(from: options.hourlyPoints)
        let dateSlots = buildDateSlots(bounds: bounds, fallbackChart: report.chart, calendar: options.calendar)
        let activeCal = bounds?.period == .week
            ? WeeklyBuilder.isoCalendar(from: options.calendar)
            : options.calendar
        let cutoffKey: String? = {
            guard let bounds, let span, span.isRunning else { return nil }
            let offset = span.elapsed - 1
            guard let cutoff = activeCal.date(byAdding: .day, value: offset, to: bounds.start) else {
                return nil
            }
            return ReportPeriodBounds.formatDayKey(cutoff, calendar: activeCal)
        }()

        return dateSlots.enumerated().map { idx, date in
            let breakdown = extractDayBreakdown(
                normalized: normalizedByDate[date],
                chartDay: chartByDate[date],
                colorRank: colorRank
            )
            return HTMLDayItem(
                date: date,
                shortLabel: formatShortDayLabel(
                    date: date,
                    slotIndex: idx,
                    isWeekly: bounds?.period == .week,
                    chinese: options.chinese
                ),
                longLabel: formatLongDayLabel(
                    date: date,
                    slotIndex: idx,
                    isWeekly: bounds?.period == .week,
                    chinese: options.chinese
                ),
                tokens: breakdown.tokens,
                messages: breakdown.messages,
                upcoming: cutoffKey.map { date > $0 } ?? false,
                byAgent: breakdown.agents,
                byModel: breakdown.models,
                hourly: hourlyByDate[date]
            )
        }
    }

    private static func buildHourlyMap(from points: [ReportHTMLHourlyPoint]) -> [String: [Int]] {
        var result: [String: [Int]] = [:]
        for point in points where (0 ... 23).contains(point.hour) && point.tokens >= 0 {
            var slots = result[point.date] ?? Array(repeating: 0, count: 24)
            slots[point.hour] = slots[point.hour].addingSaturating(point.tokens)
            result[point.date] = slots
        }
        return result.filter { $0.value.contains(where: { $0 > 0 }) }
    }

    private static func buildDateSlots(
        bounds: ReportPeriodBounds?,
        fallbackChart: [DayContribution],
        calendar: Calendar
    ) -> [String] {
        guard let bounds else { return fallbackChart.map(\.date) }
        let activeCal = bounds.period == .week ? WeeklyBuilder.isoCalendar(from: calendar) : calendar
        var dates: [String] = []
        dates.reserveCapacity(bounds.spanDays)
        for offset in 0 ..< bounds.spanDays {
            if let date = activeCal.date(byAdding: .day, value: offset, to: bounds.start) {
                dates.append(ReportPeriodBounds.formatDayKey(date, calendar: activeCal))
            }
        }
        return dates
    }

    private struct DayBreakdown {
        let agents: [HTMLSeriesValue]
        let models: [HTMLSeriesValue]
        let tokens: Int
        let messages: Int
    }

    private static func extractDayBreakdown(
        normalized: NormalizedDay?,
        chartDay: DayContribution?,
        colorRank: [String: Int]
    ) -> DayBreakdown {
        if let normalized {
            var agentTotals: [String: Int] = [:]
            var modelTotals: [String: Int] = [:]
            for row in normalized.rows where row.tokens.total > 0 {
                agentTotals[row.client] = (agentTotals[row.client] ?? 0).addingSaturating(row.tokens.total)
                modelTotals[row.canonicalModel] = (modelTotals[row.canonicalModel] ?? 0)
                    .addingSaturating(row.tokens.total)
            }
            let agents = agentTotals
                .sorted { lhs, rhs in
                    if lhs.value != rhs.value { return lhs.value > rhs.value }
                    return (colorRank[lhs.key] ?? .max) < (colorRank[rhs.key] ?? .max)
                }
                .map { HTMLSeriesValue(id: $0.key, label: AgentNaming.displayName(for: $0.key), tokens: $0.value) }
            let models = modelTotals
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map { HTMLSeriesValue(id: $0.key, label: $0.key, tokens: $0.value) }
            let totalTokens = max(normalized.totals.tokens, SafeNumerics.sumSaturating(agents.map(\.tokens)))
            return DayBreakdown(
                agents: agents,
                models: models,
                tokens: totalTokens,
                messages: normalized.totals.messages
            )
        }
        if let chartDay {
            let agents = chartDay.segments.filter { $0.tokens > 0 }.map {
                HTMLSeriesValue(id: $0.model, label: AgentNaming.displayName(for: $0.model), tokens: $0.tokens)
            }
            return DayBreakdown(agents: agents, models: [], tokens: chartDay.totalTokens, messages: 0)
        }
        return DayBreakdown(agents: [], models: [], tokens: 0, messages: 0)
    }

    private static func formatMonthTitle(_ key: String, chinese: Bool) -> String {
        guard chinese else { return key }
        let parts = key.split(separator: "-")
        guard parts.count == 2, let month = Int(parts[1]) else { return key }
        return "\(parts[0])年\(month)月"
    }

    private static func formatShortDayLabel(
        date: String,
        slotIndex: Int,
        isWeekly: Bool,
        chinese: Bool
    ) -> String {
        if isWeekly, (0 ..< 7).contains(slotIndex) {
            let enWeekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
            let zhWeekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
            return chinese ? zhWeekdays[slotIndex] : enWeekdays[slotIndex]
        }
        let parts = date.split(separator: "-")
        if parts.count == 3, let day = Int(parts[2]) {
            return "\(day)"
        }
        return date
    }

    private static func formatLongDayLabel(
        date: String,
        slotIndex: Int,
        isWeekly: Bool,
        chinese: Bool
    ) -> String {
        let parts = date.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else {
            return date
        }
        if isWeekly, (0 ..< 7).contains(slotIndex) {
            let enFull = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
            let zhFull = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
            if chinese {
                return "\(month)月\(day)日 \(zhFull[slotIndex])"
            }
            return "\(enFull[slotIndex]) \(WeeklyBuilder.shortMonthDay(month: month, day: day))"
        }
        return chinese ? "\(month)月\(day)日" : WeeklyBuilder.shortMonthDay(month: month, day: day)
    }

    private static func makeLabels(chinese: Bool) -> HTMLLabels {
        HTMLLabels(
            offline: chinese ? "离线" : "Offline",
            tokens: chinese ? "Token" : "Tokens",
            messages: chinese ? "消息" : "Messages",
            byAgent: chinese ? "按 Agent" : "By Agent",
            byModel: chinese ? "按模型" : "By Model",
            dailyTokensByAgent: chinese ? "每日 Token（按 Agent）" : "Daily tokens by agent",
            dailyTokensByModel: chinese ? "每日 Token（按模型）" : "Daily tokens by model",
            dailyMessagesByAgent: chinese ? "每日消息（按 Agent）" : "Daily messages by agent",
            dailyMessagesByModel: chinese ? "每日消息（按模型）" : "Daily messages by model",
            clickBarHint: chinese ? "点击柱状条查看当日明细" : "Click a day bar to inspect breakdown",
            drillDownSuffix: chinese ? "明细" : "Drill-Down",
            hourlyActivity: chinese ? "小时活跃度 (00–23)" : "Hourly activity (00–23)",
            peakPrefix: chinese ? "峰值" : "Peak",
            noData: chinese ? "暂无数据" : "No activity",
            agentDetail: chinese ? "Agent 明细" : "Agent detail",
            modelDetail: chinese ? "模型明细" : "Model detail",
            agentCol: "Agent",
            modelCol: chinese ? "模型" : "Model",
            shareCol: chinese ? "占比" : "Share",
            activeDaysCol: chinese ? "活跃天数" : "Days",
            cacheReadCol: chinese ? "缓存读" : "Cache read",
            totalSuffix: chinese ? "总计" : "total",
            activeSuffix: chinese ? "个活跃" : "active",
            toggleTheme: chinese ? "切换浅色/深色外观" : "Toggle Light or Dark theme",
            totalTokens: chinese ? "总 Token" : "Total tokens",
            topAgent: chinese ? "主力 Agent" : "Top Agent",
            topModel: chinese ? "主力模型" : "Top Model",
            peakDay: chinese ? "峰值日" : "Peak Day",
            cacheSavings: chinese ? "缓存读占比" : "Cache Savings",
            cacheReadSuffix: chinese ? "缓存读" : "read",
            noscriptNotice: chinese
                ? "当前环境已禁用 JavaScript，已显示静态汇总视图。"
                : "JavaScript is disabled; showing static summary tables."
        )
    }
}
