import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension DirectAPIBalancePoller {
    static func fetchWarpQuotaAsync(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        let config = try makeWarpPostConfig(apiKey: apiKey, timeout: timeout)
        let response = try await executePostHTTPAsync(config, runner: runner)
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseWarpQuota(data: response.body)
    }

    static func fetchWarpQuota(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        let config = try makeWarpPostConfig(apiKey: apiKey, timeout: timeout)
        let response = try executePostHTTP(config, runner: runner)
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseWarpQuota(data: response.body)
    }

    static func parseWarpQuota(data: Data, now: Date = Date()) throws -> ProviderQuota {
        let decoded: WarpGraphQLResponse
        do {
            decoded = try JSONDecoder().decode(WarpGraphQLResponse.self, from: data)
        } catch {
            throw DirectAPIBalanceError.malformedResponse("Invalid Warp GraphQL JSON")
        }

        if let userNode = decoded.data?.user,
           let limitInfo = userNode.user?.requestLimitInfo
        {
            return try buildWarpProviderQuota(
                user: userNode.user,
                limitInfo: limitInfo,
                now: now
            )
        }

        if let firstError = decoded.errors?.first?.message {
            let lowered = firstError.lowercased()
            if lowered.contains("unauthenticated")
                || lowered.contains("unauthorized")
                || lowered.contains("invalid token")
                || lowered.contains("forbidden")
            {
                throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
            }
            throw DirectAPIBalanceError.malformedResponse("Warp GraphQL error: \(firstError)")
        }

        throw DirectAPIBalanceError.malformedResponse("Warp GraphQL response missing requestLimitInfo")
    }
}

private extension DirectAPIBalancePoller {
    static let warpRequestLimitQuery = """
    query GetRequestLimitInfo($requestContext: RequestContext!) { \
    user(requestContext: $requestContext) { __typename ... on UserOutput { \
    user { requestLimitInfo { isUnlimited nextRefreshTime requestLimit requestsUsedSinceLastRefresh } \
    bonusGrants { requestCreditsGranted requestCreditsRemaining expiration } \
    workspaces { bonusGrantsInfo { grants { requestCreditsGranted requestCreditsRemaining expiration } } } } } } }
    """

    static func makeWarpPostConfig(apiKey: String, timeout: TimeInterval) throws -> DirectAPIPostConfig {
        guard let url = URL(string: warpGraphQLURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let payload: [String: Any] = [
            "operationName": "GetRequestLimitInfo",
            "query": warpRequestLimitQuery,
            "variables": [
                "requestContext": [
                    "clientContext": [String: Any](),
                    "osContext": [String: Any]()
                ]
            ]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            throw DirectAPIBalanceError.malformedResponse("Failed to encode Warp GraphQL request")
        }
        return DirectAPIPostConfig(
            url: url,
            apiKey: apiKey,
            body: body,
            contentType: "application/json",
            timeout: timeout,
            additionalHeaders: ["x-warp-client-id": "warp-app"],
            httpShouldHandleCookies: false
        )
    }

    static func buildWarpProviderQuota(
        user: WarpUserPayload?,
        limitInfo: WarpRequestLimitInfo,
        now: Date
    ) throws -> ProviderQuota {
        let resetsAt = QuotaParser.parseDate(limitInfo.nextRefreshTime)
        let monthlyMetric = try buildWarpMonthlyMetric(limitInfo: limitInfo, resetsAt: resetsAt)
        var metrics = [monthlyMetric]

        if let addOnMetric = buildWarpAddOnMetric(user: user, now: now) {
            metrics.append(addOnMetric)
        }

        let plan = formatWarpPlan(user: user, limitInfo: limitInfo)
        return ProviderQuota(
            provider: "Warp",
            canonicalKey: "warp",
            plan: plan,
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: metrics
        )
    }

    static func buildWarpMonthlyMetric(
        limitInfo: WarpRequestLimitInfo,
        resetsAt: Date?
    ) throws -> QuotaMetricItem {
        if limitInfo.isUnlimited == true {
            return QuotaMetricItem(
                label: DirectAPIMetricLabel.monthly.rawValue,
                remainingPercent: 100.0,
                remainingLabel: "Unlimited",
                resetsAt: resetsAt
            )
        }
        guard let limit = limitInfo.requestLimit?.value, limit.isFinite, limit > 0 else {
            throw DirectAPIBalanceError.malformedResponse("Warp requestLimitInfo missing positive requestLimit")
        }
        let used = max(0, limitInfo.requestsUsedSinceLastRefresh?.value ?? 0)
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

    static func buildWarpAddOnMetric(user: WarpUserPayload?, now: Date) -> QuotaMetricItem? {
        var allGrants: [WarpBonusGrant] = user?.bonusGrants ?? []
        for workspace in user?.workspaces ?? [] {
            if let workspaceGrants = workspace.bonusGrantsInfo?.grants {
                allGrants.append(contentsOf: workspaceGrants)
            }
        }
        var totalRemaining: Double = 0
        var earliestExpiration: Date?
        for grant in allGrants {
            let expiration = QuotaParser.parseDate(grant.expiration)
            if let expiration, expiration < now {
                continue
            }
            let remaining = grant.requestCreditsRemaining?.value ?? 0
            guard remaining.isFinite, remaining > 0 else { continue }
            totalRemaining += remaining
            if let expiration {
                if let currentEarliest = earliestExpiration {
                    if expiration < currentEarliest {
                        earliestExpiration = expiration
                    }
                } else {
                    earliestExpiration = expiration
                }
            }
        }
        guard totalRemaining > 0 else { return nil }
        return QuotaMetricItem(
            label: DirectAPIMetricLabel.addOn.rawValue,
            remainingPercent: nil,
            remainingLabel: "\(formatCreditCount(totalRemaining)) credits",
            resetsAt: earliestExpiration
        )
    }

    static func formatWarpPlan(user: WarpUserPayload?, limitInfo: WarpRequestLimitInfo) -> String {
        if let rawPlan = user?.planName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPlan.isEmpty {
            return rawPlan
        }
        if limitInfo.isUnlimited == true {
            return "Unlimited"
        }
        return "Warp"
    }
}

private struct WarpGraphQLResponse: Decodable {
    let data: WarpGraphQLData?
    let errors: [WarpGraphQLError]?
}

private struct WarpGraphQLError: Decodable {
    let message: String?
}

private struct WarpGraphQLData: Decodable {
    let user: WarpUserOutput?
}

private struct WarpUserOutput: Decodable {
    let user: WarpUserPayload?
}

private struct WarpUserPayload: Decodable {
    let planName: String?
    let requestLimitInfo: WarpRequestLimitInfo?
    let bonusGrants: [WarpBonusGrant]?
    let workspaces: [WarpWorkspacePayload]?
}

private struct WarpRequestLimitInfo: Decodable {
    let isUnlimited: Bool?
    let nextRefreshTime: String?
    let requestLimit: DirectAPIFlexDouble?
    let requestsUsedSinceLastRefresh: DirectAPIFlexDouble?
}

private struct WarpWorkspacePayload: Decodable {
    let bonusGrantsInfo: WarpBonusGrantsInfo?
}

private struct WarpBonusGrantsInfo: Decodable {
    let grants: [WarpBonusGrant]?
}

private struct WarpBonusGrant: Decodable {
    let requestCreditsGranted: DirectAPIFlexDouble?
    let requestCreditsRemaining: DirectAPIFlexDouble?
    let expiration: String?
}
