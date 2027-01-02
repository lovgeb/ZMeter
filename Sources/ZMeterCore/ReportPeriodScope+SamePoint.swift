import Foundation

/// Same-elapsed-point (or full-period) comparison between a report and its
/// immediately preceding calendar period.
public struct SamePointComparison: Equatable, Sendable {
    public let period: TimePeriod
    public let currentKey: String
    public let previousKey: String
    public let currentTokens: Int
    public let previousTokens: Int
    public let elapsedDays: Int
    public let totalDays: Int
    public let isSamePoint: Bool
    public let currentStartKey: String
    public let currentEndKey: String
    public let previousStartKey: String
    public let previousEndKey: String

    public init(
        period: TimePeriod,
        currentKey: String,
        previousKey: String,
        currentTokens: Int,
        previousTokens: Int,
        elapsedDays: Int,
        totalDays: Int,
        isSamePoint: Bool,
        currentStartKey: String,
        currentEndKey: String,
        previousStartKey: String,
        previousEndKey: String
    ) {
        self.period = period
        self.currentKey = currentKey
        self.previousKey = previousKey
        self.currentTokens = currentTokens
        self.previousTokens = previousTokens
        self.elapsedDays = elapsedDays
        self.totalDays = totalDays
        self.isSamePoint = isSamePoint
        self.currentStartKey = currentStartKey
        self.currentEndKey = currentEndKey
        self.previousStartKey = previousStartKey
        self.previousEndKey = previousEndKey
    }

    public var deltaPercent: Double? {
        guard previousTokens > 0 else { return nil }
        let pct = (Double(currentTokens) - Double(previousTokens)) / Double(previousTokens) * 100.0
        return pct.isFinite ? pct : nil
    }

    public var isPositive: Bool {
        (deltaPercent ?? 0) > 0
    }

    public var isNeutral: Bool {
        previousTokens > 0 && currentTokens == previousTokens
    }

    /// Formats a compact delta pill label, e.g. `"Mon–Wed vs last Mon–Wed +18%"`
    /// for running weeks or `"vs last week −5%"` for finished periods.
    public func formattedDeltaBadge(chinese: Bool = prefersChinese) -> String? {
        guard let pct = deltaPercent else { return nil }
        let change: String
        if isNeutral {
            change = "0%"
        } else if abs(pct) < 1 {
            change = "\(pct >= 0 ? "+" : "−")<1%"
        } else if let rounded = SafeNumerics.safeSaturatingRoundedInt(abs(pct)) {
            change = "\(pct >= 0 ? "+" : "−")\(rounded)%"
        } else {
            return nil
        }
        return "\(comparisonScopeLabel(chinese: chinese)) \(change)"
    }

    private func comparisonScopeLabel(chinese: Bool) -> String {
        if isSamePoint {
            if period == .week {
                return weeklySamePointLabel(chinese: chinese)
            }
            if period == .month {
                if elapsedDays <= 1 {
                    return chinese ? "1日 vs 上月同期" : "Day 1 vs last month"
                }
                return chinese
                    ? "1–\(elapsedDays)日 vs 上月同期"
                    : "Day 1–\(elapsedDays) vs last month"
            }
        }
        switch period {
        case .week:
            return chinese ? "vs 上周" : "vs last week"
        case .month:
            return chinese ? "vs 上月" : "vs last month"
        case .year:
            return chinese ? "vs \(previousKey)年" : "vs \(previousKey)"
        case .day:
            return "vs \(previousKey)"
        }
    }

    private func weeklySamePointLabel(chinese: Bool) -> String {
        let enDays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let zhDays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        let clamped = min(max(elapsedDays, 1), 7)
        if clamped == 1 {
            return chinese ? "周一 vs 上周一" : "Mon vs last Mon"
        }
        let endEN = enDays[clamped - 1]
        let endZH = zhDays[clamped - 1]
        return chinese
            ? "周一–\(endZH) vs 上周同期"
            : "Mon–\(endEN) vs last Mon–\(endEN)"
    }
}

/// Shared period key navigation and same-elapsed-point baseline slicing for
/// weekly and monthly recaps.
public enum ReportPeriodScope {
    /// Returns the immediately preceding calendar period key for `key`
    /// (`2026-W01` → `2025-W52`, `2026-01` → `2025-12`, `2026` → `2025`).
    public static func previousPeriodKey(
        for key: String,
        calendar: Calendar = .current
    ) -> String? {
        guard let bounds = ReportPeriodBounds.parse(forReportKey: key, calendar: calendar) else {
            return nil
        }
        switch bounds.period {
        case .week:
            let iso = WeeklyBuilder.isoCalendar(from: calendar)
            guard let prevStart = iso.date(byAdding: .day, value: -7, to: bounds.start) else {
                return nil
            }
            return WeeklyBuilder.isoWeekKey(for: prevStart, calendar: calendar)
        case .month:
            guard let prevStart = calendar.date(byAdding: .month, value: -1, to: bounds.start) else {
                return nil
            }
            let comps = calendar.dateComponents([.year, .month], from: prevStart)
            guard let year = comps.year, let month = comps.month else { return nil }
            return String(format: "%04d-%02d", year, month)
        case .year:
            guard let year = Int(key) else { return nil }
            return "\(year - 1)"
        case .day:
            return nil
        }
    }

    /// Result of slicing a period's daily contributions to elapsed days `1 ... N`.
    public struct SamePointSlice: Equatable, Sendable {
        public let tokens: Int
        public let startKey: String
        public let endKey: String

        public init(tokens: Int, startKey: String, endKey: String) {
            self.tokens = tokens
            self.startKey = startKey
            self.endKey = endKey
        }
    }

    /// Sums tokens in `days` falling within days `1 ... elapsedDays` of `periodKey`.
    public static func samePointSlice(
        days: [DayContribution],
        periodKey: String,
        elapsedDays: Int,
        calendar: Calendar = .current
    ) -> SamePointSlice? {
        guard let bounds = ReportPeriodBounds.parse(forReportKey: periodKey, calendar: calendar) else {
            return nil
        }
        let clampedElapsed = min(max(elapsedDays, 1), bounds.spanDays)
        let activeCalendar = bounds.period == .week
            ? WeeklyBuilder.isoCalendar(from: calendar)
            : calendar
        guard let cutoffDate = activeCalendar.date(
            byAdding: .day,
            value: clampedElapsed - 1,
            to: bounds.start
        ) else {
            return nil
        }
        let cutoffKey = ReportPeriodBounds.formatDayKey(cutoffDate, calendar: activeCalendar)
        let slicedTokens = SafeNumerics.sumSaturating(
            days
                .filter { $0.date >= bounds.startKey && $0.date <= cutoffKey }
                .map(\.totalTokens)
        )
        return SamePointSlice(tokens: slicedTokens, startKey: bounds.startKey, endKey: cutoffKey)
    }

    /// Compares `current` against its immediately preceding period `previous`.
    /// When `current` is still running, both periods are sliced to elapsed days
    /// `1 ... N`; when finished, full totals are compared.
    public static func compareToPreviousPeriod(
        current: some ReportData,
        previous: (any ReportData)?,
        at generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) -> SamePointComparison? {
        guard let previous, let bounds = ReportPeriodBounds.parse(forReportKey: current.key, calendar: calendar) else {
            return nil
        }
        if previousPeriodKey(for: current.key, calendar: calendar) != previous.key { return nil }
        guard let span = ReportProjection.periodSpan(for: current.key, at: generatedAt, calendar: calendar) else {
            return nil
        }
        let prevKey = previous.key
        guard let prevBounds = ReportPeriodBounds.parse(forReportKey: prevKey, calendar: calendar) else {
            return nil
        }

        if span.isRunning {
            return runningSamePointComparison(
                current: current,
                previous: previous,
                period: bounds.period,
                span: span,
                calendar: calendar
            )
        }

        return SamePointComparison(
            period: bounds.period,
            currentKey: current.key,
            previousKey: previous.key,
            currentTokens: current.tokens,
            previousTokens: previous.tokens,
            elapsedDays: span.total,
            totalDays: span.total,
            isSamePoint: false,
            currentStartKey: bounds.startKey,
            currentEndKey: bounds.endKey,
            previousStartKey: prevBounds.startKey,
            previousEndKey: prevBounds.endKey
        )
    }

    private static func runningSamePointComparison(
        current: some ReportData,
        previous: any ReportData,
        period: ReportPeriod,
        span: ReportProjection.PeriodSpan,
        calendar: Calendar
    ) -> SamePointComparison? {
        let elapsed = span.elapsed
        guard let currentSlice = samePointSlice(
            days: current.chart,
            periodKey: current.key,
            elapsedDays: elapsed,
            calendar: calendar
        ) else {
            return nil
        }
        let previousKey = previous.key
        guard let prevSlice = samePointSlice(
            days: previous.chart,
            periodKey: previousKey,
            elapsedDays: elapsed,
            calendar: calendar
        ) else {
            return nil
        }
        return SamePointComparison(
            period: period,
            currentKey: current.key,
            previousKey: previous.key,
            currentTokens: currentSlice.tokens,
            previousTokens: prevSlice.tokens,
            elapsedDays: span.elapsed,
            totalDays: span.total,
            isSamePoint: true,
            currentStartKey: currentSlice.startKey,
            currentEndKey: currentSlice.endKey,
            previousStartKey: prevSlice.startKey,
            previousEndKey: prevSlice.endKey
        )
    }
}
