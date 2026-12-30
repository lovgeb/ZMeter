import Foundation
import Network
import ZMeterCore

/// Ephemeral IPv4 loopback (`127.0.0.1`) HTTP listener for system-browser OAuth callbacks.
/// Modeled on `LoopbackHTTPServer`: binds strictly to `127.0.0.1` on an OS-assigned port,
/// runs all socket I/O on a background queue, enforces bounded connections and timeouts,
/// and stops automatically after delivering the first callback.
final class OAuthLoopbackListener: @unchecked Sendable {
    enum CallbackDecision: Equatable {
        case acceptSuccess(target: String)
        case acceptError(target: String, statusLine: String, title: String, body: String)
        case reject(statusLine: String, title: String, body: String)
    }

    private static let maxConcurrentConnections = 8
    private static let requestTimeoutSeconds: TimeInterval = 5
    static let defaultListenerTimeoutSeconds: TimeInterval = BrowserOAuthPKCE.defaultSessionTTL

    private let queue = DispatchQueue(label: "com.zmeter.oauth-loopback", qos: .utility)
    private let expectedPath: String
    private let expectedState: String
    private let onReady: @Sendable (Int) -> Void
    private let onCallback: @Sendable (String) -> Void
    private let onError: @Sendable (String) -> Void

    private var listener: NWListener?
    private var activeSessions: [ObjectIdentifier: CallbackConnection] = [:]
    private var timeoutWorkItem: DispatchWorkItem?
    private var didDeliverResult = false

    init(
        expectedPath: String,
        expectedState: String = "",
        onReady: @escaping @Sendable (Int) -> Void,
        onCallback: @escaping @Sendable (String) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
        self.expectedPath = expectedPath.hasPrefix("/") ? expectedPath : "/\(expectedPath)"
        self.expectedState = expectedState
        self.onReady = onReady
        self.onCallback = onCallback
        self.onError = onError
    }

    static func evaluateCallbackTarget(
        _ target: String,
        expectedPath: String,
        expectedState: String
    ) -> CallbackDecision {
        let normalizedExpected = expectedPath.hasPrefix("/") ? expectedPath : "/\(expectedPath)"
        let pathOnly = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        guard pathOnly == normalizedExpected else {
            return .reject(
                statusLine: "404 Not Found",
                title: "Not Found",
                body: "Unknown OAuth callback path."
            )
        }
        guard let components = URLComponents(string: "http://127.0.0.1\(target)") else {
            return .reject(
                statusLine: "400 Bad Request",
                title: "Invalid Request",
                body: "Malformed OAuth callback."
            )
        }
        var queryPairs: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if let value = item.value {
                queryPairs[item.name] = value
            }
        }
        if !expectedState.isEmpty, queryPairs["state"] != expectedState {
            return .reject(
                statusLine: "400 Bad Request",
                title: "Invalid OAuth State",
                body: "OAuth state is missing or does not match the active sign-in session."
            )
        }
        if let errorCode = queryPairs["error"], !errorCode.isEmpty {
            return .acceptError(
                target: target,
                statusLine: "400 Bad Request",
                title: "ZMeter Sign-In Failed",
                body: "Authentication was cancelled or denied. You can close this browser tab and return to ZMeter."
            )
        }
        if let code = queryPairs["code"], !code.isEmpty {
            return .acceptSuccess(target: target)
        }
        return .reject(
            statusLine: "400 Bad Request",
            title: "Invalid OAuth Callback",
            body: "Callback request is missing an authorization code."
        )
    }

    deinit {
        listener?.cancel()
        for session in activeSessions.values {
            session.cancel()
        }
    }

    func start(timeout: TimeInterval = defaultListenerTimeoutSeconds) {
        queue.async { [weak self] in
            self?.startOnQueue(timeout: timeout)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    func stopSynchronously() {
        queue.sync {
            stopOnQueue()
        }
    }

    private func startOnQueue(timeout: TimeInterval) {
        stopOnQueue()
        didDeliverResult = false

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: .any
        )

        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters)
        } catch {
            deliverError(ZMeterLogger.redact(error.localizedDescription))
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

        let timeoutItem = DispatchWorkItem { [weak self] in
            self?.deliverError("Timed out waiting for browser OAuth callback.")
        }
        timeoutWorkItem = timeoutItem
        queue.asyncAfter(deadline: .now() + max(5, timeout), execute: timeoutItem)
    }

    private func stopOnQueue() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for session in activeSessions.values {
            session.cancel()
        }
        activeSessions.removeAll()
    }

    private func handleListenerState(_ state: NWListener.State, listener activeListener: NWListener) {
        guard listener === activeListener else { return }
        switch state {
        case .ready:
            guard let port = activeListener.port.map({ Int($0.rawValue) }), port > 0 else {
                deliverError("Failed to allocate loopback port for OAuth callback.")
                return
            }
            onReady(port)
        case let .failed(error):
            deliverError(ZMeterLogger.redact(error.localizedDescription))
        case .cancelled, .setup, .waiting:
            break
        @unknown default:
            break
        }
    }

    private func acceptConnection(_ connection: NWConnection) {
        guard !didDeliverResult, activeSessions.count < Self.maxConcurrentConnections else {
            connection.cancel()
            return
        }
        let expectedPath = expectedPath
        let expectedState = expectedState
        let session = CallbackConnection(
            connection: connection,
            queue: queue,
            timeoutSeconds: Self.requestTimeoutSeconds,
            expectedPath: expectedPath,
            expectedState: expectedState,
            onRequestTarget: { [weak self] target in
                self?.deliverCallback(target)
            }
        )
        let key = ObjectIdentifier(session)
        activeSessions[key] = session
        session.onComplete = { [weak self] in
            self?.activeSessions.removeValue(forKey: key)
        }
        session.start()
    }

    private func deliverCallback(_ target: String) {
        guard !didDeliverResult else { return }
        didDeliverResult = true
        stopOnQueue()
        onCallback(target)
    }

    private func deliverError(_ message: String) {
        guard !didDeliverResult else { return }
        didDeliverResult = true
        stopOnQueue()
        onError(message)
    }
}

private final class CallbackConnection {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let timeoutSeconds: TimeInterval
    private let expectedPath: String
    private let expectedState: String
    private let onRequestTarget: (String) -> Void

    private var buffer = Data()
    private var timeoutWorkItem: DispatchWorkItem?
    private var finished = false
    var onComplete: (() -> Void)?

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        timeoutSeconds: TimeInterval,
        expectedPath: String,
        expectedState: String,
        onRequestTarget: @escaping (String) -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.timeoutSeconds = timeoutSeconds
        self.expectedPath = expectedPath
        self.expectedState = expectedState
        self.onRequestTarget = onRequestTarget
    }

    func start() {
        let timeoutItem = DispatchWorkItem { [weak self] in
            self?.sendHTML(statusLine: "408 Request Timeout", title: "Timed Out", body: "Sign-in request timed out.")
        }
        timeoutWorkItem = timeoutItem
        queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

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
        let chunkLimit = min(8192, remaining)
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
                switch LocalHTTPParser.parseIncremental(buffer) {
                case let .complete(request):
                    handleParsedRequest(request)
                case .failed:
                    sendHTML(statusLine: "400 Bad Request", title: "Invalid Request", body: "Malformed OAuth callback.")
                case .incomplete:
                    if isComplete {
                        finish()
                    } else {
                        receiveNextChunk()
                    }
                }
            }
    }

    private func handleParsedRequest(_ request: LocalHTTPRequest) {
        guard request.method.uppercased() == "GET" else {
            sendHTML(statusLine: "405 Method Not Allowed", title: "Method Not Allowed", body: "Expected GET callback.")
            return
        }
        let decision = OAuthLoopbackListener.evaluateCallbackTarget(
            request.target,
            expectedPath: expectedPath,
            expectedState: expectedState
        )
        switch decision {
        case let .reject(statusLine, title, body):
            sendHTML(statusLine: statusLine, title: title, body: body)
        case let .acceptError(target, statusLine, title, body):
            sendHTML(statusLine: statusLine, title: title, body: body) { [onRequestTarget] in
                onRequestTarget(target)
            }
        case let .acceptSuccess(target):
            sendHTML(
                statusLine: "200 OK",
                title: "ZMeter Sign-In Received",
                body: "Authentication response received. You can close this browser tab and return to ZMeter."
            ) { [onRequestTarget] in
                onRequestTarget(target)
            }
        }
    }

    private func sendHTML(
        statusLine: String,
        title: String,
        body: String,
        afterSend: (() -> Void)? = nil
    ) {
        guard !finished else { return }
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head>
        <body style="font-family:-apple-system,sans-serif;padding:32px;max-width:480px;margin:auto;">
        <h3>\(title)</h3><p>\(body)</p></body></html>
        """
        let bodyData = Data(html.utf8)
        let header = "HTTP/1.1 \(statusLine)\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(bodyData.count)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(bodyData)
        connection.send(
            content: payload,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] _ in
                self?.finish()
                afterSend?()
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
