import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension DirectAPIBalancePoller {
    static func fetchDeepSeekBalanceAsync(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        guard let url = URL(string: deepSeekBalanceURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let response = try await executeHTTPAsync(url: url, apiKey: apiKey, timeout: timeout, runner: runner)
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseDeepSeekBalance(data: response.body)
    }

    static func fetchDeepSeekBalance(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        guard let url = URL(string: deepSeekBalanceURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let response = try executeHTTP(url: url, apiKey: apiKey, timeout: timeout, runner: runner)
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseDeepSeekBalance(data: response.body)
    }

    static func parseDeepSeekBalance(data: Data) throws -> ProviderQuota {
        let decoded: DeepSeekBalanceResponse
        do {
            decoded = try JSONDecoder().decode(DeepSeekBalanceResponse.self, from: data)
        } catch {
            throw DirectAPIBalanceError.malformedResponse("Invalid DeepSeek balance JSON")
        }

        let infos = decoded.balanceInfos
        let metrics: [QuotaMetricItem]
        if infos.isEmpty {
            if decoded.isAvailable == false {
                metrics = [QuotaMetricItem(
                    label: DirectAPIMetricLabel.balance.rawValue,
                    remainingPercent: 0,
                    remainingLabel: formatCurrency(0, currency: "USD"),
                    resetsAt: nil
                )]
            } else {
                throw DirectAPIBalanceError.malformedResponse("DeepSeek balance payload contained no balance entries")
            }
        } else if infos.count == 1, let info = infos.first {
            metrics = buildSingleCurrencyDeepSeekMetrics(info)
        } else {
            metrics = infos.map { info in
                let total = info.resolvedTotal
                let code = info.normalizedCurrency
                return QuotaMetricItem(
                    label: code,
                    remainingPercent: nil,
                    remainingLabel: formatCurrency(total, currency: code),
                    resetsAt: nil
                )
            }
        }

        return ProviderQuota(
            provider: "DeepSeek",
            canonicalKey: "deepseek",
            plan: "API",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: metrics
        )
    }

    static func fetchOpenRouterBalanceAsync(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        let creditsURL = URL(string: openRouterCreditsURLString)
        let authKeyURL = URL(string: openRouterAuthKeyURLString)
        guard let creditsURL, let authKeyURL else { throw DirectAPIBalanceError.invalidURL }

        if cachedOpenRouterRoute(for: apiKey) == .authKey {
            let keyResponse = try await executeHTTPAsync(
                url: authKeyURL,
                apiKey: apiKey,
                timeout: timeout,
                runner: runner
            )
            return try handleOpenRouterAuthKeyResponse(keyResponse, apiKey: apiKey, cacheOnSuccess: false)
        }

        let creditsResponse = try await executeHTTPAsync(
            url: creditsURL,
            apiKey: apiKey,
            timeout: timeout,
            runner: runner
        )
        switch creditsResponse.statusCode {
        case 200 ... 299:
            return try parseOpenRouterCredits(data: creditsResponse.body)
        case 401:
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        case 429:
            throw DirectAPIBalanceError.rateLimited(retryAfter: creditsResponse.retryAfter)
        case 400, 403, 404:
            let keyResponse = try await executeHTTPAsync(
                url: authKeyURL,
                apiKey: apiKey,
                timeout: timeout,
                runner: runner
            )
            return try handleOpenRouterAuthKeyResponse(keyResponse, apiKey: apiKey, cacheOnSuccess: true)
        default:
            throw DirectAPIBalanceError.httpStatus(creditsResponse.statusCode)
        }
    }

    static func fetchOpenRouterBalance(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        let creditsURL = URL(string: openRouterCreditsURLString)
        let authKeyURL = URL(string: openRouterAuthKeyURLString)
        guard let creditsURL, let authKeyURL else { throw DirectAPIBalanceError.invalidURL }

        if cachedOpenRouterRoute(for: apiKey) == .authKey {
            let keyResponse = try executeHTTP(url: authKeyURL, apiKey: apiKey, timeout: timeout, runner: runner)
            return try handleOpenRouterAuthKeyResponse(keyResponse, apiKey: apiKey, cacheOnSuccess: false)
        }

        let creditsResponse = try executeHTTP(url: creditsURL, apiKey: apiKey, timeout: timeout, runner: runner)
        switch creditsResponse.statusCode {
        case 200 ... 299:
            return try parseOpenRouterCredits(data: creditsResponse.body)
        case 401:
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        case 429:
            throw DirectAPIBalanceError.rateLimited(retryAfter: creditsResponse.retryAfter)
        case 400, 403, 404:
            let keyResponse = try executeHTTP(url: authKeyURL, apiKey: apiKey, timeout: timeout, runner: runner)
            return try handleOpenRouterAuthKeyResponse(keyResponse, apiKey: apiKey, cacheOnSuccess: true)
        default:
            throw DirectAPIBalanceError.httpStatus(creditsResponse.statusCode)
        }
    }

    static func parseOpenRouterCredits(data: Data) throws -> ProviderQuota {
        let decoded: OpenRouterCreditsResponse
        do {
            decoded = try JSONDecoder().decode(OpenRouterCreditsResponse.self, from: data)
        } catch {
            throw DirectAPIBalanceError.malformedResponse("Invalid OpenRouter credits JSON")
        }
        let creditsValue = decoded.data.totalCredits?.value
        let usageValue = decoded.data.totalUsage?.value
        guard let totalCredits = creditsValue, let totalUsage = usageValue else {
            throw DirectAPIBalanceError.malformedResponse("Missing OpenRouter credit fields")
        }
        let remaining = max(0, totalCredits - totalUsage)
        let remainingPercent: Double? = totalCredits > 0
            ? SafeNumerics.clampedPercent((remaining / totalCredits) * 100.0)
            : nil
        let metric = QuotaMetricItem(
            label: DirectAPIMetricLabel.balance.rawValue,
            remainingPercent: remainingPercent,
            remainingLabel: formatCurrency(remaining, currency: "USD"),
            resetsAt: nil
        )
        return ProviderQuota(
            provider: "OpenRouter",
            canonicalKey: "openrouter",
            plan: "API",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [metric]
        )
    }

    static func parseOpenRouterAuthKey(data: Data) throws -> ProviderQuota {
        let decoded: OpenRouterAuthKeyResponse
        do {
            decoded = try JSONDecoder().decode(OpenRouterAuthKeyResponse.self, from: data)
        } catch {
            throw DirectAPIBalanceError.malformedResponse("Invalid OpenRouter key JSON")
        }
        let payload = decoded.data
        let plan = payload.isFreeTier == true ? "Free" : "API"
        let metric = try buildOpenRouterAuthKeyMetric(payload)

        return ProviderQuota(
            provider: "OpenRouter",
            canonicalKey: "openrouter",
            plan: plan,
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [metric]
        )
    }
}

private extension DirectAPIBalancePoller {
    static func handleOpenRouterAuthKeyResponse(
        _ response: DirectAPIHTTPResponse,
        apiKey: String,
        cacheOnSuccess: Bool
    ) throws -> ProviderQuota {
        if [400, 401, 403, 404].contains(response.statusCode) {
            invalidateCachedOpenRouterRoute(for: apiKey)
        }
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        let quota = try parseOpenRouterAuthKey(data: response.body)
        if cacheOnSuccess {
            storeCachedOpenRouterRoute(.authKey, for: apiKey)
        }
        return quota
    }

    static func buildSingleCurrencyDeepSeekMetrics(_ info: DeepSeekBalanceInfo) -> [QuotaMetricItem] {
        let code = info.normalizedCurrency
        let total = info.resolvedTotal
        var metrics = [QuotaMetricItem(
            label: DirectAPIMetricLabel.balance.rawValue,
            remainingPercent: nil,
            remainingLabel: formatCurrency(total, currency: code),
            resetsAt: nil
        )]
        let paid = info.toppedUpBalance?.value ?? 0
        let granted = info.grantedBalance?.value ?? 0
        if paid > 0, granted > 0 {
            metrics.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.paid.rawValue,
                remainingPercent: nil,
                remainingLabel: formatCurrency(paid, currency: code),
                resetsAt: nil
            ))
            metrics.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.granted.rawValue,
                remainingPercent: nil,
                remainingLabel: formatCurrency(granted, currency: code),
                resetsAt: nil
            ))
        } else if granted > 0, paid <= 0 {
            metrics.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.granted.rawValue,
                remainingPercent: nil,
                remainingLabel: formatCurrency(granted, currency: code),
                resetsAt: nil
            ))
        }
        return metrics
    }

    static func buildOpenRouterAuthKeyMetric(
        _ payload: OpenRouterAuthKeyPayload
    ) throws -> QuotaMetricItem {
        if let limitRemaining = payload.limitRemaining?.value, limitRemaining.isFinite {
            let remaining = max(0, limitRemaining)
            let pct: Double? = if let limit = payload.limit?.value, limit.isFinite, limit > 0 {
                SafeNumerics.clampedPercent((remaining / limit) * 100.0)
            } else {
                nil
            }
            return QuotaMetricItem(
                label: DirectAPIMetricLabel.balance.rawValue,
                remainingPercent: pct,
                remainingLabel: formatCurrency(remaining, currency: "USD"),
                resetsAt: nil
            )
        }
        if let limit = payload.limit?.value, limit.isFinite, limit > 0,
           let usage = payload.usage?.value, usage.isFinite
        {
            let remaining = max(0, limit - usage)
            let pct = SafeNumerics.clampedPercent((remaining / limit) * 100.0)
            return QuotaMetricItem(
                label: DirectAPIMetricLabel.balance.rawValue,
                remainingPercent: pct,
                remainingLabel: formatCurrency(remaining, currency: "USD"),
                resetsAt: nil
            )
        }
        if let usage = payload.usage?.value, usage.isFinite {
            return QuotaMetricItem(
                label: DirectAPIMetricLabel.used.rawValue,
                remainingPercent: nil,
                remainingLabel: formatCurrency(max(0, usage), currency: "USD"),
                resetsAt: nil
            )
        }
        throw DirectAPIBalanceError.malformedResponse("Missing OpenRouter key usage fields")
    }
}

struct DirectAPIFlexDouble: Decodable {
    let value: Double

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let doubleVal = try? container.decode(Double.self), doubleVal.isFinite {
            value = doubleVal
            return
        }
        if let strVal = try? container.decode(String.self) {
            let trimmed = strVal.trimmingCharacters(in: .whitespacesAndNewlines)
            if let parsed = Double(trimmed), parsed.isFinite {
                value = parsed
                return
            }
        }
        throw DecodingError.typeMismatch(
            Double.self,
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected numeric value")
        )
    }
}

private struct DeepSeekBalanceResponse: Decodable {
    let isAvailable: Bool?
    let balanceInfos: [DeepSeekBalanceInfo]

    enum CodingKeys: String, CodingKey {
        case isAvailable = "is_available"
        case balanceInfos = "balance_infos"
    }
}

private struct DeepSeekBalanceInfo: Decodable {
    let currency: String
    let totalBalance: DirectAPIFlexDouble?
    let grantedBalance: DirectAPIFlexDouble?
    let toppedUpBalance: DirectAPIFlexDouble?

    enum CodingKeys: String, CodingKey {
        case currency
        case totalBalance = "total_balance"
        case grantedBalance = "granted_balance"
        case toppedUpBalance = "topped_up_balance"
    }

    var normalizedCurrency: String {
        let trimmed = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return trimmed.isEmpty ? "USD" : trimmed
    }

    var resolvedTotal: Double {
        if let total = totalBalance?.value {
            return total
        }
        return (toppedUpBalance?.value ?? 0) + (grantedBalance?.value ?? 0)
    }
}

private struct OpenRouterCreditsPayload: Decodable {
    let totalCredits: DirectAPIFlexDouble?
    let totalUsage: DirectAPIFlexDouble?

    enum CodingKeys: String, CodingKey {
        case totalCredits = "total_credits"
        case totalUsage = "total_usage"
    }
}

private struct OpenRouterCreditsResponse: Decodable {
    let data: OpenRouterCreditsPayload
}

private struct OpenRouterAuthKeyPayload: Decodable {
    let usage: DirectAPIFlexDouble?
    let limit: DirectAPIFlexDouble?
    let limitRemaining: DirectAPIFlexDouble?
    let isFreeTier: Bool?

    enum CodingKeys: String, CodingKey {
        case usage
        case limit
        case limitRemaining = "limit_remaining"
        case isFreeTier = "is_free_tier"
    }
}

private struct OpenRouterAuthKeyResponse: Decodable {
    let data: OpenRouterAuthKeyPayload
}
