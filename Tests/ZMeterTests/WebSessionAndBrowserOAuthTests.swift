import Foundation
import Security
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class InMemoryWebSessionKeychain: APIKeyStoring {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func readKey(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        lock.lock()
        storage[account] = value
        lock.unlock()
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        lock.lock()
        storage.removeValue(forKey: account)
        lock.unlock()
        return true
    }
}

final class CapturedRequestsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [URLRequest] = []

    func append(_ request: URLRequest) {
        lock.lock()
        items.append(request)
        lock.unlock()
    }

    func snapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

final class WebSessionAndBrowserOAuthTests: XCTestCase {
    override func tearDown() {
        WebSessionQuotaPoller.clearOrganizationCache()
        super.tearDown()
    }

    func testScopedKeychainAccountsAndDeviceOnlyAccessibility() throws {
        XCTAssertEqual(KeychainStore.providerSessionAccount(for: "claude"), "provider.claude.session-key")
        XCTAssertEqual(KeychainStore.providerOAuthAccount(for: "claude"), "provider.claude.oauth-token")
        XCTAssertEqual(KeychainStore.providerSessionAccount(for: "codex"), "provider.codex.session-key")
        XCTAssertEqual(KeychainStore.providerOAuthAccount(for: "codex"), "provider.codex.oauth-token")

        var capturedAdd: [String: Any]?
        let ops = KeychainStore.Operations(
            copyMatching: { _ in (errSecItemNotFound, nil) },
            update: { _, _ in errSecItemNotFound },
            add: { query in
                capturedAdd = query
                return errSecSuccess
            },
            delete: { _ in errSecSuccess }
        )
        let store = KeychainStore(service: KeychainStore.defaultService, operations: ops)
        let payload = OAuthTokenPayload(
            accessToken: "oauth-access-token-12345",
            refreshToken: "oauth-refresh-token-67890",
            expiresAt: Date(timeIntervalSince1970: 1_900_000_000),
            scope: "user:profile user:inference"
        )
        XCTAssertTrue(store.saveOAuthToken(payload, forProvider: "claude"))
        XCTAssertEqual(capturedAdd?[kSecAttrService as String] as? String, KeychainStore.defaultService)
        XCTAssertEqual(capturedAdd?[kSecAttrAccount as String] as? String, "provider.claude.oauth-token")
        XCTAssertEqual(
            capturedAdd?[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        )

        let rawData = try XCTUnwrap(capturedAdd?[kSecValueData as String] as? Data)
        let rawString = try XCTUnwrap(String(bytes: rawData, encoding: .utf8))
        let decoded = try XCTUnwrap(OAuthTokenPayload.decode(from: rawString))
        XCTAssertEqual(decoded.accessToken, payload.accessToken)
        XCTAssertEqual(decoded.refreshToken, payload.refreshToken)
        XCTAssertEqual(decoded.scope, payload.scope)
    }

    func testCredentialPrecedenceAndTokscaleEnvironmentIsolation() {
        let keychain = InMemoryWebSessionKeychain()
        let missing = URL(filePath: "/tmp/nonexistent-zmeter-config.json")
        let env = ["ANTHROPIC_API_KEY": "sk-ant-env-key-123456"]

        let envOnly = ProviderCredentialRegistry.resolveCredential(
            for: "claude", keychain: keychain, environment: env, localConfigURL: missing
        )
        XCTAssertEqual(envOnly.source, .environment)

        XCTAssertTrue(keychain.saveSessionKey("sk-ant-sid01-session-secret", forProvider: "claude"))
        let envWinsOverSession = ProviderCredentialRegistry.resolveCredential(
            for: "claude", keychain: keychain, environment: env, localConfigURL: missing
        )
        XCTAssertEqual(envWinsOverSession.source, .environment)
        XCTAssertEqual(envWinsOverSession.key, "sk-ant-env-key-123456")

        let session = ProviderCredentialRegistry.resolveCredential(
            for: "claude", keychain: keychain, environment: [:], localConfigURL: missing
        )
        XCTAssertEqual(session.source, .sessionKey)
        XCTAssertEqual(session.key, "sk-ant-sid01-session-secret")
        XCTAssertTrue(ProviderCredentialRegistry.resolvedEnvironment(
            for: "claude", keychain: keychain, environment: [:], localConfigURL: missing
        ).environment.isEmpty)

        let oauth = OAuthTokenPayload(accessToken: "oauth-access-live-99999", refreshToken: "oauth-refresh-99999")
        XCTAssertTrue(keychain.saveOAuthToken(oauth, forProvider: "claude"))
        let oauthRes = ProviderCredentialRegistry.resolveCredential(
            for: "claude", keychain: keychain, environment: [:], localConfigURL: missing
        )
        XCTAssertEqual(oauthRes.source, .oauthToken)
        XCTAssertEqual(oauthRes.key, "oauth-access-live-99999")
        XCTAssertTrue(ProviderCredentialRegistry.resolvedEnvironment(
            for: "claude", keychain: keychain, environment: [:], localConfigURL: missing
        ).environment.isEmpty)

        XCTAssertTrue(keychain.saveKey("sk-ant-api-key-top", account: KeychainStore.providerAccount(for: "claude")))
        let apiRes = ProviderCredentialRegistry.resolvedEnvironment(
            for: "claude", keychain: keychain, environment: [:], localConfigURL: missing
        )
        XCTAssertEqual(apiRes.source, .keychain)
        XCTAssertEqual(apiRes.environment["ANTHROPIC_API_KEY"], "sk-ant-api-key-top")
    }

    func testOAuthPKCECallbackParsingAndTokenExchange() throws {
        let config = try XCTUnwrap(BrowserOAuthProviderConfig.config(for: "claude"))
        let session = try XCTUnwrap(BrowserOAuthPKCE.makeSession(config: config, loopbackPort: 43210))
        XCTAssertEqual(session.redirectURI, "http://127.0.0.1:43210/callback")
        XCTAssertEqual(BrowserOAuthPKCE.s256Challenge(for: session.codeVerifier), session.codeChallenge)
        XCTAssertTrue(session.authorizeURL.absoluteString.contains("code_challenge_method=S256"))
        XCTAssertFalse(session.authorizeURL.absoluteString.contains("code=true"))

        let loopback = BrowserOAuthCallbackParser.parse(
            rawInput: "/callback?code=auth-code-111&state=\(session.state)", expectedState: session.state
        )
        XCTAssertEqual(try loopback.get().code, "auth-code-111")

        let manualURL = BrowserOAuthCallbackParser.parse(
            rawInput: "http://127.0.0.1:43210/callback?code=auth-code-222&state=\(session.state)",
            expectedState: session.state
        )
        XCTAssertEqual(try manualURL.get().code, "auth-code-222")

        let hashPaste = BrowserOAuthCallbackParser.parse(
            rawInput: "auth-code-333#\(session.state)", expectedState: session.state
        )
        XCTAssertEqual(try hashPaste.get().code, "auth-code-333")

        let mismatch = BrowserOAuthCallbackParser.parse(
            rawInput: "/callback?code=auth-code-111&state=wrong-state", expectedState: session.state
        )
        XCTAssertEqual(mismatch, .failure(.stateMismatch))

        let providerErr = BrowserOAuthCallbackParser.parse(
            rawInput: "/callback?error=access_denied&error_description=User+cancelled",
            expectedState: session.state
        )
        XCTAssertEqual(providerErr, .failure(.providerError("User cancelled")))

        let tokenJSON = #"{"access_token":"tok-access-xyz","refresh_token":"tok-refresh-xyz","expires_in":3600}"#
        let payload = try BrowserOAuthTokenExchanger.exchangeCode(
            "auth-code-111", config: config, session: session,
            runner: { _ in DirectAPIHTTPResponse(statusCode: 200, body: Data(tokenJSON.utf8)) }
        )
        XCTAssertEqual(payload.accessToken, "tok-access-xyz")
        XCTAssertEqual(payload.refreshToken, "tok-refresh-xyz")
        XCTAssertNotNil(payload.expiresAt)
    }

    @MainActor
    func testLogRedactionAndExpiredSessionNoticeNeverLeakSecrets() {
        let sessionSecret = "sk-ant-sid01-supersecret98765"
        let oauthAccess = "oauth_live_access_secret_54321"
        let oauthRefresh = "oauth_live_refresh_secret_11111"

        let keychain = InMemoryWebSessionKeychain()
        XCTAssertTrue(keychain.saveSessionKey(sessionSecret, forProvider: "claude"))
        XCTAssertTrue(keychain.saveOAuthToken(
            OAuthTokenPayload(accessToken: oauthAccess, refreshToken: oauthRefresh),
            forProvider: "codex"
        ))

        let rawLog = """
        Cookie: sessionKey=\(sessionSecret); other=1
        Authorization: Bearer \(oauthAccess)
        refresh=\(oauthRefresh)
        """
        let redacted = ZMeterLogger.redact(rawLog)
        XCTAssertFalse(redacted.contains(sessionSecret))
        XCTAssertFalse(redacted.contains(oauthAccess))
        XCTAssertFalse(redacted.contains(oauthRefresh))
        XCTAssertTrue(redacted.contains("[REDACTED]"))

        let sessionNotice = Store.conciseProviderConnectionErrorMessage(
            from: ProviderConnectionTestError.authenticationFailed(statusCode: 401),
            apiKeySource: .sessionKey,
            chinese: false
        )
        XCTAssertEqual(sessionNotice, "Session expired or invalid — paste a fresh session key")
        XCTAssertFalse(sessionNotice.contains(sessionSecret))

        let oauthNotice = Store.conciseProviderConnectionErrorMessage(
            from: ProviderConnectionTestError.authenticationFailed(statusCode: 403),
            apiKeySource: .oauthToken,
            chinese: false
        )
        XCTAssertEqual(oauthNotice, "Browser OAuth session expired — sign in again")
        XCTAssertFalse(oauthNotice.contains(oauthAccess))
    }

    func testOAuthLoopbackCallbackValidationAndTimeoutAlignment() {
        XCTAssertEqual(OAuthLoopbackListener.defaultListenerTimeoutSeconds, BrowserOAuthPKCE.defaultSessionTTL)

        let wrongPath = OAuthLoopbackListener.evaluateCallbackTarget(
            "/callback?code=abc&state=valid-state",
            expectedPath: "/auth/callback",
            expectedState: "valid-state"
        )
        if case let .reject(statusLine, _, _) = wrongPath {
            XCTAssertEqual(statusLine, "404 Not Found")
        } else {
            XCTFail("Expected 404 reject for mismatched callback path")
        }

        let badState = OAuthLoopbackListener.evaluateCallbackTarget(
            "/auth/callback?code=abc&state=spoofed",
            expectedPath: "/auth/callback",
            expectedState: "valid-state"
        )
        if case let .reject(statusLine, _, _) = badState {
            XCTAssertEqual(statusLine, "400 Bad Request")
        } else {
            XCTFail("Expected 400 reject for mismatched state")
        }

        let missingCode = OAuthLoopbackListener.evaluateCallbackTarget(
            "/auth/callback?state=valid-state",
            expectedPath: "/auth/callback",
            expectedState: "valid-state"
        )
        if case let .reject(statusLine, _, _) = missingCode {
            XCTAssertEqual(statusLine, "400 Bad Request")
        } else {
            XCTFail("Expected 400 reject when code is missing")
        }

        let validSuccess = OAuthLoopbackListener.evaluateCallbackTarget(
            "/auth/callback?code=auth-123&state=valid-state",
            expectedPath: "/auth/callback",
            expectedState: "valid-state"
        )
        XCTAssertEqual(validSuccess, .acceptSuccess(target: "/auth/callback?code=auth-123&state=valid-state"))

        let validError = OAuthLoopbackListener.evaluateCallbackTarget(
            "/auth/callback?error=access_denied&state=valid-state",
            expectedPath: "/auth/callback",
            expectedState: "valid-state"
        )
        if case let .acceptError(target, statusLine, _, _) = validError {
            XCTAssertEqual(target, "/auth/callback?error=access_denied&state=valid-state")
            XCTAssertEqual(statusLine, "400 Bad Request")
        } else {
            XCTFail("Expected acceptError when provider error includes matching state")
        }
    }
}

extension WebSessionAndBrowserOAuthTests {
    func testOAuthTokenAndRefreshRequestEncodings() throws {
        let jsonConfig = try XCTUnwrap(BrowserOAuthProviderConfig.config(for: "claude"))
        let formConfig = try XCTUnwrap(BrowserOAuthProviderConfig.config(for: "codex"))
        let jsonSession = try XCTUnwrap(BrowserOAuthPKCE.makeSession(config: jsonConfig, loopbackPort: 43211))
        let formSession = try XCTUnwrap(BrowserOAuthPKCE.makeSession(config: formConfig, loopbackPort: 43212))

        let jsonTokenReq = try BrowserOAuthTokenExchanger.makeTokenRequest(
            config: jsonConfig, code: "code-json", session: jsonSession, timeout: 7
        )
        XCTAssertEqual(jsonTokenReq.httpMethod, "POST")
        XCTAssertEqual(jsonTokenReq.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(jsonTokenReq.timeoutInterval, 7)
        XCTAssertEqual(jsonTokenReq.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(jsonTokenReq.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let jsonTokenBody = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(jsonTokenReq.httpBody)) as? [String: String]
        )
        XCTAssertEqual(jsonTokenBody["grant_type"], "authorization_code")
        XCTAssertEqual(jsonTokenBody["code"], "code-json")
        XCTAssertEqual(jsonTokenBody["state"], jsonSession.state)

        let formTokenReq = try BrowserOAuthTokenExchanger.makeTokenRequest(
            config: formConfig, code: "code-form", session: formSession
        )
        XCTAssertEqual(formTokenReq.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        let formTokenData = try XCTUnwrap(formTokenReq.httpBody)
        let formTokenBody = try XCTUnwrap(String(bytes: formTokenData, encoding: .utf8))
        XCTAssertTrue(formTokenBody.contains("grant_type=authorization_code"))
        XCTAssertTrue(formTokenBody.contains("code=code-form"))
        XCTAssertFalse(formTokenBody.contains("state="))

        let jsonRefreshReq = try BrowserOAuthTokenExchanger.makeRefreshRequest(
            config: jsonConfig, refreshToken: "ref-json", timeout: 8
        )
        XCTAssertEqual(jsonRefreshReq.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let jsonRefreshBody = try XCTUnwrap(
            JSONSerialization.jsonObject(with: XCTUnwrap(jsonRefreshReq.httpBody)) as? [String: String]
        )
        XCTAssertEqual(jsonRefreshBody["grant_type"], "refresh_token")
        XCTAssertEqual(jsonRefreshBody["refresh_token"], "ref-json")
        XCTAssertEqual(jsonRefreshBody["client_id"], jsonConfig.clientID)

        let formRefreshReq = try BrowserOAuthTokenExchanger.makeRefreshRequest(
            config: formConfig, refreshToken: "ref-form"
        )
        XCTAssertEqual(formRefreshReq.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        let formRefreshData = try XCTUnwrap(formRefreshReq.httpBody)
        let formRefreshBody = try XCTUnwrap(String(bytes: formRefreshData, encoding: .utf8))
        XCTAssertTrue(formRefreshBody.contains("grant_type=refresh_token"))
        XCTAssertTrue(formRefreshBody.contains("refresh_token=ref-form"))
    }

    func testOAuthExchangeAndRefreshHTTPErrorPrefixes() throws {
        let config = try XCTUnwrap(BrowserOAuthProviderConfig.config(for: "claude"))
        let session = try XCTUnwrap(BrowserOAuthPKCE.makeSession(config: config, loopbackPort: 43213))

        XCTAssertThrowsError(
            try BrowserOAuthTokenExchanger.exchangeCode(
                "transient-code-secret-12345", config: config, session: session,
                runner: { _ in DirectAPIHTTPResponse(statusCode: 400, body: Data()) }
            )
        ) { error in
            XCTAssertEqual(error as? BrowserOAuthError, .tokenExchangeFailed("Token exchange failed (HTTP 400)"))
        }

        XCTAssertThrowsError(
            try BrowserOAuthTokenExchanger.refreshToken(
                "refresh-secret-67890", config: config,
                runner: { _ in DirectAPIHTTPResponse(statusCode: 502, body: Data()) }
            )
        ) { error in
            XCTAssertEqual(error as? BrowserOAuthError, .tokenExchangeFailed("Token refresh failed (HTTP 502)"))
        }
    }

    func testOAuthExchangeAndRefreshRedactionAndRefreshPreservation() throws {
        let config = try XCTUnwrap(BrowserOAuthProviderConfig.config(for: "claude"))
        let session = try XCTUnwrap(BrowserOAuthPKCE.makeSession(config: config, loopbackPort: 43214))

        let transientCode = "oauth-code-secret-xyz98765"
        XCTAssertThrowsError(
            try BrowserOAuthTokenExchanger.exchangeCode(
                transientCode, config: config, session: session,
                runner: { _ in throw DirectAPIBalanceError.networkError("Leak \(transientCode)") }
            )
        ) { error in
            let message = (error as? BrowserOAuthError)?.redactedDescription ?? ""
            XCTAssertFalse(message.contains(transientCode))
            XCTAssertTrue(message.contains("[REDACTED]"))
        }

        let originalRefresh = "oauth-refresh-secret-abc54321"
        XCTAssertThrowsError(
            try BrowserOAuthTokenExchanger.refreshToken(
                originalRefresh, config: config,
                runner: { _ in throw DirectAPIBalanceError.networkError("Leak \(originalRefresh)") }
            )
        ) { error in
            let message = (error as? BrowserOAuthError)?.redactedDescription ?? ""
            XCTAssertFalse(message.contains(originalRefresh))
            XCTAssertTrue(message.contains("[REDACTED]"))
        }

        let noRefreshJSON = #"{"access_token":"new-access-tok","expires_in":1800}"#
        let preserved = try BrowserOAuthTokenExchanger.refreshToken(
            originalRefresh, config: config,
            runner: { _ in DirectAPIHTTPResponse(statusCode: 200, body: Data(noRefreshJSON.utf8)) }
        )
        XCTAssertEqual(preserved.accessToken, "new-access-tok")
        XCTAssertEqual(preserved.refreshToken, originalRefresh)
    }
}
