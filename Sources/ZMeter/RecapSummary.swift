import Foundation
import ZMeterCore

enum RecapRange: String, CaseIterable, Identifiable {
    case thisWeek
    case lastWeek
    case thisMonth
    case lastMonth

    var id: String { rawValue }

    var isWeekly: Bool {
        self == .thisWeek || self == .lastWeek
    }

    func title(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .thisWeek: L("This week", chinese: chinese)
        case .lastWeek: L("Last week", chinese: chinese)
        case .thisMonth: L("This month", chinese: chinese)
        case .lastMonth: L("Last month", chinese: chinese)
        }
    }
}

struct RecapSparklineBar: Identifiable, Equatable {
    let id: String
    let label: String
    let tokens: Int
    let isPeak: Bool
    let isUpcoming: Bool
}

enum RecapExportTarget {
    case week(WeekReport, comparison: SamePointComparison?)
    case month(MonthReport, comparison: SamePointComparison?)

    var reportKey: String {
        switch self {
        case let .week(report, _): report.key
        case let .month(report, _): report.key
        }
    }
}

struct RecapSummary {
    let range: RecapRange
    let periodKey: String
    let totalTokens: Int
    let messages: Int
    let comparison: SamePointComparison?
    let topAgentText: String
    let topModelText: String
    let peakDayText: String
    let cacheSavingsText: String
    let hasCacheSavings: Bool
    let sparkline: [RecapSparklineBar]
    let upcomingHint: String?
    let exportTarget: RecapExportTarget

    static func build(
        from snapshot: UsageSnapshot,
        range: RecapRange,
        chinese: Bool = prefersChinese
    ) -> RecapSummary {
        let now = snapshot.generatedAt
        let cal = snapshot.calendar
        if range.isWeekly {
            return buildWeekly(from: snapshot, range: range, now: now, calendar: cal, chinese: chinese)
        }
        return buildMonthly(from: snapshot, range: range, now: now, calendar: cal, chinese: chinese)
    }

    private static func buildWeekly(
        from snapshot: UsageSnapshot,
        range: RecapRange,
        now: Date,
        calendar: Calendar,
        chinese: Bool
    ) -> RecapSummary {
        let thisKey = WeeklyBuilder.isoWeekKey(for: now, calendar: calendar)
        let targetKey = range == .thisWeek
            ? thisKey
            : (ReportPeriodScope.previousPeriodKey(for: thisKey, calendar: calendar) ?? thisKey)
        let prevKey = ReportPeriodScope.previousPeriodKey(for: targetKey, calendar: calendar)
        let weeksByKey = Dictionary(uniqueKeysWithValues: snapshot.weeks.map { ($0.key, $0) })
        let report = weeksByKey[targetKey] ?? WeekReport(key: targetKey)
        let prevReport = prevKey.flatMap { weeksByKey[$0] }
        let comparison = ReportPeriodScope.compareToPreviousPeriod(
            current: report,
            previous: prevReport,
            at: now,
            calendar: calendar
        )
        return assemble(
            range: range,
            report: report,
            comparison: comparison,
            context: AssemblyContext(now: now, calendar: calendar, chinese: chinese),
            target: .week(report, comparison: comparison)
        )
    }

    private static func buildMonthly(
        from snapshot: UsageSnapshot,
        range: RecapRange,
        now: Date,
        calendar: Calendar,
        chinese: Bool
    ) -> RecapSummary {
        let comps = calendar.dateComponents([.year, .month], from: now)
        let thisKey = String(format: "%04d-%02d", comps.year ?? 0, comps.month ?? 0)
        let targetKey = range == .thisMonth
            ? thisKey
            : (ReportPeriodScope.previousPeriodKey(for: thisKey, calendar: calendar) ?? thisKey)
        let prevKey = ReportPeriodScope.previousPeriodKey(for: targetKey, calendar: calendar)
        let monthsByKey = Dictionary(uniqueKeysWithValues: snapshot.months.map { ($0.key, $0) })
        let report = monthsByKey[targetKey] ?? MonthReport(key: targetKey)
        let prevReport = prevKey.flatMap { monthsByKey[$0] }
        let comparison = ReportPeriodScope.compareToPreviousPeriod(
            current: report,
            previous: prevReport,
            at: now,
            calendar: calendar
        )
        return assemble(
            range: range,
            report: report,
            comparison: comparison,
            context: AssemblyContext(now: now, calendar: calendar, chinese: chinese),
            target: .month(report, comparison: comparison)
        )
    }

    private struct AssemblyContext {
        let now: Date
        let calendar: Calendar
        let chinese: Bool
    }

    private static func assemble(
        range: RecapRange,
        report: some ReportData,
        comparison: SamePointComparison?,
        context: AssemblyContext,
        target: RecapExportTarget
    ) -> RecapSummary {
        let topAgentText: String
        if let first = report.agents.first, report.tokens > 0 {
            let pct = Int((Double(first.tokens) / Double(report.tokens) * 100).rounded())
            topAgentText = "\(AgentNaming.displayName(for: first.id)) (\(pct)%)"
        } else {
            topAgentText = "—"
        }
        let topModelText = report.models.first?.model ?? "—"
        let peakDay = report.chart.filter { $0.totalTokens > 0 }.max { $0.totalTokens < $1.totalTokens }
        let peakDayText: String
        if let peakDay {
            let label = formatPeakDayLabel(
                peakDay.date,
                isWeekly: range.isWeekly,
                calendar: context.calendar,
                chinese: context.chinese
            )
            peakDayText = "\(label) · \(Fmt.tokens(peakDay.totalTokens))"
        } else {
            peakDayText = "—"
        }
        let hitRate = PromptCacheMetrics.hitRate(
            input: report.input,
            cacheRead: report.cacheRead,
            cacheWrite: report.cacheWrite
        )
        let cacheSavingsText: String
        if let hitRate {
            let pct = Int((hitRate * 100).rounded())
            cacheSavingsText = context.chinese ? "\(pct)% 缓存读" : "\(pct)% read"
        } else {
            cacheSavingsText = "—"
        }
        let (bars, upcomingHint) = buildSparkline(for: report, isWeekly: range.isWeekly, context: context)
        return RecapSummary(
            range: range,
            periodKey: report.key,
            totalTokens: report.tokens,
            messages: report.messages,
            comparison: comparison,
            topAgentText: topAgentText,
            topModelText: topModelText,
            peakDayText: peakDayText,
            cacheSavingsText: cacheSavingsText,
            hasCacheSavings: hitRate != nil,
            sparkline: bars,
            upcomingHint: upcomingHint,
            exportTarget: target
        )
    }

    private static func formatPeakDayLabel(
        _ dateKey: String,
        isWeekly: Bool,
        calendar: Calendar,
        chinese: Bool
    ) -> String {
        guard isWeekly else { return Fmt.shortDay(dateKey) }
        let parts = dateKey.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return Fmt.shortDay(dateKey)
        }
        let iso = WeeklyBuilder.isoCalendar(from: calendar)
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let date = iso.date(from: comps) else { return Fmt.shortDay(dateKey) }
        let weekday = iso.component(.weekday, from: date)
        let idx = weekday == 1 ? 6 : max(0, weekday - 2)
        let enWeekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let zhWeekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        return chinese ? zhWeekdays[idx] : enWeekdays[idx]
    }

    private static func buildSparkline(
        for report: some ReportData,
        isWeekly: Bool,
        context: AssemblyContext
    ) -> ([RecapSparklineBar], String?) {
        guard let bounds = ReportPeriodBounds.parse(forReportKey: report.key, calendar: context.calendar) else {
            return ([], nil)
        }
        let span = ReportProjection.periodSpan(for: report.key, at: context.now, calendar: context.calendar)
        let byDate = Dictionary(uniqueKeysWithValues: report.chart.map { ($0.date, $0.totalTokens) })
        let peakTokens = report.chart.map(\.totalTokens).max() ?? 0
        let activeCal = isWeekly ? WeeklyBuilder.isoCalendar(from: context.calendar) : context.calendar
        let enLetters = ["M", "T", "W", "T", "F", "S", "S"]
        let zhLetters = ["一", "二", "三", "四", "五", "六", "日"]

        var bars: [RecapSparklineBar] = []
        for idx in 0 ..< bounds.spanDays {
            guard let date = activeCal.date(byAdding: .day, value: idx, to: bounds.start) else { continue }
            let dayKey = formatDayKey(date, calendar: activeCal)
            let tokens = byDate[dayKey] ?? 0
            let isUpcoming = span.map { $0.isRunning && (idx + 1) > $0.elapsed } ?? false
            let label = isWeekly
                ? (context.chinese ? zhLetters[idx % 7] : enLetters[idx % 7])
                : "\(idx + 1)"
            bars.append(RecapSparklineBar(
                id: dayKey,
                label: label,
                tokens: tokens,
                isPeak: peakTokens > 0 && tokens == peakTokens && !isUpcoming,
                isUpcoming: isUpcoming
            ))
        }
        let hint = buildUpcomingHint(span: span, isWeekly: isWeekly, chinese: context.chinese)
        return (bars, hint)
    }

    private static func buildUpcomingHint(
        span: ReportPeriodSpan?,
        isWeekly: Bool,
        chinese: Bool
    ) -> String? {
        guard let span, span.isRunning else { return nil }
        if isWeekly {
            let enWeekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
            let zhWeekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
            let nextIdx = min(span.elapsed, 6)
            if nextIdx == 6 {
                return chinese ? "周日待统计" : "Sun upcoming"
            }
            return chinese
                ? "\(zhWeekdays[nextIdx])–周日待统计"
                : "\(enWeekdays[nextIdx])–Sun upcoming"
        }
        let remaining = span.total - span.elapsed
        return chinese ? "剩余 \(remaining) 天" : "\(remaining)d left"
    }

    private static func formatDayKey(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }
}
