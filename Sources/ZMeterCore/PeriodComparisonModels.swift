import Foundation

/// Inclusive calendar date range keyed by `"yyyy-MM-dd"` strings.
public struct ComparisonDateRange: Equatable, Hashable, Sendable {
    public let startKey: String
    public let endKey: String

    public init(startKey: String, endKey: String) {
        if startKey <= endKey {
            self.startKey = startKey
            self.endKey = endKey
        } else {
            self.startKey = endKey
            self.endKey = startKey
        }
    }

    public func contains(_ dayKey: String) -> Bool {
        dayKey >= startKey && dayKey <= endKey
    }

    /// Enumerates every inclusive `"yyyy-MM-dd"` key from `startKey` through `endKey`.
    public func dayKeys(calendar: Calendar = .current) -> [String] {
        let gregorian = Self.gregorianCalendar(for: calendar)
        let parsedStart = Self.parseDate(startKey, calendar: gregorian)
        let parsedEnd = Self.parseDate(endKey, calendar: gregorian)
        guard let startDate = parsedStart, let endDate = parsedEnd else {
            return startKey == endKey ? [startKey] : [startKey, endKey]
        }
        let startDay = gregorian.startOfDay(for: startDate)
        let endDay = gregorian.startOfDay(for: endDate)
        let rawDays = gregorian.dateComponents([.day], from: startDay, to: endDay).day ?? 0
        let count = max(1, min(rawDays + 1, 3660))
        let startComps = gregorian.dateComponents([.year, .month, .day], from: startDay)
        guard var year = startComps.year, var month = startComps.month, var day = startComps.day else {
            return [startKey]
        }

        var keys: [String] = []
        keys.reserveCapacity(count)
        for _ in 0 ..< count {
            keys.append(Self.formatDayKey(year: year, month: month, day: day))
            day += 1
            if day > Self.daysInMonth(year: year, month: month) {
                day = 1
                month += 1
                if month > 12 {
                    month = 1
                    year += 1
                }
            }
        }
        return keys.isEmpty ? [startKey] : keys
    }

    public func dayCount(calendar: Calendar = .current) -> Int {
        dayKeys(calendar: calendar).count
    }

    public static func fromDates(
        start: Date,
        end: Date,
        calendar: Calendar = .current
    ) -> ComparisonDateRange {
        let gregorian = gregorianCalendar(for: calendar)
        return ComparisonDateRange(
            startKey: formatDayKey(for: start, calendar: gregorian),
            endKey: formatDayKey(for: end, calendar: gregorian)
        )
    }

    public func startDate(calendar: Calendar = .current) -> Date? {
        Self.parseDate(startKey, calendar: calendar)
    }

    public func endDate(calendar: Calendar = .current) -> Date? {
        Self.parseDate(endKey, calendar: calendar)
    }
}

/// Built-in comparison presets for the Session Explorer Compare toolbar.
public enum ComparisonPreset: String, CaseIterable, Identifiable, Equatable, Sendable {
    case last7VsPrior7
    case last30VsPrior30
    case thisMonthVsLastMonth
    case custom

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .last7VsPrior7:
            L("Last 7 vs prior 7")
        case .last30VsPrior30:
            L("Last 30 vs prior 30")
        case .thisMonthVsLastMonth:
            L("This month vs last month")
        case .custom:
            L("Custom")
        }
    }

    /// Resolves `(rangeA, rangeB)` where `rangeA` is the baseline period and `rangeB` is the target period.
    public func resolveRanges(
        referenceDate: Date,
        calendar: Calendar = .current
    ) -> (rangeA: ComparisonDateRange, rangeB: ComparisonDateRange) {
        let gregorian = ComparisonDateRange.gregorianCalendar(for: calendar)
        let today = gregorian.startOfDay(for: referenceDate)

        switch self {
        case .last7VsPrior7, .custom:
            return Self.trailingWindowPair(days: 7, endingOn: today, calendar: gregorian)
        case .last30VsPrior30:
            return Self.trailingWindowPair(days: 30, endingOn: today, calendar: gregorian)
        case .thisMonthVsLastMonth:
            return Self.monthToDateVsPriorMonth(today: today, calendar: gregorian)
        }
    }

    private static func trailingWindowPair(
        days: Int,
        endingOn today: Date,
        calendar: Calendar
    ) -> (ComparisonDateRange, ComparisonDateRange) {
        let startB = calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
        let endA = calendar.date(byAdding: .day, value: -days, to: today) ?? today
        let startA = calendar.date(byAdding: .day, value: -(days * 2 - 1), to: today) ?? endA
        let rangeA = ComparisonDateRange(
            startKey: ComparisonDateRange.formatDayKey(for: startA, calendar: calendar),
            endKey: ComparisonDateRange.formatDayKey(for: endA, calendar: calendar)
        )
        let rangeB = ComparisonDateRange(
            startKey: ComparisonDateRange.formatDayKey(for: startB, calendar: calendar),
            endKey: ComparisonDateRange.formatDayKey(for: today, calendar: calendar)
        )
        return (rangeA, rangeB)
    }

    private static func monthToDateVsPriorMonth(
        today: Date,
        calendar: Calendar
    ) -> (ComparisonDateRange, ComparisonDateRange) {
        let comps = calendar.dateComponents([.year, .month], from: today)
        let startB = calendar.date(from: comps) ?? today
        let endA = calendar.date(byAdding: .day, value: -1, to: startB) ?? startB
        let startA = calendar.date(byAdding: .month, value: -1, to: startB) ?? endA
        let rangeA = ComparisonDateRange(
            startKey: ComparisonDateRange.formatDayKey(for: startA, calendar: calendar),
            endKey: ComparisonDateRange.formatDayKey(for: endA, calendar: calendar)
        )
        let rangeB = ComparisonDateRange(
            startKey: ComparisonDateRange.formatDayKey(for: startB, calendar: calendar),
            endKey: ComparisonDateRange.formatDayKey(for: today, calendar: calendar)
        )
        return (rangeA, rangeB)
    }
}

/// Primary metric toggle for the Compare chart and mover tables.
public enum ComparisonMetric: String, CaseIterable, Identifiable, Equatable, Sendable {
    case cost
    case tokens

    public var id: String { rawValue }
}

/// Safe percentage delta representation that avoids dividing by zero on empty baselines.
public enum ComparisonDeltaPercent: Equatable, Sendable {
    case percent(Double)
    case new
    case notApplicable

    public static func compute(baseline: Double, current: Double) -> ComparisonDeltaPercent {
        guard baseline.isFinite, current.isFinite else { return .notApplicable }
        if abs(baseline) < 1e-9 {
            return current > 1e-9 ? .new : .notApplicable
        }
        let pct = ((current - baseline) / baseline) * 100.0
        guard pct.isFinite else { return .notApplicable }
        return .percent(pct)
    }

    public func formatted(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .new:
            return L("New", chinese: chinese)
        case .notApplicable:
            return L("N/A", chinese: chinese)
        case let .percent(value):
            let absValue = abs(value)
            let magnitude: String
            if absValue >= 999.5 {
                magnitude = "999+"
            } else if let rounded = SafeNumerics.safeSaturatingRoundedInt(absValue) {
                magnitude = "\(rounded)"
            } else {
                return L("N/A", chinese: chinese)
            }
            if absValue < 0.5 {
                return "0%"
            }
            return "\(value > 0 ? "+" : "-")\(magnitude)%"
        }
    }
}

/// Aggregate metrics for a single date range.
public struct ComparisonPeriodMetrics: Equatable, Sendable {
    public let totalCostUSD: Double
    public let totalTokens: Int
    public let messageCount: Int
    public let activeDays: Int
    public let calendarDays: Int
    public let costPerCalendarDay: Double
    public let tokensPerCalendarDay: Double
    public let messagesPerCalendarDay: Double
    public let costPer100Messages: Double?
    public let tokensPer100Messages: Double?

    public init(
        totalCostUSD: Double,
        totalTokens: Int,
        messageCount: Int,
        activeDays: Int,
        calendarDays: Int
    ) {
        let safeDays = max(1, calendarDays)
        let safeCost = totalCostUSD.isFinite && totalCostUSD > 0 ? totalCostUSD : 0
        self.totalCostUSD = safeCost
        self.totalTokens = SafeNumerics.clampNonNegative(totalTokens)
        self.messageCount = SafeNumerics.clampNonNegative(messageCount)
        self.activeDays = SafeNumerics.clampNonNegative(activeDays)
        self.calendarDays = safeDays
        costPerCalendarDay = safeCost / Double(safeDays)
        tokensPerCalendarDay = Double(self.totalTokens) / Double(safeDays)
        messagesPerCalendarDay = Double(self.messageCount) / Double(safeDays)
        if self.messageCount > 0 {
            let scale = 100.0 / Double(self.messageCount)
            costPer100Messages = safeCost * scale
            tokensPer100Messages = Double(self.totalTokens) * scale
        } else {
            costPer100Messages = nil
            tokensPer100Messages = nil
        }
    }
}

/// Paired `B − A` delta for a numeric metric.
public struct ComparisonMetricDelta: Equatable, Sendable {
    public let valueA: Double
    public let valueB: Double
    public let delta: Double
    public let deltaPercent: ComparisonDeltaPercent

    public init(valueA: Double, valueB: Double) {
        let safeA = valueA.isFinite ? valueA : 0
        let safeB = valueB.isFinite ? valueB : 0
        self.valueA = safeA
        self.valueB = safeB
        delta = safeB - safeA
        deltaPercent = ComparisonDeltaPercent.compute(baseline: safeA, current: safeB)
    }

    public static func optional(valueA: Double?, valueB: Double?) -> ComparisonMetricDelta? {
        guard valueA != nil || valueB != nil else { return nil }
        return ComparisonMetricDelta(valueA: valueA ?? 0, valueB: valueB ?? 0)
    }
}

/// Single calendar day's metrics inside Range A or Range B.
public struct ComparisonDaySlot: Equatable, Sendable {
    public let dateKey: String
    public let costUSD: Double
    public let tokens: Int
    public let messages: Int

    public init(dateKey: String, costUSD: Double, tokens: Int, messages: Int) {
        self.dateKey = dateKey
        self.costUSD = costUSD.isFinite && costUSD > 0 ? costUSD : 0
        self.tokens = SafeNumerics.clampNonNegative(tokens)
        self.messages = SafeNumerics.clampNonNegative(messages)
    }
}

/// Aligned `Day 1 ... Day N` pair across Range A and Range B.
public struct ComparisonPairedDay: Identifiable, Equatable, Sendable {
    public var id: Int { dayIndex }
    public let dayIndex: Int
    public let slotA: ComparisonDaySlot?
    public let slotB: ComparisonDaySlot?

    public init(dayIndex: Int, slotA: ComparisonDaySlot?, slotB: ComparisonDaySlot?) {
        self.dayIndex = dayIndex
        self.slotA = slotA
        self.slotB = slotB
    }
}

/// Top mover row by model or by project, retaining both Range A and Range B values.
public struct ComparisonMover: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let costA: Double
    public let costB: Double
    public let tokensA: Int
    public let tokensB: Int
    public let costDelta: Double
    public let tokenDelta: Int
    public let costDeltaPercent: ComparisonDeltaPercent
    public let tokenDeltaPercent: ComparisonDeltaPercent

    public init(
        id: String,
        displayName: String,
        costA: Double,
        costB: Double,
        tokensA: Int,
        tokensB: Int
    ) {
        let safeCostA = costA.isFinite && costA > 0 ? costA : 0
        let safeCostB = costB.isFinite && costB > 0 ? costB : 0
        let safeTokensA = SafeNumerics.clampNonNegative(tokensA)
        let safeTokensB = SafeNumerics.clampNonNegative(tokensB)
        self.id = id
        self.displayName = displayName
        self.costA = safeCostA
        self.costB = safeCostB
        self.tokensA = safeTokensA
        self.tokensB = safeTokensB
        costDelta = safeCostB - safeCostA
        tokenDelta = safeTokensB - safeTokensA
        costDeltaPercent = ComparisonDeltaPercent.compute(baseline: safeCostA, current: safeCostB)
        tokenDeltaPercent = ComparisonDeltaPercent.compute(
            baseline: Double(safeTokensA),
            current: Double(safeTokensB)
        )
    }
}

/// Complete deterministic result of comparing Range A (baseline) against Range B (target).
public struct PeriodComparisonResult: Equatable, Sendable {
    public let rangeA: ComparisonDateRange
    public let rangeB: ComparisonDateRange
    public let metricsA: ComparisonPeriodMetrics
    public let metricsB: ComparisonPeriodMetrics
    public let totalCostDelta: ComparisonMetricDelta
    public let totalTokensDelta: ComparisonMetricDelta
    public let messageCountDelta: ComparisonMetricDelta
    public let activeDaysDelta: ComparisonMetricDelta
    public let costPerDayDelta: ComparisonMetricDelta
    public let tokensPerDayDelta: ComparisonMetricDelta
    public let costPer100MessagesDelta: ComparisonMetricDelta?
    public let tokensPer100MessagesDelta: ComparisonMetricDelta?
    public let hasDurationMismatch: Bool
    public let hasDateOverlap: Bool
    public let overlapDayCount: Int
    public let pairedDays: [ComparisonPairedDay]
    public let topModelMovers: [ComparisonMover]
    public let topProjectMovers: [ComparisonMover]
}
