import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

enum StubTransportAction: Sendable {
    case response(statusCode: Int, headers: [String: String], chunks: [Data])
    case redirect(statusCode: Int, location: URL)
    case nonHTTPResponse(data: Data)
    case hang(onStart: @Sendable () -> Void)
}

final class StubProviderStatusURLProtocol: URLProtocol {
    static let stubIDHeader = "X-ZMeter-Stub-ID"

    private static let lock = NSLock()
    private static var handlers: [String: @Sendable (URLRequest) -> StubTransportAction] = [:]
    private static var requestedURLs: [String: [URL]] = [:]

    private let stateLock = NSLock()
    private var isStopped = false

    static func register(
        id: String,
        handler: @escaping @Sendable (URLRequest) -> StubTransportAction
    ) {
        lock.lock()
        handlers[id] = handler
        requestedURLs[id] = []
        lock.unlock()
    }

    static func unregister(id: String) {
        lock.lock()
        handlers.removeValue(forKey: id)
        requestedURLs.removeValue(forKey: id)
        lock.unlock()
    }

    static func recordedURLs(for id: String) -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return requestedURLs[id] ?? []
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: stubIDHeader) != nil
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let stubID = request.value(forHTTPHeaderField: Self.stubIDHeader), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let handler: (@Sendable (URLRequest) -> StubTransportAction)?
        Self.lock.lock()
        Self.requestedURLs[stubID, default: []].append(url)
        handler = Self.handlers[stubID]
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }

        switch handler(request) {
        case let .redirect(statusCode, location):
            deliverRedirect(from: url, statusCode: statusCode, location: location)
        case let .response(statusCode, headers, chunks):
            deliverResponse(from: url, statusCode: statusCode, headers: headers, chunks: chunks)
        case let .nonHTTPResponse(data):
            deliverNonHTTPResponse(from: url, data: data)
        case let .hang(onStart):
            onStart()
        }
    }

    private func deliverRedirect(from url: URL, statusCode: Int, location: URL) {
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": location.absoluteString]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        var redirectedRequest = request
        redirectedRequest.url = location
        client?.urlProtocol(self, wasRedirectedTo: redirectedRequest, redirectResponse: response)
    }

    private func deliverResponse(from url: URL, statusCode: Int, headers: [String: String], chunks: [Data]) {
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in chunks {
            stateLock.lock()
            let stopped = isStopped
            stateLock.unlock()
            if stopped { return }
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    private func deliverNonHTTPResponse(from url: URL, data: Data) {
        let response = URLResponse(
            url: url,
            mimeType: "application/octet-stream",
            expectedContentLength: data.count,
            textEncodingName: nil
        )
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        stateLock.lock()
        isStopped = true
        stateLock.unlock()
    }
}

final class ProviderStatusTransportTests: XCTestCase {
    private let anchorDate = Date(timeIntervalSince1970: 1_767_268_800)

    func makeStubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProviderStatusURLProtocol.self]
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }

    func makeStubRequest(url: URL, stubID: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(stubID, forHTTPHeaderField: StubProviderStatusURLProtocol.stubIDHeader)
        return request
    }

    func testDefaultSessionConfigurationIsEphemeralAndBounded() {
        let session = URLSessionProviderStatusTransport.makeDefaultSession(timeout: 7)
        let config = session.configuration
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertEqual(config.timeoutIntervalForRequest, 7)
        XCTAssertEqual(config.timeoutIntervalForResource, 7)
    }

    func testRedirectPolicyValidation() throws {
        let origin = try XCTUnwrap(URL(string: "https://status.claude.com/api/v2/status.json"))
        let sameHost = try XCTUnwrap(URL(string: "https://STATUS.CLAUDE.COM/api/v2/status.json/"))
        let crossHost = try XCTUnwrap(URL(string: "https://evil.example/api/v2/status.json"))
        let httpDowngrade = try XCTUnwrap(URL(string: "http://status.claude.com/api/v2/status.json"))
        let withUserinfo = try XCTUnwrap(URL(string: "https://user:pass@status.claude.com/api/v2/status.json"))
        let customPort = try XCTUnwrap(URL(string: "https://status.claude.com:8443/api/v2/status.json"))
        let loopbackHost = try XCTUnwrap(URL(string: "https://localhost/api/v2/status.json"))
        let ipv4Host = try XCTUnwrap(URL(string: "https://127.0.0.1/api/v2/status.json"))
        let ipv6Host = try XCTUnwrap(URL(string: "https://[::1]/api/v2/status.json"))

        XCTAssertTrue(URLSessionProviderStatusTransport.isAllowedRedirect(from: origin, to: sameHost))
        XCTAssertFalse(URLSessionProviderStatusTransport.isAllowedRedirect(from: origin, to: crossHost))
        XCTAssertFalse(URLSessionProviderStatusTransport.isAllowedRedirect(from: origin, to: httpDowngrade))
        XCTAssertFalse(URLSessionProviderStatusTransport.isAllowedRedirect(from: origin, to: withUserinfo))
        XCTAssertFalse(URLSessionProviderStatusTransport.isAllowedRedirect(from: origin, to: customPort))
        XCTAssertFalse(URLSessionProviderStatusTransport.isAllowedRedirect(from: loopbackHost, to: loopbackHost))
        XCTAssertFalse(URLSessionProviderStatusTransport.isAllowedRedirect(from: ipv4Host, to: ipv4Host))
        XCTAssertFalse(URLSessionProviderStatusTransport.isAllowedRedirect(from: ipv6Host, to: ipv6Host))
    }

    func testTransportAllowsSameHostHTTPSRedirectAndValidResponses() async throws {
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }

        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let redirectedURL = try XCTUnwrap(URL(string: "https://status.claude.com/api/v2/status.json/"))
        let validBody = Data(#"{"status":{"indicator":"none","description":"All Systems Operational"}}"#.utf8)

        StubProviderStatusURLProtocol.register(id: stubID) { request in
            if request.url == endpoint.feedURL {
                return .redirect(statusCode: 301, location: redirectedURL)
            }
            return .response(
                statusCode: 200,
                headers: ["Content-Type": "application/json", "ETag": "\"v2\""],
                chunks: [validBody]
            )
        }

        let transport = URLSessionProviderStatusTransport(session: makeStubSession())
        let response = try await transport.fetch(makeStubRequest(url: endpoint.feedURL, stubID: stubID))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.etag, "\"v2\"")

        let parsed = try ProviderStatusParser.parse(data: response.body, endpoint: endpoint, checkedAt: anchorDate)
        XCTAssertEqual(parsed.severity, .operational)
        XCTAssertEqual(StubProviderStatusURLProtocol.recordedURLs(for: stubID), [endpoint.feedURL, redirectedURL])
    }

    func testTransportRejectsCrossHostRedirectAndHTTPDowngrade() async throws {
        let originURL = try XCTUnwrap(URL(string: "https://status.claude.com/api/v2/status.json"))
        let targets = try [
            XCTUnwrap(URL(string: "https://evil.example/api/v2/status.json")),
            XCTUnwrap(URL(string: "http://status.claude.com/api/v2/status.json"))
        ]

        for targetURL in targets {
            let stubID = UUID().uuidString
            defer { StubProviderStatusURLProtocol.unregister(id: stubID) }

            StubProviderStatusURLProtocol.register(id: stubID) { _ in
                .redirect(statusCode: 302, location: targetURL)
            }

            let transport = URLSessionProviderStatusTransport(session: makeStubSession())
            do {
                _ = try await transport.fetch(makeStubRequest(url: originURL, stubID: stubID))
                XCTFail("Expected disallowedRedirect for \(targetURL)")
            } catch let error as ProviderStatusTransportError {
                XCTAssertEqual(error, .disallowedRedirect)
            }
            XCTAssertEqual(StubProviderStatusURLProtocol.recordedURLs(for: stubID), [originURL])
        }
    }

    func testTransportRejectsRedirectExceedingHopLimit() async throws {
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }

        let hop0 = try XCTUnwrap(URL(string: "https://status.claude.com/hop0"))
        let hop1 = try XCTUnwrap(URL(string: "https://status.claude.com/hop1"))
        let hop2 = try XCTUnwrap(URL(string: "https://status.claude.com/hop2"))

        StubProviderStatusURLProtocol.register(id: stubID) { request in
            if request.url == hop0 {
                return .redirect(statusCode: 302, location: hop1)
            }
            return .redirect(statusCode: 302, location: hop2)
        }

        let transport = URLSessionProviderStatusTransport(session: makeStubSession(), maxRedirects: 1)
        do {
            _ = try await transport.fetch(makeStubRequest(url: hop0, stubID: stubID))
            XCTFail("Expected disallowedRedirect when hop limit is exceeded")
        } catch let error as ProviderStatusTransportError {
            XCTAssertEqual(error, .disallowedRedirect)
        }
        XCTAssertEqual(StubProviderStatusURLProtocol.recordedURLs(for: stubID), [hop0, hop1])
    }

    func testTransportRejectsOversizedDeclaredAndStreamedBodies() async throws {
        let url = try XCTUnwrap(URL(string: "https://status.claude.com/api/v2/status.json"))

        // 1. Declared Content-Length exceeds cap.
        let declaredStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: declaredStubID) }
        StubProviderStatusURLProtocol.register(id: declaredStubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Length": "512"],
                chunks: [Data(repeating: 0x61, count: 16)]
            )
        }
        let transport = URLSessionProviderStatusTransport(session: makeStubSession(), maxResponseBytes: 64)
        do {
            _ = try await transport.fetch(makeStubRequest(url: url, stubID: declaredStubID))
            XCTFail("Expected responseTooLarge for declared oversized Content-Length")
        } catch let error as ProviderStatusTransportError {
            XCTAssertEqual(error, .responseTooLarge(maxBytes: 64))
        }

        // 2. Chunked / unknown-length body exceeds cap while streaming.
        let streamedStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: streamedStubID) }
        StubProviderStatusURLProtocol.register(id: streamedStubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [
                    Data(repeating: 0x61, count: 40),
                    Data(repeating: 0x62, count: 40)
                ]
            )
        }
        do {
            _ = try await transport.fetch(makeStubRequest(url: url, stubID: streamedStubID))
            XCTFail("Expected responseTooLarge for streamed oversized body")
        } catch let error as ProviderStatusTransportError {
            XCTAssertEqual(error, .responseTooLarge(maxBytes: 64))
        }

        // 3. Valid 304 Not Modified response succeeds with empty body.
        let notModifiedStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: notModifiedStubID) }
        StubProviderStatusURLProtocol.register(id: notModifiedStubID) { _ in
            .response(statusCode: 304, headers: ["ETag": "\"v1\""], chunks: [])
        }
        let notModified = try await transport.fetch(makeStubRequest(url: url, stubID: notModifiedStubID))
        XCTAssertEqual(notModified.statusCode, 304)
        XCTAssertEqual(notModified.etag, "\"v1\"")
        XCTAssertTrue(notModified.body.isEmpty)
    }

    @MainActor
    func testStoreResolvedStatusPageURLDefenseInDepth() throws {
        let claudeEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let validURL = try XCTUnwrap(URL(string: "https://STATUS.CLAUDE.COM/incidents/1"))
        let evilURL = try XCTUnwrap(URL(string: "https://evil.example/phish"))
        let userinfoURL = try XCTUnwrap(URL(string: "https://user:pass@status.claude.com/incidents/1"))
        let httpURL = try XCTUnwrap(URL(string: "http://status.claude.com/incidents/1"))

        let makeStatus: (String, URL) -> ProviderServiceStatus = { providerKey, url in
            ProviderServiceStatus(
                providerKey: providerKey,
                severity: .degraded,
                incidentID: "inc-1",
                summary: "Degraded",
                checkedAt: self.anchorDate,
                statusPageURL: url
            )
        }

        XCTAssertEqual(Store.resolvedStatusPageURL(for: makeStatus("claude", validURL)), validURL)
        XCTAssertEqual(Store.resolvedStatusPageURL(for: makeStatus("claude", evilURL)), claudeEndpoint.statusPageURL)
        XCTAssertEqual(
            Store.resolvedStatusPageURL(for: makeStatus("claude", userinfoURL)),
            claudeEndpoint.statusPageURL
        )
        XCTAssertEqual(Store.resolvedStatusPageURL(for: makeStatus("claude", httpURL)), claudeEndpoint.statusPageURL)
        XCTAssertNil(Store.resolvedStatusPageURL(for: makeStatus("z.ai", evilURL)))
    }
}
