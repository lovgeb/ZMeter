import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension DirectAPIBalancePoller {
    static func fetchKiroQuotaAsync(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        let config = try makeKiroPostConfig(apiKey: apiKey, timeout: timeout)
        let response = try await executePostHTTPAsync(config, runner: runner)
        if response.statusCode == 401 || response.statusCode == 403 {
            KiroLocalTokenReader.invalidateCache()
        }
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseKiroQuota(data: response.body)
    }

    static func fetchKiroQuota(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        let config = try makeKiroPostConfig(apiKey: apiKey, timeout: timeout)
        let response = try executePostHTTP(config, runner: runner)
        if response.statusCode == 401 || response.statusCode == 403 {
            KiroLocalTokenReader.invalidateCache()
        }
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseKiroQuota(data: response.body)
    }

    static func parseKiroQuota(data: Data, now: Date = Date()) throws -> ProviderQuota {
        let decoded: KiroUsageLimitsResponse
        do {
            decoded = try JSONDecoder().decode(KiroUsageLimitsResponse.self, from: data)
        } catch {
            throw DirectAPIBalanceError.malformedResponse("Invalid Kiro GetUsageLimits JSON")
        }

        let breakdowns = decoded.usageBreakdownList ?? []
        let primary = breakdowns.first {
            ($0.resourceType ?? "").caseInsensitiveCompare("CREDIT") == .orderedSame
        } ?? breakdowns.first

        guard let primary else {
            throw DirectAPIBalanceError.malformedResponse("Kiro response missing usageBreakdownList")
        }

        let resetsAt = resolveKiroResetDate(primary: primary, response: decoded, now: now)
        let monthlyMetric = try buildKiroMonthlyMetric(breakdown: primary, resetsAt: resetsAt)
        var metrics = [monthlyMetric]

        if let bonusMetric = buildKiroBonusMetric(breakdown: primary, now: now) {
            metrics.append(bonusMetric)
        }
        if let overageMetric = buildKiroOverageMetric(breakdown: primary, resetsAt: resetsAt) {
            metrics.append(overageMetric)
        }

        let plan = formatKiroPlan(decoded.subscriptionInfo)
        return ProviderQuota(
            provider: "Kiro",
            canonicalKey: "kiro",
            plan: plan,
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: metrics
        )
    }
}

private extension DirectAPIBalancePoller {
    static let kiroUsageLimitsTarget = "AmazonCodeWhispererService.GetUsageLimits"

    static func makeKiroPostConfig(apiKey: String, timeout: TimeInterval) throws -> DirectAPIPostConfig {
        guard let url = URL(string: kiroUsageLimitsURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let payload: [String: String] = [
            "origin": "AI_EDITOR",
            "resourceType": "AGENTIC_REQUEST"
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw DirectAPIBalanceError.malformedResponse("Failed to encode Kiro GetUsageLimits request")
        }
        return DirectAPIPostConfig(
            url: url,
            apiKey: apiKey,
            body: body,
            contentType: "application/x-amz-json-1.0",
            timeout: timeout,
            additionalHeaders: ["X-Amz-Target": kiroUsageLimitsTarget],
            httpShouldHandleCookies: false
        )
    }

    static func buildKiroMonthlyMetric(
        breakdown: KiroUsageBreakdown,
        resetsAt: Date?
    ) throws -> QuotaMetricItem {
        guard let limit = breakdown.resolvedLimit, limit.isFinite, limit > 0 else {
            throw DirectAPIBalanceError.malformedResponse("Kiro usage breakdown missing positive usageLimit")
        }
        let used = max(0, breakdown.resolvedUsage ?? 0)
        let remaining = max(0, limit - used)
        let percent = SafeNumerics.clampedPercent((remaining / limit) * 100.0)
        let label = "\(formatCreditCount(remaining)) / \(formatCreditCount(limit)) credits"
        return QuotaMetricItem(
            label: DirectAPIMetricLabel.monthly.rawValue,
            remainingPercent: percent,
            remainingLabel: label,
            resetsAt: resetsAt
        )
    }

    static func buildKiroBonusMetric(breakdown: KiroUsageBreakdown, now: Date) -> QuotaMetricItem? {
        var totalRemaining: Double = 0
        var earliestExpiry: Date?

        if let trial = breakdown.freeTrialInfo, trial.isActive {
            let expiry = trial.freeTrialExpiry?.date
            if expiry == nil || (expiry ?? now) >= now {
                let remaining = trial.resolvedRemaining
                if remaining > 0 {
                    totalRemaining += remaining
                    earliestExpiry = earlierDate(earliestExpiry, expiry)
                }
            }
        }

        for bonus in breakdown.bonuses ?? [] where bonus.isActive {
            let expiry = bonus.expiresAt?.date
            if let expiry, expiry < now {
                continue
            }
            let remaining = bonus.resolvedRemaining
            guard remaining > 0 else { continue }
            totalRemaining += remaining
            earliestExpiry = earlierDate(earliestExpiry, expiry)
        }

        guard totalRemaining > 0 else { return nil }
        return QuotaMetricItem(
            label: DirectAPIMetricLabel.bonus.rawValue,
            remainingPercent: nil,
            remainingLabel: "\(formatCreditCount(totalRemaining)) credits left",
            resetsAt: earliestExpiry
        )
    }

    static func buildKiroOverageMetric(
        breakdown: KiroUsageBreakdown,
        resetsAt: Date?
    ) -> QuotaMetricItem? {
        let overageCredits = breakdown.resolvedOverages ?? 0
        let overageCharges = breakdown.overageCharges?.value ?? 0
        guard overageCredits > 0 || overageCharges > 0 else { return nil }

        let label: String = if overageCharges > 0 {
            formatCurrency(overageCharges, currency: breakdown.currency ?? "USD")
        } else {
            "\(formatCreditCount(overageCredits)) credits"
        }
        return QuotaMetricItem(
            label: DirectAPIMetricLabel.overage.rawValue,
            remainingPercent: nil,
            remainingLabel: label,
            resetsAt: resetsAt
        )
    }

    static func resolveKiroResetDate(
        primary: KiroUsageBreakdown,
        response: KiroUsageLimitsResponse,
        now: Date
    ) -> Date? {
        if let resetDate = primary.nextDateReset?.date ?? response.nextDateReset?.date {
            return resetDate
        }
        if let days = response.daysUntilReset?.value, days.isFinite, days > 0 {
            return now.addingTimeInterval(days * 86400)
        }
        return nil
    }

    static func earlierDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case let (left?, right?):
            min(left, right)
        case let (left?, nil):
            left
        case let (nil, right?):
            right
        case (nil, nil):
            nil
        }
    }

    static func formatKiroPlan(_ info: KiroSubscriptionInfo?) -> String {
        let rawTitle = info?.subscriptionTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !rawTitle.isEmpty {
            let upper = rawTitle.uppercased()
            if upper.contains("PRO+") || upper.contains("PRO PLUS") {
                return "Pro+"
            }
            if upper.contains("POWER") {
                return "Power"
            }
            if upper.contains("PRO") {
                return "Pro"
            }
            if upper.contains("FREE") {
                return "Free"
            }
            return rawTitle
        }
        let rawType = info?.type?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        if rawType.contains("PRO_PLUS") {
            return "Pro+"
        }
        if rawType.contains("POWER") {
            return "Power"
        }
        if rawType.contains("PRO") {
            return "Pro"
        }
        if rawType.contains("FREE") {
            return "Free"
        }
        return "Kiro"
    }
}

private struct KiroFlexTimestamp: Decodable {
    let date: Date?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Double.self), number.isFinite, number > 0 {
            let seconds = number > 10_000_000_000 ? number / 1000.0 : number
            date = Date(timeIntervalSince1970: seconds)
            return
        }
        if let text = try? container.decode(String.self) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let numeric = Double(trimmed), numeric.isFinite, numeric > 0 {
                let seconds = numeric > 10_000_000_000 ? numeric / 1000.0 : numeric
                date = Date(timeIntervalSince1970: seconds)
                return
            }
            date = QuotaParser.parseDate(trimmed)
            return
        }
        date = nil
    }
}

private struct KiroUsageLimitsResponse: Decodable {
    let daysUntilReset: DirectAPIFlexDouble?
    let nextDateReset: KiroFlexTimestamp?
    let subscriptionInfo: KiroSubscriptionInfo?
    let usageBreakdownList: [KiroUsageBreakdown]?
}

private struct KiroSubscriptionInfo: Decodable {
    let subscriptionTitle: String?
    let type: String?
}

private struct KiroUsageBreakdown: Decodable {
    let resourceType: String?
    let currentUsage: DirectAPIFlexDouble?
    let currentUsageWithPrecision: DirectAPIFlexDouble?
    let usageLimit: DirectAPIFlexDouble?
    let usageLimitWithPrecision: DirectAPIFlexDouble?
    let nextDateReset: KiroFlexTimestamp?
    let freeTrialInfo: KiroFreeTrialInfo?
    let bonuses: [KiroBonusGrant]?
    let currentOverages: DirectAPIFlexDouble?
    let currentOveragesWithPrecision: DirectAPIFlexDouble?
    let overageCharges: DirectAPIFlexDouble?
    let currency: String?

    var resolvedLimit: Double? {
        usageLimitWithPrecision?.value ?? usageLimit?.value
    }

    var resolvedUsage: Double? {
        currentUsageWithPrecision?.value ?? currentUsage?.value
    }

    var resolvedOverages: Double? {
        currentOveragesWithPrecision?.value ?? currentOverages?.value
    }
}

private struct KiroFreeTrialInfo: Decodable {
    let freeTrialStatus: String?
    let currentUsage: DirectAPIFlexDouble?
    let currentUsageWithPrecision: DirectAPIFlexDouble?
    let usageLimit: DirectAPIFlexDouble?
    let usageLimitWithPrecision: DirectAPIFlexDouble?
    let freeTrialExpiry: KiroFlexTimestamp?

    var isActive: Bool {
        guard let status = freeTrialStatus?.trimmingCharacters(in: .whitespacesAndNewlines),
              !status.isEmpty else { return true }
        return status.caseInsensitiveCompare("ACTIVE") == .orderedSame
    }

    var resolvedRemaining: Double {
        guard let limit = usageLimitWithPrecision?.value ?? usageLimit?.value,
              limit.isFinite, limit > 0 else { return 0 }
        let used = max(0, currentUsageWithPrecision?.value ?? currentUsage?.value ?? 0)
        return max(0, limit - used)
    }
}

private struct KiroBonusGrant: Decodable {
    let status: String?
    let currentUsage: DirectAPIFlexDouble?
    let usageLimit: DirectAPIFlexDouble?
    let expiresAt: KiroFlexTimestamp?

    var isActive: Bool {
        guard let status = status?.trimmingCharacters(in: .whitespacesAndNewlines),
              !status.isEmpty else { return true }
        return status.caseInsensitiveCompare("ACTIVE") == .orderedSame
    }

    var resolvedRemaining: Double {
        guard let limit = usageLimit?.value, limit.isFinite, limit > 0 else { return 0 }
        let used = max(0, currentUsage?.value ?? 0)
        return max(0, limit - used)
    }
}
