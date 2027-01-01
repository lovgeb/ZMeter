import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#else
    import CFNetwork
#endif

/// Supported application-level proxy URL schemes.
public enum NetworkProxyScheme: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case http
    case https
    case socks5
}

/// Validated, normalized network proxy endpoint (`scheme://host:port`).
public struct NetworkProxyEndpoint: Equatable, Hashable, Sendable {
    public let scheme: NetworkProxyScheme
    public let host: String
    public let port: Int

    public init(scheme: NetworkProxyScheme, host: String, port: Int) {
        self.scheme = scheme
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        self.port = port
    }

    public var normalizedURLString: String {
        let formattedHost = host.contains(":") ? "[\(host)]" : host
        return "\(scheme.rawValue)://\(formattedHost):\(port)"
    }
}

/// Validation errors surfaced when parsing a user-supplied network proxy URL.
public enum NetworkProxyValidationError: Error, Equatable, Sendable {
    case unsupportedScheme
    case credentialsNotAllowed
    case missingHost
    case missingOrInvalidPort
    case invalidFormat

    public func localizedDescription(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .unsupportedScheme:
            L("Proxy URL must start with http://, https://, or socks5://.", chinese: chinese)
        case .credentialsNotAllowed:
            L("Proxy URL must not include embedded credentials (user:pass@).", chinese: chinese)
        case .missingHost:
            L("Proxy URL must include a host name or IP address.", chinese: chinese)
        case .missingOrInvalidPort:
            L("Proxy URL must include a port between 1 and 65535.", chinese: chinese)
        case .invalidFormat:
            L("Enter a proxy URL in the format scheme://host:port.", chinese: chinese)
        }
    }
}

extension NetworkProxyValidationError: LocalizedError {
    public var errorDescription: String? {
        localizedDescription(chinese: prefersChinese)
    }
}

/// Proxy routing policy applied to a hardened `URLSessionConfiguration`.
public enum BoundedHTTPProxyPolicy: Equatable, Sendable {
    /// Applies the active user-configured remote proxy (with automatic local bypass), or system defaults when unset.
    case activeRemote
    /// Applies a specific validated proxy endpoint (or system defaults when `nil`).
    case explicit(NetworkProxyEndpoint?)
    /// Explicitly disables all proxies (`connectionProxyDictionary = [:]`) so loopback probes always connect directly.
    case directLoopback
}

/// Parses, validates, stores, and applies ZMeter's machine-local network proxy configuration.
public enum NetworkProxyConfiguration {
    public static let minPort = 1
    public static let maxPort = 65535

    /// Loopback, link-local, and local-network hosts that automatically bypass the app proxy.
    public static let localBypassList: [String] = [
        "localhost",
        "127.0.0.0/8",
        "::1",
        "169.254.0.0/16",
        "fe80::/10",
        "*.local"
    ]

    private static let lock = NSLock()
    private static var activeEndpoint: NetworkProxyEndpoint?
    private static var activeGeneration: UInt64 = 0

    /// Current active validated proxy endpoint, or `nil` when using default macOS networking.
    public static var activeProxy: NetworkProxyEndpoint? {
        lock.lock()
        defer { lock.unlock() }
        return activeEndpoint
    }

    /// Current active normalized proxy URL string, or `nil` when unset.
    public static var activeProxyURL: String? {
        activeProxy?.normalizedURLString
    }

    /// Monotonically increasing counter incremented whenever the active proxy changes.
    public static var generation: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return activeGeneration
    }

    /// Updates the process-wide active proxy endpoint from a raw or normalized URL string.
    /// Invalid or empty inputs clear the active proxy.
    @discardableResult
    public static func setActiveProxyURL(_ rawValue: String?) -> NetworkProxyEndpoint? {
        let next: NetworkProxyEndpoint? = switch parse(rawValue) {
        case let .success(endpoint):
            endpoint
        case .failure:
            nil
        }
        return setActiveProxy(next)
    }

    /// Updates the process-wide active proxy endpoint directly.
    @discardableResult
    public static func setActiveProxy(_ endpoint: NetworkProxyEndpoint?) -> NetworkProxyEndpoint? {
        lock.lock()
        defer { lock.unlock() }
        if activeEndpoint != endpoint {
            activeEndpoint = endpoint
            activeGeneration &+= 1
        }
        return activeEndpoint
    }

    /// Parses and validates a raw proxy URL string.
    /// Returns `.success(nil)` for `nil` or whitespace-only input.
    public static func parse(_ rawValue: String?) -> Result<NetworkProxyEndpoint?, NetworkProxyValidationError> {
        guard let rawValue else { return .success(nil) }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success(nil) }

        if trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) {
            return .failure(.invalidFormat)
        }

        guard let schemeRange = trimmed.range(of: "://") else {
            return .failure(.unsupportedScheme)
        }
        let rawScheme = String(trimmed[..<schemeRange.lowerBound]).lowercased()
        guard let scheme = NetworkProxyScheme(rawValue: rawScheme) else {
            return .failure(.unsupportedScheme)
        }

        let remainder = trimmed[schemeRange.upperBound...]
        let authorityEnd = remainder.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? remainder.endIndex
        let authority = remainder[..<authorityEnd]

        if authority.contains("@") {
            return .failure(.credentialsNotAllowed)
        }
        if authority.isEmpty {
            return .failure(.missingHost)
        }

        guard let components = URLComponents(string: trimmed) else {
            return .failure(classifyMalformedAuthority(authority))
        }

        return validateComponents(components, scheme: scheme)
    }

    private static func validateComponents(
        _ components: URLComponents,
        scheme: NetworkProxyScheme
    ) -> Result<NetworkProxyEndpoint?, NetworkProxyValidationError> {
        if components.user != nil || components.password != nil {
            return .failure(.credentialsNotAllowed)
        }
        let encodedPath = components.percentEncodedPath
        if !encodedPath.isEmpty, encodedPath != "/" {
            return .failure(.invalidFormat)
        }
        if components.query != nil || components.fragment != nil {
            return .failure(.invalidFormat)
        }

        let rawHost = components.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased() ?? ""
        guard !rawHost.isEmpty else {
            return .failure(.missingHost)
        }

        guard let port = components.port, (minPort ... maxPort).contains(port) else {
            return .failure(.missingOrInvalidPort)
        }

        return .success(NetworkProxyEndpoint(scheme: scheme, host: rawHost, port: port))
    }

    /// Returns the normalized proxy URL string when valid, or `nil` when empty or invalid.
    public static func sanitize(_ rawValue: String?) -> String? {
        switch parse(rawValue) {
        case let .success(endpoint):
            endpoint?.normalizedURLString
        case .failure:
            nil
        }
    }

    /// Builds a `URLSessionConfiguration.connectionProxyDictionary` for the given proxy endpoint
    /// with automatic local/loopback bypass rules. Returns `nil` when no proxy is configured or on Linux.
    public static func connectionProxyDictionary(for endpoint: NetworkProxyEndpoint?) -> [AnyHashable: Any]? {
        #if canImport(FoundationNetworking)
            _ = endpoint
            return nil
        #else
            guard let endpoint else { return nil }
            var dictionary: [AnyHashable: Any] = [
                kCFNetworkProxiesExceptionsList as String: localBypassList,
                kCFNetworkProxiesExcludeSimpleHostnames as String: 1
            ]
            switch endpoint.scheme {
            case .http, .https:
                dictionary[kCFNetworkProxiesHTTPEnable as String] = 1
                dictionary[kCFNetworkProxiesHTTPProxy as String] = endpoint.host
                dictionary[kCFNetworkProxiesHTTPPort as String] = endpoint.port
                dictionary[kCFNetworkProxiesHTTPSEnable as String] = 1
                dictionary[kCFNetworkProxiesHTTPSProxy as String] = endpoint.host
                dictionary[kCFNetworkProxiesHTTPSPort as String] = endpoint.port
            case .socks5:
                dictionary[kCFNetworkProxiesSOCKSEnable as String] = 1
                dictionary[kCFNetworkProxiesSOCKSProxy as String] = endpoint.host
                dictionary[kCFNetworkProxiesSOCKSPort as String] = endpoint.port
            }
            return dictionary
        #endif
    }

    /// Applies the specified proxy policy to a `URLSessionConfiguration`.
    public static func applyProxy(
        to configuration: URLSessionConfiguration,
        policy: BoundedHTTPProxyPolicy = .activeRemote
    ) {
        #if canImport(FoundationNetworking)
            _ = configuration
            _ = policy
        #else
            switch policy {
            case .activeRemote:
                configuration.connectionProxyDictionary = connectionProxyDictionary(for: activeProxy)
            case let .explicit(endpoint):
                configuration.connectionProxyDictionary = connectionProxyDictionary(for: endpoint)
            case .directLoopback:
                configuration.connectionProxyDictionary = [:]
            }
        #endif
    }

    private static func classifyMalformedAuthority(_ authority: Substring) -> NetworkProxyValidationError {
        if authority.hasPrefix(":") {
            return .missingHost
        }
        if authority.hasPrefix("[") {
            guard let closingBracket = authority.firstIndex(of: "]") else {
                return .invalidFormat
            }
            let hostSlice = authority[authority.index(after: authority.startIndex) ..< closingBracket]
            if hostSlice.isEmpty {
                return .missingHost
            }
            let afterBracket = authority[authority.index(after: closingBracket)...]
            if afterBracket.isEmpty || afterBracket.hasPrefix(":") {
                return .missingOrInvalidPort
            }
            return .invalidFormat
        }
        if let colonIndex = authority.lastIndex(of: ":") {
            let hostSlice = authority[..<colonIndex]
            return hostSlice.isEmpty ? .missingHost : .missingOrInvalidPort
        }
        return .invalidFormat
    }
}
