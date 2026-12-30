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
        let session = ProviderCredentialRegistry.resolveCredential(
            for: "claude", keychain: keychain, environment: env, localConfigURL: missing
        )
        XCTAssertEqual(session.source, .sessionKey)
        XCTAssertEqual(session.key, "sk-ant-sid01-session-secret")
        XCTAssertTrue(ProviderCredentialRegistry.resolvedEnvironment(
            for: "claude", keychain: keychain, environment: env, localConfigURL: missing
        ).environment.isEmpty)

        let oauth = OAuthTokenPayload(accessToken: "oauth-access-live-99999", refreshToken: "oauth-refresh-99999")
        XCTAssertTrue(keychain.saveOAuthToken(oauth, forProvider: "claude"))
        let oauthRes = ProviderCredentialRegistry.resolveCredential(
            for: "claude", keychain: keychain, environment: env, localConfigURL: missing
        )
        XCTAssertEqual(oauthRes.source, .oauthToken)
        XCTAssertEqual(oauthRes.key, "oauth-access-live-99999")
        XCTAssertTrue(ProviderCredentialRegistry.resolvedEnvironment(
            for: "claude", keychain: keychain, environment: env, localConfigURL: missing
        ).environment.isEmpty)

        XCTAssertTrue(keychain.saveKey("sk-ant-api-key-top", account: KeychainStore.providerAccount(for: "claude")))
        let apiRes = ProviderCredentialRegistry.resolvedEnvironment(
            for: "claude", keychain: keychain, environment: env, localConfigURL: missing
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
