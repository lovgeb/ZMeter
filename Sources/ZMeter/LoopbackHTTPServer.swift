import Foundation
import Network
import ZMeterCore

/// Live lifecycle status of the opt-in loopback HTTP/MCP server.
enum LocalAPIServerStatus: Equatable, Sendable {
    case stopped
    case starting(port: Int)
    case listening(port: Int)
    case portConflict(port: Int)
    case failed(port: Int, message: String)

    var activePort: Int? {
        switch self {
        case let .listening(port):
            port
        case .stopped, .starting, .portConflict, .failed:
            nil
        }
    }

    var conflictingPort: Int? {
        switch self {
        case let .portConflict(port):
            port
        case .stopped, .starting, .listening, .failed:
            nil
        }
    }
}

/// Opt-in, read-only HTTP/1.1 & Streamable HTTP MCP listener bound strictly to IPv4 `127.0.0.1`.
/// All socket accept, read, parse, and response serialization run on a dedicated background queue
/// and never block `@MainActor`.
final class LoopbackHTTPServer: @unchecked Sendable {
    private static let maxConcurrentConnections = 32

    private let stateBox: LocalAPIStateBox
    private let portFileURL: URL
    private let queue = DispatchQueue(label: "com.zmeter.local-api", qos: .utility)
    private let onStatusChange: @Sendable (LocalAPIServerStatus) -> Void

    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: ConnectionSession] = [:]
    private var configuredPort: Int?
    private var didWritePortFile = false

    init(
        stateBox: LocalAPIStateBox,
        portFileURL: URL = LocalAPIPortFile.defaultURL,
        onStatusChange: @escaping @Sendable (LocalAPIServerStatus) -> Void
    ) {
        self.stateBox = stateBox
        self.portFileURL = portFileURL
        self.onStatusChange = onStatusChange
    }

    deinit {
        listener?.cancel()
        for session in activeConnections.values {
            session.cancel()
        }
    }

    func start(port rawPort: Int) {
        let port = QuotaDisplaySettings.sanitizeLocalAPIPort(rawPort)
        queue.async { [weak self] in
            self?.startOnQueue(port: port)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue(notify: true)
        }
    }

    /// Synchronous shutdown used during `applicationWillTerminate` to ensure the listener
    /// and port discovery file are cleaned up before process exit.
    func stopSynchronously() {
        queue.sync {
            stopOnQueue(notify: true)
        }
    }

    private func startOnQueue(port: Int) {
        stopOnQueue(notify: false)
        configuredPort = port
        onStatusChange(.starting(port: port))

        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            onStatusChange(.failed(port: port, message: "Invalid port \(port)."))
            return
        }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: nwPort
        )

        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters)
        } catch {
            handleListenerError(error, port: port)
            return
        }

        listener = newListener
        newListener.stateUpdateHandler = { [weak self] state in
            self?.handleListenerState(state, listener: newListener, requestedPort: port)
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.acceptConnection(connection, port: port)
        }
        newListener.start(queue: queue)
    }

    private func stopOnQueue(notify: Bool) {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        configuredPort = nil

        for session in activeConnections.values {
            session.cancel()
        }
        activeConnections.removeAll()

        if didWritePortFile {
            LocalAPIPortFile.remove(at: portFileURL)
            didWritePortFile = false
        }
        if notify {
            onStatusChange(.stopped)
        }
    }

    private func handleListenerState(
        _ state: NWListener.State,
        listener activeListener: NWListener,
        requestedPort: Int
    ) {
        guard listener === activeListener else { return }
        switch state {
        case .ready:
            let boundPort = activeListener.port.map { Int($0.rawValue) } ?? requestedPort
            configuredPort = boundPort
            do {
                try LocalAPIPortFile.write(port: boundPort, to: portFileURL)
                didWritePortFile = true
            } catch {
                ZMeterLogger.shared.warning(
                    "Failed to write local API port file: \(error.localizedDescription)",
                    category: "local-api",
                    stage: "port-file"
                )
            }
            onStatusChange(.listening(port: boundPort))
        case let .failed(error):
            handleListenerError(error, port: requestedPort)
        case .cancelled:
            break
        case .setup, .waiting:
            break
        @unknown default:
            break
        }
    }

    private func handleListenerError(_ error: Error, port: Int) {
        stopOnQueue(notify: false)
        if Self.isAddressInUse(error) {
            onStatusChange(.portConflict(port: port))
            return
        }
        onStatusChange(.failed(port: port, message: ZMeterLogger.redact(error.localizedDescription)))
    }

    private static func isAddressInUse(_ error: Error) -> Bool {
        if case let NWError.posix(code) = error {
            return code == .EADDRINUSE
        }
        let nsError = error as NSError
        return nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(POSIXErrorCode.EADDRINUSE.rawValue)
    }

    private func acceptConnection(_ connection: NWConnection, port: Int) {
        guard activeConnections.count < Self.maxConcurrentConnections else {
            connection.cancel()
            return
        }
        let session = ConnectionSession(
            connection: connection,
            port: port,
            queue: queue,
            stateBox: stateBox
        )
        let key = ObjectIdentifier(session)
        activeConnections[key] = session
        session.onComplete = { [weak self] in
            self?.activeConnections.removeValue(forKey: key)
        }
        session.start()
    }
}

private final class ConnectionSession {
    private let connection: NWConnection
    private let port: Int
    private let queue: DispatchQueue
    private let stateBox: LocalAPIStateBox
    private var buffer = Data()
    private var timeoutWorkItem: DispatchWorkItem?
    private var finished = false
    var onComplete: (() -> Void)?

    init(
        connection: NWConnection,
        port: Int,
        queue: DispatchQueue,
        stateBox: LocalAPIStateBox
    ) {
        self.connection = connection
        self.port = port
        self.queue = queue
        self.stateBox = stateBox
    }

    func start() {
        let timeoutItem = DispatchWorkItem { [weak self] in
            self?.sendAndClose(LocalHTTPResponse.error(
                statusCode: 408,
                reasonPhrase: "Request Timeout",
                message: "HTTP request timed out."
            ))
        }
        timeoutWorkItem = timeoutItem
        queue.asyncAfter(
            deadline: .now() + LocalAPIHTTPConstants.requestTimeoutSeconds,
            execute: timeoutItem
        )

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.finish()
            case .setup, .waiting, .preparing, .ready:
                break
            @unknown default:
                break
            }
        }
        connection.start(queue: queue)
        receiveNextChunk()
    }

    func cancel() {
        finish()
    }

    private func receiveNextChunk() {
        guard !finished else { return }
        let remaining = max(1, (LocalAPIHTTPConstants.maxRequestBytes + 1) - buffer.count)
        let chunkLimit = min(16384, remaining)
        connection
            .receive(minimumIncompleteLength: 1, maximumLength: chunkLimit) { [weak self] data, _, isComplete, error in
                guard let self, !finished else { return }
                if let data, !data.isEmpty {
                    buffer.append(data)
                }
                if error != nil {
                    finish()
                    return
                }

                let parseState = LocalHTTPParser.parseIncremental(buffer)
                switch parseState {
                case let .complete(request):
                    let snapshot = stateBox.snapshot
                    let response = LocalAPIRouter.handle(request, state: snapshot, expectedPort: port)
                    sendAndClose(response)
                case let .failed(errorResponse):
                    sendAndClose(errorResponse)
                case .incomplete:
                    if isComplete {
                        if buffer.isEmpty {
                            finish()
                        } else {
                            sendAndClose(LocalHTTPResponse.error(
                                statusCode: 400,
                                reasonPhrase: "Bad Request",
                                message: "Incomplete HTTP request."
                            ))
                        }
                    } else {
                        receiveNextChunk()
                    }
                }
            }
    }

    private func sendAndClose(_ response: LocalHTTPResponse) {
        guard !finished else { return }
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        let payload = response.serialized()
        connection.send(
            content: payload,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] _ in
                self?.finish()
            }
        )
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        let completion = onComplete
        onComplete = nil
        completion?()
    }
}
