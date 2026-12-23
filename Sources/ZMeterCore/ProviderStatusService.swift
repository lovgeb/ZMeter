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

    public static func endpoint(for rawProvider: String) -> ProviderStatusEndpoint? {
        let key = QuotaParser.canonicalKey(for: rawProvider)
        guard !key.isEmpty else { return nil }
        return supportedEndpoints[key]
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

public struct URLSessionProviderStatusTransport: ProviderStatusTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetch(_ request: URLRequest) async throws -> ProviderStatusHTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ProviderStatusParseError.invalidPayload
        }
        let etag = httpResponse.value(forHTTPHeaderField: "ETag")
        return ProviderStatusHTTPResponse(
            statusCode: httpResponse.statusCode,
            etag: etag,
            body: data
        )
    }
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

    public func clearCache() {
        etags.removeAll()
        cachedStatuses.removeAll()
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
            let checkedAt = now()
            if response.statusCode == 304, let cachedStatus = cached.status {
                let refreshed = ProviderServiceStatus(
                    providerKey: cachedStatus.providerKey,
                    severity: cachedStatus.severity,
                    incidentID: cachedStatus.incidentID,
                    summary: cachedStatus.summary,
                    checkedAt: checkedAt,
                    statusPageURL: cachedStatus.statusPageURL
                )
                return PollOutcome(status: refreshed, etag: response.etag ?? cached.etag)
            }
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
