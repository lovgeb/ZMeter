import Foundation

/// Shared currency symbol formatting for provider spend overages and credit balances.
public enum ProviderCurrencyFormatter {
    public static func symbol(for currencyCode: String) -> String {
        switch currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "", "USD":
            "$"
        case "EUR":
            "€"
        case "GBP":
            "£"
        case "JPY", "CNY", "RMB":
            "¥"
        default:
            "\(currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) "
        }
    }

    public static func formatAmount(_ amount: Double, currencyCode: String = "USD") -> String {
        let clamped = amount.isFinite ? max(0, amount) : 0
        let formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), clamped)
        return "\(symbol(for: currencyCode))\(formatted)"
    }
}

/// Structured monthly/period spend overage details (e.g., Claude Extra Usage).
public struct ProviderSpendOverage: Codable, Equatable, Sendable {
    public let label: String
    public let spent: Double
    public let limit: Double?
    public let utilizationPercent: Double?
    public let currencyCode: String
    public let resetsAt: Date?

    private enum CodingKeys: String, CodingKey {
        case label
        case spent
        case limit
        case utilizationPercent
        case currencyCode
        case resetsAt
    }

    public init(
        label: String = "Extra Usage",
        spent: Double,
        limit: Double? = nil,
        utilizationPercent: Double? = nil,
        currencyCode: String = "USD",
        resetsAt: Date? = nil
    ) {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = trimmedLabel.isEmpty ? "Extra Usage" : trimmedLabel
        let sanitizedSpent = spent.isFinite ? max(0, spent) : 0
        self.spent = sanitizedSpent
        let sanitizedLimit: Double? = if let limit, limit.isFinite, limit > 0 {
            limit
        } else {
            nil
        }
        self.limit = sanitizedLimit
        if let utilizationPercent, let clamped = SafeNumerics.clampedPercent(utilizationPercent) {
            self.utilizationPercent = clamped
        } else if let sanitizedLimit, sanitizedLimit > 0 {
            self.utilizationPercent = SafeNumerics.clampedPercent((sanitizedSpent / sanitizedLimit) * 100)
        } else {
            self.utilizationPercent = nil
        }
        let trimmedCurrency = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.currencyCode = trimmedCurrency.isEmpty ? "USD" : trimmedCurrency
        self.resetsAt = resetsAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedLabel = try container.decodeIfPresent(String.self, forKey: .label) ?? "Extra Usage"
        let decodedSpent = try container.decodeIfPresent(Double.self, forKey: .spent) ?? 0
        let decodedLimit = try container.decodeIfPresent(Double.self, forKey: .limit)
        let decodedUtilization = try container.decodeIfPresent(Double.self, forKey: .utilizationPercent)
        let decodedCurrency = try container.decodeIfPresent(String.self, forKey: .currencyCode) ?? "USD"
        let decodedResetsAt = try container.decodeIfPresent(Date.self, forKey: .resetsAt)
        self.init(
            label: decodedLabel,
            spent: decodedSpent,
            limit: decodedLimit,
            utilizationPercent: decodedUtilization,
            currencyCode: decodedCurrency,
            resetsAt: decodedResetsAt
        )
    }

    /// Remaining percentage of the spend cap (`100 - utilizationPercent`) when a cap is present.
    public var remainingPercent: Double? {
        utilizationPercent.flatMap { SafeNumerics.clampedPercent(100 - $0) }
    }

    /// Formatted spend summary such as `"$18.40 / $50.00"` or `"$18.40"`.
    public func formattedSummary(compact: Bool = false) -> String {
        let spentText = ProviderCurrencyFormatter.formatAmount(spent, currencyCode: currencyCode)
        if let limit, limit > 0 {
            let limitText = ProviderCurrencyFormatter.formatAmount(limit, currencyCode: currencyCode)
            return compact ? "\(spentText)/\(limitText)" : "\(spentText) / \(limitText)"
        }
        return spentText
    }
}

/// Structured remaining credit balance details (e.g., Codex credits).
public struct ProviderCreditBalance: Codable, Equatable, Sendable {
    public let label: String
    public let balance: Double?
    public let isUnlimited: Bool
    public let currencyCode: String

    private enum CodingKeys: String, CodingKey {
        case label
        case balance
        case isUnlimited
        case currencyCode
    }

    public init(
        label: String = "Credits",
        balance: Double? = nil,
        isUnlimited: Bool = false,
        currencyCode: String = "USD"
    ) {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = trimmedLabel.isEmpty ? "Credits" : trimmedLabel
        if let balance, balance.isFinite {
            self.balance = max(0, balance)
        } else {
            self.balance = nil
        }
        self.isUnlimited = isUnlimited
        let trimmedCurrency = currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.currencyCode = trimmedCurrency.isEmpty ? "USD" : trimmedCurrency
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedLabel = try container.decodeIfPresent(String.self, forKey: .label) ?? "Credits"
        let decodedBalance = try container.decodeIfPresent(Double.self, forKey: .balance)
        let decodedUnlimited = try container.decodeIfPresent(Bool.self, forKey: .isUnlimited) ?? false
        let decodedCurrency = try container.decodeIfPresent(String.self, forKey: .currencyCode) ?? "USD"
        self.init(
            label: decodedLabel,
            balance: decodedBalance,
            isUnlimited: decodedUnlimited,
            currencyCode: decodedCurrency
        )
    }

    /// Formatted credit balance such as `"$24.50"`, `"$24.50 left"`, or `"Unlimited"`.
    public func formattedBalance(
        includeRemainingSuffix: Bool = false,
        chinese: Bool = prefersChinese
    ) -> String {
        if isUnlimited {
            return L("Unlimited", chinese: chinese)
        }
        guard let balance else {
            return "—"
        }
        let formatted = ProviderCurrencyFormatter.formatAmount(balance, currencyCode: currencyCode)
        if includeRemainingSuffix {
            return chinese ? "剩余 \(formatted)" : "\(formatted) left"
        }
        return formatted
    }
}

/// Structured model-scoped or feature-scoped quota window (e.g., Opus 7d, Sonnet 7d, Spark 7d, Code Review).
public struct ProviderModelQuota: Codable, Equatable, Sendable {
    public let label: String
    public let remainingPercent: Double
    public let resetsAt: Date?
    public let windowDuration: TimeInterval?

    private enum CodingKeys: String, CodingKey {
        case label
        case remainingPercent
        case resetsAt
        case windowDuration
    }

    public init(
        label: String,
        remainingPercent: Double,
        resetsAt: Date? = nil,
        windowDuration: TimeInterval? = nil
    ) {
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.remainingPercent = SafeNumerics.clampedPercent(remainingPercent) ?? 0
        self.resetsAt = resetsAt
        self.windowDuration = QuotaWindowDuration.sanitized(windowDuration)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedLabel = try container.decode(String.self, forKey: .label)
        let decodedRemaining = try container.decode(Double.self, forKey: .remainingPercent)
        let decodedResetsAt = try container.decodeIfPresent(Date.self, forKey: .resetsAt)
        let decodedDuration = try container.decodeIfPresent(TimeInterval.self, forKey: .windowDuration)
        self.init(
            label: decodedLabel,
            remainingPercent: decodedRemaining,
            resetsAt: decodedResetsAt,
            windowDuration: decodedDuration
        )
    }
}
