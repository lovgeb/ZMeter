import Foundation
import XCTest
@testable import ZMeterCore

extension ProviderStatusTransportTests {
    func testTransportAllowsExactLimitBodiesAndZeroByteEmptyResponse() async throws {
        let url = try XCTUnwrap(URL(string: "https://status.claude.com/api/v2/status.json"))
        let exactBody = Data(repeating: 0x7A, count: 64)

        let declaredStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: declaredStubID) }
        StubProviderStatusURLProtocol.register(id: declaredStubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Length": "\(exactBody.count)", "ETag": "\"exact\""],
                chunks: [exactBody]
            )
        }
        let transport = URLSessionProviderStatusTransport(session: makeStubSession(), maxResponseBytes: 64)
        let declaredResponse = try await transport.fetch(makeStubRequest(url: url, stubID: declaredStubID))
        XCTAssertEqual(declaredResponse.statusCode, 200)
        XCTAssertEqual(declaredResponse.etag, "\"exact\"")
        XCTAssertEqual(declaredResponse.body, exactBody)

        let chunkedStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: chunkedStubID) }
        StubProviderStatusURLProtocol.register(id: chunkedStubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Type": "application/json"],
                chunks: [Data(repeating: 0x61, count: 32), Data(repeating: 0x62, count: 32)]
            )
        }
        let chunkedResponse = try await transport.fetch(makeStubRequest(url: url, stubID: chunkedStubID))
        XCTAssertEqual(chunkedResponse.body.count, 64)
        XCTAssertEqual(chunkedResponse.body, Data(repeating: 0x61, count: 32) + Data(repeating: 0x62, count: 32))

        let zeroCapStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: zeroCapStubID) }
        StubProviderStatusURLProtocol.register(id: zeroCapStubID) { _ in
            .response(statusCode: 304, headers: ["ETag": "\"empty\""], chunks: [])
        }
        let zeroCapTransport = URLSessionProviderStatusTransport(session: makeStubSession(), maxResponseBytes: 0)
        let emptyResponse = try await zeroCapTransport.fetch(makeStubRequest(url: url, stubID: zeroCapStubID))
        XCTAssertEqual(emptyResponse.statusCode, 304)
        XCTAssertEqual(emptyResponse.etag, "\"empty\"")
        XCTAssertTrue(emptyResponse.body.isEmpty)
    }

    func testTransportAssemblesMultiChunkPayload() async throws {
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }
        let url = try XCTUnwrap(URL(string: "https://status.claude.com/api/v2/status.json"))
        let chunks = [
            Data("{\"status\":".utf8),
            Data("{\"indicator\":\"none\",".utf8),
            Data("\"description\":\"All Systems Operational\"}}".utf8)
        ]
        StubProviderStatusURLProtocol.register(id: stubID) { _ in
            .response(
                statusCode: 200,
                headers: ["Content-Type": "application/json", "ETag": "\"chunked-v1\""],
                chunks: chunks
            )
        }

        let transport = URLSessionProviderStatusTransport(session: makeStubSession())
        let response = try await transport.fetch(makeStubRequest(url: url, stubID: stubID))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(response.etag, "\"chunked-v1\"")
        XCTAssertEqual(response.body, chunks.reduce(into: Data()) { $0.append($1) })
    }

    func testTransportRejectsNonHTTPResponse() async throws {
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }
        let url = try XCTUnwrap(URL(string: "https://status.claude.com/api/v2/status.json"))
        StubProviderStatusURLProtocol.register(id: stubID) { _ in
            .nonHTTPResponse(data: Data("raw".utf8))
        }

        let transport = URLSessionProviderStatusTransport(session: makeStubSession())
        do {
            _ = try await transport.fetch(makeStubRequest(url: url, stubID: stubID))
            XCTFail("Expected invalidResponse for non-HTTP URLResponse")
        } catch let error as ProviderStatusTransportError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testTransportCancelsInFlightAndPreCancelledFetch() async throws {
        let url = try XCTUnwrap(URL(string: "https://status.claude.com/api/v2/status.json"))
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

        let transport = URLSessionProviderStatusTransport(session: makeStubSession())
        let request = makeStubRequest(url: url, stubID: stubID)
        let inFlightTask = Task {
            try await transport.fetch(request)
        }
        for await _ in startedStream {
            break
        }
        inFlightTask.cancel()
        do {
            _ = try await inFlightTask.value
            XCTFail("Expected cancellation error for in-flight fetch")
        } catch is CancellationError {
            // Expected on macOS streaming transport.
        } catch let error as URLError where error.code == .cancelled {
            // Acceptable fallback on FoundationNetworking.
        }

        let preCancelledStubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: preCancelledStubID) }
        StubProviderStatusURLProtocol.register(id: preCancelledStubID) { _ in
            .response(statusCode: 200, headers: [:], chunks: [Data("ok".utf8)])
        }
        let preCancelledRequest = makeStubRequest(url: url, stubID: preCancelledStubID)
        let preCancelledTask = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            return try await transport.fetch(preCancelledRequest)
        }
        preCancelledTask.cancel()
        do {
            _ = try await preCancelledTask.value
            XCTFail("Expected CancellationError for pre-cancelled fetch")
        } catch is CancellationError {
            // Expected.
        } catch let error as URLError where error.code == .cancelled {
            // Acceptable fallback on FoundationNetworking.
        }
    }

    func testTransportStreamsOneMiBMultiChunkBodyBenchmark() async throws {
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }
        let url = try XCTUnwrap(URL(string: "https://www.google.com/appsstatus/dashboard/incidents.json"))

        let chunkCount = 64
        let chunkSize = URLSessionProviderStatusTransport.defaultMaxResponseBytes / chunkCount
        let chunks = (0 ..< chunkCount).map { index in
            Data(repeating: UInt8(truncatingIfNeeded: index &+ 1), count: chunkSize)
        }
        let expectedBody = chunks.reduce(
            into: Data(capacity: URLSessionProviderStatusTransport.defaultMaxResponseBytes)
        ) {
            $0.append($1)
        }
        StubProviderStatusURLProtocol.register(id: stubID) { _ in
            .response(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: chunks)
        }

        let transport = URLSessionProviderStatusTransport(session: makeStubSession())
        let request = makeStubRequest(url: url, stubID: stubID)

        // Warm up once before measuring steady-state chunked streaming.
        let warmup = try await transport.fetch(request)
        XCTAssertEqual(warmup.body.count, URLSessionProviderStatusTransport.defaultMaxResponseBytes)

        let iterations = 5
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0 ..< iterations {
            let response = try await transport.fetch(request)
            XCTAssertEqual(response.statusCode, 200)
            XCTAssertEqual(response.body, expectedBody)
        }
        let averageElapsed = (CFAbsoluteTimeGetCurrent() - start) / Double(iterations)
        XCTAssertLessThan(
            averageElapsed,
            1.0,
            "1 MiB multi-chunk fetch should complete well under 1s (measured avg: \(averageElapsed * 1000) ms)"
        )
    }

    func testTransportEnforcesRequestTimeoutIntervalViaDelegateTimer() async throws {
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }
        let url = try XCTUnwrap(URL(string: "https://status.claude.com/api/v2/status.json"))
        StubProviderStatusURLProtocol.register(id: stubID) { _ in
            .hang {}
        }

        let transport = URLSessionProviderStatusTransport(session: makeStubSession())
        var request = makeStubRequest(url: url, stubID: stubID)
        request.timeoutInterval = 0.15

        do {
            _ = try await transport.fetch(request)
            XCTFail("Expected URLError(.timedOut) for stalled provider status request")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
    }
}
