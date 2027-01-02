import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

extension WebSessionQuotaPoller {
    static func fetchClaudeQuotaAsync(
        credential: WebSessionCredential,
        preferredOrganizationID: String? = nil,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        switch credential {
        case let .oauthToken(payload):
            payload.registerSensitiveValues(accountPrefix: KeychainStore.providerOAuthAccount(for: "claude"))
            guard let url = URL(string: claudeOAuthUsageURLString) else {
                throw DirectAPIBalanceError.invalidURL
            }
            let request = makeOAuthRequest(
                url: url,
                accessToken: payload.accessToken,
                tokenType: payload.tokenType,
                timeout: timeout,
                additionalHeaders: ["anthropic-beta": "oauth-2025-04-20"]
            )
            let response = try await executeRequestAsync(request, runner: runner)
            try DirectAPIBalancePoller.validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
            return try parseClaudeUsageResponse(response.body)

        case let .sessionKey(rawSecret):
            return try await fetchClaudeSessionKeyQuotaAsync(
                rawSecret: rawSecret,
                preferredOrganizationID: preferredOrganizationID,
                timeout: timeout,
                runner: runner
            )

        case .localToken:
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
    }

    static func fetchClaudeQuota(
        credential: WebSessionCredential,
        preferredOrganizationID: String? = nil,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        switch credential {
        case let .oauthToken(payload):
            payload.registerSensitiveValues(accountPrefix: KeychainStore.providerOAuthAccount(for: "claude"))
            guard let url = URL(string: claudeOAuthUsageURLString) else {
                throw DirectAPIBalanceError.invalidURL
            }
            let request = makeOAuthRequest(
                url: url,
                accessToken: payload.accessToken,
                tokenType: payload.tokenType,
                timeout: timeout,
                additionalHeaders: ["anthropic-beta": "oauth-2025-04-20"]
            )
            let response = try executeRequest(request, runner: runner)
            try DirectAPIBalancePoller.validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
            return try parseClaudeUsageResponse(response.body)

        case let .sessionKey(rawSecret):
            return try fetchClaudeSessionKeyQuota(
                rawSecret: rawSecret,
                preferredOrganizationID: preferredOrganizationID,
                timeout: timeout,
                runner: runner
            )

        case .localToken:
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
    }

    static func parseClaudeUsageResponse(_ data: Data) throws -> ProviderQuota {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DirectAPIBalanceError.malformedResponse("Claude usage response is not valid JSON")
        }
        let fiveHour = parseClaudeWindow(json["five_hour"] as? [String: Any])
        let sevenDay = parseClaudeWindow(json["seven_day"] as? [String: Any])
            ?? parseClaudeWindow(json["seven_day_oauth_apps"] as? [String: Any])
        let modelQuotas = parseClaudeModelQuotas(json)
        let spendOverage = parseClaudeExtraUsage(json["extra_usage"] as? [String: Any])
        let metrics = buildClaudeMetrics(
            fiveHour: fiveHour,
            sevenDay: sevenDay,
            modelQuotas: modelQuotas,
            spendOverage: spendOverage
        )
        guard !metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Claude usage response missing quota windows")
        }
        return ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Web",
            sessionRemainingPercent: fiveHour?.remaining,
            sessionResetsAt: fiveHour?.resetsAt,
            sessionWindowDuration: fiveHour != nil ? QuotaWindowDuration.session : nil,
            weeklyRemainingPercent: sevenDay?.remaining,
            weeklyResetsAt: sevenDay?.resetsAt,
            weeklyWindowDuration: sevenDay != nil ? QuotaWindowDuration.weekly : nil,
            metrics: metrics,
            spendOverage: spendOverage,
            modelQuotas: modelQuotas.isEmpty ? nil : modelQuotas
        )
    }

    static func fetchCodexQuotaAsync(
        credential: WebSessionCredential,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        guard let url = URL(string: codexUsageURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let request = try makeCodexRequest(url: url, credential: credential, timeout: timeout)
        let response = try await executeRequestAsync(request, runner: runner)
        try DirectAPIBalancePoller.validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseCodexUsageResponse(response.body)
    }

    static func fetchCodexQuota(
        credential: WebSessionCredential,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        guard let url = URL(string: codexUsageURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let request = try makeCodexRequest(url: url, credential: credential, timeout: timeout)
        let response = try executeRequest(request, runner: runner)
        try DirectAPIBalancePoller.validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseCodexUsageResponse(response.body)
    }

    private static func makeCodexRequest(
        url: URL,
        credential: WebSessionCredential,
        timeout: TimeInterval
    ) throws -> URLRequest {
        switch credential {
        case let .oauthToken(payload):
            payload.registerSensitiveValues(accountPrefix: KeychainStore.providerOAuthAccount(for: "codex"))
            return makeOAuthRequest(
                url: url,
                accessToken: payload.accessToken,
                tokenType: payload.tokenType,
                timeout: timeout
            )
        case let .sessionKey(rawSecret):
            guard let cookieHeader = normalizeCookieHeader(raw: rawSecret, providerKey: "codex") else {
                throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
            }
            return makeSessionRequest(url: url, cookieHeader: cookieHeader, timeout: timeout)
        case .localToken:
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
    }

    static func parseCodexUsageResponse(_ data: Data, now: Date = Date()) throws -> ProviderQuota {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DirectAPIBalanceError.malformedResponse("Codex usage response is not valid JSON")
        }
        let plan = (json["plan_type"] as? String)?.capitalized ?? "Web"
        let rateLimit = json["rate_limit"] as? [String: Any]
        let primary = parseCodexWindow(
            rateLimit?["primary_window"] as? [String: Any],
            defaultDuration: QuotaWindowDuration.session,
            now: now
        )
        let secondary = parseCodexWindow(
            rateLimit?["secondary_window"] as? [String: Any],
            defaultDuration: QuotaWindowDuration.weekly,
            now: now
        )
        let modelQuotas = parseCodexAdditionalRateLimits(json, now: now)
            + parseCodexCodeReviewLimits(json["code_review_rate_limit"] as? [String: Any], now: now)
        let creditBalance = parseCodexCredits(json["credits"] as? [String: Any])
        let metrics = buildCodexMetrics(
            primary: primary,
            secondary: secondary,
            modelQuotas: modelQuotas,
            creditBalance: creditBalance
        )
        guard !metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Codex usage response missing quota windows")
        }
        return ProviderQuota(
            provider: "Codex",
            canonicalKey: "codex",
            plan: plan,
            sessionRemainingPercent: primary?.remaining,
            sessionResetsAt: primary?.resetsAt,
            sessionWindowDuration: primary?.windowDuration,
            weeklyRemainingPercent: secondary?.remaining,
            weeklyResetsAt: secondary?.resetsAt,
            weeklyWindowDuration: secondary?.windowDuration,
            metrics: metrics,
            creditBalance: creditBalance,
            modelQuotas: modelQuotas.isEmpty ? nil : modelQuotas
        )
    }
}
