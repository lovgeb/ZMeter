import Foundation
import XCTest
@testable import ZMeterCore

final class LocalRuntimeTransportTests: XCTestCase {
    private func makeStubSession() -> URLSession {
        let config = LocalRuntimeCollector.makeHardenedSessionConfiguration(timeout: 2.0)
        config.protocolClasses = [StubProviderStatusURLProtocol.self]
        return URLSession(configuration: config)
    }

    func testLoopbackURLGuardRejectsUserinfo() throws {
        XCTAssertFalse(
            try LocalRuntimeCollector.isLoopbackURL(XCTUnwrap(URL(string: "http://user@127.0.0.1:11434/api/ps")))
        )
        XCTAssertFalse(
            try LocalRuntimeCollector.isLoopbackURL(
                XCTUnwrap(URL(string: "http://user:pass@localhost:1234/v1/models"))
            )
        )
        XCTAssertFalse(
            try LocalRuntimeCollector.isLoopbackURL(XCTUnwrap(URL(string: "http://:pass@127.0.0.1:8000/status")))
        )
        XCTAssertFalse(
            try LocalRuntimeCollector.isLoopbackURL(XCTUnwrap(URL(string: "http://@127.0.0.1:11434/api/ps")))
        )
    }

    func testHardenedSessionConfigurationDisablesCookiesCacheAndCredentials() {
        NetworkProxyConfiguration.setActiveProxyURL("http://127.0.0.1:7890")
        defer { NetworkProxyConfiguration.setActiveProxyURL(nil) }

        let config = LocalRuntimeCollector.makeHardenedSessionConfiguration(timeout: 1.5)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertEqual(config.timeoutIntervalForRequest, 1.5)
        XCTAssertEqual(config.timeoutIntervalForResource, 1.5)
        #if !canImport(FoundationNetworking)
            XCTAssertNotNil(config.connectionProxyDictionary)
            XCTAssertTrue(config.connectionProxyDictionary?.isEmpty == true)
        #endif
    }

    func testFetchLoopbackHTTPBlocksRedirectsToMetadataOrExternalHosts() async throws {
        let originURL = try XCTUnwrap(URL(string: "http://127.0.0.1:11434/api/ps"))
        let targets = try [
            XCTUnwrap(URL(string: "http://169.254.169.254/latest/meta-data/")),
            XCTUnwrap(URL(string: "https://example.com/secret"))
        ]

        for redirectTarget in targets {
            let stubID = UUID().uuidString
            defer { StubProviderStatusURLProtocol.unregister(id: stubID) }
            StubProviderStatusURLProtocol.register(id: stubID) { _ in
                .redirect(statusCode: 302, location: redirectTarget)
            }

            let result = await LocalRuntimeCollector.fetchLoopbackHTTPDetailed(
                url: originURL,
                timeout: 2.0,
                session: makeStubSession(),
                extraHeaders: [StubProviderStatusURLProtocol.stubIDHeader: stubID]
            )
            XCTAssertEqual(result, .invalidResponse)
            XCTAssertEqual(StubProviderStatusURLProtocol.recordedURLs(for: stubID), [originURL])
        }
    }

    func testFetchLoopbackHTTPRejectsDeclaredOversizedContentLength() async throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:11434/api/ps"))
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }
        StubProviderStatusURLProtocol.register(id: stubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Length": "128"],
                chunks: [Data(repeating: 0x41, count: 128)]
            )
        }
        let result = await LocalRuntimeCollector.fetchLoopbackHTTPDetailed(
            url: url,
            timeout: 2.0,
            session: makeStubSession(),
            maxResponseBytes: 64,
            extraHeaders: [StubProviderStatusURLProtocol.stubIDHeader: stubID]
        )
        XCTAssertEqual(result, .invalidResponse)
    }

    func testFetchLoopbackHTTPAbortsOversizedStreamedResponseAndAcceptsValidPayload() async throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:11434/api/ps"))

        let streamedStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: streamedStubID) }
        StubProviderStatusURLProtocol.register(id: streamedStubID) { _ in
            .response(
                statusCode: 200,
                headers: [:],
                chunks: [
                    Data(repeating: 0x42, count: 40),
                    Data(repeating: 0x43, count: 40)
                ]
            )
        }
        let streamedResult = await LocalRuntimeCollector.fetchLoopbackHTTPDetailed(
            url: url,
            timeout: 2.0,
            session: makeStubSession(),
            maxResponseBytes: 64,
            extraHeaders: [StubProviderStatusURLProtocol.stubIDHeader: streamedStubID]
        )
        XCTAssertEqual(streamedResult, .invalidResponse)

        let okStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: okStubID) }
        let payload = Data(#"{"models":[]}"#.utf8)
        StubProviderStatusURLProtocol.register(id: okStubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Length": "\(payload.count)"],
                chunks: [payload]
            )
        }
        let okResult = await LocalRuntimeCollector.fetchLoopbackHTTPDetailed(
            url: url,
            timeout: 2.0,
            session: makeStubSession(),
            maxResponseBytes: 64,
            extraHeaders: [StubProviderStatusURLProtocol.stubIDHeader: okStubID]
        )
        XCTAssertEqual(okResult, .response(payload, 200))
    }

    func testInvalidPortSanitizationFallsBackToKindDefaultPort() {
        XCTAssertEqual(LocalRuntimeKind.ollama.sanitizePort(nil), 11434)
        XCTAssertEqual(LocalRuntimeKind.ollama.sanitizePort(80), 11434)
        XCTAssertEqual(LocalRuntimeKind.lmstudio.sanitizePort(0), 1234)
        XCTAssertEqual(LocalRuntimeKind.omlx.sanitizePort(70000), 8000)
        XCTAssertEqual(LocalRuntimeKind.ollama.sanitizePort(11435), 11435)

        XCTAssertEqual(LocalRuntimeTarget(kind: .ollama, port: 80, isMonitored: true).port, 11434)
        XCTAssertEqual(LocalRuntimeTarget(kind: .lmstudio, port: 0, isMonitored: true).port, 1234)
        XCTAssertEqual(LocalRuntimeTarget(kind: .omlx, port: 70000, isMonitored: true).port, 8000)

        XCTAssertEqual(LocalRuntimeSnapshot(kind: .ollama, port: 80, isRunning: false).port, 11434)
        XCTAssertEqual(LocalRuntimeSnapshot(kind: .lmstudio, port: 70000, isRunning: false).port, 1234)
        XCTAssertEqual(LocalRuntimeSnapshot(kind: .omlx, port: -1, isRunning: false).port, 8000)

        XCTAssertNil(LocalRuntimeCollector.makeLoopbackURL(port: 80, path: "/api/ps"))
        XCTAssertNil(LocalRuntimeCollector.makeLoopbackURL(port: 70000, path: "/api/ps"))
        XCTAssertNotNil(LocalRuntimeCollector.makeLoopbackURL(port: 11434, path: "/api/ps"))
    }
}
