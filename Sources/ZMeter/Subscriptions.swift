import Foundation

enum SubscriptionCurrency: String, Codable, CaseIterable, Equatable {
    case cny
    case usd

    var symbol: String {
        switch self {
        case .cny: return "¥"
        case .usd: return "$"
        }
    }

    var toggled: SubscriptionCurrency {
        self == .cny ? .usd : .cny
    }

    static var defaultForLocale: SubscriptionCurrency {
        prefersChinese ? .cny : .usd
    }
}

enum BillingCycle: String, Codable, CaseIterable, Equatable, Identifiable {
    case daily
    case weekly
    case monthly
    case yearly

    var id: String { rawValue }

    var toggled: BillingCycle {
        switch self {
        case .daily: return .weekly
        case .weekly: return .monthly
        case .monthly: return .yearly
        case .yearly: return .daily
        }
    }

    var label: String {
        switch self {
        case .daily: return L("Day")
        case .weekly: return L("Week (tab)")
        case .monthly: return L("Month (tab)")
        case .yearly: return L("Year")
        }
    }

    var shortUnit: String {
        switch self {
        case .daily: return prefersChinese ? "/日" : "/d"
        case .weekly: return prefersChinese ? "/周" : "/wk"
        case .monthly: return prefersChinese ? "/月" : "/mo"
        case .yearly: return prefersChinese ? "/年" : "/yr"
        }
    }
}

struct AgentSubscription: Codable, Equatable, Identifiable {
    let id: UUID
    var amount: Double
    var currency: SubscriptionCurrency
    var cycle: BillingCycle
    /// Canonical "yyyy-MM-dd" start date for subscription or rental income.
    /// `nil` preserves legacy evergreen behavior across all periods.
    var startDate: String?

    init(
        id: UUID = UUID(),
        amount: Double,
        currency: SubscriptionCurrency,
        cycle: BillingCycle,
        startDate: String? = nil
    ) {
        self.id = id
        self.amount = amount
        self.currency = currency
        self.cycle = cycle
        self.startDate = startDate.flatMap { SubscriptionFmt.parseDateKey($0) }
    }

    private enum CodingKeys: String, CodingKey {
        case id, amount, currency, cycle, startDate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        amount = try container.decode(Double.self, forKey: .amount)
        currency = try container.decode(SubscriptionCurrency.self, forKey: .currency)
        cycle = try container.decode(BillingCycle.self, forKey: .cycle)
        let rawDate = try container.decodeIfPresent(String.self, forKey: .startDate)
        startDate = rawDate.flatMap { SubscriptionFmt.parseDateKey($0) }
    }

    var isValid: Bool {
        amount.isFinite && abs(amount) >= 0.005
    }

    var isIncome: Bool {
        amount < 0
    }

    var monthlyAmount: Double {
        switch cycle {
        case .daily: return amount * 30.0
        case .weekly: return amount * (30.0 / 7.0)
        case .monthly: return amount
        case .yearly: return amount / 12.0
        }
    }

    var yearlyAmount: Double {
        switch cycle {
        case .daily: return amount * 365.0
        case .weekly: return amount * (365.0 / 7.0)
        case .monthly: return amount * 12.0
        case .yearly: return amount
        }
    }

    var formatted: String {
        SubscriptionFmt.amount(amount, currency: currency) + cycle.shortUnit
    }

    var formattedMonthly: String {
        SubscriptionFmt.amount(monthlyAmount, currency: currency) + BillingCycle.monthly.shortUnit
    }

    var formattedYearly: String {
        SubscriptionFmt.amount(yearlyAmount, currency: currency) + BillingCycle.yearly.shortUnit
    }

    private static func mondayWeekStart(for date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: day) // 1 = Sun, 2 = Mon, ..., 7 = Sat
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: day) ?? day
    }

    /// Inclusive [start, end] natural calendar date span covered by this dated subscription/rental entry.
    func coverageRange(calendar: Calendar = .current) -> (start: Date, end: Date, totalDays: Int)? {
        guard let startDate,
              let parsed = SubscriptionFmt.date(from: startDate, calendar: calendar) else {
            return nil
        }
        let anchor = calendar.startOfDay(for: parsed)
        switch cycle {
        case .daily:
            return (anchor, anchor, 1)
        case .weekly:
            let weekStart = Self.mondayWeekStart(for: anchor, calendar: calendar)
            let weekEnd = calendar.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
            return (weekStart, weekEnd, 7)
        case .monthly:
            let comps = calendar.dateComponents([.year, .month], from: anchor)
            let monthStart = calendar.date(from: comps) ?? anchor
            let monthDays = calendar.range(of: .day, in: .month, for: monthStart)?.count ?? 30
            let monthEnd = calendar.date(byAdding: .day, value: monthDays - 1, to: monthStart) ?? monthStart
            return (monthStart, monthEnd, monthDays)
        case .yearly:
            let year = calendar.component(.year, from: anchor)
            let yearStart = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? anchor
            let yearDays = calendar.range(of: .day, in: .year, for: yearStart)?.count ?? 365
            let yearEnd = calendar.date(byAdding: .day, value: yearDays - 1, to: yearStart) ?? yearStart
            return (yearStart, yearEnd, yearDays)
        }
    }

    /// Natural-period cost/income overlapping `[start, end]`. Dated entries belong strictly to
    /// the natural period of their `startDate` (zero cross-period leak) and amortize downward
    /// when viewed at finer granularities. Undated (`startDate == nil`) legacy entries scale smoothly.
    func allocatedAmount(
        in start: Date,
        end: Date,
        period: TimePeriod,
        calendar: Calendar = .current
    ) -> Double? {
        let pStart = calendar.startOfDay(for: start)
        let pEnd = calendar.startOfDay(for: end)
        if let startDate {
            guard let rawAnchor = SubscriptionFmt.date(from: startDate, calendar: calendar) else {
                return nil
            }
            let anchor = calendar.startOfDay(for: rawAnchor)
            let anchorInPeriod = anchor >= pStart && anchor <= pEnd
            switch (cycle, period) {
            case (.daily, _),
                 (.weekly, .week), (.weekly, .month), (.weekly, .year),
                 (.monthly, .month), (.monthly, .year),
                 (.yearly, .year):
                return anchorInPeriod ? amount : nil
            case (.yearly, .month):
                return calendar.component(.year, from: anchor) == calendar.component(.year, from: pStart)
                    ? (amount / 12.0)
                    : nil
            case (.yearly, .week), (.yearly, .day),
                 (.monthly, .week), (.monthly, .day),
                 (.weekly, .day):
                guard let cov = coverageRange(calendar: calendar) else { return nil }
                let overlapStart = max(cov.start, pStart)
                let overlapEnd = min(cov.end, pEnd)
                guard overlapStart <= overlapEnd else { return nil }
                let overlapDays = (calendar.dateComponents([.day], from: overlapStart, to: overlapEnd).day ?? 0) + 1
                guard overlapDays > 0 else { return nil }
                return amount * Double(overlapDays) / Double(cov.totalDays)
            }
        }

        let monthDays = Double(calendar.range(of: .day, in: .month, for: pStart)?.count ?? 30)
        let yearDays = Double(calendar.range(of: .day, in: .year, for: pStart)?.count ?? 365)
        switch period {
        case .day:
            switch cycle {
            case .daily: return amount
            case .weekly: return amount / 7.0
            case .monthly: return amount / monthDays
            case .yearly: return amount / yearDays
            }
        case .week:
            switch cycle {
            case .daily: return amount * 7.0
            case .weekly: return amount
            case .monthly: return amount * 7.0 / monthDays
            case .yearly: return amount * 7.0 / yearDays
            }
        case .month:
            switch cycle {
            case .daily: return amount * monthDays
            case .weekly: return amount * monthDays / 7.0
            case .monthly: return amount
            case .yearly: return amount / 12.0
            }
        case .year:
            switch cycle {
            case .daily: return amount * yearDays
            case .weekly: return amount * yearDays / 7.0
            case .monthly: return amount * 12.0
            case .yearly: return amount
            }
        }
    }

    func allocatedAmount(for period: PeriodSnapshot, calendar: Calendar = .current) -> Double? {
        allocatedAmount(
            in: period.calendarStartDate,
            end: period.calendarEndDate,
            period: period.period,
            calendar: calendar
        )
    }

    func formattedStartDate(referenceYear: Int? = nil, calendar: Calendar = .current) -> String? {
        guard let startDate,
              let date = SubscriptionFmt.date(from: startDate, calendar: calendar) else {
            return nil
        }
        let year = calendar.component(.year, from: date)
        let ref = referenceYear ?? calendar.component(.year, from: Date())
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        return year == ref ? "\(month)/\(day)" : "\(year)/\(month)/\(day)"
    }
}

struct AllocatedSubscription: Identifiable {
    var id: UUID { subscription.id }
    let subscription: AgentSubscription
    let allocatedAmount: Double
}

/// Evaluates manual subscription spend against tokscale's USD API estimate.
/// Never fabricates FX conversions when CNY or mixed currencies are present.
struct SubscriptionROI: Equatable {
    let estimatedAPIUSD: Double
    let paidUSD: Double?
    let hasNonUSDCurrency: Bool
    let isNetIncome: Bool

    var hasEstimatedCost: Bool {
        estimatedAPIUSD > 0.0001
    }

    /// True only when all allocated fees are USD, net cost is positive, and API spend > 0.
    var isPureUSDComparison: Bool {
        guard !hasNonUSDCurrency, !isNetIncome, hasEstimatedCost,
              let paidUSD, paidUSD >= 0.005 else {
            return false
        }
        return true
    }

    var netSavingsUSD: Double? {
        guard isPureUSDComparison, let paidUSD else { return nil }
        return estimatedAPIUSD - paidUSD
    }

    var valueMultiple: Double? {
        guard isPureUSDComparison, let paidUSD, paidUSD >= 0.005 else { return nil }
        return estimatedAPIUSD / paidUSD
    }

    static func evaluate(
        items: [AllocatedSubscription],
        estimatedAPIUSD: Double
    ) -> SubscriptionROI {
        var usdTotal = 0.0
        var hasUSD = false
        var hasNonUSD = false
        for item in items {
            switch item.subscription.currency {
            case .usd:
                hasUSD = true
                usdTotal += item.allocatedAmount
            case .cny:
                hasNonUSD = true
            }
        }
        let cleanAPI = (estimatedAPIUSD.isFinite && estimatedAPIUSD > 0) ? estimatedAPIUSD : 0
        return SubscriptionROI(
            estimatedAPIUSD: cleanAPI,
            paidUSD: hasUSD ? usdTotal : nil,
            hasNonUSDCurrency: hasNonUSD,
            isNetIncome: SubscriptionFmt.isNetIncome(for: items)
        )
    }

    /// Header sub-label beneath Est. API Value (e.g. "+$56.40 saved (2.4x)" or "USD API est.").
    func headerSubtitle(chinese: Bool = prefersChinese) -> (text: String, isPositive: Bool)? {
        if let savings = netSavingsUSD, let multiple = valueMultiple {
            let multText = Fmt.roiMultiple(multiple)
            if savings >= 0.005 {
                let text = chinese
                    ? "\(L("saved", chinese: true)) \(Fmt.usd(savings)) (\(multText))"
                    : "\(Fmt.usdSigned(savings)) \(L("saved", chinese: false)) (\(multText))"
                return (text, true)
            }
            if savings <= -0.005 {
                return ("\(Fmt.usdSigned(savings)) (\(multText))", false)
            }
            return (L("Break-even", chinese: chinese), false)
        }
        if hasEstimatedCost {
            return (L("USD API est.", chinese: chinese), false)
        }
        return nil
    }

    /// Per-agent row ROI sub-label (e.g. "+$44.20 value") for pure USD plans.
    func rowDeltaLabel(chinese: Bool = prefersChinese) -> (text: String, isPositive: Bool)? {
        guard let savings = netSavingsUSD else { return nil }
        if savings >= 0.005 {
            let text = chinese
                ? "\(L("saved", chinese: true)) \(Fmt.usd(savings))"
                : "\(Fmt.usdSigned(savings)) \(L("value", chinese: false))"
            return (text, true)
        }
        if savings <= -0.005 {
            return (Fmt.usdSigned(savings), false)
        }
        return (L("Break-even", chinese: chinese), false)
    }
}

enum SubscriptionFmt {
    static func plainNumber(_ value: Double) -> String {
        guard value.isFinite, abs(value) >= 0.005 else { return "0" }
        var text = String(format: "%.2f", value)
        if text.contains(".") {
            while text.hasSuffix("0") {
                text.removeLast()
            }
            if text.hasSuffix(".") {
                text.removeLast()
            }
        }
        return text == "-0" ? "0" : text
    }

    static func amount(_ value: Double, currency: SubscriptionCurrency) -> String {
        guard value.isFinite, abs(value) >= 0.005 else {
            return currency.symbol + "0"
        }
        let num = plainNumber(abs(value))
        if num == "0" { return currency.symbol + "0" }
        return (value < 0 ? "-" : "") + currency.symbol + num
    }

    private static func isValidThousandsGrouped(_ text: Substring, separator: Character) -> Bool {
        let groups = text.split(separator: separator, omittingEmptySubsequences: false)
        guard groups.count >= 2,
              let first = groups.first,
              (1...3).contains(first.count),
              first.first != "0" else {
            return false
        }
        return groups.dropFirst().allSatisfy { $0.count == 3 }
    }

    static func parseAmount(_ raw: String) -> Double? {
        var text = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "－", with: "-")
        guard !text.isEmpty else { return nil }

        let isNegative: Bool
        if text.hasPrefix("-") {
            isNegative = true
            text.removeFirst()
        } else if text.hasPrefix("+") {
            isNegative = false
            text.removeFirst()
        } else {
            isNegative = false
        }
        guard !text.isEmpty else { return nil }

        guard text.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," }) else {
            return nil
        }

        let hasDot = text.contains(".")
        let hasComma = text.contains(",")
        let normalizedMagnitude: String

        if hasDot && hasComma {
            guard let lastDot = text.lastIndex(of: "."),
                  let lastComma = text.lastIndex(of: ",") else {
                return nil
            }
            if lastDot > lastComma {
                guard text.firstIndex(of: ".") == lastDot else { return nil }
                let intPart = text[..<lastDot]
                let fracPart = text[text.index(after: lastDot)...]
                guard !fracPart.isEmpty,
                      isValidThousandsGrouped(intPart, separator: ",") else {
                    return nil
                }
                normalizedMagnitude = String(intPart).replacingOccurrences(of: ",", with: "") + "." + String(fracPart)
            } else {
                guard text.firstIndex(of: ",") == lastComma else { return nil }
                let intPart = text[..<lastComma]
                let fracPart = text[text.index(after: lastComma)...]
                guard !fracPart.isEmpty,
                      isValidThousandsGrouped(intPart, separator: ".") else {
                    return nil
                }
                normalizedMagnitude = String(intPart).replacingOccurrences(of: ".", with: "") + "." + String(fracPart)
            }
        } else if hasComma {
            let parts = text.split(separator: ",", omittingEmptySubsequences: false)
            if parts.count == 2 {
                let intPart = parts[0]
                let fracPart = parts[1]
                guard !fracPart.isEmpty else { return nil }
                if isValidThousandsGrouped(text[...], separator: ",") {
                    normalizedMagnitude = String(intPart) + String(fracPart)
                } else if fracPart.count <= 2 || intPart == "0" {
                    normalizedMagnitude = String(intPart) + "." + String(fracPart)
                } else {
                    return nil
                }
            } else {
                guard isValidThousandsGrouped(text[...], separator: ",") else { return nil }
                normalizedMagnitude = text.replacingOccurrences(of: ",", with: "")
            }
        } else if hasDot {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count == 2 {
                guard !parts[1].isEmpty else { return nil }
                normalizedMagnitude = text
            } else {
                guard isValidThousandsGrouped(text[...], separator: ".") else { return nil }
                normalizedMagnitude = text.replacingOccurrences(of: ".", with: "")
            }
        } else {
            normalizedMagnitude = text
        }

        let normalized = (isNegative ? "-" : "") + normalizedMagnitude
        guard let value = Double(normalized),
              value.isFinite,
              abs(value) >= 0.005 else {
            return nil
        }
        return value
    }

    static func todayDateKey(now: Date = Date(), calendar: Calendar = .current) -> String {
        dateKey(from: now, calendar: calendar)
    }

    static func dateKey(from date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else {
            return ""
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func date(from key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              let year = Int(parts[0]), (1...9999).contains(year),
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.timeZone = calendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = calendar.date(from: comps) else { return nil }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else {
            return nil
        }
        return date
    }

    /// Parses "YYYY-MM-DD", "YYYY/MM/DD", "YYYY.MM.DD" (single-digit month/day allowed)
    /// into canonical "yyyy-MM-dd" after verifying calendar validity.
    static func parseDateKey(_ raw: String, calendar: Calendar = .current) -> String? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              let year = Int(parts[0]), (2000...2100).contains(year),
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else {
            return nil
        }
        let candidate = String(format: "%04d-%02d-%02d", year, month, day)
        guard let parsed = date(from: candidate, calendar: calendar),
              dateKey(from: parsed, calendar: calendar) == candidate else {
            return nil
        }
        return candidate
    }

    static func activeEntries(
        _ subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        calendar: Calendar = .current
    ) -> [(key: String, items: [AllocatedSubscription])] {
        subscriptions.compactMap { key, subs -> (key: String, items: [AllocatedSubscription])? in
            let allocated = subs.compactMap { sub -> AllocatedSubscription? in
                guard sub.isValid, let value = sub.allocatedAmount(for: period, calendar: calendar) else {
                    return nil
                }
                return AllocatedSubscription(subscription: sub, allocatedAmount: value)
            }
            return allocated.isEmpty ? nil : (key, allocated)
        }
        .sorted { lhs, rhs in
            let lTotal = lhs.items.reduce(0.0) { $0 + $1.allocatedAmount }
            let rTotal = rhs.items.reduce(0.0) { $0 + $1.allocatedAmount }
            if abs(lTotal - rTotal) >= 0.005 { return lTotal > rTotal }
            return AgentStyle.displayName(for: lhs.key) < AgentStyle.displayName(for: rhs.key)
        }
    }

    static func periodTotal(
        _ subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        calendar: Calendar = .current
    ) -> String? {
        let items = activeEntries(subscriptions, in: period, calendar: calendar).flatMap(\.items)
        return periodTotal(for: items)
    }

    static func periodTotal(for items: [AllocatedSubscription]) -> String? {
        formatCurrencyTotals(items.map { ($0.subscription.currency, $0.allocatedAmount) }, unit: "")
    }

    static func periodDailyAverage(
        _ subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        calendar: Calendar = .current
    ) -> String? {
        let items = activeEntries(subscriptions, in: period, calendar: calendar).flatMap(\.items)
        return periodDailyAverage(for: items, in: period, calendar: calendar)
    }

    static func periodDailyAverage(
        for items: [AllocatedSubscription],
        in period: PeriodSnapshot,
        calendar: Calendar = .current
    ) -> String? {
        let pStart = calendar.startOfDay(for: period.calendarStartDate)
        let pEnd = calendar.startOfDay(for: period.calendarEndDate)
        let totalDays = max(1, (calendar.dateComponents([.day], from: pStart, to: pEnd).day ?? 0) + 1)
        return formatCurrencyTotals(
            items.map { ($0.subscription.currency, $0.allocatedAmount / Double(totalDays)) },
            unit: BillingCycle.daily.shortUnit
        )
    }

    static func isNetIncome(for items: [AllocatedSubscription]) -> Bool {
        var totals: [SubscriptionCurrency: Double] = [:]
        for item in items {
            totals[item.subscription.currency, default: 0] += item.allocatedAmount
        }
        let nonZero = totals.values.filter { abs($0) >= 0.005 }
        return !nonZero.isEmpty && nonZero.allSatisfy { $0 < 0 }
    }

    static func isNetIncome(
        _ subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        calendar: Calendar = .current
    ) -> Bool {
        let items = activeEntries(subscriptions, in: period, calendar: calendar).flatMap(\.items)
        return isNetIncome(for: items)
    }

    static func hasPositiveNetCost(for items: [AllocatedSubscription]) -> Bool {
        var totals: [SubscriptionCurrency: Double] = [:]
        for item in items {
            totals[item.subscription.currency, default: 0] += item.allocatedAmount
        }
        return totals.values.contains { $0 >= 0.005 }
    }

    static func combinedSummary(_ items: [AgentSubscription]) -> String {
        let valid = items.filter(\.isValid)
        guard let first = valid.first else { return "" }
        var summary = first.formatted
        for item in valid.dropFirst() {
            if item.amount < 0 {
                summary += " - " + amount(abs(item.amount), currency: item.currency) + item.cycle.shortUnit
            } else {
                summary += " + " + item.formatted
            }
        }
        return summary
    }

    static func monthlyTotal(_ subscriptions: [String: [AgentSubscription]]) -> String? {
        total(subscriptions.values.joined(), unit: BillingCycle.monthly.shortUnit) { $0.monthlyAmount }
    }

    static func yearlyTotal(_ subscriptions: [String: [AgentSubscription]]) -> String? {
        total(subscriptions.values.joined(), unit: BillingCycle.yearly.shortUnit) { $0.yearlyAmount }
    }

    static func monthlyTotal(for items: [AgentSubscription]) -> String? {
        total(items, unit: BillingCycle.monthly.shortUnit) { $0.monthlyAmount }
    }

    static func yearlyTotal(for items: [AgentSubscription]) -> String? {
        total(items, unit: BillingCycle.yearly.shortUnit) { $0.yearlyAmount }
    }

    static func isNetIncome(_ subscriptions: [String: [AgentSubscription]]) -> Bool {
        isNetIncome(subscriptions.values.joined())
    }

    static func isNetIncome(for items: [AgentSubscription]) -> Bool {
        isNetIncome(items)
    }

    static func hasPositiveNetCost(for items: [AgentSubscription]) -> Bool {
        var totals: [SubscriptionCurrency: Double] = [:]
        for sub in items where sub.isValid {
            totals[sub.currency, default: 0] += sub.monthlyAmount
        }
        return totals.values.contains { $0 >= 0.005 }
    }

    private static func isNetIncome<S: Sequence>(_ subscriptions: S) -> Bool where S.Element == AgentSubscription {
        var totals: [SubscriptionCurrency: Double] = [:]
        for sub in subscriptions where sub.isValid {
            totals[sub.currency, default: 0] += sub.monthlyAmount
        }
        let nonZero = totals.values.filter { abs($0) >= 0.005 }
        return !nonZero.isEmpty && nonZero.allSatisfy { $0 < 0 }
    }

    private static func total<S: Sequence>(
        _ subscriptions: S,
        unit: String,
        value: (AgentSubscription) -> Double
    ) -> String? where S.Element == AgentSubscription {
        let pairs = subscriptions.compactMap { sub -> (SubscriptionCurrency, Double)? in
            guard sub.isValid else { return nil }
            return (sub.currency, value(sub))
        }
        return formatCurrencyTotals(pairs, unit: unit)
    }

    static func formatCurrencyTotals(
        _ pairs: [(SubscriptionCurrency, Double)],
        unit: String
    ) -> String? {
        var totals: [SubscriptionCurrency: Double] = [:]
        for (currency, val) in pairs {
            totals[currency, default: 0] += val
        }
        let primary = SubscriptionCurrency.defaultForLocale
        let order = [primary, primary.toggled]
        let activePieces: [(currency: SubscriptionCurrency, sum: Double)] = order.compactMap { currency in
            guard let sum = totals[currency], abs(sum) >= 0.005 else { return nil }
            return (currency, sum)
        }
        guard let first = activePieces.first else {
            if let zeroCurrency = order.first(where: { totals[$0] != nil }) {
                return amount(0, currency: zeroCurrency) + unit
            }
            return nil
        }
        if activePieces.count == 1 {
            return amount(first.sum, currency: first.currency) + unit
        }
        var formatted = amount(first.sum, currency: first.currency)
        for piece in activePieces.dropFirst() {
            if piece.sum < 0 {
                formatted += " - " + amount(abs(piece.sum), currency: piece.currency)
            } else {
                formatted += " + " + amount(piece.sum, currency: piece.currency)
            }
        }
        return unit.isEmpty ? formatted : (formatted + " " + unit)
    }
}

enum SubscriptionPersistence {
    static let defaultsKey = "agentSubscriptions"

    static func load(from defaults: UserDefaults = .standard) -> [String: [AgentSubscription]] {
        guard let data = defaults.data(forKey: defaultsKey) else {
            return [:]
        }
        return decode(from: data)
    }

    static func decode(from data: Data) -> [String: [AgentSubscription]] {
        let rawMap: [String: [AgentSubscription]]
        if let decoded = try? JSONDecoder().decode([String: [AgentSubscription]].self, from: data) {
            rawMap = decoded
        } else if let legacy = try? JSONDecoder().decode([String: AgentSubscription].self, from: data) {
            rawMap = legacy.mapValues { [$0] }
        } else {
            return [:]
        }
        var cleaned: [String: [AgentSubscription]] = [:]
        for (rawID, subs) in rawMap {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let valid = subs.filter(\.isValid)
            guard !id.isEmpty, !valid.isEmpty else { continue }
            var combined = cleaned[id, default: []]
            combined.append(contentsOf: valid)
            cleaned[id] = combined
        }
        return cleaned
    }

    static func save(_ map: [String: [AgentSubscription]], to defaults: UserDefaults = .standard) {
        var filtered: [String: [AgentSubscription]] = [:]
        for (rawID, subs) in map {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let valid = subs.filter(\.isValid)
            guard !id.isEmpty, !valid.isEmpty else { continue }
            filtered[id] = valid
        }
        guard let data = try? JSONEncoder().encode(filtered) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
