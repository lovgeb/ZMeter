import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Transport errors surfaced when fetching `models.dev/api.json`.
public enum ModelPricingCatalogError: Error, Equatable, Sendable {
    case invalidURL
    case httpStatus(Int)
    case invalidPayload
    case disallowedRedirect
    case responseTooLarge(maxBytes: Int)
    case timedOut
}

/// Typed, user-facing failure reason surfaced as a non-blocking notice in Settings.
public enum ModelPricingCatalogSyncFailure: Equatable, Sendable {
    case networkUnavailable
    case timedOut
    case httpStatus(Int)
    case disallowedRedirect
    case responseTooLarge
    case invalidPayload

    public static func from(_ error: Error) -> ModelPricingCatalogSyncFailure {
        if let catalogError = error as? ModelPricingCatalogError {
            switch catalogError {
            case .invalidURL, .invalidPayload:
                return .invalidPayload
            case let .httpStatus(code):
                return .httpStatus(code)
            case .disallowedRedirect:
                return .disallowedRedirect
            case .responseTooLarge:
                return .responseTooLarge
            case .timedOut:
                return .timedOut
            }
        }
        if let urlError = error as? URLError {
            if urlError.code == .timedOut {
                return .timedOut
            }
            return .networkUnavailable
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == URLError.timedOut.rawValue {
            return .timedOut
        }
        return .networkUnavailable
    }

    public func localizedMessage(
        hasCachedCatalog: Bool,
        chinese: Bool = prefersChinese
    ) -> String {
        let reason: String = switch self {
        case .networkUnavailable:
            L("Couldn't reach models.dev.", chinese: chinese)
        case .timedOut:
            L("Pricing catalog request timed out.", chinese: chinese)
        case let .httpStatus(code):
            String(format: L("models.dev returned HTTP %d.", chinese: chinese), code)
        case .disallowedRedirect:
            L("Blocked unexpected redirect from models.dev.", chinese: chinese)
        case .responseTooLarge:
            L("Pricing catalog response exceeded the 2 MiB limit.", chinese: chinese)
        case .invalidPayload:
            L("Received an invalid pricing catalog response.", chinese: chinese)
        }
        let fallbackNote = hasCachedCatalog
            ? L("Using cached catalog.", chinese: chinese)
            : L("Using bundled fallback rates.", chinese: chinese)
        return "\(reason) \(fallbackNote)"
    }
}

/// Conditional HTTP fetch outcome for `models.dev/api.json`.
public enum ModelPricingCatalogFetchOutcome: Equatable, Sendable {
    case fetched(data: Data, etag: String?)
    case notModified(etag: String?)
}

/// Transport abstraction for conditional `models.dev/api.json` fetches.
public protocol ModelPricingCatalogTransport: Sendable {
    func fetchCatalog(
        from url: URL,
        ifNoneMatch etag: String?
    ) async throws -> ModelPricingCatalogFetchOutcome
}

/// Hardened streaming HTTP transport for `models.dev/api.json` enforcing HTTPS-only URLs,
/// same-host redirects, a 10-second timeout, a 2 MiB response size cap, and proxy awareness.
public struct URLSessionModelPricingCatalogTransport: ModelPricingCatalogTransport {
    public static let defaultTimeout: TimeInterval = 10
    public static let defaultMaxResponseBytes = 2 * 1024 * 1024
    public static let defaultMaxRedirects = URLSessionProviderStatusTransport.defaultMaxRedirects

    private static let sharedSessionPool = ProxyAwareSessionPool {
        makeDefaultSessionConfiguration(timeout: defaultTimeout)
    }

    static var sharedSession: URLSession {
        sharedSessionPool.currentSession
    }

    private let timeout: TimeInterval
    private let customSession: URLSession?
    private let maxResponseBytes: Int
    private let maxRedirects: Int

    var session: URLSession {
        if let customSession {
            return customSession
        }
        if timeout <= Self.defaultTimeout {
            return Self.sharedSession
        }
        return URLSession(configuration: Self.makeDefaultSessionConfiguration(timeout: timeout))
    }

    public init(
        timeout: TimeInterval = defaultTimeout,
        session: URLSession? = nil,
        maxResponseBytes: Int = defaultMaxResponseBytes,
        maxRedirects: Int = defaultMaxRedirects
    ) {
        self.timeout = timeout
        customSession = session
        self.maxResponseBytes = max(0, maxResponseBytes)
        self.maxRedirects = max(0, maxRedirects)
    }

    public static func makeDefaultSessionConfiguration(
        timeout: TimeInterval = defaultTimeout
    ) -> URLSessionConfiguration {
        BoundedHTTPTransport.makeHardenedSessionConfiguration(timeout: timeout)
    }

    public func fetchCatalog(
        from url: URL,
        ifNoneMatch etag: String?
    ) async throws -> ModelPricingCatalogFetchOutcome {
        guard DirectAPIHTTPTransport.isAllowedRequestURL(url) else {
            throw ModelPricingCatalogError.invalidURL
        }

        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let normalizedETag = ModelPricingCatalog.normalizedETag(etag) {
            request.setValue(normalizedETag, forHTTPHeaderField: "If-None-Match")
        }

        let ownsSession = customSession == nil && timeout > Self.defaultTimeout
        let activeSession = session
        defer {
            if ownsSession {
                activeSession.finishTasksAndInvalidate()
            }
        }

        #if canImport(FoundationNetworking)
            return try await fetchBuffered(request, sentETag: etag, session: activeSession)
        #else
            return try await fetchStreaming(request, sentETag: etag, session: activeSession)
        #endif
    }

    #if canImport(FoundationNetworking)
        private func fetchBuffered(
            _ request: URLRequest,
            sentETag: String?,
            session: URLSession
        ) async throws -> ModelPricingCatalogFetchOutcome {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ModelPricingCatalogError.invalidPayload
            }
            if http.statusCode == 304 {
                let responseETag = ModelPricingCatalog.normalizedETag(http.value(forHTTPHeaderField: "ETag"))
                return .notModified(etag: responseETag ?? ModelPricingCatalog.normalizedETag(sentETag))
            }
            if http.expectedContentLength > Int64(maxResponseBytes) || data.count > maxResponseBytes {
                throw ModelPricingCatalogError.responseTooLarge(maxBytes: maxResponseBytes)
            }
            guard (200 ... 299).contains(http.statusCode) else {
                throw ModelPricingCatalogError.httpStatus(http.statusCode)
            }
            return .fetched(
                data: data,
                etag: ModelPricingCatalog.normalizedETag(http.value(forHTTPHeaderField: "ETag"))
            )
        }
    #else
        private func fetchStreaming(
            _ request: URLRequest,
            sentETag: String?,
            session: URLSession
        ) async throws -> ModelPricingCatalogFetchOutcome {
            let delegate = BoundedHTTPStreamingDelegate(
                maxResponseBytes: maxResponseBytes,
                redirectPolicy: .sameHostHTTPS(maxRedirects: maxRedirects)
            )
            let task = session.dataTask(with: request)
            task.delegate = delegate

            let response: BoundedHTTPResponse
            do {
                response = try await BoundedHTTPTransport.executeAsync(
                    task: task,
                    delegate: delegate,
                    timeout: timeout
                )
            } catch let error as BoundedHTTPStreamingError {
                throw Self.mapStreamingError(error)
            }

            if response.statusCode == 304 {
                let responseETag = ModelPricingCatalog.normalizedETag(response.etag)
                return .notModified(etag: responseETag ?? ModelPricingCatalog.normalizedETag(sentETag))
            }
            guard (200 ... 299).contains(response.statusCode) else {
                throw ModelPricingCatalogError.httpStatus(response.statusCode)
            }
            return .fetched(
                data: response.body,
                etag: ModelPricingCatalog.normalizedETag(response.etag)
            )
        }

        private static func mapStreamingError(_ error: BoundedHTTPStreamingError) -> Error {
            switch error {
            case .invalidResponse, .noResponse:
                ModelPricingCatalogError.invalidPayload
            case .disallowedRedirect:
                ModelPricingCatalogError.disallowedRedirect
            case let .responseTooLarge(maxBytes):
                ModelPricingCatalogError.responseTooLarge(maxBytes: maxBytes)
            case .timedOut:
                ModelPricingCatalogError.timedOut
            }
        }
    #endif
}
