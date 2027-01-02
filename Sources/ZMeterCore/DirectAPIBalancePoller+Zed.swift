import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension DirectAPIBalancePoller {
    static let zedUserMeURLString = "https://cloud.zed.dev/client/users/me"

    static func makeZedUserMeRequest(
        apiKey: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout
    ) throws -> URLRequest {
        guard let url = URL(string: zedUserMeURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let authHeader: String = if trimmed.lowercased().hasPrefix("bearer ") {
            trimmed
        } else if trimmed.contains(" ") {
            trimmed
        } else {
            "Bearer \(trimmed)"
        }
        return QuotaPollingSupport.makeJSONGetRequest(
            url: url,
            timeout: timeout,
            httpShouldHandleCookies: false,
            headers: ["Authorization": authHeader]
        )
    }

    static func fetchZedQuotaAsync(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        let request = try makeZedUserMeRequest(apiKey: apiKey, timeout: timeout)
        let response = try await QuotaPollingSupport.executeMappedRequestAsync(request, runner: runner)
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseZedUserMe(data: response.body)
    }

    static func fetchZedQuota(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        let request = try makeZedUserMeRequest(apiKey: apiKey, timeout: timeout)
        let response = try QuotaPollingSupport.executeMappedRequest(request, runner: runner)
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseZedUserMe(data: response.body)
    }

    static func parseZedUserMe(data: Data) throws -> ProviderQuota {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DirectAPIBalanceError.malformedResponse("Invalid Zed user JSON")
        }
        let payload = (root["user"] as? [String: Any]) ?? root

        let rawPlan = extractZedPlanString(from: payload)
        let plan = formatZedPlan(rawPlan)
        let cycleResetsAt = extractZedBillingCycleReset(from: payload)

        var metrics: [QuotaMetricItem] = []
        if let editPredictions = extractZedEditPredictionsMetric(from: payload, resetsAt: cycleResetsAt) {
            metrics.append(editPredictions)
        }
        if let modelRequests = extractZedCountMetric(
            from: payload,
            keys: ["model_requests", "modelRequests", "prompts"],
            label: "Prompts",
            resetsAt: cycleResetsAt
        ) {
            metrics.append(modelRequests)
        }

        if metrics.isEmpty, let rawPlan, !rawPlan.isEmpty {
            metrics.append(QuotaMetricItem(
                label: "Plan",
                remainingPercent: nil,
                remainingLabel: plan,
                resetsAt: cycleResetsAt
            ))
        }

        guard !metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Zed user response missing plan and quota fields")
        }

        let primaryMetric = metrics.first
        return ProviderQuota(
            provider: "Zed",
            canonicalKey: "zed",
            plan: plan,
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: primaryMetric?.remainingPercent,
            weeklyResetsAt: primaryMetric?.resetsAt ?? cycleResetsAt,
            metrics: metrics
        )
    }
}

private extension DirectAPIBalancePoller {
    static func extractZedPlanString(from payload: [String: Any]) -> String? {
        let directKeys = ["plan_v2", "planV2", "plan", "plan_v1", "planV1", "subscription_status", "tier"]
        for key in directKeys {
            if let str = payload[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            if let dict = payload[key] as? [String: Any] {
                for nestedKey in ["plan_v2", "plan_v1", "name", "plan", "status", "tier"] {
                    if let str = dict[nestedKey] as? String {
                        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    }
                }
            }
        }
        return nil
    }

    static func formatZedPlan(_ rawPlan: String?) -> String {
        let normalized = rawPlan?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch normalized {
        case "zed_pro", "pro":
            return "Pro Plan"
        case "zed_pro_trial", "pro_trial":
            return "Pro Trial"
        case "zed_free", "free":
            return "Free Plan"
        case "zed_student", "student":
            return "Student Plan"
        case "zed_business", "business":
            return "Business Plan"
        case "zed_enterprise", "enterprise":
            return "Enterprise Plan"
        case "":
            return "Zed"
        default:
            return normalized
                .replacingOccurrences(of: "zed_", with: "")
                .replacingOccurrences(of: "_", with: " ")
                .capitalized
        }
    }

    static func extractZedBillingCycleReset(from payload: [String: Any]) -> Date? {
        let cycleContainers = [
            payload["billing_cycle"] as? [String: Any],
            payload["billingCycle"] as? [String: Any],
            payload["subscription_period"] as? [String: Any],
            payload["subscriptionPeriod"] as? [String: Any],
            payload["current_period"] as? [String: Any],
            payload["current_usage"] as? [String: Any],
            payload["currentUsage"] as? [String: Any],
            payload["plan"] as? [String: Any],
            payload
        ].compactMap { $0 }

        let dateKeys = [
            "ended_at", "endedAt", "ends_at", "endsAt",
            "resets_at", "resetsAt", "period_end", "periodEnd",
            "billing_period_end", "billingPeriodEnd",
            "billing_cycle_end", "billingCycleEnd", "next_billing_date"
        ]
        for container in cycleContainers {
            for key in dateKeys {
                if let date = parseZedDate(container[key]) {
                    return date
                }
            }
        }
        return nil
    }

    static func extractZedEditPredictionsMetric(
        from payload: [String: Any],
        resetsAt: Date?
    ) -> QuotaMetricItem? {
        extractZedCountMetric(
            from: payload,
            keys: ["edit_predictions", "editPredictions"],
            label: "Edit Predictions",
            resetsAt: resetsAt
        )
    }

    static func extractZedCountMetric(
        from payload: [String: Any],
        keys: [String],
        label: String,
        resetsAt: Date?
    ) -> QuotaMetricItem? {
        let containers = [
            payload,
            payload["usage"] as? [String: Any],
            payload["current_usage"] as? [String: Any],
            payload["currentUsage"] as? [String: Any],
            payload["plan"] as? [String: Any]
        ].compactMap { $0 }

        for container in containers {
            for key in keys {
                guard let dict = container[key] as? [String: Any] else { continue }
                if let metric = buildZedCountMetric(from: dict, label: label, fallbackReset: resetsAt) {
                    return metric
                }
            }
        }
        return nil
    }

    static func buildZedCountMetric(
        from dict: [String: Any],
        label: String,
        fallbackReset: Date?
    ) -> QuotaMetricItem? {
        let itemReset = parseZedDate(dict["resets_at"] ?? dict["resetsAt"]) ?? fallbackReset
        if dict["unlimited"] as? Bool == true {
            return QuotaMetricItem(
                label: label,
                remainingPercent: 100.0,
                remainingLabel: "Unlimited",
                resetsAt: itemReset
            )
        }
        let limit = zedDouble(from: dict, keys: ["limit", "max", "allowance", "total"])
        let remaining = zedDouble(from: dict, keys: ["remaining", "left", "available"])
        let used = zedDouble(from: dict, keys: ["used", "count", "spent"])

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
            let remInt = SafeNumerics.safeSaturatingRoundedInt(effectiveRemaining) ?? 0
            let limInt = SafeNumerics.safeSaturatingRoundedInt(limit) ?? 0
            return QuotaMetricItem(
                label: label,
                remainingPercent: pct,
                remainingLabel: "\(remInt) / \(limInt)",
                resetsAt: itemReset
            )
        }
        if let used {
            let usedInt = SafeNumerics.safeSaturatingRoundedInt(used) ?? 0
            return QuotaMetricItem(
                label: label,
                remainingPercent: nil,
                remainingLabel: "\(usedInt) used",
                resetsAt: itemReset
            )
        }
        return nil
    }

    static func zedDouble(from dict: [String: Any], keys: [String]) -> Double? {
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

    static func parseZedDate(_ raw: Any?) -> Date? {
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
