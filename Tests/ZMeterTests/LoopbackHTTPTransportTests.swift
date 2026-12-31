import Foundation
import Network
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initialValue: Value) {
        storage = initialValue
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(&storage)
    }
}

final class LoopbackHTTPTransportTests: XCTestCase {
    private let clientQueue = DispatchQueue(label: "com.zmeter.tests.loopback-transport-client")

    private func connectAndWaitUntilReady(port: Int, timeout: TimeInterval = 5) throws -> NWConnection {
        let nwPort = try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(port)))
        let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        let readyExpectation = expectation(description: "Client connection ready")
        let didFulfill = LockedBox(false)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled:
                didFulfill.mutate { fulfilled in
                    guard !fulfilled else { return }
                    fulfilled = true
                    readyExpectation.fulfill()
                }
            default:
                break
            }
        }
        connection.start(queue: clientQueue)
        wait(for: [readyExpectation], timeout: timeout)
        return connection
    }

    private func readToEOF(connection: NWConnection, into buffer: LockedBox<Data>, finish: @escaping () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                buffer.mutate { $0.append(data) }
            }
            if isComplete || error != nil {
                finish()
            } else {
                self.readToEOF(connection: connection, into: buffer, finish: finish)
            }
        }
    }

    private func sendAndReadAll(
        connection: NWConnection,
        chunks: [Data],
        closeWriteAfterSend: Bool = false,
        timeout: TimeInterval = 5
    ) -> Data {
        let doneExpectation = expectation(description: "Receive full HTTP response")
        let responseBuffer = LockedBox(Data())
        let didFinish = LockedBox(false)
        let finish: () -> Void = {
            didFinish.mutate { finished in
                guard !finished else { return }
                finished = true
                doneExpectation.fulfill()
            }
        }

        func sendChunk(at index: Int) {
            guard index < chunks.count else {
                readToEOF(connection: connection, into: responseBuffer, finish: finish)
                return
            }
            let isLast = index == chunks.count - 1
            let isFinal = isLast && closeWriteAfterSend
            connection.send(
                content: chunks[index],
                contentContext: isFinal ? .finalMessage : .defaultMessage,
                isComplete: isFinal,
                completion: .contentProcessed { error in
                    if error != nil {
                        finish()
                    } else if isLast {
                        self.readToEOF(connection: connection, into: responseBuffer, finish: finish)
                    } else {
                        self.clientQueue.asyncAfter(deadline: .now() + 0.02) { sendChunk(at: index + 1) }
                    }
                }
            )
        }

        sendChunk(at: 0)
        wait(for: [doneExpectation], timeout: timeout)
        return responseBuffer.value
    }

    private func decodeUTF8(_ data: Data) throws -> String {
        try XCTUnwrap(String(bytes: data, encoding: .utf8))
    }

    private func startTransport(
        maxConcurrentConnections: Int = 8,
        requestTimeoutSeconds: TimeInterval = 5,
        shouldAcceptConnection: (() -> Bool)? = nil,
        onRequest: @escaping (LocalHTTPRequest) -> LoopbackHTTPResponsePayload,
        onIncompleteEOF: (() -> LoopbackHTTPResponsePayload?)? = nil
    ) throws -> (LoopbackHTTPTransport, Int) {
        let transport = LoopbackHTTPTransport(
            configuration: .init(
                queueLabel: "com.zmeter.tests.loopback-transport.\(UUID().uuidString)",
                maxConcurrentConnections: maxConcurrentConnections,
                requestTimeoutSeconds: requestTimeoutSeconds
            )
        )
        let readyExpectation = expectation(description: "LoopbackHTTPTransport ready")
        let boundPortBox = LockedBox<Int?>(nil)
        var handlers = LoopbackHTTPTransport.Handlers(
            onReady: { port in
                boundPortBox.mutate { $0 = port }
                readyExpectation.fulfill()
            },
            onFailure: { XCTFail("Unexpected transport failure: \($0)") },
            shouldAcceptConnection: shouldAcceptConnection,
            onRequest: onRequest
        )
        if let onIncompleteEOF {
            handlers.onIncompleteEOF = onIncompleteEOF
        }
        transport.start(port: .any, handlers: handlers)
        wait(for: [readyExpectation], timeout: 5)
        let port = try XCTUnwrap(boundPortBox.value)
        XCTAssertGreaterThan(port, 0)
        return (transport, port)
    }

    func testStartupAndSynchronousShutdown() throws {
        let (transport, port) = try startTransport(onRequest: { request in
            LoopbackHTTPResponsePayload(
                LocalHTTPResponse.json(body: Data("{\"path\":\"\(request.routePath)\"}".utf8))
            )
        })
        defer { transport.stopSynchronously() }

        let connection = try connectAndWaitUntilReady(port: port)
        defer { connection.cancel() }

        let rawRequest = Data("GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8)
        let responseText = try decodeUTF8(sendAndReadAll(connection: connection, chunks: [rawRequest]))
        XCTAssertTrue(responseText.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(responseText.contains("{\"path\":\"/ping\"}"))

        var didRunStopCallback = false
        transport.stopSynchronously { didRunStopCallback = true }
        XCTAssertTrue(didRunStopCallback)
        XCTAssertEqual(transport.activeConnectionCount(), 0)
    }

    func testIncrementalRequestParsingAcrossMultipleChunks() throws {
        let receivedRequest = LockedBox<LocalHTTPRequest?>(nil)
        let (transport, port) = try startTransport(onRequest: { request in
            receivedRequest.mutate { $0 = request }
            return LoopbackHTTPResponsePayload(LocalHTTPResponse.json(body: request.body))
        })
        defer { transport.stopSynchronously() }

        let connection = try connectAndWaitUntilReady(port: port)
        defer { connection.cancel() }

        let body = Data("{\"hello\":\"incremental-loopback\"}".utf8)
        let chunk1 = Data("POST /echo HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n".utf8)
        let chunk2 = Data("Content-Length: \(body.count)\r\n\r\n".utf8) + body.prefix(10)
        let chunk3 = Data(body.dropFirst(10))

        let responseText = try decodeUTF8(sendAndReadAll(connection: connection, chunks: [chunk1, chunk2, chunk3]))
        XCTAssertTrue(responseText.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(responseText.contains("{\"hello\":\"incremental-loopback\"}"))
        let captured = try XCTUnwrap(receivedRequest.value)
        XCTAssertEqual(captured.method, "POST")
        XCTAssertEqual(captured.routePath, "/echo")
        XCTAssertEqual(captured.body, body)
    }

    func testPostSendCallbackOrdering() throws {
        let events = LockedBox<[String]>([])
        let afterSendExpectation = expectation(description: "afterSend invoked after response processed")

        let (transport, port) = try startTransport(onRequest: { _ in
            events.mutate { $0.append("onRequest") }
            return LoopbackHTTPResponsePayload(LocalHTTPResponse.json(body: Data("{\"ok\":true}".utf8))) {
                events.mutate { $0.append("afterSend") }
                afterSendExpectation.fulfill()
            }
        })
        defer { transport.stopSynchronously() }

        let connection = try connectAndWaitUntilReady(port: port)
        defer { connection.cancel() }

        let rawRequest = Data("GET /ordered HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8)
        let responseText = try decodeUTF8(sendAndReadAll(connection: connection, chunks: [rawRequest]))
        wait(for: [afterSendExpectation], timeout: 5)

        XCTAssertTrue(responseText.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertEqual(events.value, ["onRequest", "afterSend"])
    }

    func testConcurrentConnectionCapEnforcement() throws {
        let (transport, port) = try startTransport(
            maxConcurrentConnections: 2,
            onRequest: { _ in LoopbackHTTPResponsePayload(LocalHTTPResponse.json(body: Data("{\"ok\":true}".utf8))) }
        )
        defer { transport.stopSynchronously() }

        let held1 = try connectAndWaitUntilReady(port: port)
        let held2 = try connectAndWaitUntilReady(port: port)
        defer {
            held1.cancel()
            held2.cancel()
        }

        let partialHeader = Data("GET /hold HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n".utf8)
        let send1Done = expectation(description: "Send partial header 1")
        let send2Done = expectation(description: "Send partial header 2")
        held1.send(content: partialHeader, completion: .contentProcessed { _ in send1Done.fulfill() })
        held2.send(content: partialHeader, completion: .contentProcessed { _ in send2Done.fulfill() })
        wait(for: [send1Done, send2Done], timeout: 5)

        let deadline = Date().addingTimeInterval(2)
        while transport.activeConnectionCount() < 2, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(transport.activeConnectionCount(), 2)

        let overflow = try connectAndWaitUntilReady(port: port)
        defer { overflow.cancel() }
        let overflowRequest = Data("GET /overflow HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8)
        XCTAssertTrue(sendAndReadAll(connection: overflow, chunks: [overflowRequest]).isEmpty)

        let finishHeld1 = try decodeUTF8(sendAndReadAll(connection: held1, chunks: [Data("\r\n".utf8)]))
        XCTAssertTrue(finishHeld1.hasPrefix("HTTP/1.1 200 OK\r\n"))

        let afterRelease = try connectAndWaitUntilReady(port: port)
        defer { afterRelease.cancel() }
        let okResponse = try decodeUTF8(sendAndReadAll(connection: afterRelease, chunks: [overflowRequest]))
        XCTAssertTrue(okResponse.hasPrefix("HTTP/1.1 200 OK\r\n"))
    }

    func testIncompleteEOFPolicies() throws {
        let (jsonTransport, jsonPort) = try startTransport(onRequest: { _ in
            LoopbackHTTPResponsePayload(LocalHTTPResponse.accepted())
        })
        defer { jsonTransport.stopSynchronously() }

        let jsonConnection = try connectAndWaitUntilReady(port: jsonPort)
        defer { jsonConnection.cancel() }
        let partial = Data("GET /incomplete HTTP/1.1\r\nHost: 127.0.0.1:\(jsonPort)\r\n".utf8)
        let jsonEOFText = try decodeUTF8(
            sendAndReadAll(connection: jsonConnection, chunks: [partial], closeWriteAfterSend: true)
        )
        XCTAssertTrue(jsonEOFText.hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
        XCTAssertTrue(jsonEOFText.contains("Incomplete HTTP request."))

        let (silentTransport, silentPort) = try startTransport(
            onRequest: { _ in LoopbackHTTPResponsePayload(LocalHTTPResponse.accepted()) },
            onIncompleteEOF: { nil }
        )
        defer { silentTransport.stopSynchronously() }

        let silentConnection = try connectAndWaitUntilReady(port: silentPort)
        defer { silentConnection.cancel() }
        let silentResponse = sendAndReadAll(
            connection: silentConnection,
            chunks: [partial],
            closeWriteAfterSend: true
        )
        XCTAssertTrue(silentResponse.isEmpty)
    }
}

extension LoopbackHTTPTransportTests {
    func testOAuthLoopbackListenerDeliversCallbackAndStops() throws {
        let readyExpectation = expectation(description: "OAuth listener ready")
        let callbackExpectation = expectation(description: "OAuth callback delivered")
        let portBox = LockedBox<Int?>(nil)
        let callbackTargetBox = LockedBox<String?>(nil)

        let listener = OAuthLoopbackListener(
            expectedPath: "/auth/callback",
            expectedState: "state-xyz",
            onReady: { port in
                portBox.mutate { $0 = port }
                readyExpectation.fulfill()
            },
            onCallback: { target in
                callbackTargetBox.mutate { $0 = target }
                callbackExpectation.fulfill()
            },
            onError: { XCTFail("Unexpected OAuth listener error: \($0)") }
        )
        defer { listener.stopSynchronously() }

        listener.start(timeout: 10)
        wait(for: [readyExpectation], timeout: 5)
        let port = try XCTUnwrap(portBox.value)

        let connection = try connectAndWaitUntilReady(port: port)
        defer { connection.cancel() }
        let target = "/auth/callback?code=auth-42&state=state-xyz"
        let request = Data("GET \(target) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n".utf8)
        let responseText = try decodeUTF8(sendAndReadAll(connection: connection, chunks: [request]))
        wait(for: [callbackExpectation], timeout: 5)

        XCTAssertTrue(responseText.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(responseText.contains("ZMeter Sign-In Received"))
        XCTAssertEqual(callbackTargetBox.value, target)
    }

    func testLoopbackHTTPServerLifecycleAndHealthRoute() throws {
        let (probeTransport, freePort) = try startTransport(onRequest: { _ in
            LoopbackHTTPResponsePayload(LocalHTTPResponse.accepted())
        })
        probeTransport.stopSynchronously()

        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-loopback-server-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let portFileURL = tempDir.appending(component: "api-port", directoryHint: .notDirectory)

        let listeningExpectation = expectation(description: "LoopbackHTTPServer listening")
        let statuses = LockedBox<[LocalAPIServerStatus]>([])
        let server = LoopbackHTTPServer(stateBox: LocalAPIStateBox(), portFileURL: portFileURL) { status in
            statuses.mutate { $0.append(status) }
            if case .listening = status {
                listeningExpectation.fulfill()
            }
        }
        defer { server.stopSynchronously() }

        server.start(port: freePort)
        wait(for: [listeningExpectation], timeout: 5)
        XCTAssertEqual(LocalAPIPortFile.read(from: portFileURL), freePort)

        let connection = try connectAndWaitUntilReady(port: freePort)
        defer { connection.cancel() }
        let healthRequest = Data("GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1:\(freePort)\r\n\r\n".utf8)
        let responseText = try decodeUTF8(sendAndReadAll(connection: connection, chunks: [healthRequest]))
        XCTAssertTrue(responseText.hasPrefix("HTTP/1.1 200 OK\r\n"))

        server.stopSynchronously()
        XCTAssertNil(LocalAPIPortFile.read(from: portFileURL))
        XCTAssertEqual(statuses.value.last, .stopped)
    }
}
