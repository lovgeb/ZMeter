import Foundation
import Network
import ZMeterCore

/// Serialized HTTP/1.1 response payload paired with an optional post-send callback
/// invoked on the transport serial queue after the response finishes writing.
struct LoopbackHTTPResponsePayload {
    let data: Data
    let afterSend: (() -> Void)?

    init(data: Data, afterSend: (() -> Void)? = nil) {
        self.data = data
        self.afterSend = afterSend
    }

    init(_ response: LocalHTTPResponse, afterSend: (() -> Void)? = nil) {
        data = response.serialized()
        self.afterSend = afterSend
    }
}

/// Shared IPv4 loopback (`127.0.0.1`) HTTP/1.1 listener transport owning a serial `DispatchQueue`,
/// an `NWListener`, bounded concurrent connection tracking, and incremental request framing.
/// All listener and socket lifecycle callbacks execute on `queue`; when `workerQueueLabel` is set,
/// request handling and response serialization execute concurrently on a dedicated worker queue and
/// hop back to `queue` to send the response and cancel the connection timeout.
final class LoopbackHTTPTransport: @unchecked Sendable {
    struct Configuration: Sendable {
        let queueLabel: String
        let maxConcurrentConnections: Int
        var requestTimeoutSeconds: TimeInterval = LocalAPIHTTPConstants.requestTimeoutSeconds
        var workerQueueLabel: String?
    }

    struct Handlers {
        var onReady: ((Int?) -> Void)?
        var onFailure: ((Error) -> Void)?
        var shouldAcceptConnection: (() -> Bool)?
        var onRequest: (LocalHTTPRequest) -> LoopbackHTTPResponsePayload
        var onParseFailure: (LocalHTTPResponse) -> LoopbackHTTPResponsePayload = { LoopbackHTTPResponsePayload($0) }
        var onTimeout: () -> LoopbackHTTPResponsePayload = {
            LoopbackHTTPResponsePayload(
                .error(statusCode: 408, reasonPhrase: "Request Timeout", message: "HTTP request timed out.")
            )
        }

        var onIncompleteEOF: () -> LoopbackHTTPResponsePayload? = {
            LoopbackHTTPResponsePayload(
                .error(statusCode: 400, reasonPhrase: "Bad Request", message: "Incomplete HTTP request.")
            )
        }
    }

    let queue: DispatchQueue
    private let workerQueue: DispatchQueue?
    private let maxConcurrentConnections: Int
    private let requestTimeoutSeconds: TimeInterval

    private var listener: NWListener?
    private var activeConnections: [ObjectIdentifier: LoopbackHTTPConnection] = [:]
    private var activeHandlers: Handlers?

    init(configuration: Configuration) {
        queue = DispatchQueue(label: configuration.queueLabel, qos: .utility)
        workerQueue = configuration.workerQueueLabel.map {
            DispatchQueue(label: $0, qos: .utility, attributes: .concurrent)
        }
        maxConcurrentConnections = max(1, configuration.maxConcurrentConnections)
        requestTimeoutSeconds = configuration.requestTimeoutSeconds
    }

    deinit {
        stopOnQueue()
    }

    func start(port: NWEndpoint.Port = .any, handlers: Handlers) {
        queue.async { [weak self] in
            self?.startOnQueue(port: port, handlers: handlers)
        }
    }

    func startOnQueue(port: NWEndpoint.Port = .any, handlers: Handlers) {
        stopOnQueue()
        activeHandlers = handlers

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)

        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters)
        } catch {
            stopOnQueue()
            handlers.onFailure?(error)
            return
        }

        listener = newListener
        newListener.stateUpdateHandler = { [weak self] state in
            self?.handleListenerState(state, listener: newListener)
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.acceptConnection(connection)
        }
        newListener.start(queue: queue)
    }

    func stop(onStopped: (() -> Void)? = nil) {
        queue.async { [weak self] in
            self?.stopOnQueue()
            onStopped?()
        }
    }

    func stopSynchronously(onStopped: () -> Void = {}) {
        queue.sync {
            stopOnQueue()
            onStopped()
        }
    }

    func stopOnQueue() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        activeHandlers = nil

        let sessions = Array(activeConnections.values)
        activeConnections.removeAll()
        for session in sessions {
            session.cancel()
        }
    }

    func activeConnectionCount() -> Int {
        queue.sync { activeConnections.count }
    }

    private func handleListenerState(_ state: NWListener.State, listener activeListener: NWListener) {
        guard listener === activeListener else { return }
        switch state {
        case .ready:
            activeHandlers?.onReady?(activeListener.port.map { Int($0.rawValue) })
        case let .failed(error):
            let failureHandler = activeHandlers?.onFailure
            stopOnQueue()
            failureHandler?(error)
        case .cancelled, .setup, .waiting:
            break
        @unknown default:
            break
        }
    }

    private func acceptConnection(_ connection: NWConnection) {
        guard let handlers = activeHandlers else {
            connection.cancel()
            return
        }
        let allowed = handlers.shouldAcceptConnection?() ?? true
        guard allowed, activeConnections.count < maxConcurrentConnections else {
            connection.cancel()
            return
        }
        let session = LoopbackHTTPConnection(
            connection: connection,
            queue: queue,
            workerQueue: workerQueue,
            timeoutSeconds: requestTimeoutSeconds,
            handlers: handlers
        )
        let key = ObjectIdentifier(session)
        activeConnections[key] = session
        session.onComplete = { [weak self] in
            self?.activeConnections.removeValue(forKey: key)
        }
        session.start()
    }
}

private final class LoopbackHTTPConnection {
    private static let readChunkLimit = 16384

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let workerQueue: DispatchQueue?
    private let timeoutSeconds: TimeInterval
    private let handlers: LoopbackHTTPTransport.Handlers

    private var buffer = Data()
    private var timeoutWorkItem: DispatchWorkItem?
    private var isHandlingRequest = false
    private var isSending = false
    private var finished = false
    var onComplete: (() -> Void)?

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        workerQueue: DispatchQueue?,
        timeoutSeconds: TimeInterval,
        handlers: LoopbackHTTPTransport.Handlers
    ) {
        self.connection = connection
        self.queue = queue
        self.workerQueue = workerQueue
        self.timeoutSeconds = timeoutSeconds
        self.handlers = handlers
    }

    func start() {
        let timeoutItem = DispatchWorkItem { [weak self] in
            guard let self, !finished, !isSending else { return }
            sendAndClose(handlers.onTimeout())
        }
        timeoutWorkItem = timeoutItem
        queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.finish()
            } else if case .cancelled = state {
                self?.finish()
            }
        }
        connection.start(queue: queue)
        receiveNextChunk()
    }

    func cancel() {
        finish()
    }

    private func receiveNextChunk() {
        guard !finished, !isSending, !isHandlingRequest else { return }
        let remaining = max(1, (LocalAPIHTTPConstants.maxRequestBytes + 1) - buffer.count)
        let chunkLimit = min(Self.readChunkLimit, remaining)
        connection
            .receive(minimumIncompleteLength: 1, maximumLength: chunkLimit) { [weak self] data, _, isComplete, error in
                guard let self, !finished, !isSending, !isHandlingRequest else { return }
                if let data, !data.isEmpty {
                    buffer.append(data)
                }
                if error != nil {
                    finish()
                    return
                }

                switch LocalHTTPParser.parseIncremental(buffer) {
                case let .complete(request):
                    dispatchRequest(request)
                case let .failed(errorResponse):
                    sendAndClose(handlers.onParseFailure(errorResponse))
                case .incomplete:
                    if isComplete {
                        if !buffer.isEmpty, let payload = handlers.onIncompleteEOF() {
                            sendAndClose(payload)
                        } else {
                            finish()
                        }
                    } else {
                        receiveNextChunk()
                    }
                }
            }
    }

    private func dispatchRequest(_ request: LocalHTTPRequest) {
        guard !finished, !isSending, !isHandlingRequest else { return }
        isHandlingRequest = true
        guard let workerQueue else {
            sendAndClose(handlers.onRequest(request))
            return
        }
        let onRequest = handlers.onRequest
        let controlQueue = queue
        workerQueue.async { [weak self] in
            let payload = onRequest(request)
            controlQueue.async { [weak self] in
                guard let self, !finished, !isSending else { return }
                sendAndClose(payload)
            }
        }
    }

    private func sendAndClose(_ payload: LoopbackHTTPResponsePayload) {
        guard !finished, !isSending else { return }
        isSending = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        connection.send(
            content: payload.data,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] _ in
                self?.finish()
                payload.afterSend?()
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
