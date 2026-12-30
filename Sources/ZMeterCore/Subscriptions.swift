import Foundation

public enum SubscriptionCurrency: String, Codable, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case usd
    case eur
    case gbp
    case jpy
    case cny
    case cad
    case aud
    case chf
    case hkd
    case sgd
    case krw
    case inr
    case twd
    case nzd
    case sek
    case nok
    case dkk
    case pln
    case brl
    case mxn
    case zar
    case thb
    case idr
    case vnd
    case uah
    case ils
    case `try`

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let matched = SubscriptionCurrency(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported currency code: \(raw)"
            )
        }
        self = matched
    }

    public var symbol: String {
        switch self {
        case .usd: "$"
        case .eur: "€"
        case .gbp: "£"
        case .jpy: "¥"
        case .cny: "¥"
        case .cad: "CA$"
        case .aud: "A$"
        case .chf: "CHF "
        case .hkd: "HK$"
        case .sgd: "S$"
        case .krw: "₩"
        case .inr: "₹"
        case .twd: "NT$"
        case .nzd: "NZ$"
        case .sek, .nok, .dkk: "kr "
        case .pln: "zł"
        case .brl: "R$"
        case .mxn: "MX$"
        case .zar: "R"
        case .thb: "฿"
        case .idr: "Rp"
        case .vnd: "₫"
        case .uah: "₴"
        case .ils: "₪"
        case .try: "₺"
        }
    }

    public var toggled: SubscriptionCurrency {
        self == .cny ? .usd : .cny
    }

    public static var defaultForLocale: SubscriptionCurrency {
        resolvedForLocale(.current, chinese: prefersChinese)
    }
}

public enum BillingCycle: String, Codable, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case daily
    case weekly
    case monthly
    case yearly

    public var id: String { rawValue }

    public var toggled: BillingCycle {
        switch self {
        case .daily: .weekly
        case .weekly: .monthly
        case .monthly: .yearly
        case .yearly: .daily
        }
    }

    public var label: String {
        switch self {
        case .daily: L("Day")
        case .weekly: L("Week (tab)")
        case .monthly: L("Month (tab)")
        case .yearly: L("Year")
        }
    }

    public var shortUnit: String {
        switch self {
        case .daily: prefersChinese ? "/日" : "/d"
        case .weekly: prefersChinese ? "/周" : "/wk"
        case .monthly: prefersChinese ? "/月" : "/mo"
        case .yearly: prefersChinese ? "/年" : "/yr"
        }
    }
}

public struct AgentSubscription: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var amount: Double
    public var currency: SubscriptionCurrency
    public var cycle: BillingCycle
    /// Canonical "yyyy-MM-dd" start date for subscription or rental income.
    /// `nil` preserves legacy evergreen behavior across all periods.
    public var startDate: String?

    public init(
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

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        amount = try container.decode(Double.self, forKey: .amount)
        currency = try container.decode(SubscriptionCurrency.self, forKey: .currency)
        cycle = try container.decode(BillingCycle.self, forKey: .cycle)
        let rawDate = try container.decodeIfPresent(String.self, forKey: .startDate)
        startDate = rawDate.flatMap { SubscriptionFmt.parseDateKey($0) }
    }

    public var isValid: Bool {
        amount.isFinite && abs(amount) >= 0.005
    }

    public var isIncome: Bool {
        amount < 0
    }

    public var monthlyAmount: Double {
        switch cycle {
        case .daily: amount * 30.0
        case .weekly: amount * (30.0 / 7.0)
        case .monthly: amount
        case .yearly: amount / 12.0
        }
    }

    public var yearlyAmount: Double {
        switch cycle {
        case .daily: amount * 365.0
        case .weekly: amount * (365.0 / 7.0)
        case .monthly: amount * 12.0
        case .yearly: amount
        }
    }

    public var formatted: String {
        SubscriptionFmt.amount(amount, currency: currency) + cycle.shortUnit
    }

    public var formattedMonthly: String {
        SubscriptionFmt.amount(monthlyAmount, currency: currency) + BillingCycle.monthly.shortUnit
    }

    public var formattedYearly: String {
        SubscriptionFmt.amount(yearlyAmount, currency: currency) + BillingCycle.yearly.shortUnit
    }

    private static func mondayWeekStart(for date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: day) // 1 = Sun, 2 = Mon, ..., 7 = Sat
        let daysFromMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysFromMonday, to: day) ?? day
    }

    /// Inclusive [start, end] natural calendar date span covered by this dated subscription/rental entry.
    public func coverageRange(calendar: Calendar = .current) -> (start: Date, end: Date, totalDays: Int)? {
        guard let startDate,
              let parsed = SubscriptionFmt.date(from: startDate, calendar: calendar) else
        {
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
    public func allocatedAmount(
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

    public func allocatedAmount(for period: PeriodSnapshot, calendar: Calendar = .current) -> Double? {
        allocatedAmount(
            in: period.calendarStartDate,
            end: period.calendarEndDate,
            period: period.period,
            calendar: calendar
        )
    }

    public func formattedStartDate(referenceYear: Int? = nil, calendar: Calendar = .current) -> String? {
        guard let startDate,
              let date = SubscriptionFmt.date(from: startDate, calendar: calendar) else
        {
            return nil
        }
        let year = calendar.component(.year, from: date)
        let ref = referenceYear ?? calendar.component(.year, from: Date())
        let month = calendar.component(.month, from: date)
        let day = calendar.component(.day, from: date)
        return year == ref ? "\(month)/\(day)" : "\(year)/\(month)/\(day)"
    }
}

public struct AllocatedSubscription: Equatable, Identifiable {
    public var id: UUID { subscription.id }
    public let subscription: AgentSubscription
    public let allocatedAmount: Double

    public init(subscription: AgentSubscription, allocatedAmount: Double) {
        self.subscription = subscription
        self.allocatedAmount = allocatedAmount
    }
}

/// Evaluates manual subscription spend against tokscale's USD API estimate.
/// Converts non-USD and mixed-currency plans into USD when an `ExchangeRateTable` is provided.
public struct SubscriptionROI: Equatable {
    public let estimatedAPIUSD: Double
    public let paidUSD: Double?
    public let hasNonUSDCurrency: Bool
    public let isNetIncome: Bool
    public let isFXConverted: Bool

    public init(
        estimatedAPIUSD: Double,
        paidUSD: Double?,
        hasNonUSDCurrency: Bool,
        isNetIncome: Bool,
        isFXConverted: Bool = false
    ) {
        self.estimatedAPIUSD = estimatedAPIUSD
        self.paidUSD = paidUSD
        self.hasNonUSDCurrency = hasNonUSDCurrency
        self.isNetIncome = isNetIncome
        self.isFXConverted = isFXConverted
    }

    public var hasEstimatedCost: Bool {
        estimatedAPIUSD > 0.0001
    }

    /// True only when all allocated fees are USD, net cost is positive, and API spend > 0.
    public var isPureUSDComparison: Bool {
        guard !hasNonUSDCurrency, !isNetIncome, hasEstimatedCost,
              let paidUSD, paidUSD >= 0.005 else
        {
            return false
        }
        return true
    }

    /// True when ROI comparison is valid either natively in USD or via FX conversion.
    public var isComparable: Bool {
        guard !isNetIncome, hasEstimatedCost, let paidUSD, paidUSD >= 0.005 else { return false }
        return !hasNonUSDCurrency || isFXConverted
    }

    public var netSavingsUSD: Double? {
        guard isComparable, let paidUSD else { return nil }
        return estimatedAPIUSD - paidUSD
    }

    public var valueMultiple: Double? {
        guard isComparable, let paidUSD, paidUSD >= 0.005 else { return nil }
        return estimatedAPIUSD / paidUSD
    }

    public static func evaluate(
        items: [AllocatedSubscription],
        estimatedAPIUSD: Double,
        exchangeRates: ExchangeRateTable? = nil
    ) -> SubscriptionROI {
        var usdTotal = 0.0
        var hasConvertedAmount = false
        var hasNonUSD = false
        for item in items {
            if item.subscription.currency == .usd {
                hasConvertedAmount = true
                usdTotal += item.allocatedAmount
            } else {
                hasNonUSD = true
                if let exchangeRates {
                    hasConvertedAmount = true
                    usdTotal += exchangeRates.convertToUSD(item.allocatedAmount, from: item.subscription.currency)
                }
            }
        }
        let cleanAPI = (estimatedAPIUSD.isFinite && estimatedAPIUSD > 0) ? estimatedAPIUSD : 0
        let converted = exchangeRates != nil && hasNonUSD
        let netIncome = converted
            ? (hasConvertedAmount && usdTotal <= -0.005)
            : SubscriptionFmt.isNetIncome(for: items)
        return SubscriptionROI(
            estimatedAPIUSD: cleanAPI,
            paidUSD: hasConvertedAmount ? usdTotal : nil,
            hasNonUSDCurrency: hasNonUSD,
            isNetIncome: netIncome,
            isFXConverted: converted
        )
    }

    /// Header sub-label beneath Est. API Value (e.g. "+€51.20 saved (2.4x)" or "USD API est.").
    public func headerSubtitle(
        currency: SubscriptionCurrency = .usd,
        exchangeRates: ExchangeRateTable = .fallback,
        chinese: Bool = prefersChinese
    ) -> (text: String, isPositive: Bool)? {
        if let savings = netSavingsUSD, let multiple = valueMultiple {
            let multText = Fmt.roiMultiple(multiple)
            if savings >= 0.005 {
                let amountText = Fmt.currency(savings, currency: currency, exchangeRates: exchangeRates)
                let signedText = Fmt.currencySigned(savings, currency: currency, exchangeRates: exchangeRates)
                let text = chinese
                    ? "\(L("saved", chinese: true)) \(amountText) (\(multText))"
                    : "\(signedText) \(L("saved", chinese: false)) (\(multText))"
                return (text, true)
            }
            if savings <= -0.005 {
                let signed = Fmt.currencySigned(savings, currency: currency, exchangeRates: exchangeRates)
                return ("\(signed) (\(multText))", false)
            }
            return (L("Break-even", chinese: chinese), false)
        }
        if hasEstimatedCost {
            if currency == .usd {
                return (L("USD API est.", chinese: chinese), false)
            }
            return ("\(currency.isoCode) \(L("API est.", chinese: chinese))", false)
        }
        return nil
    }

    /// Per-agent row ROI sub-label (e.g. "+€44.20 value").
    public func rowDeltaLabel(
        currency: SubscriptionCurrency = .usd,
        exchangeRates: ExchangeRateTable = .fallback,
        chinese: Bool = prefersChinese
    ) -> (text: String, isPositive: Bool)? {
        guard let savings = netSavingsUSD else { return nil }
        if savings >= 0.005 {
            let amountText = Fmt.currency(savings, currency: currency, exchangeRates: exchangeRates)
            let signedText = Fmt.currencySigned(savings, currency: currency, exchangeRates: exchangeRates)
            let text = chinese
                ? "\(L("saved", chinese: true)) \(amountText)"
                : "\(signedText) \(L("value", chinese: false))"
            return (text, true)
        }
        if savings <= -0.005 {
            return (Fmt.currencySigned(savings, currency: currency, exchangeRates: exchangeRates), false)
        }
        return (L("Break-even", chinese: chinese), false)
    }
}

public enum SubscriptionFmt {
    public static func plainNumber(_ value: Double, decimalPlaces: Int = 2) -> String {
        if decimalPlaces == 0 {
            guard value.isFinite, abs(value) >= 0.5 else { return "0" }
            let rounded = value.rounded()
            let text = String(format: "%.0f", rounded)
            return text == "-0" ? "0" : text
        }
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

    public static func amount(_ value: Double, currency: SubscriptionCurrency) -> String {
        let threshold = currency.usesZeroDecimals ? 0.5 : 0.005
        guard value.isFinite, abs(value) >= threshold else {
            return currency.symbol + "0"
        }
        let num = plainNumber(abs(value), decimalPlaces: currency.decimalPlaces)
        if num == "0" { return currency.symbol + "0" }
        return (value < 0 ? "-" : "") + currency.symbol + num
    }

    private static func isValidThousandsGrouped(_ text: Substring, separator: Character) -> Bool {
        let groups = text.split(separator: separator, omittingEmptySubsequences: false)
        guard groups.count >= 2,
              let first = groups.first,
              (1 ... 3).contains(first.count),
              first.first != "0" else
        {
            return false
        }
        return groups.dropFirst().allSatisfy { $0.count == 3 }
    }

    public static func parseAmount(_ raw: String) -> Double? {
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
        guard !text.isEmpty, text.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," }) else {
            return nil
        }

        let hasDot = text.contains(".")
        let hasComma = text.contains(",")
        let normalizedMagnitude: String

        if hasDot && hasComma {
            guard let lastDot = text.lastIndex(of: "."),
                  let lastComma = text.lastIndex(of: ",") else
            {
                return nil
            }
            if lastDot > lastComma {
                guard text.firstIndex(of: ".") == lastDot else { return nil }
                let intPart = text[..<lastDot]
                let fracPart = text[text.index(after: lastDot)...]
                guard !fracPart.isEmpty,
                      isValidThousandsGrouped(intPart, separator: ",") else
                {
                    return nil
                }
                normalizedMagnitude = String(intPart).replacingOccurrences(of: ",", with: "") + "." + String(fracPart)
            } else {
                guard text.firstIndex(of: ",") == lastComma else { return nil }
                let intPart = text[..<lastComma]
                let fracPart = text[text.index(after: lastComma)...]
                guard !fracPart.isEmpty,
                      isValidThousandsGrouped(intPart, separator: ".") else
                {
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
              abs(value) >= 0.005 else
        {
            return nil
        }
        return value
    }

    public static func todayDateKey(now: Date = Date(), calendar: Calendar = .current) -> String {
        dateKey(from: now, calendar: calendar)
    }

    public static func dateKey(from date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else {
            return ""
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func date(from key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              let year = Int(parts[0]), (1 ... 9999).contains(year),
              let month = Int(parts[1]), (1 ... 12).contains(month),
              let day = Int(parts[2]), (1 ... 31).contains(day) else
        {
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
    public static func parseDateKey(_ raw: String, calendar: Calendar = .current) -> String? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              let year = Int(parts[0]), (2000 ... 2100).contains(year),
              let month = Int(parts[1]), (1 ... 12).contains(month),
              let day = Int(parts[2]), (1 ... 31).contains(day) else
        {
            return nil
        }
        let candidate = String(format: "%04d-%02d-%02d", year, month, day)
        guard let parsed = date(from: candidate, calendar: calendar),
              dateKey(from: parsed, calendar: calendar) == candidate else
        {
            return nil
        }
        return candidate
    }

    public static func activeEntries(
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
            return AgentNaming.displayName(for: lhs.key) < AgentNaming.displayName(for: rhs.key)
        }
    }

    public static func periodTotal(
        _ subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        calendar: Calendar = .current,
        preferredCurrency: SubscriptionCurrency? = nil
    ) -> String? {
        let items = activeEntries(subscriptions, in: period, calendar: calendar).flatMap(\.items)
        return periodTotal(for: items, preferredCurrency: preferredCurrency)
    }

    public static func periodTotal(
        for items: [AllocatedSubscription],
        preferredCurrency: SubscriptionCurrency? = nil
    ) -> String? {
        formatCurrencyTotals(
            items.map { ($0.subscription.currency, $0.allocatedAmount) },
            unit: "",
            preferredCurrency: preferredCurrency
        )
    }

    public static func periodDailyAverage(
        _ subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        calendar: Calendar = .current
    ) -> String? {
        let items = activeEntries(subscriptions, in: period, calendar: calendar).flatMap(\.items)
        return periodDailyAverage(for: items, in: period, calendar: calendar)
    }

    public static func periodDailyAverage(
        for items: [AllocatedSubscription],
        in period: PeriodSnapshot,
        calendar: Calendar = .current,
        preferredCurrency: SubscriptionCurrency? = nil
    ) -> String? {
        let pStart = calendar.startOfDay(for: period.calendarStartDate)
        let pEnd = calendar.startOfDay(for: period.calendarEndDate)
        let totalDays = max(1, (calendar.dateComponents([.day], from: pStart, to: pEnd).day ?? 0) + 1)
        return formatCurrencyTotals(
            items.map { ($0.subscription.currency, $0.allocatedAmount / Double(totalDays)) },
            unit: BillingCycle.daily.shortUnit,
            preferredCurrency: preferredCurrency
        )
    }

    public static func isNetIncome(for items: [AllocatedSubscription]) -> Bool {
        var totals: [SubscriptionCurrency: Double] = [:]
        for item in items {
            totals[item.subscription.currency, default: 0] += item.allocatedAmount
        }
        let nonZero = totals.values.filter { abs($0) >= 0.005 }
        return !nonZero.isEmpty && nonZero.allSatisfy { $0 < 0 }
    }

    public static func isNetIncome(
        _ subscriptions: [String: [AgentSubscription]],
        in period: PeriodSnapshot,
        calendar: Calendar = .current
    ) -> Bool {
        let items = activeEntries(subscriptions, in: period, calendar: calendar).flatMap(\.items)
        return isNetIncome(for: items)
    }

    public static func hasPositiveNetCost(for items: [AllocatedSubscription]) -> Bool {
        var totals: [SubscriptionCurrency: Double] = [:]
        for item in items {
            totals[item.subscription.currency, default: 0] += item.allocatedAmount
        }
        return totals.values.contains { $0 >= 0.005 }
    }

    public static func combinedSummary(_ items: [AgentSubscription]) -> String {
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

    public static func monthlyTotal(
        _ subscriptions: [String: [AgentSubscription]],
        preferredCurrency: SubscriptionCurrency? = nil
    ) -> String? {
        total(
            subscriptions.values.joined(),
            unit: BillingCycle.monthly.shortUnit,
            preferredCurrency: preferredCurrency,
            value: \.monthlyAmount
        )
    }

    public static func yearlyTotal(
        _ subscriptions: [String: [AgentSubscription]],
        preferredCurrency: SubscriptionCurrency? = nil
    ) -> String? {
        total(
            subscriptions.values.joined(),
            unit: BillingCycle.yearly.shortUnit,
            preferredCurrency: preferredCurrency,
            value: \.yearlyAmount
        )
    }

    public static func monthlyTotal(
        for items: [AgentSubscription],
        preferredCurrency: SubscriptionCurrency? = nil
    ) -> String? {
        total(items, unit: BillingCycle.monthly.shortUnit, preferredCurrency: preferredCurrency, value: \.monthlyAmount)
    }

    public static func yearlyTotal(
        for items: [AgentSubscription],
        preferredCurrency: SubscriptionCurrency? = nil
    ) -> String? {
        total(items, unit: BillingCycle.yearly.shortUnit, preferredCurrency: preferredCurrency, value: \.yearlyAmount)
    }

    public static func isNetIncome(_ subscriptions: [String: [AgentSubscription]]) -> Bool {
        isNetIncome(subscriptions.values.joined())
    }

    public static func isNetIncome(for items: [AgentSubscription]) -> Bool {
        isNetIncome(items)
    }

    public static func hasPositiveNetCost(for items: [AgentSubscription]) -> Bool {
        var totals: [SubscriptionCurrency: Double] = [:]
        for sub in items where sub.isValid {
            totals[sub.currency, default: 0] += sub.monthlyAmount
        }
        return totals.values.contains { $0 >= 0.005 }
    }

    private static func isNetIncome(_ subscriptions: some Sequence<AgentSubscription>) -> Bool {
        var totals: [SubscriptionCurrency: Double] = [:]
        for sub in subscriptions where sub.isValid {
            totals[sub.currency, default: 0] += sub.monthlyAmount
        }
        let nonZero = totals.values.filter { abs($0) >= 0.005 }
        return !nonZero.isEmpty && nonZero.allSatisfy { $0 < 0 }
    }

    private static func total(
        _ subscriptions: some Sequence<AgentSubscription>,
        unit: String,
        preferredCurrency: SubscriptionCurrency? = nil,
        value: (AgentSubscription) -> Double
    ) -> String? {
        let pairs = subscriptions.compactMap { sub -> (SubscriptionCurrency, Double)? in
            guard sub.isValid else { return nil }
            return (sub.currency, value(sub))
        }
        return formatCurrencyTotals(pairs, unit: unit, preferredCurrency: preferredCurrency)
    }
}

public enum SubscriptionPersistence {
    public static let defaultsKey = "agentSubscriptions"

    public static func load(from defaults: UserDefaults = .standard) -> [String: [AgentSubscription]] {
        guard let data = defaults.data(forKey: defaultsKey) else {
            return [:]
        }
        return decode(from: data)
    }

    public static func sanitize(_ rawMap: [String: [AgentSubscription]]) -> [String: [AgentSubscription]] {
        var cleaned: [String: [AgentSubscription]] = [:]
        var seenIDsByAgent: [String: Set<UUID>] = [:]
        for rawID in rawMap.keys.sorted() {
            guard let subs = rawMap[rawID] else { continue }
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty else { continue }
            var seenIDs = seenIDsByAgent[id] ?? []
            var valid: [AgentSubscription] = []
            for sub in subs where sub.isValid {
                guard seenIDs.insert(sub.id).inserted else { continue }
                valid.append(sub)
            }
            guard !valid.isEmpty else { continue }
            var combined = cleaned[id, default: []]
            combined.append(contentsOf: valid)
            cleaned[id] = combined
            seenIDsByAgent[id] = seenIDs
        }
        return cleaned
    }

    public static func decode(from data: Data) -> [String: [AgentSubscription]] {
        let rawMap: [String: [AgentSubscription]]
        if let decoded = try? JSONDecoder().decode([String: [AgentSubscription]].self, from: data) {
            rawMap = decoded
        } else if let legacy = try? JSONDecoder().decode([String: AgentSubscription].self, from: data) {
            rawMap = legacy.mapValues { [$0] }
        } else {
            return [:]
        }
        return sanitize(rawMap)
    }

    public static func save(_ map: [String: [AgentSubscription]], to defaults: UserDefaults = .standard) {
        let filtered = sanitize(map)
        guard let data = try? JSONEncoder().encode(filtered) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
