import Foundation

/// One ISO 8601 calendar week (`YYYY-Www`) rolled up across all agents.
public struct WeekReport: Identifiable, Sendable {
    public let key: String // "2026-W42"
    public var tokens = 0
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    public var messages = 0
    public var agents: [MonthlyAgentRow] = []
    public var models: [ModelSegment] = []
    public var days: [DayContribution] = [] // ascending
    /// The newest earlier week that has data; nil for the oldest.
    public var prev: ReportPrev?
    /// Palette rank for agent colors (see `MonthReport.colorOrder`).
    public var colorOrder: [String] = []

    public init(
        key: String,
        tokens: Int = 0,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        messages: Int = 0,
        agents: [MonthlyAgentRow] = [],
        models: [ModelSegment] = [],
        days: [DayContribution] = [],
        prev: ReportPrev? = nil,
        colorOrder: [String] = []
    ) {
        self.key = key
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.messages = messages
        self.agents = agents
        self.models = models
        self.days = days
        self.prev = prev
        self.colorOrder = colorOrder
    }

    public var id: String { key }
    public var activeDays: Int { days.filter { $0.totalTokens > 0 }.count }

    public var title: String {
        formattedTitle(chinese: prefersChinese)
    }

    public func formattedTitle(
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> String {
        guard let bounds = ReportPeriodBounds.parse(forReportKey: key, calendar: calendar) else {
            return key
        }
        let iso = WeeklyBuilder.isoCalendar(from: calendar)
        let startComps = iso.dateComponents([.month, .day], from: bounds.start)
        let endComps = iso.dateComponents([.month, .day], from: bounds.end)
        guard let startMonth = startComps.month,
              let startDay = startComps.day,
              let endMonth = endComps.month,
              let endDay = endComps.day else
        {
            return key
        }
        if chinese {
            let parts = key.split(separator: "-W", omittingEmptySubsequences: false)
            if parts.count == 2, let week = Int(parts[1]) {
                return "\(parts[0])年 第\(week)周 (\(startMonth)/\(startDay) – \(endMonth)/\(endDay))"
            }
            return "\(key) (\(startMonth)/\(startDay) – \(endMonth)/\(endDay))"
        }
        let startLabel = WeeklyBuilder.shortMonthDay(month: startMonth, day: startDay)
        let endLabel = WeeklyBuilder.shortMonthDay(month: endMonth, day: endDay)
        return "\(key) (\(startLabel) – \(endLabel))"
    }
}

extension WeekReport: ReportData {
    public var eyebrow: String { L("Weekly usage report") }
    public var chart: [DayContribution] { days }
    public var chartTitle: String { L("Daily tokens by agent") }
}

extension WeekReport: TokenCountable {}

/// Aggregates daily contributions into ISO 8601 calendar weeks (`YYYY-Www`).
public enum WeeklyBuilder {
    private static let enShortMonths = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ]

    public static func isoCalendar(from calendar: Calendar = .current) -> Calendar {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        return iso
    }

    static func shortMonthDay(month: Int, day: Int) -> String {
        guard (1 ... 12).contains(month) else { return "\(month)/\(day)" }
        return "\(enShortMonths[month - 1]) \(day)"
    }

    /// Formats a `Date` as its ISO 8601 week key (`YYYY-Www`).
    public static func isoWeekKey(for date: Date, calendar: Calendar = .current) -> String {
        let iso = isoCalendar(from: calendar)
        let year = iso.component(.yearForWeekOfYear, from: date)
        let week = iso.component(.weekOfYear, from: date)
        return String(format: "%04d-W%02d", year, week)
    }

    /// Converts a valid `"YYYY-MM-DD"` calendar day key into its ISO 8601 week key (`"YYYY-Www"`).
    public static func isoWeekKey(for dateKey: String, calendar: Calendar = .current) -> String? {
        let parts = dateKey.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else
        {
            return nil
        }
        let iso = isoCalendar(from: calendar)
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let date = iso.date(from: comps) else { return nil }
        let check = iso.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return isoWeekKey(for: date, calendar: calendar)
    }

    /// Finalizes accumulated per-week agent buckets into `[WeekReport]`, newest first.
    public static func finalize(
        _ weekAgents: [String: [String: MonthlyAgentAcc]],
        weekMessages: [String: Int]
    ) -> [WeekReport] {
        var reports: [WeekReport] = weekAgents.keys.sorted(by: >).map { key in
            buildReport(
                key: key,
                byAgent: weekAgents[key] ?? [:],
                messages: weekMessages[key] ?? 0
            )
        }
        ReportAggregation.linkPredecessors(&reports, prev: \.prev)
        return reports
    }

    /// Aggregates `[DayContribution]` directly into ISO calendar weeks (`YYYY-Www`).
    public static func build(
        from contributions: [DayContribution],
        messagesByDate: [String: Int] = [:],
        calendar: Calendar = .current
    ) -> [WeekReport] {
        var weekAgents: [String: [String: MonthlyAgentAcc]] = [:]
        var weekMessages: [String: Int] = [:]

        for day in contributions {
            guard let weekKey = isoWeekKey(for: day.date, calendar: calendar) else { continue }
            if let dayMsgs = messagesByDate[day.date], dayMsgs > 0 {
                weekMessages[weekKey] = (weekMessages[weekKey] ?? 0).addingSaturating(dayMsgs)
            }
            for seg in day.segments where seg.tokens > 0 {
                var agent = weekAgents[weekKey, default: [:]][seg.model] ?? MonthlyAgentAcc()
                agent.tokens = agent.tokens.addingSaturating(seg.tokens)
                agent.input = agent.input.addingSaturating(seg.input)
                agent.output = agent.output.addingSaturating(seg.output)
                agent.cacheRead = agent.cacheRead.addingSaturating(seg.cacheRead)
                agent.cacheWrite = agent.cacheWrite.addingSaturating(seg.cacheWrite)
                agent.reasoning = agent.reasoning.addingSaturating(seg.reasoning)
                agent.dayTokens[day.date] = (agent.dayTokens[day.date] ?? 0).addingSaturating(seg.tokens)
                weekAgents[weekKey, default: [:]][seg.model] = agent
            }
        }
        return finalize(weekAgents, weekMessages: weekMessages)
    }

    /// Builds `[WeekReport]` from `SnapshotBuilder`'s normalized daily contributions and optional
    /// per-client daily message overrides (AutoClaw, DevEco, Antigravity).
    static func buildFromNormalizedDays(
        _ days: [NormalizedDay],
        clientMessages: [(clientID: String, daily: [String: [String: Int]]?)],
        yearOrder: [String: [String]],
        calendar: Calendar
    ) -> [WeekReport] {
        var weekAgents: [String: [String: MonthlyAgentAcc]] = [:]
        var weekMessages: [String: Int] = [:]

        for day in days {
            guard let weekKey = isoWeekKey(for: day.date, calendar: calendar) else { continue }
            weekMessages[weekKey] = (weekMessages[weekKey] ?? 0).addingSaturating(day.totals.messages)
            for row in day.rows {
                accumulateRow(row, date: day.date, weekKey: weekKey, into: &weekAgents)
            }
        }

        for entry in clientMessages {
            guard let daily = entry.daily else { continue }
            for (date, modelMsgs) in daily {
                let messages = SafeNumerics.sumSaturating(Array(modelMsgs.values))
                guard messages > 0, let weekKey = isoWeekKey(for: date, calendar: calendar),
                      var agent = weekAgents[weekKey]?[entry.clientID] else { continue }
                agent.messages = agent.messages.addingSaturating(messages)
                agent.hasMessages = true
                weekAgents[weekKey]?[entry.clientID] = agent
            }
        }

        var weeks = finalize(weekAgents, weekMessages: weekMessages)
        for idx in weeks.indices {
            weeks[idx].colorOrder = yearOrder[String(weeks[idx].key.prefix(4))] ?? []
        }
        return weeks
    }

    private static func accumulateRow(
        _ row: NormalizedClientRow,
        date: String,
        weekKey: String,
        into weekAgents: inout [String: [String: MonthlyAgentAcc]]
    ) {
        var agent = weekAgents[weekKey, default: [:]][row.client] ?? MonthlyAgentAcc()
        agent.tokens = agent.tokens.addingSaturating(row.tokens.total)
        agent.input = agent.input.addingSaturating(row.tokens.input)
        agent.output = agent.output.addingSaturating(row.tokens.output)
        agent.cacheRead = agent.cacheRead.addingSaturating(row.tokens.cacheRead)
        agent.cacheWrite = agent.cacheWrite.addingSaturating(row.tokens.cacheWrite)
        agent.reasoning = agent.reasoning.addingSaturating(row.tokens.reasoning)
        agent.dayTokens[date] = (agent.dayTokens[date] ?? 0).addingSaturating(row.tokens.total)

        var model = agent.models[row.canonicalModel] ?? MonthlyModelAcc()
        model.tokens = model.tokens.addingSaturating(row.tokens.total)
        model.input = model.input.addingSaturating(row.tokens.input)
        model.output = model.output.addingSaturating(row.tokens.output)
        model.cacheRead = model.cacheRead.addingSaturating(row.tokens.cacheRead)
        model.cacheWrite = model.cacheWrite.addingSaturating(row.tokens.cacheWrite)
        model.reasoning = model.reasoning.addingSaturating(row.tokens.reasoning)
        model.days.insert(date)
        agent.models[row.canonicalModel] = model

        weekAgents[weekKey, default: [:]][row.client] = agent
    }

    private static func buildReport(
        key: String,
        byAgent: [String: MonthlyAgentAcc],
        messages: Int
    ) -> WeekReport {
        var agentAccs: [String: ReportAgentAccumulator] = [:]
        var modelTotals: [String: MonthlyModelAcc] = [:]
        var dayTokens: [String: [String: Int]] = [:]

        for (id, acc) in byAgent {
            agentAccs[id] = ReportAgentAccumulator(acc)
            for (model, macc) in acc.models {
                modelTotals[model, default: MonthlyModelAcc()].merge(macc)
            }
            for (day, tokens) in acc.dayTokens where tokens > 0 {
                dayTokens[day, default: [:]][id] = tokens
            }
        }

        let agents = ReportAggregation.finalizeAgents(agentAccs)
        let models = ReportAggregation.finalizeModels(modelTotals)
        let chartEntries = dayTokens.keys.sorted().map { date in
            let items = (dayTokens[date] ?? [:]).map { (id: $0.key, tokens: $0.value) }
            return ReportChartEntry(
                date: date,
                agentTokens: items,
                totalTokens: SafeNumerics.sumSaturating(items.map(\.tokens))
            )
        }
        let totals = ReportAggregation.sumTotals(agents)

        return WeekReport(
            key: key,
            tokens: totals.tokens,
            input: totals.input,
            output: totals.output,
            cacheRead: totals.cacheRead,
            cacheWrite: totals.cacheWrite,
            reasoning: totals.reasoning,
            messages: messages,
            agents: agents,
            models: models,
            days: ReportAggregation.buildChart(entries: chartEntries, rankedBy: agents)
        )
    }
}
