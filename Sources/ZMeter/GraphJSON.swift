import Foundation

// Shapes for `tokscale usage --json` output (subscription quota).

struct UsageMetric: Decodable {
    let label: String
    let remaining_percent: Double?
    let remaining_label: String?
    let resets_at: String?
}

struct UsageEntry: Decodable {
    let provider: String
    let plan: String?
    let metrics: [UsageMetric]
}

struct ProviderQuota: Equatable {
    let provider: String
    let plan: String
    let sessionRemainingPercent: Double?
    let sessionResetsAt: Date?
    let weeklyRemainingPercent: Double?
    let weeklyResetsAt: Date?
}

enum QuotaParser {
    static func build(from entries: [UsageEntry]) -> ProviderQuota? {
        guard let entry = entries.first(where: { $0.provider.lowercased().contains("z.ai") }) else {
            return nil
        }
        func metric(_ label: String) -> UsageMetric? {
            entry.metrics.first { $0.label.caseInsensitiveCompare(label) == .orderedSame }
        }
        return ProviderQuota(
            provider: entry.provider,
            plan: entry.plan ?? "",
            sessionRemainingPercent: metric("Session")?.remaining_percent,
            sessionResetsAt: parseDate(metric("Session")?.resets_at),
            weeklyRemainingPercent: metric("Weekly")?.remaining_percent,
            weeklyResetsAt: parseDate(metric("Weekly")?.resets_at)
        )
    }

    static func parseDate(_ string: String?) -> Date? {
        guard let string else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: string) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: string) { return date }
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: string)
    }
}

// Shapes for `tokscale hourly --today --json` (current-hour activity).

struct HourlyJSON: Decodable {
    struct Entry: Decodable {
        let hour: String
        let clients: [String]
        let models: [String]?
        let input: Int
        let output: Int
        let cacheRead: Int
        let cacheWrite: Int
        let messageCount: Int?

        var tokens: Int { input + output + cacheRead + cacheWrite }
    }

    let entries: [Entry]
}

// Shapes for `tokscale graph --no-spinner` JSON output (all clients).

struct GraphJSON: Decodable {
    // fields are var so SnapshotBuilder can fold merged-in clients
    // (AutoClaw, DevEco) into the decoded payload
    struct Summary: Decodable {
        var totalTokens: Int
        var totalCost: Double
    }

    struct TokenBreakdown: Decodable {
        var input: Int
        var output: Int
        var cacheRead: Int
        var cacheWrite: Int
        var reasoning: Int

        var total: Int { input + output + cacheRead + cacheWrite + reasoning }
    }

    struct Totals: Decodable {
        var tokens: Int
        var cost: Double
        var messages: Int
    }

    struct ClientRow: Decodable {
        var client: String
        var modelId: String
        var tokens: TokenBreakdown
        var cost: Double
    }

    struct Contribution: Decodable {
        let date: String
        var totals: Totals
        var clients: [ClientRow]
    }

    var summary: Summary
    var contributions: [Contribution]
}

struct Bucket {
    var tokens = 0
    var cost = 0.0
    var messages = 0
    var input = 0
    var output = 0
    var cacheRead = 0
    var reasoning = 0

    mutating func add(tokens: Int, cost: Double, input: Int, output: Int,
                      cacheRead: Int, reasoning: Int = 0) {
        self.tokens += tokens
        self.cost += cost
        self.input += input
        self.output += output
        self.cacheRead += cacheRead
        self.reasoning += reasoning
    }

    /// Kind subtotals without tokens/cost/messages — the day `Totals` add
    /// covers those, so the two together decompose a bucket exactly.
    mutating func addBreakdown(input: Int, output: Int, cacheRead: Int, reasoning: Int) {
        self.input += input
        self.output += output
        self.cacheRead += cacheRead
        self.reasoning += reasoning
    }
}

struct AgentModelRow: Identifiable {
    var id: String { model }
    let model: String
    let tokens: Int
    let input: Int
    let output: Int
    let cacheRead: Int
    let cost: Double
}

struct AgentUsage: Identifiable {
    let id: String
    let today: Bucket
    let week: Bucket
    let month: Bucket
    let all: Bucket
    let models: [AgentModelRow]

    var isActiveToday: Bool { today.tokens > 0 }
}

/// One day's usage split by model, stacked in a fixed model order.
struct ModelSegment: Identifiable {
    var id: String { model }
    let model: String
    let tokens: Int
    let cost: Double
    let input: Int
    let output: Int
    let cacheRead: Int
    let cacheWrite: Int
    let reasoning: Int
}

private struct ModelAgg {
    var tokens = 0
    var cost = 0.0
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var reasoning = 0

    mutating func add(_ row: GraphJSON.ClientRow, cost: Double) {
        tokens += row.tokens.total
        self.cost += cost
        input += row.tokens.input
        output += row.tokens.output
        cacheRead += row.tokens.cacheRead
        cacheWrite += row.tokens.cacheWrite
        reasoning += row.tokens.reasoning
    }
}

struct DayContribution: Identifiable {
    var id: String { date }
    let date: String
    let segments: [ModelSegment]
    let totalTokens: Int
    let totalCost: Double
}

struct MaxDayInfo: Equatable {
    let date: String
    let tokens: Int
    let cost: Double
}

struct UsageSnapshot {
    let generatedAt: Date
    let agents: [AgentUsage]
    let recentDays: [DayContribution]
    let modelTotals: [ModelSegment]
    let modelClients: [String: [String]]
    let agentRecentDays: [DayContribution]
    let agentTotals: [ModelSegment]
    let activeDays: Int
    let maxDay: MaxDayInfo?
    /// provider-reported cost rows excluded by the sanity filter
    let suspectRows: Int
    let suspectCost: Double
    let today: Bucket
    let week: Bucket
    let month: Bucket
    let all: Bucket
    /// calendar-month rollups over the full history, newest first
    /// (monthly export)
    let months: [MonthReport]
    /// same months rolled up per calendar year, newest first (yearly export)
    let years: [YearReport]
}

enum SnapshotBuilder {
    static let recentDaysCount = 30
    static let autoclawID = "autoclaw"
    static let antigravityPrefix = "antigravity/"
    static let devecoID = "deveco"

    static func build(from json: GraphJSON, autoclaw: AutoClawSummary? = nil,
                      antigravity: OmpAntigravitySummary? = nil,
                      deveco: DevecoSummary? = nil) -> UsageSnapshot {
        var json = json
        if let deveco { mergeDeveco(deveco, into: &json) }
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = calendar.timeZone

        let todayKey = formatter.string(from: Date())
        let weekStartKey = formatter.string(
            from: calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: Date()))!
        )
        let recentStartKey = formatter.string(
            from: calendar.date(byAdding: .day, value: -(recentDaysCount - 1), to: calendar.startOfDay(for: Date()))!
        )
        let monthKey = String(todayKey.prefix(7))

        final class AgentAccumulator {
            let todayKey: String
            let weekStartKey: String
            let monthKey: String
            var today = Bucket()
            var week = Bucket()
            var month = Bucket()
            var all = Bucket()
            var models: [String: AgentModelRow] = [:]

            init(todayKey: String, weekStartKey: String, monthKey: String) {
                self.todayKey = todayKey
                self.weekStartKey = weekStartKey
                self.monthKey = monthKey
            }

            func add(_ row: GraphJSON.ClientRow, trustedCost: Double, on date: String) {
                let tokens = row.tokens.total
                if date == todayKey {
                    today.add(tokens: tokens, cost: trustedCost, input: row.tokens.input,
                              output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                              reasoning: row.tokens.reasoning)
                    if let existing = models[row.modelId] {
                        models[row.modelId] = AgentModelRow(
                            model: existing.model,
                            tokens: existing.tokens + tokens,
                            input: existing.input + row.tokens.input,
                            output: existing.output + row.tokens.output,
                            cacheRead: existing.cacheRead + row.tokens.cacheRead,
                            cost: existing.cost + trustedCost
                        )
                    } else {
                        models[row.modelId] = AgentModelRow(
                            model: row.modelId,
                            tokens: tokens,
                            input: row.tokens.input,
                            output: row.tokens.output,
                            cacheRead: row.tokens.cacheRead,
                            cost: trustedCost
                        )
                    }
                }
                if date >= weekStartKey && date <= todayKey {
                    week.add(tokens: tokens, cost: trustedCost, input: row.tokens.input,
                             output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                             reasoning: row.tokens.reasoning)
                }
                if date.hasPrefix(monthKey) {
                    month.add(tokens: tokens, cost: trustedCost, input: row.tokens.input,
                              output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                              reasoning: row.tokens.reasoning)
                }
                all.add(tokens: tokens, cost: trustedCost, input: row.tokens.input,
                        output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                        reasoning: row.tokens.reasoning)
            }
        }

        var agents: [String: AgentAccumulator] = [:]
        var today = Bucket()
        var week = Bucket()
        var month = Bucket()
        var all = Bucket()
        // all.cost accumulates per-day trusted costs below; json.summary's
        // totalCost includes provider-reported garbage and is not used
        all.tokens = json.summary.totalTokens

        // per-day × per-model aggregation over the recent window
        var dayModels: [String: [String: ModelAgg]] = [:]
        var dayAgents: [String: [String: (tokens: Int, cost: Double)]] = [:]
        var modelClients: [String: Set<String>] = [:]
        var maxDay: MaxDayInfo?

        // calendar-month rollups over the whole history (same sanitized
        // costs as every other bucket); AutoClaw folds in after the loop
        var monthAgents: [String: [String: MonthlyAgentAcc]] = [:]
        var monthMessages: [String: Int] = [:]

        func accumulateMonth(_ row: GraphJSON.ClientRow, cost: Double, date: String) {
            let monthKey = String(date.prefix(7))
            var agent = monthAgents[monthKey, default: [:]][row.client] ?? MonthlyAgentAcc()
            agent.tokens += row.tokens.total
            agent.input += row.tokens.input
            agent.output += row.tokens.output
            agent.cacheRead += row.tokens.cacheRead
            agent.cost += cost
            agent.dayTokens[date, default: 0] += row.tokens.total
            var model = agent.models[row.modelId] ?? MonthlyModelAcc()
            model.tokens += row.tokens.total
            model.input += row.tokens.input
            model.output += row.tokens.output
            model.cacheRead += row.tokens.cacheRead
            model.cacheWrite += row.tokens.cacheWrite
            model.cost += cost
            model.days.insert(date)
            agent.models[row.modelId] = model
            monthAgents[monthKey, default: [:]][row.client] = agent
        }

        func add(_ totals: GraphJSON.Totals, to bucket: inout Bucket) {
            bucket.tokens += totals.tokens
            bucket.cost += totals.cost
            bucket.messages += totals.messages
        }

        // Costs are recomputed from token counts at OpenRouter reference
        // rates (see ModelPricing) whenever the model is known: proxies
        // disagree wildly on reported costs and some report garbage.
        // Unknown models keep their provider-reported cost unless it
        // implies an absurd unit price (Hermes's proxy reports ~10⁶× off).
        let saneCostPerMillion = 10.0
        var suspectRows = 0
        var suspectCost = 0.0

        func trustedCost(_ row: GraphJSON.ClientRow) -> Double {
            if let priced = ModelPricing.cost(modelId: row.modelId, tokens: row.tokens) {
                return priced
            }
            let tokens = row.tokens.total
            guard tokens > 0 else {
                // cost with no tokens is definitionally broken
                if row.cost > 0 { suspectRows += 1; suspectCost += row.cost }
                return 0
            }
            let implied = row.cost / (Double(tokens) / 1_000_000)
            if implied > saneCostPerMillion {
                suspectRows += 1
                suspectCost += row.cost
                return 0
            }
            return row.cost
        }

        for contribution in json.contributions.sorted(by: { $0.date < $1.date }) {
            let date = contribution.date
            all.messages += contribution.totals.messages
            if date == todayKey { today.messages += contribution.totals.messages }
            monthMessages[String(date.prefix(7)), default: 0] += contribution.totals.messages

            var dayTokens = 0
            var dayTrustedCost = 0.0
            for row in contribution.clients {
                if agents[row.client] == nil {
                    agents[row.client] = AgentAccumulator(
                        todayKey: todayKey, weekStartKey: weekStartKey, monthKey: monthKey
                    )
                }
                // aggregate under the canonical name so provider variants
                // (z-ai/glm-5.3-flash, gemini-3.8-flash-tiered, …) merge;
                // pricing stays on the raw id — a -free route must stay free
                var namedRow = row
                namedRow.modelId = ModelName.canonical(row.modelId)
                let cost = trustedCost(row)
                dayTokens += row.tokens.total
                dayTrustedCost += cost
                // all.tokens is overwritten from json.summary below; the
                // in/out/cacheRead breakdown accumulates here per row and
                // sums to summary.totalTokens exactly (verified against the
                // live payload), so the three subtotals decompose the
                // displayed total. AutoClaw folds in via absorb() further down.
                all.input += row.tokens.input
                all.output += row.tokens.output
                all.cacheRead += row.tokens.cacheRead
                all.reasoning += row.tokens.reasoning
                agents[row.client]?.add(namedRow, trustedCost: cost, on: date)
                accumulateMonth(namedRow, cost: cost, date: date)
                if date == todayKey {
                    today.add(tokens: row.tokens.total, cost: cost, input: row.tokens.input,
                              output: row.tokens.output, cacheRead: row.tokens.cacheRead,
                              reasoning: row.tokens.reasoning)
                }
                // week/month kind subtotals accumulate per row: the day
                // `sanitized` add below carries only tokens/cost/messages,
                // so without this the footer's in/out/cache/reasoning would
                // count AutoClaw alone
                if date >= weekStartKey && date <= todayKey {
                    week.addBreakdown(input: row.tokens.input, output: row.tokens.output,
                                      cacheRead: row.tokens.cacheRead, reasoning: row.tokens.reasoning)
                }
                if date.hasPrefix(monthKey) {
                    month.addBreakdown(input: row.tokens.input, output: row.tokens.output,
                                       cacheRead: row.tokens.cacheRead, reasoning: row.tokens.reasoning)
                }
                if date >= recentStartKey {
                    dayModels[date, default: [:]][namedRow.modelId, default: ModelAgg()].add(namedRow, cost: cost)
                    modelClients[namedRow.modelId, default: []].insert(row.client)
                    let perDay = dayAgents[date, default: [:]]
                    let existing = perDay[row.client] ?? (0, 0.0)
                    dayAgents[date, default: [:]][row.client] = (existing.0 + row.tokens.total,
                                                                 existing.1 + cost)
                }
            }

            let sanitized = GraphJSON.Totals(
                tokens: contribution.totals.tokens,
                cost: dayTrustedCost,
                messages: contribution.totals.messages
            )
            if date >= weekStartKey && date <= todayKey { add(sanitized, to: &week) }
            if date.hasPrefix(monthKey) { add(sanitized, to: &month) }
            all.cost += dayTrustedCost

            if maxDay == nil || sanitized.cost > maxDay!.cost {
                maxDay = MaxDayInfo(
                    date: date,
                    tokens: sanitized.tokens,
                    cost: sanitized.cost
                )
            }
        }

        // DevEco's per-day message counts exist only in its own summary —
        // mergeDeveco folds tokens+cost into the contributions but the graph
        // row shape has no messages field, so the monthly agent table would
        // otherwise show "—" for a source that actually knows
        if let deveco {
            for (date, models) in deveco.daily {
                let messages = models.values.reduce(0) { $0 + $1.messages }
                guard messages > 0 else { continue }
                let monthKey = String(date.prefix(7))
                guard var agent = monthAgents[monthKey]?[devecoID] else { continue }
                agent.messages += messages
                agent.hasMessages = true
                monthAgents[monthKey]?[devecoID] = agent
            }
        }

        // split Antigravity-routed omp usage into `antigravity/<model>`
        // entries and subtract them from the plain model ids, so the model
        // dimension distinguishes the route without double counting
        if let av = antigravity {
            for (date, models) in av.daily where date >= recentStartKey {
                for (model, usage) in models {
                    // canonical on both sides so the subtraction still finds
                    // the plain entry after the main loop's key rewrite
                    let base = ModelName.canonical(model)
                    let routedModel = antigravityPrefix + base
                    // the routed row carries omp's real in/out/cache split
                    var routed = dayModels[date]?[routedModel] ?? ModelAgg()
                    routed.tokens += usage.tokens
                    routed.input += usage.input
                    routed.output += usage.output
                    routed.cacheRead += usage.cacheRead
                    routed.cacheWrite += usage.cacheWrite
                    dayModels[date, default: [:]][routedModel] = routed
                    modelClients[routedModel, default: []].insert("omp")
                    // scale the plain entry down proportionally so no field
                    // double counts the routed share
                    if var plain = dayModels[date]?[base], plain.tokens > 0 {
                        if plain.tokens > usage.tokens {
                            let scale = Double(plain.tokens - usage.tokens) / Double(plain.tokens)
                            plain.input = Int(Double(plain.input) * scale)
                            plain.output = Int(Double(plain.output) * scale)
                            plain.cacheRead = Int(Double(plain.cacheRead) * scale)
                            plain.cacheWrite = Int(Double(plain.cacheWrite) * scale)
                            plain.reasoning = Int(Double(plain.reasoning) * scale)
                            plain.cost *= scale
                            plain.tokens -= usage.tokens
                            dayModels[date]?[base] = plain
                        } else {
                            dayModels[date]?[base] = nil
                        }
                    }
                }
            }
        }

        // global model ranking over the recent window fixes the stacking order
        var modelTotalsDict: [String: ModelAgg] = [:]
        for (_, models) in dayModels {
            for (model, agg) in models {
                var total = modelTotalsDict[model] ?? ModelAgg()
                total.tokens += agg.tokens
                total.cost += agg.cost
                total.input += agg.input
                total.output += agg.output
                total.cacheRead += agg.cacheRead
                total.cacheWrite += agg.cacheWrite
                total.reasoning += agg.reasoning
                modelTotalsDict[model] = total
            }
        }
        let modelOrder = modelTotalsDict.sorted { $0.value.tokens > $1.value.tokens }.map(\.key)

        let recentDays = dayModels.keys.sorted().map { date -> DayContribution in
            let byModel = dayModels[date] ?? [:]
            let segments = modelOrder.compactMap { model -> ModelSegment? in
                guard let agg = byModel[model] else { return nil }
                return ModelSegment(
                    model: model,
                    tokens: agg.tokens,
                    cost: agg.cost,
                    input: agg.input,
                    output: agg.output,
                    cacheRead: agg.cacheRead,
                    cacheWrite: agg.cacheWrite,
                    reasoning: agg.reasoning
                )
            }
            return DayContribution(
                date: date,
                segments: segments,
                totalTokens: segments.reduce(0) { $0 + $1.tokens },
                totalCost: segments.reduce(0) { $0 + $1.cost }
            )
        }

        let modelTotals = modelOrder.map { model -> ModelSegment in
            let agg = modelTotalsDict[model] ?? ModelAgg()
            return ModelSegment(
                model: model,
                tokens: agg.tokens,
                cost: agg.cost,
                input: agg.input,
                output: agg.output,
                cacheRead: agg.cacheRead,
                cacheWrite: agg.cacheWrite,
                reasoning: agg.reasoning
            )
        }
        let modelClientList = modelClients.mapValues { $0.sorted() }

        // same window stacked by agent; agent order by 30-day tokens
        var agentTotalsDict: [String: (tokens: Int, cost: Double)] = [:]
        for (_, byClient) in dayAgents {
            for (client, agg) in byClient {
                let existing = agentTotalsDict[client] ?? (0, 0.0)
                agentTotalsDict[client] = (existing.0 + agg.0, existing.1 + agg.1)
            }
        }
        let agentOrder = agentTotalsDict.sorted { $0.value.0 > $1.value.0 }.map(\.key)
        let agentRecentDays0 = dayAgents.keys.sorted().map { date -> DayContribution in
            let byClient = dayAgents[date] ?? [:]
            let segments = agentOrder.compactMap { client -> ModelSegment? in
                guard let agg = byClient[client] else { return nil }
                return ModelSegment(
                    model: client,
                    tokens: agg.0,
                    cost: agg.1,
                    input: 0,
                    output: 0,
                    cacheRead: 0,
                    cacheWrite: 0,
                    reasoning: 0
                )
            }
            return DayContribution(
                date: date,
                segments: segments,
                totalTokens: segments.reduce(0) { $0 + $1.tokens },
                totalCost: segments.reduce(0) { $0 + $1.cost }
            )
        }
        let agentTotals0 = agentOrder.map { client -> ModelSegment in
            let agg = agentTotalsDict[client] ?? (0, 0.0)
            return ModelSegment(
                model: client,
                tokens: agg.0,
                cost: agg.1,
                input: 0,
                output: 0,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            )
        }

        let usage0 = agents.compactMap { id, acc -> AgentUsage? in
            guard acc.all.tokens > 0 else { return nil }
            return AgentUsage(
                id: id,
                today: acc.today,
                week: acc.week,
                month: acc.month,
                all: acc.all,
                models: acc.models.values.sorted { $0.tokens > $1.tokens }
            )
        }
        .sorted {
            if $0.today.tokens != $1.today.tokens { return $0.today.tokens > $1.today.tokens }
            return $0.all.tokens > $1.all.tokens
        }

        // merge AutoClaw (own trace format, invisible to tokscale) into the
        // same client space: buckets, per-agent stack, and today's totals
        var agentRecentDays = agentRecentDays0
        var agentTotals = agentTotals0
        var usage = usage0
        if let ac = autoclaw {
            var acToday = Bucket()
            var acWeek = Bucket()
            var acMonth = Bucket()
            var acAll = Bucket()
            var recent30 = 0
            for (date, stat) in ac.daily {
                func absorb(_ target: inout Bucket) {
                    target.tokens += stat.tokens
                    target.messages += stat.messages
                    target.input += stat.input
                    target.output += stat.output
                    target.cacheRead += stat.cacheRead
                }
                if date == todayKey { absorb(&acToday) }
                if date >= weekStartKey && date <= todayKey { absorb(&acWeek) }
                if date.hasPrefix(monthKey) { absorb(&acMonth) }
                absorb(&acAll)
                if date >= recentStartKey { recent30 += stat.tokens }
            }

            func absorb(_ source: Bucket, into target: inout Bucket) {
                target.tokens += source.tokens
                target.messages += source.messages
                target.input += source.input
                target.output += source.output
                target.cacheRead += source.cacheRead
            }
            absorb(acToday, into: &today)
            absorb(acWeek, into: &week)
            absorb(acMonth, into: &month)
            absorb(acAll, into: &all)

            usage.append(AgentUsage(
                id: autoclawID, today: acToday, week: acWeek, month: acMonth, all: acAll,
                // canonical + fold: two raw ids can land on one name
                models: (ac.daily[todayKey]?.models ?? [:])
                    .map { (ModelName.canonical($0.key), $0.value.tokens) }
                    .reduce(into: [String: Int]()) { $0[$1.0, default: 0] += $1.1 }
                    .map { AgentModelRow(model: $0.key, tokens: $0.value, input: 0, output: 0, cacheRead: 0, cost: 0) }
                    .sorted { $0.tokens > $1.tokens }
            ))
            usage.sort {
                if $0.today.tokens != $1.today.tokens { return $0.today.tokens > $1.today.tokens }
                return $0.all.tokens > $1.all.tokens
            }

            agentRecentDays = agentRecentDays.map { day in
                let stat = ac.bucket(for: day.date)
                guard stat.tokens > 0 else { return day }
                var segments = day.segments
                segments.append(ModelSegment(
                    model: autoclawID, tokens: stat.tokens, cost: 0,
                    input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                ))
                return DayContribution(
                    date: day.date,
                    segments: segments,
                    totalTokens: day.totalTokens + stat.tokens,
                    totalCost: day.totalCost
                )
            }
            agentTotals.append(ModelSegment(
                model: autoclawID, tokens: recent30, cost: 0,
                input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
            ))
            agentTotals.sort { $0.tokens > $1.tokens }

            // fold AutoClaw into the monthly rollups: real in/out splits and
            // message counts per model, cost 0 (subscription-plan usage)
            for (date, stat) in ac.daily where stat.tokens > 0 {
                let monthKey = String(date.prefix(7))
                var agent = monthAgents[monthKey, default: [:]][autoclawID] ?? MonthlyAgentAcc()
                agent.tokens += stat.tokens
                agent.input += stat.input
                agent.output += stat.output
                agent.cacheRead += stat.cacheRead
                agent.messages += stat.messages
                agent.hasMessages = true
                agent.dayTokens[date, default: 0] += stat.tokens
                for (model, use) in stat.models {
                    let modelName = ModelName.canonical(model)
                    var modelAcc = agent.models[modelName] ?? MonthlyModelAcc()
                    modelAcc.tokens += use.tokens
                    modelAcc.input += use.input
                    modelAcc.output += use.output
                    modelAcc.cacheRead += use.cacheRead
                    modelAcc.days.insert(date)
                    agent.models[modelName] = modelAcc
                }
                monthAgents[monthKey, default: [:]][autoclawID] = agent
                monthMessages[monthKey, default: 0] += stat.messages
            }
        }

        let months = MonthlyBuilder.finalize(monthAgents, monthMessages: monthMessages)
        return UsageSnapshot(
            generatedAt: Date(),
            agents: usage,
            recentDays: recentDays,
            modelTotals: modelTotals,
            modelClients: modelClientList,
            agentRecentDays: agentRecentDays,
            agentTotals: agentTotals,
            activeDays: json.contributions.count,
            maxDay: maxDay,
            suspectRows: suspectRows,
            suspectCost: suspectCost,
            today: today,
            week: week,
            month: month,
            all: all,
            months: months,
            years: YearlyBuilder.finalize(from: months)
        )
    }

    /// DevEco usage arrives as its own day × model table; folding it into
    /// the contributions as a regular client row lets every downstream
    /// aggregation (buckets, agent stack, model ranking, cost card) treat
    /// it exactly like a tokscale-reported client.
    private static func mergeDeveco(_ deveco: DevecoSummary, into json: inout GraphJSON) {
        var indexByDate: [String: Int] = [:]
        for (index, contribution) in json.contributions.enumerated() {
            indexByDate[contribution.date] = index
        }
        var totalTokens = 0
        for (date, models) in deveco.daily.sorted(by: { $0.key < $1.key }) {
            var rows: [GraphJSON.ClientRow] = []
            var dayTokens = 0
            var dayCost = 0.0
            for (model, usage) in models.sorted(by: { $0.key < $1.key }) {
                // bookkeeping-only rows (e.g. a probe message with zero
                // tokens) would otherwise trail the model rankings forever
                guard usage.tokens > 0 else { continue }
                rows.append(GraphJSON.ClientRow(
                    client: devecoID,
                    modelId: model,
                    tokens: GraphJSON.TokenBreakdown(
                        input: usage.input,
                        output: usage.output,
                        cacheRead: usage.cacheRead,
                        cacheWrite: usage.cacheWrite,
                        reasoning: usage.reasoning
                    ),
                    cost: usage.cost
                ))
                dayTokens += usage.tokens
                dayCost += usage.cost
            }
            let totals = GraphJSON.Totals(
                tokens: dayTokens,
                cost: dayCost,
                messages: models.values.reduce(0) { $0 + $1.messages }
            )
            totalTokens += dayTokens
            if let index = indexByDate[date] {
                json.contributions[index].clients.append(contentsOf: rows)
                json.contributions[index].totals.tokens += totals.tokens
                json.contributions[index].totals.cost += totals.cost
                json.contributions[index].totals.messages += totals.messages
            } else {
                indexByDate[date] = json.contributions.count
                json.contributions.append(
                    GraphJSON.Contribution(date: date, totals: totals, clients: rows)
                )
            }
        }
        json.summary.totalTokens += totalTokens
    }
}
