import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

extension WebSessionQuotaPoller {
    static func fetchClaudeQuotaAsync(
        credential: WebSessionCredential,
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
            guard let cookieHeader = normalizeCookieHeader(raw: rawSecret, providerKey: "claude") else {
                throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
            }
            let orgID = try await resolveClaudeOrganizationIDAsync(
                cookieHeader: cookieHeader,
                timeout: timeout,
                runner: runner
            )
            guard let usageURL = URL(string: "https://claude.ai/api/organizations/\(orgID)/usage") else {
                throw DirectAPIBalanceError.invalidURL
            }
            let usageReq = makeSessionRequest(url: usageURL, cookieHeader: cookieHeader, timeout: timeout)
            let usageResp = try await executeRequestAsync(usageReq, runner: runner)
            if usageResp.statusCode == 401 || usageResp.statusCode == 403 {
                invalidateCachedClaudeOrg(for: cookieHeader)
            }
            try DirectAPIBalancePoller.validateSuccessStatus(usageResp.statusCode, retryAfter: usageResp.retryAfter)
            return try parseClaudeUsageResponse(usageResp.body)

        case .localToken:
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
    }

    static func fetchClaudeQuota(
        credential: WebSessionCredential,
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
            guard let cookieHeader = normalizeCookieHeader(raw: rawSecret, providerKey: "claude") else {
                throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
            }
            let orgID = try resolveClaudeOrganizationID(
                cookieHeader: cookieHeader,
                timeout: timeout,
                runner: runner
            )
            guard let usageURL = URL(string: "https://claude.ai/api/organizations/\(orgID)/usage") else {
                throw DirectAPIBalanceError.invalidURL
            }
            let usageReq = makeSessionRequest(url: usageURL, cookieHeader: cookieHeader, timeout: timeout)
            let usageResp = try executeRequest(usageReq, runner: runner)
            if usageResp.statusCode == 401 || usageResp.statusCode == 403 {
                invalidateCachedClaudeOrg(for: cookieHeader)
            }
            try DirectAPIBalancePoller.validateSuccessStatus(usageResp.statusCode, retryAfter: usageResp.retryAfter)
            return try parseClaudeUsageResponse(usageResp.body)

        case .localToken:
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
    }

    static func parseFirstOrganizationID(from data: Data) -> String? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        for org in list {
            if let uuid = (org["uuid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !uuid.isEmpty {
                return uuid
            }
            if let id = (org["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                return id
            }
        }
        return nil
    }

    static func parseClaudeUsageResponse(_ data: Data) throws -> ProviderQuota {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DirectAPIBalanceError.malformedResponse("Claude usage response is not valid JSON")
        }
        let fiveHour = parseClaudeWindow(json["five_hour"] as? [String: Any])
        let sevenDay = parseClaudeWindow(json["seven_day"] as? [String: Any])
        var metrics: [QuotaMetricItem] = []
        if let fiveHour {
            metrics.append(QuotaMetricItem(
                label: "5h",
                remainingPercent: fiveHour.remaining,
                remainingLabel: nil,
                resetsAt: fiveHour.resetsAt
            ))
        }
        if let sevenDay {
            metrics.append(QuotaMetricItem(
                label: "7d",
                remainingPercent: sevenDay.remaining,
                remainingLabel: nil,
                resetsAt: sevenDay.resetsAt
            ))
        }
        guard !metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Claude usage response missing quota windows")
        }
        return ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Web",
            sessionRemainingPercent: fiveHour?.remaining,
            sessionResetsAt: fiveHour?.resetsAt,
            sessionWindowDuration: fiveHour != nil ? 5 * 3600 : nil,
            weeklyRemainingPercent: sevenDay?.remaining,
            weeklyResetsAt: sevenDay?.resetsAt,
            weeklyWindowDuration: sevenDay != nil ? 7 * 86400 : nil,
            metrics: metrics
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
        let primary = parseCodexWindow(rateLimit?["primary_window"] as? [String: Any], now: now)
        let secondary = parseCodexWindow(rateLimit?["secondary_window"] as? [String: Any], now: now)
        var metrics: [QuotaMetricItem] = []
        if let primary {
            metrics.append(QuotaMetricItem(
                label: "5h",
                remainingPercent: primary.remaining,
                remainingLabel: nil,
                resetsAt: primary.resetsAt
            ))
        }
        if let secondary {
            metrics.append(QuotaMetricItem(
                label: "7d",
                remainingPercent: secondary.remaining,
                remainingLabel: nil,
                resetsAt: secondary.resetsAt
            ))
        }
        guard !metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Codex usage response missing quota windows")
        }
        return ProviderQuota(
            provider: "Codex",
            canonicalKey: "codex",
            plan: plan,
            sessionRemainingPercent: primary?.remaining,
            sessionResetsAt: primary?.resetsAt,
            weeklyRemainingPercent: secondary?.remaining,
            weeklyResetsAt: secondary?.resetsAt,
            metrics: metrics
        )
    }

    private struct ParsedWindow {
        let remaining: Double
        let resetsAt: Date?
    }

    private static func resolveClaudeOrganizationIDAsync(
        cookieHeader: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> String {
        if let cached = cachedClaudeOrg(for: cookieHeader) {
            return cached
        }
        guard let orgsURL = URL(string: claudeOrgsURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let req = makeSessionRequest(url: orgsURL, cookieHeader: cookieHeader, timeout: timeout)
        let resp = try await executeRequestAsync(req, runner: runner)
        try DirectAPIBalancePoller.validateSuccessStatus(resp.statusCode, retryAfter: resp.retryAfter)
        guard let orgID = parseFirstOrganizationID(from: resp.body) else {
            throw DirectAPIBalanceError.malformedResponse("Claude organizations response missing organization UUID")
        }
        storeCachedClaudeOrg(orgID, for: cookieHeader)
        return orgID
    }

    private static func resolveClaudeOrganizationID(
        cookieHeader: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> String {
        if let cached = cachedClaudeOrg(for: cookieHeader) {
            return cached
        }
        guard let orgsURL = URL(string: claudeOrgsURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let req = makeSessionRequest(url: orgsURL, cookieHeader: cookieHeader, timeout: timeout)
        let resp = try executeRequest(req, runner: runner)
        try DirectAPIBalancePoller.validateSuccessStatus(resp.statusCode, retryAfter: resp.retryAfter)
        guard let orgID = parseFirstOrganizationID(from: resp.body) else {
            throw DirectAPIBalanceError.malformedResponse("Claude organizations response missing organization UUID")
        }
        storeCachedClaudeOrg(orgID, for: cookieHeader)
        return orgID
    }

    private static func parseClaudeWindow(_ dict: [String: Any]?) -> ParsedWindow? {
        guard let dict, let rawUtil = (dict["utilization"] as? NSNumber)?.doubleValue, rawUtil.isFinite else {
            return nil
        }
        let remaining = max(0, min(100, 100 - rawUtil))
        let resetsAt = QuotaParser.parseDate(dict["resets_at"] as? String)
        return ParsedWindow(remaining: remaining, resetsAt: resetsAt)
    }

    private static func parseCodexWindow(_ dict: [String: Any]?, now: Date) -> ParsedWindow? {
        guard let dict, let usedPercent = (dict["used_percent"] as? NSNumber)?.doubleValue, usedPercent.isFinite else {
            return nil
        }
        let remaining = max(0, min(100, 100 - usedPercent))
        let resetsAt: Date? = if let epoch = (dict["reset_at"] as? NSNumber)?.doubleValue, epoch > 0 {
            Date(timeIntervalSince1970: epoch)
        } else if let after = (dict["reset_after_seconds"] as? NSNumber)?.doubleValue, after > 0 {
            now.addingTimeInterval(after)
        } else {
            nil
        }
        return ParsedWindow(remaining: remaining, resetsAt: resetsAt)
    }
}
