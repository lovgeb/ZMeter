import Foundation
import Network
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class ConcurrencyLockedBox<Value>: @unchecked Sendable {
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

final class LoopbackHTTPServerConcurrencyTests: XCTestCase {
    private let clientQueue = DispatchQueue(
        label: "com.zmeter.tests.loopback-concurrency-client",
        attributes: .concurrent
    )

    func testConcurrentWorkerDispatchAvoidsHeadOfLineBlocking() throws {
        let slowStarted = DispatchSemaphore(value: 0)
        let releaseSlow = DispatchSemaphore(value: 0)
        let completionOrder = ConcurrencyLockedBox<[String]>([])

        let (transport, port) = try startConcurrentTransport(timeout: 5) { request in
            if request.routePath == "/slow" {
                slowStarted.signal()
                _ = releaseSlow.wait(timeout: .now() + 4)
            }
            completionOrder.mutate { $0.append(request.routePath) }
            return LoopbackHTTPResponsePayload(
                LocalHTTPResponse.json(body: Data("{\"path\":\"\(request.routePath)\"}".utf8))
            )
        }
        defer { transport.stopSynchronously() }

        let slowDone = expectation(description: "Slow request finished")
        var slowResponse = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let req = "GET /slow HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
            slowResponse = (try? self.sendHTTPRequest(port: port, rawRequest: req)) ?? ""
            slowDone.fulfill()
        }

        XCTAssertEqual(slowStarted.wait(timeout: .now() + 3), .success)
        let fastResponse = try sendHTTPRequest(
            port: port,
            rawRequest: "GET /fast HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
        )
        XCTAssertTrue(fastResponse.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(fastResponse.contains("\"/fast\""))

        releaseSlow.signal()
        wait(for: [slowDone], timeout: 5)
        XCTAssertTrue(slowResponse.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertEqual(completionOrder.value, ["/fast", "/slow"])
    }

    func testWorkerTimeoutGuardsAgainstDoubleCompletion() throws {
        let workerGate = DispatchSemaphore(value: 0)
        let (transport, port) = try startConcurrentTransport(timeout: 0.25) { _ in
            _ = workerGate.wait(timeout: .now() + 2)
            return LoopbackHTTPResponsePayload(LocalHTTPResponse.json(body: Data("{\"late\":true}".utf8)))
        }
        defer {
            workerGate.signal()
            transport.stopSynchronously()
        }

        let req = "GET /hang HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
        let response = try sendHTTPRequest(port: port, rawRequest: req, timeout: 5)
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 408 Request Timeout\r\n"))
        workerGate.signal()

        let deadline = Date().addingTimeInterval(2)
        while transport.activeConnectionCount() > 0, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(transport.activeConnectionCount(), 0)
    }

    func testLoopbackHTTPServerServesLightEndpointsAlongsideHeavySessionsQuery() throws {
        let port = try allocateEphemeralPort()
        let stateBox = LocalAPIStateBox(initial: makeHeavyState(sessionCount: 250, turnsPerSession: 20))
        let cache = LocalAPIResponseCache()
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-concurrent-server-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let portFileURL = tempDir.appending(component: "api-port", directoryHint: .notDirectory)

        let listening = expectation(description: "Server listening")
        let server = LoopbackHTTPServer(stateBox: stateBox, responseCache: cache, portFileURL: portFileURL) { status in
            if case .listening = status { listening.fulfill() }
        }
        defer { server.stopSynchronously() }
        server.start(port: port)
        wait(for: [listening], timeout: 5)

        let heavyDone = expectation(description: "Heavy sessions response")
        var heavyResponse = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let req = "GET /v1/sessions?limit=250&include_turns=true HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
            heavyResponse = (try? self.sendHTTPRequest(port: port, rawRequest: req, timeout: 10)) ?? ""
            heavyDone.fulfill()
        }

        let healthResp = try sendHTTPRequest(
            port: port,
            rawRequest: "GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
        )
        let quotaResp = try sendHTTPRequest(
            port: port,
            rawRequest: "GET /v1/quota HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
        )
        wait(for: [heavyDone], timeout: 10)

        XCTAssertTrue(healthResp.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(quotaResp.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(heavyResponse.hasPrefix("HTTP/1.1 200 OK\r\n"))
    }
}

private extension LoopbackHTTPServerConcurrencyTests {
    func startConcurrentTransport(
        timeout: TimeInterval,
        onRequest: @escaping (LocalHTTPRequest) -> LoopbackHTTPResponsePayload
    ) throws -> (LoopbackHTTPTransport, Int) {
        let transport = LoopbackHTTPTransport(
            configuration: .init(
                queueLabel: "com.zmeter.tests.concurrent-ctrl.\(UUID().uuidString)",
                maxConcurrentConnections: 8,
                requestTimeoutSeconds: timeout,
                workerQueueLabel: "com.zmeter.tests.concurrent-worker.\(UUID().uuidString)"
            )
        )
        let ready = expectation(description: "Concurrent transport ready")
        let portBox = ConcurrencyLockedBox<Int?>(nil)
        transport.start(
            port: .any,
            handlers: .init(
                onReady: { port in
                    portBox.mutate { $0 = port }
                    ready.fulfill()
                },
                onFailure: { XCTFail("Unexpected transport error: \($0)") },
                onRequest: onRequest
            )
        )
        wait(for: [ready], timeout: 5)
        return try (transport, XCTUnwrap(portBox.value))
    }

    func allocateEphemeralPort() throws -> Int {
        let (probe, port) = try startConcurrentTransport(timeout: 5) { _ in
            LoopbackHTTPResponsePayload(LocalHTTPResponse.accepted())
        }
        probe.stopSynchronously()
        return port
    }

    func sendHTTPRequest(port: Int, rawRequest: String, timeout: TimeInterval = 5) throws -> String {
        let nwPort = try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(port)))
        let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        defer { connection.cancel() }

        let done = expectation(description: "Receive response on port \(port)")
        let buffer = ConcurrencyLockedBox(Data())
        let finished = ConcurrencyLockedBox(false)
        let completeOnce: () -> Void = {
            finished.mutate { isDone in
                guard !isDone else { return }
                isDone = true
                done.fulfill()
            }
        }
        connection.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                connection.send(content: Data(rawRequest.utf8), completion: .contentProcessed { error in
                    if error != nil { completeOnce() } else {
                        self?.readToEOF(connection: connection, into: buffer, complete: completeOnce)
                    }
                })
            } else if case .failed = state {
                completeOnce()
            } else if case .cancelled = state {
                completeOnce()
            }
        }
        connection.start(queue: clientQueue)
        wait(for: [done], timeout: timeout)
        return String(bytes: buffer.value, encoding: .utf8) ?? ""
    }

    func readToEOF(connection: NWConnection, into buffer: ConcurrencyLockedBox<Data>, complete: @escaping () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty { buffer.mutate { $0.append(data) } }
            if isComplete || error != nil {
                complete()
            } else {
                self?.readToEOF(connection: connection, into: buffer, complete: complete)
            }
        }
    }

    func makeHeavyState(sessionCount: Int, turnsPerSession: Int) -> LocalAPIStateSnapshot {
        let base = Date(timeIntervalSince1970: 1_770_000_000)
        var sessions: [IndexedSession] = []
        sessions.reserveCapacity(sessionCount)
        for index in 0 ..< sessionCount {
            let turns = (1 ... turnsPerSession).map { turnIndex in
                SessionTurnRecord(turnIndex: turnIndex, timestamp: base, model: "claude-sonnet-4-5", inputTokens: 100)
            }
            sessions.append(IndexedSession(
                id: "heavy-\(index)",
                agentID: "claude",
                dayKey: "2026-12-28",
                startedAt: base,
                endedAt: base.addingTimeInterval(60),
                primaryModel: "claude-sonnet-4-5",
                modelsUsed: ["claude-sonnet-4-5"],
                inputTokens: 1000,
                outputTokens: 500,
                turnCount: turnsPerSession,
                turns: turns
            ))
        }
        return LocalAPIStateSnapshot(
            cachedSnapshot: CachedSnapshot(generatedAt: base),
            sessions: sessions,
            capturedAt: base
        )
    }
}
