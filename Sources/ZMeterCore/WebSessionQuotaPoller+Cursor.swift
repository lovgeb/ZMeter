import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension WebSessionQuotaPoller {
    static func fetchCursorQuotaAsync(
        credential: WebSessionCredential,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        guard let url = URL(string: cursorUsageSummaryURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let request = try makeCursorUsageRequest(url: url, credential: credential, timeout: timeout)
        let response = try await executeRequestAsync(request, runner: runner)
        try DirectAPIBalancePoller.validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseCursorUsageSummaryResponse(response.body)
    }

    static func fetchCursorQuota(
        credential: WebSessionCredential,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        guard let url = URL(string: cursorUsageSummaryURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let request = try makeCursorUsageRequest(url: url, credential: credential, timeout: timeout)
        let response = try executeRequest(request, runner: runner)
        try DirectAPIBalancePoller.validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseCursorUsageSummaryResponse(response.body)
    }

    static func parseCursorUsageSummaryResponse(_ data: Data) throws -> ProviderQuota {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DirectAPIBalanceError.malformedResponse("Cursor usage summary is not valid JSON")
        }

        let plan = formatCursorPlan(json["membershipType"] as? String)
        let resetsAt = QuotaParser.parseDate(json["billingCycleEnd"] as? String)
        let isUnlimited = json["isUnlimited"] as? Bool ?? false
        let individual = json["individualUsage"] as? [String: Any]
        let team = json["teamUsage"] as? [String: Any]

        var metrics: [QuotaMetricItem] = []

        if let planMetric = parseCursorPlanMetric(
            individual?["plan"] as? [String: Any],
            isUnlimited: isUnlimited,
            resetsAt: resetsAt
        ) {
            metrics.append(planMetric)
        }

        let onDemandDict = (individual?["onDemand"] as? [String: Any])
            ?? (team?["onDemand"] as? [String: Any])
        if let onDemandMetric = parseCursorOnDemandMetric(onDemandDict) {
            metrics.append(onDemandMetric)
        }

        guard !metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Cursor usage summary missing quota metrics")
        }

        return ProviderQuota(
            provider: "Cursor",
            canonicalKey: "cursor",
            plan: plan,
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: metrics
        )
    }
}

private extension WebSessionQuotaPoller {
    static func makeCursorUsageRequest(
        url: URL,
        credential: WebSessionCredential,
        timeout: TimeInterval
    ) throws -> URLRequest {
        switch credential {
        case let .oauthToken(payload):
            payload.registerSensitiveValues(accountPrefix: KeychainStore.providerOAuthAccount(for: "cursor"))
            return makeOAuthRequest(
                url: url,
                accessToken: payload.accessToken,
                tokenType: payload.tokenType,
                timeout: timeout
            )
        case let .localToken(rawToken):
            let cleaned = sanitizeCursorSecret(rawToken)
            guard !cleaned.isEmpty else {
                throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
            }
            return makeCursorJWTRequest(
                url: url,
                token: cleaned,
                redactionKey: CursorLocalTokenReader.sensitiveValueKey,
                timeout: timeout
            )
        case let .sessionKey(rawSecret):
            let trimmed = sanitizeCursorSecret(rawSecret)
            guard !trimmed.isEmpty else {
                throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
            }
            if looksLikeRawJWT(trimmed) {
                return makeCursorJWTRequest(
                    url: url,
                    token: trimmed,
                    redactionKey: KeychainStore.providerSessionAccount(for: "cursor"),
                    timeout: timeout
                )
            }
            guard let cookieHeader = normalizeCookieHeader(raw: trimmed, providerKey: "cursor") else {
                throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
            }
            return makeSessionRequest(url: url, cookieHeader: cookieHeader, timeout: timeout)
        }
    }

    static func sanitizeCursorSecret(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func looksLikeRawJWT(_ value: String) -> Bool {
        !value.contains("=")
            && !value.lowercased().hasPrefix("cookie:")
            && value.split(separator: ".", omittingEmptySubsequences: false).count == 3
    }

    static func makeCursorJWTRequest(
        url: URL,
        token: String,
        redactionKey: String,
        timeout: TimeInterval
    ) -> URLRequest {
        ZMeterLogger.registerSensitiveValue(token, forKey: redactionKey)
        var headers: [String: String] = [:]
        if let userID = CursorLocalTokenReader.extractUserID(fromJWT: token) {
            let cookieHeader = "WorkosCursorSessionToken=\(userID)%3A%3A\(token)"
            ZMeterLogger.registerSensitiveValue(cookieHeader, forKey: "\(redactionKey).cookie")
            headers["Cookie"] = cookieHeader
        }
        return makeOAuthRequest(
            url: url,
            accessToken: token,
            timeout: timeout,
            additionalHeaders: headers
        )
    }

    static func parseCursorPlanMetric(
        _ dict: [String: Any]?,
        isUnlimited: Bool,
        resetsAt: Date?
    ) -> QuotaMetricItem? {
        if let dict {
            if let totalUsedPct = numericValue(dict["totalPercentUsed"]) {
                let remaining = SafeNumerics.clampedPercent(100.0 - totalUsedPct)
                return QuotaMetricItem(
                    label: "Monthly",
                    remainingPercent: remaining,
                    remainingLabel: nil,
                    resetsAt: resetsAt
                )
            }
            if let limit = numericValue(dict["limit"]), limit > 0 {
                let remainingAmount: Double? = if let rem = numericValue(dict["remaining"]) {
                    max(0, rem)
                } else if let used = numericValue(dict["used"]) {
                    max(0, limit - used)
                } else {
                    nil
                }
                if let remainingAmount {
                    let pct = SafeNumerics.clampedPercent((remainingAmount / limit) * 100.0)
                    return QuotaMetricItem(
                        label: "Monthly",
                        remainingPercent: pct,
                        remainingLabel: nil,
                        resetsAt: resetsAt
                    )
                }
            }
        }
        if isUnlimited {
            return QuotaMetricItem(
                label: "Monthly",
                remainingPercent: 100.0,
                remainingLabel: nil,
                resetsAt: resetsAt
            )
        }
        return nil
    }

    static func parseCursorOnDemandMetric(_ dict: [String: Any]?) -> QuotaMetricItem? {
        guard let dict else { return nil }
        let enabled = dict["enabled"] as? Bool ?? false
        let usedCents = max(0, numericValue(dict["used"]) ?? 0)
        let limitCents = numericValue(dict["limit"])
        let hasLimit = (limitCents ?? 0) > 0
        guard enabled || usedCents > 0 || hasLimit else { return nil }

        let usedDollars = usedCents / 100.0
        let usedText = DirectAPIBalancePoller.formatCurrency(usedDollars, currency: "USD")
        if let limitCents, limitCents > 0 {
            let limitDollars = limitCents / 100.0
            let limitText = DirectAPIBalancePoller.formatCurrency(limitDollars, currency: "USD")
            let remainingPct = SafeNumerics.clampedPercent((max(0, limitCents - usedCents) / limitCents) * 100.0)
            return QuotaMetricItem(
                label: "On-Demand",
                remainingPercent: remainingPct,
                remainingLabel: "\(usedText) / \(limitText)",
                resetsAt: nil
            )
        }
        return QuotaMetricItem(
            label: "On-Demand",
            remainingPercent: nil,
            remainingLabel: usedText,
            resetsAt: nil
        )
    }

    static func numericValue(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber {
            let value = number.doubleValue
            return value.isFinite ? value : nil
        }
        if let string = raw as? String,
           let parsed = Double(string.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed.isFinite
        {
            return parsed
        }
        return nil
    }

    static func formatCursorPlan(_ rawMembership: String?) -> String {
        let normalized = rawMembership?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch normalized {
        case "pro":
            return "Pro"
        case "pro_plus", "pro+":
            return "Pro+"
        case "ultra":
            return "Ultra"
        case "business":
            return "Business"
        case "enterprise":
            return "Enterprise"
        case "free", "hobby":
            return "Free"
        case "":
            return "Pro"
        default:
            return normalized
                .replacingOccurrences(of: "_", with: " ")
                .capitalized
        }
    }
}
