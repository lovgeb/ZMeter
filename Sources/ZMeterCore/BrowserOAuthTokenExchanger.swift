import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Exchanges OAuth authorization codes for `OAuthTokenPayload` using ephemeral no-cookie transport.
public enum BrowserOAuthTokenExchanger {
    public static func makeTokenRequest(
        config: BrowserOAuthProviderConfig,
        code: String,
        session: BrowserOAuthSession,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout
    ) throws -> URLRequest {
        var params: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "client_id": config.clientID,
            "redirect_uri": session.redirectURI,
            "code_verifier": session.codeVerifier
        ]
        if config.tokenRequestEncoding == .json {
            params["state"] = session.state
        }
        return try makePostRequest(config: config, params: params, timeout: timeout)
    }

    public static func exchangeCodeAsync(
        _ code: String,
        config: BrowserOAuthProviderConfig,
        session: BrowserOAuthSession,
        now: Date = Date(),
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async throws -> OAuthTokenPayload {
        ZMeterLogger.registerSensitiveValue(code, forKey: "oauth.transient.code")
        let request = try makeTokenRequest(config: config, code: code, session: session)
        let body = try await performTokenRequestAsync(
            request,
            runner: runner,
            failurePrefix: "Token exchange failed"
        )
        return try parseTokenResponse(body, providerKey: config.providerKey, now: now)
    }

    public static func exchangeCode(
        _ code: String,
        config: BrowserOAuthProviderConfig,
        session: BrowserOAuthSession,
        now: Date = Date(),
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil
    ) throws -> OAuthTokenPayload {
        ZMeterLogger.registerSensitiveValue(code, forKey: "oauth.transient.code")
        let request = try makeTokenRequest(config: config, code: code, session: session)
        let body = try performTokenRequest(
            request,
            runner: runner,
            failurePrefix: "Token exchange failed"
        )
        return try parseTokenResponse(body, providerKey: config.providerKey, now: now)
    }

    public static func makeRefreshRequest(
        config: BrowserOAuthProviderConfig,
        refreshToken: String,
        timeout: TimeInterval = DirectAPIHTTPTransport.defaultTimeout
    ) throws -> URLRequest {
        let params: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": config.clientID
        ]
        return try makePostRequest(config: config, params: params, timeout: timeout)
    }

    public static func refreshTokenAsync(
        _ refreshToken: String,
        config: BrowserOAuthProviderConfig,
        now: Date = Date(),
        runner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) async throws -> OAuthTokenPayload {
        let accountPrefix = KeychainStore.providerOAuthAccount(for: config.providerKey)
        ZMeterLogger.registerSensitiveValue(refreshToken, forKey: "\(accountPrefix).refresh")
        let request = try makeRefreshRequest(config: config, refreshToken: refreshToken)
        let body = try await performTokenRequestAsync(
            request,
            runner: runner,
            failurePrefix: "Token refresh failed"
        )
        return try finalizeRefreshedToken(
            body,
            refreshToken: refreshToken,
            providerKey: config.providerKey,
            accountPrefix: accountPrefix,
            now: now
        )
    }

    public static func refreshToken(
        _ refreshToken: String,
        config: BrowserOAuthProviderConfig,
        now: Date = Date(),
        runner: DirectAPIHTTPTransport.ResponseRunner? = nil
    ) throws -> OAuthTokenPayload {
        let accountPrefix = KeychainStore.providerOAuthAccount(for: config.providerKey)
        ZMeterLogger.registerSensitiveValue(refreshToken, forKey: "\(accountPrefix).refresh")
        let request = try makeRefreshRequest(config: config, refreshToken: refreshToken)
        let body = try performTokenRequest(
            request,
            runner: runner,
            failurePrefix: "Token refresh failed"
        )
        return try finalizeRefreshedToken(
            body,
            refreshToken: refreshToken,
            providerKey: config.providerKey,
            accountPrefix: accountPrefix,
            now: now
        )
    }

    public static func parseTokenResponse(
        _ data: Data,
        providerKey: String,
        now: Date = Date()
    ) throws -> OAuthTokenPayload {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BrowserOAuthError.tokenExchangeFailed("OAuth token response missing access_token")
        }
        let rawToken = (json["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawToken.isEmpty else {
            throw BrowserOAuthError.tokenExchangeFailed("OAuth token response missing access_token")
        }
        let refreshToken = json["refresh_token"] as? String
        let tokenType = (json["token_type"] as? String) ?? "Bearer"
        let scope = json["scope"] as? String
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue
        let expiresAt = expiresIn.flatMap { $0 > 0 ? now.addingTimeInterval($0) : nil }
        let orgDict = json["organization"] as? [String: Any]
        let orgID = (orgDict?["uuid"] as? String) ?? (json["organization_id"] as? String)
        let payload = OAuthTokenPayload(
            accessToken: rawToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            tokenType: tokenType,
            scope: scope,
            organizationID: orgID
        )
        let accountPrefix = KeychainStore.providerOAuthAccount(for: providerKey)
        payload.registerSensitiveValues(accountPrefix: accountPrefix)
        return payload
    }

    private static func makePostRequest(
        config: BrowserOAuthProviderConfig,
        params: [String: String],
        timeout: TimeInterval
    ) throws -> URLRequest {
        var request = URLRequest(
            url: config.tokenURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if config.tokenRequestEncoding == .json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: params, options: [.sortedKeys])
        } else {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = encodeFormBody(params)
        }
        return request
    }

    private static func finalizeRefreshedToken(
        _ body: Data,
        refreshToken: String,
        providerKey: String,
        accountPrefix: String,
        now: Date
    ) throws -> OAuthTokenPayload {
        let parsed = try parseTokenResponse(body, providerKey: providerKey, now: now)
        if parsed.refreshToken != nil {
            return parsed
        }
        let preserved = OAuthTokenPayload(
            accessToken: parsed.accessToken,
            refreshToken: refreshToken,
            expiresAt: parsed.expiresAt,
            tokenType: parsed.tokenType,
            scope: parsed.scope,
            organizationID: parsed.organizationID
        )
        preserved.registerSensitiveValues(accountPrefix: accountPrefix)
        return preserved
    }

    private static func performTokenRequestAsync(
        _ request: URLRequest,
        runner: DirectAPIHTTPTransport.AsyncResponseRunner?,
        failurePrefix: String
    ) async throws -> Data {
        let execute: DirectAPIHTTPTransport.AsyncResponseRunner = runner ?? { req in
            try await DirectAPIHTTPTransport.performRequestAsync(req)
        }
        let response: DirectAPIHTTPResponse
        do {
            response = try await execute(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let mapped = DirectAPIHTTPTransport.mapTransportError(error)
            throw BrowserOAuthError.tokenExchangeFailed(mapped.redactedDescription)
        }
        guard (200 ... 299).contains(response.statusCode) else {
            throw BrowserOAuthError.tokenExchangeFailed("\(failurePrefix) (HTTP \(response.statusCode))")
        }
        return response.body
    }

    private static func performTokenRequest(
        _ request: URLRequest,
        runner: DirectAPIHTTPTransport.ResponseRunner?,
        failurePrefix: String
    ) throws -> Data {
        let execute: DirectAPIHTTPTransport.ResponseRunner = runner ?? { req in
            try DirectAPIHTTPTransport.performRequest(req)
        }
        let response: DirectAPIHTTPResponse
        do {
            response = try execute(request)
        } catch {
            let mapped = DirectAPIHTTPTransport.mapTransportError(error)
            throw BrowserOAuthError.tokenExchangeFailed(mapped.redactedDescription)
        }
        guard (200 ... 299).contains(response.statusCode) else {
            throw BrowserOAuthError.tokenExchangeFailed("\(failurePrefix) (HTTP \(response.statusCode))")
        }
        return response.body
    }

    private static func encodeFormBody(_ params: [String: String]) -> Data {
        var components = URLComponents()
        components.queryItems = params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
        let query = components.percentEncodedQuery ?? ""
        return Data(query.utf8)
    }
}
