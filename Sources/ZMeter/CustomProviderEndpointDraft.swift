import Foundation
import ZMeterCore

enum CustomEndpointAuthHeaderPreset: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case authorizationBearer
    case xAPIKey
    case apiKey
    case custom

    var id: String { rawValue }

    func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .authorizationBearer: "Authorization: Bearer"
        case .xAPIKey: "X-API-Key"
        case .apiKey: "api-key"
        case .custom: L("Custom", chinese: chinese)
        }
    }

    var headerName: String {
        switch self {
        case .authorizationBearer: "Authorization"
        case .xAPIKey: "X-API-Key"
        case .apiKey: "api-key"
        case .custom: "Authorization"
        }
    }

    var headerPrefix: String {
        switch self {
        case .authorizationBearer: "Bearer"
        case .xAPIKey, .apiKey, .custom: ""
        }
    }

    static func matching(headerName: String, headerPrefix: String) -> CustomEndpointAuthHeaderPreset {
        let trimmedName = headerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrefix = headerPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.caseInsensitiveCompare("Authorization") == .orderedSame,
           trimmedPrefix.caseInsensitiveCompare("Bearer") == .orderedSame
        {
            return .authorizationBearer
        }
        if trimmedName.caseInsensitiveCompare("X-API-Key") == .orderedSame, trimmedPrefix.isEmpty {
            return .xAPIKey
        }
        if trimmedName.caseInsensitiveCompare("api-key") == .orderedSame, trimmedPrefix.isEmpty {
            return .apiKey
        }
        return .custom
    }
}

enum CustomEndpointCurrencyOption: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case usd
    case eur
    case gbp
    case cny
    case tokens
    case jsonPath

    var id: String { rawValue }

    func displayTitle(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .usd: "USD"
        case .eur: "EUR"
        case .gbp: "GBP"
        case .cny: "CNY"
        case .tokens: L("Tokens", chinese: chinese)
        case .jsonPath: L("JSON Path", chinese: chinese)
        }
    }

    var currencyCode: String? {
        switch self {
        case .usd: "USD"
        case .eur: "EUR"
        case .gbp: "GBP"
        case .cny: "CNY"
        case .tokens: "TOKENS"
        case .jsonPath: nil
        }
    }

    static func matching(currencyCode: String?, currencyPath: String?) -> CustomEndpointCurrencyOption {
        if let path = currencyPath, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .jsonPath
        }
        switch (currencyCode ?? "USD").trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "EUR": return .eur
        case "GBP": return .gbp
        case "CNY", "RMB": return .cny
        case "TOKENS": return .tokens
        default: return .usd
        }
    }
}

enum CustomProviderEndpointIssue: Equatable, Hashable, Sendable {
    case missingURL
    case invalidURL(requiresLoopbackOptIn: Bool)
    case missingValuePath
    case missingAPIKey
}

struct CustomProviderEndpointReadiness: Equatable, Sendable {
    let issues: [CustomProviderEndpointIssue]
    let hasAnyEndpointInput: Bool

    var hasURLIssue: Bool {
        issues.contains {
            switch $0 {
            case .missingURL, .invalidURL:
                true
            case .missingValuePath, .missingAPIKey:
                false
            }
        }
    }

    var isMissingValuePath: Bool {
        issues.contains(.missingValuePath)
    }

    var isMissingAPIKey: Bool {
        issues.contains(.missingAPIKey)
    }

    var isReadyForPolling: Bool {
        !hasURLIssue && !isMissingValuePath
    }

    var isReadyForLiveProbe: Bool {
        isReadyForPolling && !isMissingAPIKey
    }

    func inlineMessage(chinese: Bool = prefersChinese) -> String? {
        if isReadyForLiveProbe {
            return nil
        }

        if let urlIssue = firstURLIssue, let message = urlIssueMessage(urlIssue, chinese: chinese) {
            return message
        }

        if isMissingValuePath {
            return L("Add at least one JSON value path to enable polling and testing.", chinese: chinese)
        }

        if isMissingAPIKey {
            return L("Add an API key to test this endpoint.", chinese: chinese)
        }

        return nil
    }

    private var firstURLIssue: CustomProviderEndpointIssue? {
        issues.first {
            switch $0 {
            case .missingURL, .invalidURL:
                true
            case .missingValuePath, .missingAPIKey:
                false
            }
        }
    }

    private func urlIssueMessage(_ issue: CustomProviderEndpointIssue, chinese: Bool) -> String? {
        switch issue {
        case .missingURL:
            let key = isMissingValuePath
                ? "Add an Endpoint URL and at least one JSON value path to enable polling and testing."
                : "Add an Endpoint URL to enable polling and testing."
            return L(key, chinese: chinese)
        case let .invalidURL(requiresLoopbackOptIn):
            let key: String = if requiresLoopbackOptIn {
                isMissingValuePath
                    ? "Enable Allow local HTTP and add at least one JSON value path to enable polling and testing."
                    : "Enable Allow local HTTP to use localhost or 127.0.0.1."
            } else {
                isMissingValuePath
                    ? "Enter a valid HTTPS Endpoint URL and at least one JSON value path to enable polling and testing."
                    : "Enter a valid HTTPS Endpoint URL to enable polling and testing."
            }
            return L(key, chinese: chinese)
        case .missingValuePath, .missingAPIKey:
            return nil
        }
    }
}

struct CustomProviderEndpointDraft: Equatable, Sendable {
    var preset: CustomProviderEndpointPreset
    var urlString: String
    var authHeaderPreset: CustomEndpointAuthHeaderPreset
    var customAuthHeaderName: String
    var customAuthHeaderPrefix: String
    var currencyOption: CustomEndpointCurrencyOption
    var currencyPath: String
    var remainingPath: String
    var limitPath: String
    var usedPath: String
    var allowLoopbackHTTP: Bool

    init(from config: CustomProviderEndpointConfig?) {
        guard let config else {
            preset = .custom
            urlString = ""
            authHeaderPreset = .authorizationBearer
            customAuthHeaderName = CustomProviderEndpointConfig.defaultAuthHeaderName
            customAuthHeaderPrefix = CustomProviderEndpointConfig.defaultAuthHeaderPrefix
            currencyOption = .usd
            currencyPath = ""
            remainingPath = ""
            limitPath = ""
            usedPath = ""
            allowLoopbackHTTP = false
            return
        }
        preset = CustomProviderEndpointPreset.matching(for: config)
        urlString = config.urlString
        authHeaderPreset = CustomEndpointAuthHeaderPreset.matching(
            headerName: config.authHeaderName,
            headerPrefix: config.authHeaderPrefix
        )
        customAuthHeaderName = config.authHeaderName
        customAuthHeaderPrefix = config.authHeaderPrefix
        currencyOption = CustomEndpointCurrencyOption.matching(
            currencyCode: config.currencyCode,
            currencyPath: config.currencyPath
        )
        currencyPath = config.currencyPath ?? ""
        remainingPath = config.remainingPath ?? ""
        limitPath = config.limitPath ?? ""
        usedPath = config.usedPath ?? ""
        allowLoopbackHTTP = config.allowLoopbackHTTP
    }

    mutating func applyPreset(_ nextPreset: CustomProviderEndpointPreset) {
        preset = nextPreset
        guard nextPreset != .custom else { return }
        authHeaderPreset = CustomEndpointAuthHeaderPreset.matching(
            headerName: nextPreset.defaultAuthHeaderName,
            headerPrefix: nextPreset.defaultAuthHeaderPrefix
        )
        customAuthHeaderName = nextPreset.defaultAuthHeaderName
        customAuthHeaderPrefix = nextPreset.defaultAuthHeaderPrefix
        currencyOption = .usd
        currencyPath = ""
        remainingPath = nextPreset.defaultRemainingPath
        limitPath = nextPreset.defaultLimitPath
        usedPath = nextPreset.defaultUsedPath
    }

    var resolvedAuthHeaderName: String {
        authHeaderPreset == .custom ? customAuthHeaderName : authHeaderPreset.headerName
    }

    var resolvedAuthHeaderPrefix: String {
        authHeaderPreset == .custom ? customAuthHeaderPrefix : authHeaderPreset.headerPrefix
    }

    var hasURLInput: Bool {
        !urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasAnyValuePath: Bool {
        !remainingPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !limitPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !usedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasAnyEndpointInput: Bool {
        hasURLInput || hasAnyValuePath
    }

    func readiness(hasAPIKey: Bool) -> CustomProviderEndpointReadiness {
        var issues: [CustomProviderEndpointIssue] = []
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedURL.isEmpty {
            issues.append(.missingURL)
        } else {
            let parsedURL = URL(string: trimmedURL)
            if !DirectAPIHTTPTransport.isAllowedRequestURL(parsedURL, allowLoopbackHTTP: allowLoopbackHTTP) {
                let requiresLoopbackOptIn = !allowLoopbackHTTP
                    && DirectAPIHTTPTransport.isAllowedRequestURL(parsedURL, allowLoopbackHTTP: true)
                issues.append(.invalidURL(requiresLoopbackOptIn: requiresLoopbackOptIn))
            }
        }

        if !hasAnyValuePath {
            issues.append(.missingValuePath)
        }

        if !hasAPIKey {
            issues.append(.missingAPIKey)
        }

        return CustomProviderEndpointReadiness(
            issues: issues,
            hasAnyEndpointInput: hasAnyEndpointInput
        )
    }

    func toEndpointConfig() -> CustomProviderEndpointConfig? {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return nil }
        return CustomProviderEndpointConfig(
            urlString: trimmedURL,
            authHeaderName: resolvedAuthHeaderName,
            authHeaderPrefix: resolvedAuthHeaderPrefix,
            remainingPath: remainingPath,
            limitPath: limitPath,
            usedPath: usedPath,
            currencyCode: currencyOption.currencyCode,
            currencyPath: currencyOption == .jsonPath ? currencyPath : nil,
            allowLoopbackHTTP: allowLoopbackHTTP
        )
    }

    var isConfiguredForPolling: Bool {
        readiness(hasAPIKey: true).isReadyForPolling
    }
}
