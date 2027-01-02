import Foundation
import XCTest
@testable import ZMeterCore

final class BoundedHTTPStreamingDelegateTests: XCTestCase {
    private func makeStubConfiguration(timeout: TimeInterval = 2.0) -> URLSessionConfiguration {
        let config = BoundedHTTPTransport.makeHardenedSessionConfiguration(timeout: timeout)
        config.protocolClasses = [StubProviderStatusURLProtocol.self]
        return config
    }

    private func makeStubSession(timeout: TimeInterval = 2.0) -> URLSession {
        URLSession(configuration: makeStubConfiguration(timeout: timeout))
    }

    private func makeStubRequest(url: URL, stubID: String, timeout: TimeInterval = 2.0) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(stubID, forHTTPHeaderField: StubProviderStatusURLProtocol.stubIDHeader)
        return request
    }

    func testHardenedSessionConfigurationFactoryFlags() {
        let baseConfig = BoundedHTTPTransport.makeHardenedSessionConfiguration(timeout: 5.0)
        XCTAssertNil(baseConfig.httpCookieStorage)
        XCTAssertFalse(baseConfig.httpShouldSetCookies)
        XCTAssertNil(baseConfig.urlCache)
        XCTAssertNil(baseConfig.urlCredentialStorage)
        XCTAssertEqual(baseConfig.timeoutIntervalForRequest, 5.0)
        XCTAssertEqual(baseConfig.timeoutIntervalForResource, 5.0)

        let customConfig = BoundedHTTPTransport.makeHardenedSessionConfiguration(
            timeout: 3.0,
            requestCachePolicy: .reloadIgnoringLocalCacheData,
            waitsForConnectivity: false
        )
        XCTAssertEqual(customConfig.requestCachePolicy, .reloadIgnoringLocalCacheData)
        #if !os(Linux)
            XCTAssertFalse(customConfig.waitsForConnectivity)
        #endif
    }

    func testRejectAllRedirectPolicyBlocksAnyRedirect() async throws {
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }

        let originURL = try XCTUnwrap(URL(string: "https://api.example.com/v1/data"))
        let targetURL = try XCTUnwrap(URL(string: "https://api.example.com/v2/data"))
        StubProviderStatusURLProtocol.register(id: stubID) { _ in
            .redirect(statusCode: 302, location: targetURL)
        }

        let session = makeStubSession()
        let delegate = BoundedHTTPStreamingDelegate(maxResponseBytes: 1024, redirectPolicy: .rejectAll)
        let task = session.dataTask(with: makeStubRequest(url: originURL, stubID: stubID))
        #if !canImport(FoundationNetworking)
            task.delegate = delegate
        #endif

        do {
            _ = try await BoundedHTTPTransport.executeAsync(task: task, delegate: delegate)
            XCTFail("Expected disallowedRedirect for .rejectAll policy")
        } catch let error as BoundedHTTPStreamingError {
            XCTAssertEqual(error, .disallowedRedirect)
        }
        XCTAssertEqual(StubProviderStatusURLProtocol.recordedURLs(for: stubID), [originURL])
    }

    func testSameHostHTTPSRedirectPolicyEnforcesHopLimit() async throws {
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }

        let hop0 = try XCTUnwrap(URL(string: "https://api.example.com/hop0"))
        let hop1 = try XCTUnwrap(URL(string: "https://api.example.com/hop1"))
        let hop2 = try XCTUnwrap(URL(string: "https://api.example.com/hop2"))
        StubProviderStatusURLProtocol.register(id: stubID) { request in
            if request.url == hop0 {
                return .redirect(statusCode: 301, location: hop1)
            }
            return .redirect(statusCode: 302, location: hop2)
        }

        let session = makeStubSession()
        let delegate = BoundedHTTPStreamingDelegate(
            maxResponseBytes: 1024,
            redirectPolicy: .sameHostHTTPS(maxRedirects: 1)
        )
        let task = session.dataTask(with: makeStubRequest(url: hop0, stubID: stubID))
        #if !canImport(FoundationNetworking)
            task.delegate = delegate
        #endif

        do {
            _ = try await BoundedHTTPTransport.executeAsync(task: task, delegate: delegate)
            XCTFail("Expected disallowedRedirect when hop limit is exceeded")
        } catch let error as BoundedHTTPStreamingError {
            XCTAssertEqual(error, .disallowedRedirect)
        }
        XCTAssertEqual(StubProviderStatusURLProtocol.recordedURLs(for: stubID), [hop0, hop1])
    }

    func testDeclaredAndStreamedByteCapEnforcement() async throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/items"))
        let session = makeStubSession()

        let declaredStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: declaredStubID) }
        StubProviderStatusURLProtocol.register(id: declaredStubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Length": "128"],
                chunks: [Data(repeating: 0x41, count: 16)]
            )
        }
        let declaredDelegate = BoundedHTTPStreamingDelegate(maxResponseBytes: 64, redirectPolicy: .rejectAll)
        let declaredTask = session.dataTask(with: makeStubRequest(url: url, stubID: declaredStubID))
        #if !canImport(FoundationNetworking)
            declaredTask.delegate = declaredDelegate
        #endif
        do {
            _ = try await BoundedHTTPTransport.executeAsync(task: declaredTask, delegate: declaredDelegate)
            XCTFail("Expected responseTooLarge for declared Content-Length")
        } catch let error as BoundedHTTPStreamingError {
            XCTAssertEqual(error, .responseTooLarge(maxBytes: 64))
        }

        let streamedStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: streamedStubID) }
        StubProviderStatusURLProtocol.register(id: streamedStubID) { _ in
            .response(
                statusCode: 200,
                headers: [:],
                chunks: [Data(repeating: 0x42, count: 40), Data(repeating: 0x43, count: 40)]
            )
        }
        let streamedDelegate = BoundedHTTPStreamingDelegate(maxResponseBytes: 64, redirectPolicy: .rejectAll)
        let streamedTask = session.dataTask(with: makeStubRequest(url: url, stubID: streamedStubID))
        #if !canImport(FoundationNetworking)
            streamedTask.delegate = streamedDelegate
        #endif
        do {
            _ = try await BoundedHTTPTransport.executeAsync(task: streamedTask, delegate: streamedDelegate)
            XCTFail("Expected responseTooLarge for streamed body")
        } catch let error as BoundedHTTPStreamingError {
            XCTAssertEqual(error, .responseTooLarge(maxBytes: 64))
        }
    }

    func testNonHTTPResponseRejection() async throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/items"))
        let session = makeStubSession()
        let nonHTTPStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: nonHTTPStubID) }
        StubProviderStatusURLProtocol.register(id: nonHTTPStubID) { _ in
            .nonHTTPResponse(data: Data("raw".utf8))
        }
        let nonHTTPDelegate = BoundedHTTPStreamingDelegate(maxResponseBytes: 64, redirectPolicy: .rejectAll)
        let nonHTTPTask = session.dataTask(with: makeStubRequest(url: url, stubID: nonHTTPStubID))
        #if !canImport(FoundationNetworking)
            nonHTTPTask.delegate = nonHTTPDelegate
        #endif
        do {
            _ = try await BoundedHTTPTransport.executeAsync(task: nonHTTPTask, delegate: nonHTTPDelegate)
            XCTFail("Expected invalidResponse for non-HTTP URLResponse")
        } catch let error as BoundedHTTPStreamingError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testAsyncCancellationCancelsInFlightTask() async throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/hang"))
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }

        var startedContinuation: AsyncStream<Void>.Continuation?
        let startedStream = AsyncStream<Void> { continuation in
            startedContinuation = continuation
        }
        let signalStarted = startedContinuation
        StubProviderStatusURLProtocol.register(id: stubID) { _ in
            .hang {
                signalStarted?.yield()
                signalStarted?.finish()
            }
        }

        let session = makeStubSession()
        let request = makeStubRequest(url: url, stubID: stubID)
        let inFlight = Task {
            let delegate = BoundedHTTPStreamingDelegate(maxResponseBytes: 1024, redirectPolicy: .rejectAll)
            let task = session.dataTask(with: request)
            #if !canImport(FoundationNetworking)
                task.delegate = delegate
            #endif
            return try await BoundedHTTPTransport.executeAsync(task: task, delegate: delegate)
        }
        for await _ in startedStream {
            break
        }
        inFlight.cancel()
        do {
            _ = try await inFlight.value
            XCTFail("Expected CancellationError for cancelled in-flight task")
        } catch is CancellationError {
            // Expected.
        }
    }

    func testSyncExecutionSuccessAndTimeoutHandling() throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/sync"))
        let okStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: okStubID) }
        let payload = Data(#"{"ok":true}"#.utf8)
        StubProviderStatusURLProtocol.register(id: okStubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Length": "\(payload.count)", "ETag": "\"sync-v1\""],
                chunks: [payload]
            )
        }

        let response = try BoundedHTTPTransport.executeSync(
            request: makeStubRequest(url: url, stubID: okStubID, timeout: 1.0),
            timeout: 1.0,
            maxResponseBytes: 1024,
            redirectPolicy: .sameHostHTTPS(maxRedirects: 2),
            configuration: makeStubConfiguration(timeout: 1.0)
        )
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.etag, "\"sync-v1\"")
        XCTAssertEqual(response.body, payload)

        let timeoutDelegate = BoundedHTTPStreamingDelegate(
            maxResponseBytes: 1024,
            redirectPolicy: .rejectAll,
            semaphore: DispatchSemaphore(value: 0)
        )
        XCTAssertThrowsError(try timeoutDelegate.takeResult()) { error in
            XCTAssertEqual(error as? BoundedHTTPStreamingError, .noResponse)
        }
        timeoutDelegate.recordTimeout()
        XCTAssertThrowsError(try timeoutDelegate.takeResult()) { error in
            XCTAssertEqual(error as? BoundedHTTPStreamingError, .timedOut)
        }
    }
}

extension BoundedHTTPStreamingDelegateTests {
    func testRequestLevelExecuteAsyncHandlesOwnedSessionSuccessAndReusedSessionRedirect() async throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/async-unified"))

        let okStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: okStubID) }
        let payload = Data(#"{"ok":true}"#.utf8)
        StubProviderStatusURLProtocol.register(id: okStubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Length": "\(payload.count)", "ETag": "\"async-v1\""],
                chunks: [payload]
            )
        }
        let okResponse = try await BoundedHTTPTransport.executeAsync(
            request: makeStubRequest(url: url, stubID: okStubID, timeout: 1.0),
            timeout: 1.0,
            maxResponseBytes: 1024,
            redirectPolicy: .sameHostHTTPS(maxRedirects: 2),
            configuration: makeStubConfiguration(timeout: 1.0)
        )
        XCTAssertEqual(okResponse.statusCode, 200)
        XCTAssertEqual(okResponse.etag, "\"async-v1\"")
        XCTAssertEqual(okResponse.body, payload)

        let reusedSession = makeStubSession(timeout: 5.0)
        let redirectStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: redirectStubID) }
        let redirectTarget = try XCTUnwrap(URL(string: "https://evil.example.com/redirect"))
        StubProviderStatusURLProtocol.register(id: redirectStubID) { _ in
            .redirect(statusCode: 302, location: redirectTarget)
        }
        do {
            _ = try await BoundedHTTPTransport.executeAsync(
                request: makeStubRequest(url: url, stubID: redirectStubID, timeout: 1.0),
                timeout: 1.0,
                maxResponseBytes: 1024,
                redirectPolicy: .sameHostHTTPS(maxRedirects: 2),
                configuration: reusedSession.configuration,
                session: reusedSession
            )
            XCTFail("Expected disallowedRedirect")
        } catch let error as BoundedHTTPStreamingError {
            XCTAssertEqual(error, .disallowedRedirect)
        }
    }

    func testRequestLevelExecuteAsyncEnforcesExplicitTimeout() async throws {
        let url = try XCTUnwrap(URL(string: "https://api.example.com/async-timeout"))
        let reusedSession = makeStubSession(timeout: 5.0)
        let hangStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: hangStubID) }
        StubProviderStatusURLProtocol.register(id: hangStubID) { _ in
            .hang {}
        }

        do {
            _ = try await BoundedHTTPTransport.executeAsync(
                request: makeStubRequest(url: url, stubID: hangStubID, timeout: 5.0),
                timeout: 0.15,
                maxResponseBytes: 1024,
                redirectPolicy: .rejectAll,
                configuration: reusedSession.configuration,
                session: reusedSession
            )
            XCTFail("Expected timedOut for stalled request")
        } catch let error as BoundedHTTPStreamingError {
            XCTAssertEqual(error, .timedOut)
        }
    }
}
