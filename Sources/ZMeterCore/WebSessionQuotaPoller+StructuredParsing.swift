import Foundation

extension WebSessionQuotaPoller {
    struct ParsedWindow {
        let remaining: Double
        let resetsAt: Date?
        let windowDuration: TimeInterval?
    }

    private struct CodexWindowSpec {
        let dict: [String: Any]?
        let fallbackSuffix: String
        let fallbackDuration: TimeInterval
    }

    static func buildClaudeMetrics(
        fiveHour: ParsedWindow?,
        sevenDay: ParsedWindow?,
        modelQuotas: [ProviderModelQuota],
        spendOverage: ProviderSpendOverage?
    ) -> [QuotaMetricItem] {
        var metrics: [QuotaMetricItem] = []
        if let fiveHour {
            metrics.append(QuotaMetricItem(
                label: "5h",
                remainingPercent: fiveHour.remaining,
                remainingLabel: nil,
                resetsAt: fiveHour.resetsAt,
                windowDuration: QuotaWindowDuration.session
            ))
        }
        if let sevenDay {
            metrics.append(QuotaMetricItem(
                label: "7d",
                remainingPercent: sevenDay.remaining,
                remainingLabel: nil,
                resetsAt: sevenDay.resetsAt,
                windowDuration: QuotaWindowDuration.weekly
            ))
        }
        for modelQuota in modelQuotas {
            metrics.append(QuotaMetricItem(
                label: modelQuota.label,
                remainingPercent: modelQuota.remainingPercent,
                remainingLabel: nil,
                resetsAt: modelQuota.resetsAt,
                windowDuration: modelQuota.windowDuration
            ))
        }
        if let spendOverage {
            metrics.append(QuotaMetricItem(
                label: spendOverage.label,
                remainingPercent: spendOverage.remainingPercent,
                remainingLabel: spendOverage.formattedSummary(),
                resetsAt: spendOverage.resetsAt
            ))
        }
        return metrics
    }

    static func buildCodexMetrics(
        primary: ParsedWindow?,
        secondary: ParsedWindow?,
        modelQuotas: [ProviderModelQuota],
        creditBalance: ProviderCreditBalance?
    ) -> [QuotaMetricItem] {
        var metrics: [QuotaMetricItem] = []
        if let primary {
            metrics.append(QuotaMetricItem(
                label: "5h",
                remainingPercent: primary.remaining,
                remainingLabel: nil,
                resetsAt: primary.resetsAt,
                windowDuration: primary.windowDuration
            ))
        }
        if let secondary {
            metrics.append(QuotaMetricItem(
                label: "7d",
                remainingPercent: secondary.remaining,
                remainingLabel: nil,
                resetsAt: secondary.resetsAt,
                windowDuration: secondary.windowDuration
            ))
        }
        for modelQuota in modelQuotas {
            metrics.append(QuotaMetricItem(
                label: modelQuota.label,
                remainingPercent: modelQuota.remainingPercent,
                remainingLabel: nil,
                resetsAt: modelQuota.resetsAt,
                windowDuration: modelQuota.windowDuration
            ))
        }
        if let creditBalance {
            metrics.append(QuotaMetricItem(
                label: creditBalance.label,
                remainingPercent: nil,
                remainingLabel: creditBalance.formattedBalance(includeRemainingSuffix: true, chinese: false),
                resetsAt: nil
            ))
        }
        return metrics
    }

    static func parseClaudeWindow(
        _ dict: [String: Any]?,
        defaultDuration: TimeInterval? = nil
    ) -> ParsedWindow? {
        guard let dict, let rawUtil = parseFiniteDouble(dict["utilization"]) else {
            return nil
        }
        let remaining = max(0, min(100, 100 - rawUtil))
        let resetsAt = QuotaParser.parseDate(dict["resets_at"] as? String)
        return ParsedWindow(remaining: remaining, resetsAt: resetsAt, windowDuration: defaultDuration)
    }

    static func parseClaudeModelQuotas(_ json: [String: Any]) -> [ProviderModelQuota] {
        var results: [ProviderModelQuota] = []
        var seenLabels: Set<String> = []
        let fixedKeys: [(String, String)] = [
            ("seven_day_opus", "Opus 7d"),
            ("seven_day_sonnet", "Sonnet 7d"),
            ("seven_day_routines", "Routines 7d"),
            ("seven_day_cowork", "Cowork 7d")
        ]
        for (key, label) in fixedKeys {
            guard let window = parseClaudeWindow(
                json[key] as? [String: Any],
                defaultDuration: QuotaWindowDuration.weekly
            ) else {
                continue
            }
            if seenLabels.insert(label.lowercased()).inserted {
                results.append(ProviderModelQuota(
                    label: label,
                    remainingPercent: window.remaining,
                    resetsAt: window.resetsAt,
                    windowDuration: QuotaWindowDuration.weekly
                ))
            }
        }
        if let limits = json["limits"] as? [[String: Any]] {
            for entry in limits {
                guard let quota = parseClaudeWeeklyScopedLimit(entry) else { continue }
                if seenLabels.insert(quota.label.lowercased()).inserted {
                    results.append(quota)
                }
            }
        }
        return results
    }

    private static func parseClaudeWeeklyScopedLimit(_ entry: [String: Any]) -> ProviderModelQuota? {
        guard let weeklyScoped = entry["weekly_scoped"] as? [String: Any] else { return nil }
        let defaultDuration = QuotaWindowDuration.weekly
        guard let window = parseClaudeWindow(weeklyScoped, defaultDuration: defaultDuration) else {
            return nil
        }
        let rawName = firstNonEmptyString(in: entry, keys: ["display_name", "name", "model", "label", "scope", "id"])
            ?? firstNonEmptyString(in: weeklyScoped, keys: ["display_name", "name", "model", "label", "scope"])
            ?? "Model"
        return ProviderModelQuota(
            label: formatScopedWeeklyLabel(rawName),
            remainingPercent: window.remaining,
            resetsAt: window.resetsAt,
            windowDuration: QuotaWindowDuration.weekly
        )
    }

    static func parseClaudeExtraUsage(_ dict: [String: Any]?) -> ProviderSpendOverage? {
        guard let dict else { return nil }
        if let isEnabled = dict["is_enabled"] as? Bool, !isEnabled {
            return nil
        }
        let minorSpent = parseFiniteDouble(dict["used_credits"])
        let minorLimit = parseFiniteDouble(dict["monthly_limit"])
            ?? parseFiniteDouble(dict["monthly_credit_limit"])
        let majorSpent = parseFiniteDouble(dict["spent"])
            ?? parseFiniteDouble(dict["spend"])
            ?? parseFiniteDouble(dict["used_amount"])
            ?? parseFiniteDouble(dict["monthly_spend"])
        let majorLimit = parseFiniteDouble(dict["limit"])
            ?? parseFiniteDouble(dict["spend_limit"])
            ?? parseFiniteDouble(dict["monthly_spend_limit"])

        let spent: Double? = minorSpent.map { $0 / 100.0 } ?? majorSpent
        let limit: Double? = minorLimit.map { $0 / 100.0 } ?? majorLimit
        let utilization = parseFiniteDouble(dict["utilization"])

        guard spent != nil || limit != nil || utilization != nil else {
            return nil
        }
        let currency = firstNonEmptyString(in: dict, keys: ["currency", "currency_code"]) ?? "USD"
        let resetsAt = QuotaParser.parseDate(dict["resets_at"] as? String)
        return ProviderSpendOverage(
            label: "Extra Usage",
            spent: spent ?? 0,
            limit: limit,
            utilizationPercent: utilization,
            currencyCode: currency,
            resetsAt: resetsAt
        )
    }

    static func parseCodexWindow(
        _ dict: [String: Any]?,
        defaultDuration: TimeInterval? = nil,
        now: Date
    ) -> ParsedWindow? {
        guard let dict, let usedPercent = parseFiniteDouble(dict["used_percent"]) else {
            return nil
        }
        let remaining = max(0, min(100, 100 - usedPercent))
        let resetsAt: Date? = if let epoch = parseFiniteDouble(dict["reset_at"]), epoch > 0 {
            Date(timeIntervalSince1970: epoch)
        } else if let after = parseFiniteDouble(dict["reset_after_seconds"]), after > 0 {
            now.addingTimeInterval(after)
        } else {
            nil
        }
        let parsedDuration = QuotaWindowDuration.sanitized(parseFiniteDouble(dict["limit_window_seconds"]))
        return ParsedWindow(
            remaining: remaining,
            resetsAt: resetsAt,
            windowDuration: parsedDuration ?? defaultDuration
        )
    }

    static func parseCodexAdditionalRateLimits(
        _ json: [String: Any],
        now: Date
    ) -> [ProviderModelQuota] {
        guard let entries = json["additional_rate_limits"] as? [[String: Any]] else {
            return []
        }
        var results: [ProviderModelQuota] = []
        var seenLabels: Set<String> = []
        for entry in entries {
            let baseName = normalizeCodexLimitName(
                firstNonEmptyString(in: entry, keys: ["limit_name", "display_name", "name", "metered_feature"])
                    ?? "Additional"
            )
            let rateLimit = (entry["rate_limit"] as? [String: Any]) ?? entry
            let specs = [
                CodexWindowSpec(
                    dict: rateLimit["primary_window"] as? [String: Any],
                    fallbackSuffix: "5h",
                    fallbackDuration: QuotaWindowDuration.session
                ),
                CodexWindowSpec(
                    dict: rateLimit["secondary_window"] as? [String: Any],
                    fallbackSuffix: "7d",
                    fallbackDuration: QuotaWindowDuration.weekly
                )
            ]
            for spec in specs {
                guard let parsed = parseCodexWindow(
                    spec.dict,
                    defaultDuration: spec.fallbackDuration,
                    now: now
                ) else {
                    continue
                }
                let suffix = codexWindowSuffix(duration: parsed.windowDuration, fallback: spec.fallbackSuffix)
                let label = "\(baseName) \(suffix)"
                if seenLabels.insert(label.lowercased()).inserted {
                    results.append(ProviderModelQuota(
                        label: label,
                        remainingPercent: parsed.remaining,
                        resetsAt: parsed.resetsAt,
                        windowDuration: parsed.windowDuration
                    ))
                }
            }
        }
        return results
    }

    static func parseCodexCodeReviewLimits(
        _ dict: [String: Any]?,
        now: Date
    ) -> [ProviderModelQuota] {
        guard let dict else { return [] }
        var results: [ProviderModelQuota] = []
        if let primary = parseCodexWindow(
            dict["primary_window"] as? [String: Any],
            defaultDuration: QuotaWindowDuration.weekly,
            now: now
        ) ?? parseCodexWindow(dict, defaultDuration: QuotaWindowDuration.weekly, now: now) {
            results.append(ProviderModelQuota(
                label: "Code Review",
                remainingPercent: primary.remaining,
                resetsAt: primary.resetsAt,
                windowDuration: primary.windowDuration
            ))
        }
        if let secondary = parseCodexWindow(
            dict["secondary_window"] as? [String: Any],
            defaultDuration: QuotaWindowDuration.weekly,
            now: now
        ) {
            results.append(ProviderModelQuota(
                label: "Code Review 7d",
                remainingPercent: secondary.remaining,
                resetsAt: secondary.resetsAt,
                windowDuration: secondary.windowDuration
            ))
        }
        return results
    }

    static func parseCodexCredits(_ dict: [String: Any]?) -> ProviderCreditBalance? {
        guard let dict else { return nil }
        let isUnlimited = (dict["unlimited"] as? Bool) ?? false
        let balance = parseFiniteDouble(dict["balance"])
        let hasCredits = dict["has_credits"] as? Bool
        if !isUnlimited, hasCredits == false, balance == nil || (balance ?? 0) <= 0 {
            return nil
        }
        guard isUnlimited || balance != nil else {
            return nil
        }
        let currency = firstNonEmptyString(in: dict, keys: ["currency", "currency_code"]) ?? "USD"
        return ProviderCreditBalance(
            label: "Credits",
            balance: balance,
            isUnlimited: isUnlimited,
            currencyCode: currency
        )
    }

    private static func parseFiniteDouble(_ raw: Any?) -> Double? {
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return nil
            }
            let value = num.doubleValue
            return value.isFinite ? value : nil
        }
        if let str = raw as? String {
            let cleaned = str
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "$", with: "")
                .replacingOccurrences(of: ",", with: "")
            guard let value = Double(cleaned), value.isFinite else { return nil }
            return value
        }
        return nil
    }

    private static func firstNonEmptyString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = (dict[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty
            {
                return value
            }
        }
        return nil
    }

    private static func titleCaseLabel(_ rawName: String) -> String {
        rawName
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
            .joined(separator: " ")
    }

    private static func formatScopedWeeklyLabel(_ rawName: String) -> String {
        let title = titleCaseLabel(rawName)
        guard !title.isEmpty else { return "Model 7d" }
        return title.lowercased().hasSuffix("7d") ? title : "\(title) 7d"
    }

    private static func normalizeCodexLimitName(_ rawName: String) -> String {
        if rawName.lowercased().contains("spark") { return "Spark" }
        let title = titleCaseLabel(rawName)
        return title.isEmpty ? "Additional" : title
    }

    private static func codexWindowSuffix(duration: TimeInterval?, fallback: String) -> String {
        guard let duration, duration > 0 else { return fallback }
        if duration <= 24 * 3600 {
            let hours = max(1, Int((duration / 3600).rounded()))
            return "\(hours)h"
        }
        let days = max(1, Int((duration / 86400).rounded()))
        return "\(days)d"
    }
}
