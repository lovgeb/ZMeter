import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private struct ProviderEndpointSpec {
    let key: String
    let feed: String
    let page: String
    let kind: ProviderStatusEndpoint.FeedKind
}

/// Official public status feed configuration for a canonical provider key.
public struct ProviderStatusEndpoint: Equatable, Sendable {
    public enum FeedKind: String, Equatable, Sendable {
        case statuspageV2
        case googleWorkspaceIncidents
    }

    public let providerKey: String
    public let feedURL: URL
    public let statusPageURL: URL
    public let feedKind: FeedKind

    public init(providerKey: String, feedURL: URL, statusPageURL: URL, feedKind: FeedKind) {
        self.providerKey = QuotaParser.canonicalKey(for: providerKey)
        self.feedURL = feedURL
        self.statusPageURL = statusPageURL
        self.feedKind = feedKind
    }

    public static let supportedEndpoints: [String: ProviderStatusEndpoint] = {
        let specs: [ProviderEndpointSpec] = [
            ProviderEndpointSpec(
                key: "claude",
                feed: "https://status.claude.com/api/v2/status.json",
                page: "https://status.claude.com",
                kind: .statuspageV2
            ),
            ProviderEndpointSpec(
                key: "codex",
                feed: "https://status.openai.com/api/v2/status.json",
                page: "https://status.openai.com",
                kind: .statuspageV2
            ),
            ProviderEndpointSpec(
                key: "copilot",
                feed: "https://www.githubstatus.com/api/v2/status.json",
                page: "https://www.githubstatus.com",
                kind: .statuspageV2
            ),
            ProviderEndpointSpec(
                key: "cursor",
                feed: "https://status.cursor.com/api/v2/status.json",
                page: "https://status.cursor.com",
                kind: .statuspageV2
            ),
            ProviderEndpointSpec(
                key: "google-one",
                feed: "https://www.google.com/appsstatus/dashboard/incidents.json",
                page: "https://www.google.com/appsstatus/dashboard/",
                kind: .googleWorkspaceIncidents
            )
        ]
        var result: [String: ProviderStatusEndpoint] = [:]
        for spec in specs {
            guard let feedURL = URL(string: spec.feed), let pageURL = URL(string: spec.page) else { continue }
            result[spec.key] = ProviderStatusEndpoint(
                providerKey: spec.key,
                feedURL: feedURL,
                statusPageURL: pageURL,
                feedKind: spec.kind
            )
        }
        return result
    }()

    public static let linkOnlyStatusPageURLs: [String: URL] = {
        let rawPages: [String: String] = [
            "z.ai": "https://status.z.ai",
            "kimi": "https://status.moonshot.ai",
            "minimax": "https://status.minimax.io",
            "opencode-go": "https://status.opencode.ai",
            "deepseek": "https://status.deepseek.com",
            "openrouter": "https://status.openrouter.ai",
            "mistral": "https://status.mistral.ai",
            "cohere": "https://status.cohere.com",
            "perplexity": "https://status.perplexity.com",
            "grok": "https://status.x.ai",
            "kiro": "https://health.aws.amazon.com/health/status",
            "warp": "https://status.warp.dev",
            "zed": "https://status.zed.dev"
        ]
        var result: [String: URL] = [:]
        for (key, rawURL) in rawPages {
            guard let url = URL(string: rawURL),
                  url.scheme?.lowercased() == "https",
                  let host = url.host, !host.isEmpty else { continue }
            result[key] = url
        }
        return result
    }()

    public static func endpoint(for rawProvider: String) -> ProviderStatusEndpoint? {
        let key = QuotaParser.canonicalKey(for: rawProvider)
        guard !key.isEmpty else { return nil }
        return supportedEndpoints[key]
    }

    public static func supportsStatusPolling(for rawProvider: String) -> Bool {
        let key = ProviderCatalog.normalizeProviderKey(rawProvider)
        guard !key.isEmpty else { return false }
        return supportedEndpoints[key] != nil
    }

    public static func statusPageURL(for rawProvider: String) -> URL? {
        let key = ProviderCatalog.normalizeProviderKey(rawProvider)
        guard !key.isEmpty else { return nil }
        return supportedEndpoints[key]?.statusPageURL ?? linkOnlyStatusPageURLs[key]
    }

    public func isAllowedStatusPageURL(_ candidate: URL) -> Bool {
        guard candidate.scheme?.lowercased() == "https",
              candidate.user == nil,
              candidate.password == nil,
              let expectedHost = statusPageURL.host?.lowercased(), !expectedHost.isEmpty,
              let candidateHost = candidate.host?.lowercased(), !candidateHost.isEmpty,
              candidateHost == expectedHost,
              (candidate.port ?? 443) == (statusPageURL.port ?? 443) else { return false }
        return true
    }

    public func validatedStatusPageURL(_ candidate: URL) -> URL {
        isAllowedStatusPageURL(candidate) ? candidate : statusPageURL
    }
}

/// Minimal HTTP response model used by `ProviderStatusTransport` for deterministic testing.
public struct ProviderStatusHTTPResponse: Sendable {
    public let statusCode: Int
    public let etag: String?
    public let body: Data

    public init(statusCode: Int, etag: String? = nil, body: Data = Data()) {
        self.statusCode = statusCode
        self.etag = etag
        self.body = body
    }
}

public protocol ProviderStatusTransport: Sendable {
    func fetch(_ request: URLRequest) async throws -> ProviderStatusHTTPResponse
}

/// Background poller for official provider status feeds using conditional HTTP ETags.
public actor ProviderStatusService {
    public static let defaultRequestTimeout: TimeInterval = 10

    private let transport: any ProviderStatusTransport
    private let requestTimeout: TimeInterval
    private let now: @Sendable () -> Date
    private var etags: [String: String] = [:]
    private var cachedStatuses: [String: ProviderServiceStatus] = [:]

    public init(
        transport: any ProviderStatusTransport = URLSessionProviderStatusTransport(),
        requestTimeout: TimeInterval = ProviderStatusService.defaultRequestTimeout,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.requestTimeout = requestTimeout
        self.now = now
    }

    private struct CachedEntry: Sendable {
        let etag: String?
        let status: ProviderServiceStatus?
    }

    private struct PollOutcome: Sendable {
        let status: ProviderServiceStatus?
        let etag: String?
    }

    /// Polls only the requested canonical provider keys that have configured status endpoints.
    /// Offline/timeout failures are swallowed cleanly so local quota health is never marked stale.
    public func pollStatuses(for providerKeys: [String]) async -> [String: ProviderServiceStatus] {
        let uniqueKeys = Array(Set(providerKeys.map { QuotaParser.canonicalKey(for: $0) }))
            .filter { ProviderStatusEndpoint.endpoint(for: $0) != nil }
            .sorted()
        guard !uniqueKeys.isEmpty else { return [:] }

        var results: [String: ProviderServiceStatus] = [:]
        await withTaskGroup(of: (String, PollOutcome).self) { group in
            for key in uniqueKeys {
                guard let endpoint = ProviderStatusEndpoint.endpoint(for: key) else { continue }
                let cached = CachedEntry(etag: etags[key], status: cachedStatuses[key])
                group.addTask { [transport, requestTimeout, now] in
                    let outcome = await Self.pollSingle(
                        endpoint: endpoint,
                        cached: cached,
                        transport: transport,
                        requestTimeout: requestTimeout,
                        now: now
                    )
                    return (key, outcome)
                }
            }
            for await (key, outcome) in group {
                if let status = outcome.status {
                    recordCache(for: key, etag: outcome.etag, status: status)
                    results[key] = status
                }
            }
        }
        return results
    }

    private func recordCache(for key: String, etag: String?, status: ProviderServiceStatus) {
        if let etag, !etag.isEmpty {
            etags[key] = etag
        }
        cachedStatuses[key] = status
    }

    private static func pollSingle(
        endpoint: ProviderStatusEndpoint,
        cached: CachedEntry,
        transport: any ProviderStatusTransport,
        requestTimeout: TimeInterval,
        now: @Sendable () -> Date
    ) async -> PollOutcome {
        var request = URLRequest(url: endpoint.feedURL)
        request.httpMethod = "GET"
        request.timeoutInterval = requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let cachedETag = cached.etag, !cachedETag.isEmpty {
            request.setValue(cachedETag, forHTTPHeaderField: "If-None-Match")
        }

        do {
            let response = try await transport.fetch(request)
            if response.statusCode == 304, let cachedStatus = cached.status {
                return PollOutcome(status: cachedStatus, etag: response.etag ?? cached.etag)
            }
            let checkedAt = now()
            guard (200 ... 299).contains(response.statusCode) else {
                ZMeterLogger.shared.warning(
                    "Provider status HTTP \(response.statusCode) for \(endpoint.providerKey)",
                    category: "provider_status",
                    stage: "http",
                    metadata: ["provider": endpoint.providerKey]
                )
                return PollOutcome(status: nil, etag: cached.etag)
            }
            let parsed = try ProviderStatusParser.parse(
                data: response.body,
                endpoint: endpoint,
                checkedAt: checkedAt
            )
            return PollOutcome(status: parsed, etag: response.etag ?? cached.etag)
        } catch {
            ZMeterLogger.shared.warning(
                "Provider status check failed for \(endpoint.providerKey): "
                    + ZMeterLogger.redact(error.localizedDescription),
                category: "provider_status",
                stage: "fetch",
                metadata: ["provider": endpoint.providerKey]
            )
            return PollOutcome(status: nil, etag: cached.etag)
        }
    }
}
