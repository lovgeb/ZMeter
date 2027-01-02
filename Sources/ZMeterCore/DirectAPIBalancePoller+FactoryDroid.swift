import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension DirectAPIBalancePoller {
    static let factoryDroidLimitsURLString = "https://api.factory.ai/api/billing/limits"

    static func fetchFactoryDroidQuotaAsync(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        guard let url = URL(string: factoryDroidLimitsURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let response = try await executeHTTPAsync(
            url: url,
            apiKey: apiKey,
            timeout: timeout,
            httpShouldHandleCookies: false,
            runner: runner
        )
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseFactoryDroidLimits(data: response.body)
    }

    static func fetchFactoryDroidQuota(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        guard let url = URL(string: factoryDroidLimitsURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let response = try executeHTTP(
            url: url,
            apiKey: apiKey,
            timeout: timeout,
            httpShouldHandleCookies: false,
            runner: runner
        )
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseFactoryDroidLimits(data: response.body)
    }

    static func parseFactoryDroidLimits(data: Data) throws -> ProviderQuota {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DirectAPIBalanceError.malformedResponse("Invalid Factory Droid billing limits JSON")
        }
        let payload = (root["data"] as? [String: Any])
            ?? (root["limits"] as? [String: Any])
            ?? root

        var state = FactoryDroidParseState()
        collectNamedWindows(from: payload, into: &state)
        if let list = (payload["windows"] as? [[String: Any]])
            ?? (payload["limits"] as? [[String: Any]])
            ?? (payload["pools"] as? [[String: Any]])
        {
            collectWindowArray(list, into: &state)
        }

        guard !state.metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Factory Droid billing limits missing usage windows")
        }

        let plan = formatFactoryPlan(
            extractString(from: root, keys: ["plan", "tier", "planName", "subscriptionTier"])
                ?? extractString(from: payload, keys: ["plan", "tier", "planName", "subscriptionTier"])
        )

        return ProviderQuota(
            provider: "Factory Droid",
            canonicalKey: "droid",
            plan: plan,
            sessionRemainingPercent: state.sessionPercent,
            sessionResetsAt: state.sessionResetsAt,
            sessionWindowDuration: state.sessionPercent != nil ? QuotaWindowDuration.session : nil,
            weeklyRemainingPercent: state.weeklyPercent,
            weeklyResetsAt: state.weeklyResetsAt,
            weeklyWindowDuration: state.weeklyPercent != nil ? QuotaWindowDuration.weekly : nil,
            metrics: state.metrics
        )
    }
}

private extension DirectAPIBalancePoller {
    struct FactoryDroidParseState {
        var metrics: [QuotaMetricItem] = []
        var seenLabels: Set<String> = []
        var sessionPercent: Double?
        var sessionResetsAt: Date?
        var weeklyPercent: Double?
        var weeklyResetsAt: Date?

        mutating func append(
            _ item: QuotaMetricItem,
            isSession: Bool = false,
            isWeekly: Bool = false
        ) {
            let key = item.label.lowercased()
            guard seenLabels.insert(key).inserted else { return }
            metrics.append(item)
            if isSession, sessionPercent == nil {
                sessionPercent = item.remainingPercent
                sessionResetsAt = item.resetsAt
            }
            if isWeekly, weeklyPercent == nil {
                weeklyPercent = item.remainingPercent
                weeklyResetsAt = item.resetsAt
            }
        }
    }

    static func collectNamedWindows(
        from payload: [String: Any],
        into state: inout FactoryDroidParseState
    ) {
        let specs: [(keys: [String], label: String, duration: TimeInterval?, isSession: Bool, isWeekly: Bool)] = [
            (
                ["fiveHour", "five_hour", "5h", "session", "shortWindow"],
                "5h Window",
                QuotaWindowDuration.session,
                true,
                false
            ),
            (["weekly", "sevenDay", "seven_day", "7d"], "Weekly", QuotaWindowDuration.weekly, false, true),
            (["monthly", "thirtyDay", "thirty_day", "30d", "billingCycle"], "Monthly", nil, false, false),
            (["standard", "standardPool", "standard_pool"], "Standard", nil, false, false),
            (["premium", "premiumPool", "premium_pool"], "Premium", nil, false, false)
        ]
        for spec in specs {
            for key in spec.keys {
                if let dict = payload[key] as? [String: Any],
                   let item = buildFactoryWindowMetric(label: spec.label, dict: dict, duration: spec.duration)
                {
                    state.append(item, isSession: spec.isSession, isWeekly: spec.isWeekly)
                    break
                }
            }
        }
    }

    static func collectWindowArray(
        _ list: [[String: Any]],
        into state: inout FactoryDroidParseState
    ) {
        for dict in list {
            let rawName = extractString(from: dict, keys: ["label", "name", "window", "id", "pool"]) ?? ""
            let lowered = rawName.lowercased()
            let classification = classifyFactoryWindow(lowered: lowered, rawName: rawName)
            guard let item = buildFactoryWindowMetric(
                label: classification.label,
                dict: dict,
                duration: classification.duration
            ) else { continue }
            state.append(item, isSession: classification.isSession, isWeekly: classification.isWeekly)
        }
    }

    static func classifyFactoryWindow(
        lowered: String,
        rawName: String
    ) -> (label: String, duration: TimeInterval?, isSession: Bool, isWeekly: Bool) {
        if lowered.contains("5h") || lowered.contains("five") || lowered.contains("session") {
            return ("5h Window", QuotaWindowDuration.session, true, false)
        }
        if lowered.contains("week") || lowered.contains("7d") || lowered.contains("seven") {
            return ("Weekly", QuotaWindowDuration.weekly, false, true)
        }
        if lowered.contains("month") || lowered.contains("30d") || lowered.contains("cycle") {
            return ("Monthly", nil, false, false)
        }
        if lowered.contains("standard") {
            return ("Standard", nil, false, false)
        }
        if lowered.contains("premium") {
            return ("Premium", nil, false, false)
        }
        let fallback = rawName.isEmpty ? "Usage" : rawName
        return (fallback, nil, false, false)
    }

    static func buildFactoryWindowMetric(
        label: String,
        dict: [String: Any],
        duration: TimeInterval?
    ) -> QuotaMetricItem? {
        let resetsAt = parseFactoryDate(
            dict["resetsAt"] ?? dict["resets_at"] ?? dict["resetAt"] ?? dict["reset_at"] ?? dict["nextReset"]
        )
        if let pctRemaining = extractDouble(
            from: dict,
            keys: ["remainingPercent", "remaining_percent", "percentRemaining", "percent_remaining"]
        ) {
            return QuotaMetricItem(
                label: label,
                remainingPercent: SafeNumerics.clampedPercent(pctRemaining),
                remainingLabel: nil,
                resetsAt: resetsAt,
                windowDuration: duration
            )
        }
        if let pctUsed = extractDouble(
            from: dict,
            keys: ["usedPercent", "used_percent", "percentUsed", "percent_used"]
        ) {
            return QuotaMetricItem(
                label: label,
                remainingPercent: SafeNumerics.clampedPercent(100.0 - pctUsed),
                remainingLabel: nil,
                resetsAt: resetsAt,
                windowDuration: duration
            )
        }
        let limit = extractDouble(from: dict, keys: ["limit", "total", "allowance", "max", "quota"])
        let remaining = extractDouble(from: dict, keys: ["remaining", "left", "available"])
        let used = extractDouble(from: dict, keys: ["used", "spent", "consumed"])
        if let limit, limit > 0 {
            let effectiveRemaining: Double
            if let remaining {
                effectiveRemaining = max(0, remaining)
            } else if let used {
                effectiveRemaining = max(0, limit - used)
            } else {
                return nil
            }
            let pct = SafeNumerics.clampedPercent((effectiveRemaining / limit) * 100.0)
            return QuotaMetricItem(
                label: label,
                remainingPercent: pct,
                remainingLabel: nil,
                resetsAt: resetsAt,
                windowDuration: duration
            )
        }
        if dict["unlimited"] as? Bool == true {
            return QuotaMetricItem(
                label: label,
                remainingPercent: 100.0,
                remainingLabel: nil,
                resetsAt: resetsAt,
                windowDuration: duration
            )
        }
        return nil
    }

    static func formatFactoryPlan(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return "Droid" }
        return trimmed.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func extractString(from dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    static func extractDouble(from dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            let raw = dict[key]
            if let num = raw as? Double, num.isFinite { return num }
            if let num = raw as? Int { return Double(num) }
            if let num = raw as? NSNumber {
                let val = num.doubleValue
                if val.isFinite { return val }
            }
            if let str = raw as? String,
               let val = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)),
               val.isFinite
            {
                return val
            }
        }
        return nil
    }

    static func parseFactoryDate(_ raw: Any?) -> Date? {
        if let str = raw as? String {
            return QuotaParser.parseDate(str)
        }
        if let num = raw as? Double, num.isFinite, num > 0 {
            let seconds = num > 100_000_000_000 ? num / 1000.0 : num
            return Date(timeIntervalSince1970: seconds)
        }
        if let num = raw as? Int, num > 0 {
            let dbl = Double(num)
            let seconds = dbl > 100_000_000_000 ? dbl / 1000.0 : dbl
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }
}
