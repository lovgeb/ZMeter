import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Configuration for a provider's system-browser OAuth 2.0 PKCE flow.
public struct BrowserOAuthProviderConfig: Equatable, Sendable {
    public enum TokenRequestEncoding: Equatable, Sendable {
        case json
        case formURLEncoded
    }

    public let providerKey: String
    public let authorizeURL: URL
    public let tokenURL: URL
    public let clientID: String
    public let scopes: [String]
    public let callbackPath: String
    public let tokenRequestEncoding: TokenRequestEncoding
    public let extraAuthorizeParams: [String: String]

    public init(
        providerKey: String,
        authorizeURL: URL,
        tokenURL: URL,
        clientID: String,
        scopes: [String],
        callbackPath: String = "/callback",
        tokenRequestEncoding: TokenRequestEncoding = .json,
        extraAuthorizeParams: [String: String] = [:]
    ) {
        self.providerKey = providerKey
        self.authorizeURL = authorizeURL
        self.tokenURL = tokenURL
        self.clientID = clientID
        self.scopes = scopes
        self.callbackPath = callbackPath
        self.tokenRequestEncoding = tokenRequestEncoding
        self.extraAuthorizeParams = extraAuthorizeParams
    }

    public static func config(for rawProviderKey: String) -> BrowserOAuthProviderConfig? {
        let key = ProviderCatalog.normalizeProviderKey(rawProviderKey)
        switch key {
        case "claude":
            guard let authURL = URL(string: "https://claude.ai/oauth/authorize"),
                  let tokenURL = URL(string: "https://console.anthropic.com/v1/oauth/token") else { return nil }
            return BrowserOAuthProviderConfig(
                providerKey: "claude",
                authorizeURL: authURL,
                tokenURL: tokenURL,
                clientID: "9d1c250a-e61b-44d9-88ed-5944d1962f5e",
                scopes: ["user:profile", "user:inference"],
                callbackPath: "/callback",
                tokenRequestEncoding: .json
            )
        case "codex":
            guard let authURL = URL(string: "https://auth.openai.com/oauth/authorize"),
                  let tokenURL = URL(string: "https://auth.openai.com/oauth/token") else { return nil }
            return BrowserOAuthProviderConfig(
                providerKey: "codex",
                authorizeURL: authURL,
                tokenURL: tokenURL,
                clientID: "app_EMoamEEZ73f0CkXaXp7hrann",
                scopes: ["openid", "profile", "email", "offline_access"],
                callbackPath: "/auth/callback",
                tokenRequestEncoding: .formURLEncoded
            )
        default:
            return nil
        }
    }
}

/// Active PKCE OAuth authorization session awaiting loopback or manual callback completion.
public struct BrowserOAuthSession: Equatable, Sendable {
    public let providerKey: String
    public let redirectURI: String
    public let state: String
    public let codeVerifier: String
    public let codeChallenge: String
    public let authorizeURL: URL
    public let createdAt: Date
    public let expiresAt: Date

    public init(
        providerKey: String,
        redirectURI: String,
        state: String,
        codeVerifier: String,
        codeChallenge: String,
        authorizeURL: URL,
        createdAt: Date,
        expiresAt: Date
    ) {
        self.providerKey = providerKey
        self.redirectURI = redirectURI
        self.state = state
        self.codeVerifier = codeVerifier
        self.codeChallenge = codeChallenge
        self.authorizeURL = authorizeURL
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        now >= expiresAt
    }
}

/// Parsed authorization code and state from an OAuth redirect callback.
public struct BrowserOAuthCallbackResult: Equatable, Sendable {
    public let code: String
    public let state: String?

    public init(code: String, state: String?) {
        self.code = code
        self.state = state
    }
}

/// Typed errors emitted by the system-browser OAuth PKCE flow.
public enum BrowserOAuthError: Error, Equatable, Sendable {
    case unsupportedProvider
    case invalidCallbackURL
    case stateMismatch
    case sessionExpired
    case providerError(String)
    case tokenExchangeFailed(String)

    public var redactedDescription: String {
        switch self {
        case .unsupportedProvider:
            "Browser OAuth is not supported for this provider"
        case .invalidCallbackURL:
            "Callback URL is missing a valid authorization code"
        case .stateMismatch:
            "OAuth state mismatch — please start sign-in again"
        case .sessionExpired:
            "OAuth sign-in session expired — please start sign-in again"
        case let .providerError(detail):
            ZMeterLogger.redact(detail)
        case let .tokenExchangeFailed(detail):
            ZMeterLogger.redact(detail)
        }
    }
}

extension BrowserOAuthError: LocalizedError {
    public var errorDescription: String? {
        redactedDescription
    }
}

/// PKCE S256 and OAuth authorization URL builder.
public enum BrowserOAuthPKCE {
    public static let defaultSessionTTL: TimeInterval = 600

    public static func generateRandomURLSafeString(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: max(16, byteCount))
        var rng = SystemRandomNumberGenerator()
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0 ... 255, using: &rng)
        }
        return base64URLEncode(Data(bytes))
    }

    public static func s256Challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    public static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func makeSession(
        config: BrowserOAuthProviderConfig,
        loopbackPort: Int,
        state providedState: String? = nil,
        now: Date = Date()
    ) -> BrowserOAuthSession? {
        let verifier = generateRandomURLSafeString(byteCount: 32)
        let challenge = s256Challenge(for: verifier)
        let state = (providedState?.isEmpty == false ? providedState : nil)
            ?? generateRandomURLSafeString(byteCount: 24)
        let path = config.callbackPath.hasPrefix("/") ? config.callbackPath : "/\(config.callbackPath)"
        let redirectURI = "http://127.0.0.1:\(loopbackPort)\(path)"
        guard let url = buildAuthorizeURL(
            config: config,
            redirectURI: redirectURI,
            state: state,
            codeChallenge: challenge
        ) else {
            return nil
        }
        return BrowserOAuthSession(
            providerKey: config.providerKey,
            redirectURI: redirectURI,
            state: state,
            codeVerifier: verifier,
            codeChallenge: challenge,
            authorizeURL: url,
            createdAt: now,
            expiresAt: now.addingTimeInterval(defaultSessionTTL)
        )
    }

    public static func buildAuthorizeURL(
        config: BrowserOAuthProviderConfig,
        redirectURI: String,
        state: String,
        codeChallenge: String
    ) -> URL? {
        guard var components = URLComponents(url: config.authorizeURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: config.scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        for key in config.extraAuthorizeParams.keys.sorted() {
            if let value = config.extraAuthorizeParams[key] {
                items.append(URLQueryItem(name: key, value: value))
            }
        }
        components.queryItems = items
        return components.url
    }
}

/// Parses loopback HTTP targets and manually pasted OAuth callback URLs (including `code#state`).
public enum BrowserOAuthCallbackParser {
    public static func parse(
        rawInput: String,
        expectedState: String
    ) -> Result<BrowserOAuthCallbackResult, BrowserOAuthError> {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.invalidCallbackURL)
        }
        if let shorthand = parseCodeHashState(trimmed, expectedState: expectedState) {
            return shorthand
        }
        guard let components = parseURLComponents(from: trimmed) else {
            return .failure(.invalidCallbackURL)
        }
        let queryPairs = extractQueryDictionary(from: components)
        if let errorCode = queryPairs["error"], !errorCode.isEmpty {
            let description = queryPairs["error_description"] ?? errorCode
            return .failure(.providerError(description))
        }
        guard let rawCode = queryPairs["code"], !rawCode.isEmpty else {
            return .failure(.invalidCallbackURL)
        }
        let returnedState = queryPairs["state"]
        if !expectedState.isEmpty {
            guard let returnedState, returnedState == expectedState else {
                return .failure(.stateMismatch)
            }
        }
        ZMeterLogger.registerSensitiveValue(rawCode, forKey: "oauth.transient.code")
        return .success(BrowserOAuthCallbackResult(code: rawCode, state: returnedState))
    }

    private static func parseCodeHashState(
        _ trimmed: String,
        expectedState: String
    ) -> Result<BrowserOAuthCallbackResult, BrowserOAuthError>? {
        guard !trimmed.contains("://"),
              !trimmed.hasPrefix("/"),
              !trimmed.contains("?"),
              let hashIndex = trimmed.firstIndex(of: "#") else { return nil }
        let code = String(trimmed[..<hashIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        let state = String(trimmed[trimmed.index(after: hashIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return .failure(.invalidCallbackURL) }
        if !expectedState.isEmpty, state != expectedState {
            return .failure(.stateMismatch)
        }
        ZMeterLogger.registerSensitiveValue(code, forKey: "oauth.transient.code")
        return .success(BrowserOAuthCallbackResult(code: code, state: state.isEmpty ? nil : state))
    }

    private static func parseURLComponents(from trimmed: String) -> URLComponents? {
        if trimmed.contains("://") {
            return URLComponents(string: trimmed)
        }
        if trimmed.hasPrefix("/") {
            return URLComponents(string: "http://127.0.0.1\(trimmed)")
        }
        if trimmed.hasPrefix("?") {
            return URLComponents(string: "http://127.0.0.1/callback\(trimmed)")
        }
        if trimmed.contains("code=") || trimmed.contains("error=") {
            return URLComponents(string: "http://127.0.0.1/callback?\(trimmed)")
        }
        return nil
    }

    private static func extractQueryDictionary(from components: URLComponents) -> [String: String] {
        var result: [String: String] = [:]
        for item in components.percentEncodedQueryItems ?? [] {
            if let value = item.value {
                result[decodeFormQueryValue(item.name)] = decodeFormQueryValue(value)
            }
        }
        if result["code"] == nil, let fragment = components.fragment, fragment.contains("="),
           let fragComponents = URLComponents(string: "http://127.0.0.1/?\(fragment)")
        {
            for item in fragComponents.percentEncodedQueryItems ?? [] {
                let name = decodeFormQueryValue(item.name)
                if let value = item.value, result[name] == nil {
                    result[name] = decodeFormQueryValue(value)
                }
            }
        }
        return result
    }

    private static func decodeFormQueryValue(_ rawValue: String) -> String {
        let withSpaces = rawValue.replacingOccurrences(of: "+", with: " ")
        return withSpaces.removingPercentEncoding ?? withSpaces
    }
}
