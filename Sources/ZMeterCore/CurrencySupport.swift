import Foundation

/// User-selected display currency preference (`auto` from system locale or an explicit ISO 4217 currency).
public enum PreferredCurrency: Equatable, Hashable, Sendable {
    case auto
    case fixed(SubscriptionCurrency)

    public var isAuto: Bool {
        if case .auto = self { return true }
        return false
    }

    public func resolved(locale: Locale = .current, chinese: Bool = prefersChinese) -> SubscriptionCurrency {
        switch self {
        case .auto:
            SubscriptionCurrency.resolvedForLocale(locale, chinese: chinese)
        case let .fixed(currency):
            currency
        }
    }

    public func displayLabel(locale: Locale = .current, chinese: Bool = prefersChinese) -> String {
        switch self {
        case .auto:
            let effective = resolved(locale: locale, chinese: chinese)
            return "\(L("Auto", chinese: chinese)) (\(effective.isoCode) · \(effective.displaySymbol))"
        case let .fixed(currency):
            return "\(currency.isoCode) · \(currency.displaySymbol)"
        }
    }
}

extension PreferredCurrency: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if raw.isEmpty || raw == "auto" {
            self = .auto
        } else if let currency = SubscriptionCurrency.from(isoCode: raw) {
            self = .fixed(currency)
        } else {
            self = .auto
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .auto:
            try container.encode("auto")
        case let .fixed(currency):
            try container.encode(currency.rawValue)
        }
    }
}

/// Bundled currency display preference and active FX rate table passed to cost formatters and caches.
public struct CurrencyDisplayContext: Equatable, Hashable, Sendable {
    public let currency: SubscriptionCurrency
    public let exchangeRates: ExchangeRateTable

    public static let usdFallback = CurrencyDisplayContext(currency: .usd, exchangeRates: .fallback)

    public init(currency: SubscriptionCurrency = .usd, exchangeRates: ExchangeRateTable = .fallback) {
        self.currency = currency
        self.exchangeRates = exchangeRates
    }
}

public extension SubscriptionCurrency {
    var isoCode: String {
        rawValue.uppercased()
    }

    /// Currency symbol trimmed of trailing spacing, suitable for compact badges and menu pills.
    var displaySymbol: String {
        symbol.trimmingCharacters(in: .whitespaces)
    }

    /// True for currencies conventionally displayed without fractional subunits.
    var usesZeroDecimals: Bool {
        switch self {
        case .jpy, .krw, .idr, .vnd:
            true
        default:
            false
        }
    }

    var decimalPlaces: Int {
        usesZeroDecimals ? 0 : 2
    }

    var menuLabel: String {
        "\(isoCode) · \(displaySymbol)"
    }

    var pillLabel: String {
        "\(displaySymbol) \(isoCode)"
    }

    static func from(isoCode: String) -> SubscriptionCurrency? {
        let normalized = isoCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return SubscriptionCurrency(rawValue: normalized)
    }

    static func matchedCurrency(for locale: Locale) -> SubscriptionCurrency? {
        if let identifier = locale.currency?.identifier,
           let matched = from(isoCode: identifier)
        {
            return matched
        }
        return nil
    }

    static func resolvedForLocale(
        _ locale: Locale = .current,
        chinese: Bool = prefersChinese
    ) -> SubscriptionCurrency {
        if let matched = matchedCurrency(for: locale) {
            if chinese, matched == .usd {
                return .cny
            }
            return matched
        }
        return chinese ? .cny : .usd
    }
}

public extension SubscriptionFmt {
    static func formatCurrencyTotals(
        _ pairs: [(SubscriptionCurrency, Double)],
        unit: String,
        preferredCurrency: SubscriptionCurrency? = nil
    ) -> String? {
        var totals: [SubscriptionCurrency: Double] = [:]
        for (currency, val) in pairs {
            totals[currency, default: 0] += val
        }
        let primary = preferredCurrency ?? SubscriptionCurrency.defaultForLocale
        var order: [SubscriptionCurrency] = [primary]
        for currency in SubscriptionCurrency.allCases where currency != primary && totals[currency] != nil {
            order.append(currency)
        }
        let activePieces: [(currency: SubscriptionCurrency, sum: Double)] = order.compactMap { currency in
            let threshold = currency.usesZeroDecimals ? 0.5 : 0.005
            guard let sum = totals[currency], abs(sum) >= threshold else { return nil }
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
