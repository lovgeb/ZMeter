import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

extension WebSessionQuotaPoller {
    public static func parseOrganizations(from data: Data) -> [ClaudeOrganization] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var seen = Set<String>()
        var organizations: [ClaudeOrganization] = []
        for org in list {
            let uuid = (org["uuid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackID = (org["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedID = (uuid?.isEmpty == false) ? uuid : fallbackID
            guard let id = resolvedID, !id.isEmpty, seen.insert(id).inserted else { continue }
            let name = org["name"] as? String
            let capabilities = (org["capabilities"] as? [String]) ?? []
            organizations.append(ClaudeOrganization(id: id, name: name, capabilities: capabilities))
        }
        return organizations
    }

    public static func selectOrganization(
        from organizations: [ClaudeOrganization],
        preferredID: String?
    ) -> ClaudeOrganization? {
        if let normalized = normalizePreferredOrganizationID(preferredID),
           let preferred = organizations.first(where: { $0.id == normalized })
        {
            return preferred
        }
        if let chatOrg = organizations.first(where: \.isChatCapable) {
            return chatOrg
        }
        if let nonAPIOnly = organizations.first(where: { !$0.isAPIOnly }) {
            return nonAPIOnly
        }
        return organizations.first
    }

    static func fetchClaudeSessionKeyQuotaAsync(
        rawSecret: String,
        preferredOrganizationID: String?,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota {
        guard let cookieHeader = normalizeCookieHeader(raw: rawSecret, providerKey: "claude") else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        let normalizedPreferred = normalizePreferredOrganizationID(preferredOrganizationID)
        let orgID = try await resolveClaudeOrganizationIDAsync(
            cookieHeader: cookieHeader,
            preferredOrganizationID: normalizedPreferred,
            timeout: timeout,
            runner: runner
        )
        let usageResp = try await fetchClaudeUsageResponseAsync(
            orgID: orgID,
            cookieHeader: cookieHeader,
            timeout: timeout,
            runner: runner
        )
        if let fallbackQuota = try await retryClaudeUsageWithFallbackOrgAsync(
            initialResponse: usageResp,
            failedOrgID: orgID,
            preferredOrganizationID: normalizedPreferred,
            cookieHeader: cookieHeader,
            timeout: timeout,
            runner: runner
        ) {
            return fallbackQuota
        }
        if usageResp.statusCode == 401 || usageResp.statusCode == 403 {
            invalidateCachedClaudeOrg(for: cookieHeader)
        }
        try DirectAPIBalancePoller.validateSuccessStatus(usageResp.statusCode, retryAfter: usageResp.retryAfter)
        return try parseClaudeUsageResponse(usageResp.body)
    }

    static func fetchClaudeSessionKeyQuota(
        rawSecret: String,
        preferredOrganizationID: String?,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota {
        guard let cookieHeader = normalizeCookieHeader(raw: rawSecret, providerKey: "claude") else {
            throw DirectAPIBalanceError.authenticationFailed(statusCode: 401)
        }
        let normalizedPreferred = normalizePreferredOrganizationID(preferredOrganizationID)
        let orgID = try resolveClaudeOrganizationID(
            cookieHeader: cookieHeader,
            preferredOrganizationID: normalizedPreferred,
            timeout: timeout,
            runner: runner
        )
        let usageResp = try fetchClaudeUsageResponse(
            orgID: orgID,
            cookieHeader: cookieHeader,
            timeout: timeout,
            runner: runner
        )
        if let fallbackQuota = try retryClaudeUsageWithFallbackOrg(
            initialResponse: usageResp,
            failedOrgID: orgID,
            preferredOrganizationID: normalizedPreferred,
            cookieHeader: cookieHeader,
            timeout: timeout,
            runner: runner
        ) {
            return fallbackQuota
        }
        if usageResp.statusCode == 401 || usageResp.statusCode == 403 {
            invalidateCachedClaudeOrg(for: cookieHeader)
        }
        try DirectAPIBalancePoller.validateSuccessStatus(usageResp.statusCode, retryAfter: usageResp.retryAfter)
        return try parseClaudeUsageResponse(usageResp.body)
    }

    static func resolveClaudeOrganizationsAsync(
        cookieHeader: String,
        forceRefresh: Bool = false,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> [ClaudeOrganization] {
        if !forceRefresh, let cached = cachedClaudeOrganizations(for: cookieHeader) {
            return cached
        }
        guard let orgsURL = URL(string: claudeOrgsURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let req = makeSessionRequest(url: orgsURL, cookieHeader: cookieHeader, timeout: timeout)
        let resp = try await executeRequestAsync(req, runner: runner)
        if resp.statusCode == 401 || resp.statusCode == 403 {
            invalidateCachedClaudeOrg(for: cookieHeader)
        }
        try DirectAPIBalancePoller.validateSuccessStatus(resp.statusCode, retryAfter: resp.retryAfter)
        let organizations = parseOrganizations(from: resp.body)
        guard !organizations.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Claude organizations response missing organization UUID")
        }
        storeCachedClaudeOrganizations(organizations, for: cookieHeader)
        return organizations
    }

    static func resolveClaudeOrganizations(
        cookieHeader: String,
        forceRefresh: Bool = false,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> [ClaudeOrganization] {
        if !forceRefresh, let cached = cachedClaudeOrganizations(for: cookieHeader) {
            return cached
        }
        guard let orgsURL = URL(string: claudeOrgsURLString) else {
            throw DirectAPIBalanceError.invalidURL
        }
        let req = makeSessionRequest(url: orgsURL, cookieHeader: cookieHeader, timeout: timeout)
        let resp = try executeRequest(req, runner: runner)
        if resp.statusCode == 401 || resp.statusCode == 403 {
            invalidateCachedClaudeOrg(for: cookieHeader)
        }
        try DirectAPIBalancePoller.validateSuccessStatus(resp.statusCode, retryAfter: resp.retryAfter)
        let organizations = parseOrganizations(from: resp.body)
        guard !organizations.isEmpty else {
            throw DirectAPIBalanceError.malformedResponse("Claude organizations response missing organization UUID")
        }
        storeCachedClaudeOrganizations(organizations, for: cookieHeader)
        return organizations
    }

    private static func resolveClaudeOrganizationIDAsync(
        cookieHeader: String,
        preferredOrganizationID: String?,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> String {
        let organizations = try await resolveClaudeOrganizationsAsync(
            cookieHeader: cookieHeader,
            timeout: timeout,
            runner: runner
        )
        guard let selected = selectOrganization(from: organizations, preferredID: preferredOrganizationID) else {
            throw DirectAPIBalanceError.malformedResponse("Claude organizations response missing organization UUID")
        }
        return selected.id
    }

    private static func resolveClaudeOrganizationID(
        cookieHeader: String,
        preferredOrganizationID: String?,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> String {
        let organizations = try resolveClaudeOrganizations(
            cookieHeader: cookieHeader,
            timeout: timeout,
            runner: runner
        )
        guard let selected = selectOrganization(from: organizations, preferredID: preferredOrganizationID) else {
            throw DirectAPIBalanceError.malformedResponse("Claude organizations response missing organization UUID")
        }
        return selected.id
    }

    private static func fetchClaudeUsageResponseAsync(
        orgID: String,
        cookieHeader: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> DirectAPIHTTPResponse {
        guard let usageURL = URL(string: "https://claude.ai/api/organizations/\(orgID)/usage") else {
            throw DirectAPIBalanceError.invalidURL
        }
        let usageReq = makeSessionRequest(url: usageURL, cookieHeader: cookieHeader, timeout: timeout)
        return try await executeRequestAsync(usageReq, runner: runner)
    }

    private static func fetchClaudeUsageResponse(
        orgID: String,
        cookieHeader: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> DirectAPIHTTPResponse {
        guard let usageURL = URL(string: "https://claude.ai/api/organizations/\(orgID)/usage") else {
            throw DirectAPIBalanceError.invalidURL
        }
        let usageReq = makeSessionRequest(url: usageURL, cookieHeader: cookieHeader, timeout: timeout)
        return try executeRequest(usageReq, runner: runner)
    }

    private static func retryClaudeUsageWithFallbackOrgAsync(
        initialResponse: DirectAPIHTTPResponse,
        failedOrgID: String,
        preferredOrganizationID: String?,
        cookieHeader: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner
    ) async throws -> ProviderQuota? {
        guard preferredOrganizationID == failedOrgID,
              initialResponse.statusCode == 403 || initialResponse.statusCode == 404 else
        {
            return nil
        }
        invalidateCachedClaudeOrg(for: cookieHeader)
        let refreshed = try await resolveClaudeOrganizationsAsync(
            cookieHeader: cookieHeader,
            forceRefresh: true,
            timeout: timeout,
            runner: runner
        )
        let remaining = refreshed.filter { $0.id != failedOrgID }
        guard let fallback = selectOrganization(from: remaining, preferredID: nil) else {
            return nil
        }
        let fallbackResp = try await fetchClaudeUsageResponseAsync(
            orgID: fallback.id,
            cookieHeader: cookieHeader,
            timeout: timeout,
            runner: runner
        )
        if fallbackResp.statusCode == 401 || fallbackResp.statusCode == 403 {
            invalidateCachedClaudeOrg(for: cookieHeader)
        }
        try DirectAPIBalancePoller.validateSuccessStatus(fallbackResp.statusCode, retryAfter: fallbackResp.retryAfter)
        return try parseClaudeUsageResponse(fallbackResp.body)
    }

    private static func retryClaudeUsageWithFallbackOrg(
        initialResponse: DirectAPIHTTPResponse,
        failedOrgID: String,
        preferredOrganizationID: String?,
        cookieHeader: String,
        timeout: TimeInterval,
        runner: DirectAPIHTTPTransport.ResponseRunner
    ) throws -> ProviderQuota? {
        guard preferredOrganizationID == failedOrgID,
              initialResponse.statusCode == 403 || initialResponse.statusCode == 404 else
        {
            return nil
        }
        invalidateCachedClaudeOrg(for: cookieHeader)
        let refreshed = try resolveClaudeOrganizations(
            cookieHeader: cookieHeader,
            forceRefresh: true,
            timeout: timeout,
            runner: runner
        )
        let remaining = refreshed.filter { $0.id != failedOrgID }
        guard let fallback = selectOrganization(from: remaining, preferredID: nil) else {
            return nil
        }
        let fallbackResp = try fetchClaudeUsageResponse(
            orgID: fallback.id,
            cookieHeader: cookieHeader,
            timeout: timeout,
            runner: runner
        )
        if fallbackResp.statusCode == 401 || fallbackResp.statusCode == 403 {
            invalidateCachedClaudeOrg(for: cookieHeader)
        }
        try DirectAPIBalancePoller.validateSuccessStatus(fallbackResp.statusCode, retryAfter: fallbackResp.retryAfter)
        return try parseClaudeUsageResponse(fallbackResp.body)
    }

    private static func normalizePreferredOrganizationID(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }
}
