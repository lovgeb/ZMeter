import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public extension DirectAPIBalancePoller {
    static func fetchCopilotQuotaAsync(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        guard let url = URL(string: copilotUserURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let headers = [
            "X-Github-Api-Version": "2025-04-01",
            "Editor-Version": "vscode/1.96.2",
            "Editor-Plugin-Version": "copilot-chat/0.26.7",
            "User-Agent": "GitHubCopilotChat/0.26.7"
        ]
        let response = try await executeHTTPAsync(
            url: url,
            apiKey: apiKey,
            timeout: timeout,
            additionalHeaders: headers,
            httpShouldHandleCookies: false,
            runner: runner
        )
        if response.statusCode == 401 || response.statusCode == 403 {
            ProviderCredentialRegistry.invalidateGitHubCLITokenCache()
        }
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseCopilotQuota(data: response.body)
    }

    static func fetchCopilotQuota(
        apiKey: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        guard let url = URL(string: copilotUserURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let headers = [
            "X-Github-Api-Version": "2025-04-01",
            "Editor-Version": "vscode/1.96.2",
            "Editor-Plugin-Version": "copilot-chat/0.26.7",
            "User-Agent": "GitHubCopilotChat/0.26.7"
        ]
        let response = try executeHTTP(
            url: url,
            apiKey: apiKey,
            timeout: timeout,
            additionalHeaders: headers,
            httpShouldHandleCookies: false,
            runner: runner
        )
        if response.statusCode == 401 || response.statusCode == 403 {
            ProviderCredentialRegistry.invalidateGitHubCLITokenCache()
        }
        try validateSuccessStatus(response.statusCode, retryAfter: response.retryAfter)
        return try parseCopilotQuota(data: response.body)
    }

    static func parseCopilotQuota(data: Data) throws -> ProviderQuota {
        let decoded: CopilotUserResponse
        do {
            decoded = try JSONDecoder().decode(CopilotUserResponse.self, from: data)
        } catch {
            throw DirectAPIBalanceError.malformedResponse("Invalid GitHub Copilot user JSON")
        }

        let resetDate = QuotaParser.parseDate(decoded.quotaResetDateUTC ?? decoded.quotaResetDate)
        let plan = formatCopilotPlan(decoded.copilotPlan)
        let snapshots = decoded.quotaSnapshots

        var metrics: [QuotaMetricItem] = []
        if let premium = snapshots?.premiumInteractions,
           let item = buildCopilotMetric(label: "Premium", snapshot: premium, resetsAt: resetDate)
        {
            metrics.append(item)
        }
        if let chat = snapshots?.chat,
           let item = buildCopilotMetric(label: "Chat", snapshot: chat, resetsAt: resetDate)
        {
            metrics.append(item)
        }
        if metrics.isEmpty,
           let completions = snapshots?.completions,
           let item = buildCopilotMetric(label: "Completions", snapshot: completions, resetsAt: resetDate)
        {
            metrics.append(item)
        }

        guard !metrics.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("GitHub Copilot response missing quota snapshots")
        }

        return ProviderQuota(
            provider: "Copilot",
            canonicalKey: "copilot",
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
    static func buildCopilotMetric(
        label: String,
        snapshot: CopilotQuotaSnapshot,
        resetsAt: Date?
    ) -> QuotaMetricItem? {
        if let rawPct = snapshot.percentRemaining?.value, rawPct.isFinite {
            return QuotaMetricItem(
                label: label,
                remainingPercent: SafeNumerics.clampedPercent(rawPct),
                remainingLabel: nil,
                resetsAt: resetsAt
            )
        }
        if let entitlement = snapshot.entitlement?.value, entitlement.isFinite, entitlement > 0,
           let remaining = snapshot.remaining?.value, remaining.isFinite
        {
            let pct = SafeNumerics.clampedPercent((max(0, remaining) / entitlement) * 100.0)
            return QuotaMetricItem(
                label: label,
                remainingPercent: pct,
                remainingLabel: nil,
                resetsAt: resetsAt
            )
        }
        if snapshot.unlimited == true {
            return QuotaMetricItem(
                label: label,
                remainingPercent: 100.0,
                remainingLabel: nil,
                resetsAt: resetsAt
            )
        }
        return nil
    }

    static func formatCopilotPlan(_ rawPlan: String?) -> String {
        let normalized = rawPlan?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch normalized {
        case "individual", "pro":
            return "Pro"
        case "pro_plus", "individual_pro_plus":
            return "Pro+"
        case "individual_free", "free":
            return "Free"
        case "business":
            return "Business"
        case "enterprise":
            return "Enterprise"
        case "":
            return "Copilot"
        default:
            return normalized
                .replacingOccurrences(of: "_", with: " ")
                .capitalized
        }
    }
}

private struct CopilotUserResponse: Decodable {
    let copilotPlan: String?
    let quotaResetDate: String?
    let quotaResetDateUTC: String?
    let quotaSnapshots: CopilotQuotaSnapshots?

    enum CodingKeys: String, CodingKey {
        case copilotPlan = "copilot_plan"
        case quotaResetDate = "quota_reset_date"
        case quotaResetDateUTC = "quota_reset_date_utc"
        case quotaSnapshots = "quota_snapshots"
    }
}

private struct CopilotQuotaSnapshots: Decodable {
    let premiumInteractions: CopilotQuotaSnapshot?
    let chat: CopilotQuotaSnapshot?
    let completions: CopilotQuotaSnapshot?

    enum CodingKeys: String, CodingKey {
        case premiumInteractions = "premium_interactions"
        case chat
        case completions
    }
}

private struct CopilotQuotaSnapshot: Decodable {
    let entitlement: DirectAPIFlexDouble?
    let remaining: DirectAPIFlexDouble?
    let percentRemaining: DirectAPIFlexDouble?
    let unlimited: Bool?

    enum CodingKeys: String, CodingKey {
        case entitlement
        case remaining
        case percentRemaining = "percent_remaining"
        case unlimited
    }
}
