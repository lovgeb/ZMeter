import Foundation
import ZMeterCore

/// Ephemeral IPv4 loopback (`127.0.0.1`) HTTP listener for system-browser OAuth callbacks.
/// Delegates loopback socket lifecycle, bounded connections, and incremental HTTP/1.1 framing
/// to `LoopbackHTTPTransport`, and stops automatically after delivering the first callback.
final class OAuthLoopbackListener: @unchecked Sendable {
    enum CallbackDecision: Equatable {
        case acceptSuccess(target: String)
        case acceptError(target: String, statusLine: String, title: String, body: String)
        case reject(statusLine: String, title: String, body: String)
    }

    private static let maxConcurrentConnections = 8
    private static let requestTimeoutSeconds: TimeInterval = 5
    static let defaultListenerTimeoutSeconds: TimeInterval = BrowserOAuthPKCE.defaultSessionTTL

    private let transport: LoopbackHTTPTransport
    private let expectedPath: String
    private let expectedState: String
    private let onReady: @Sendable (Int) -> Void
    private let onCallback: @Sendable (String) -> Void
    private let onError: @Sendable (String) -> Void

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
        transport = LoopbackHTTPTransport(
            configuration: .init(
                queueLabel: "com.zmeter.oauth-loopback",
                maxConcurrentConnections: Self.maxConcurrentConnections,
                requestTimeoutSeconds: Self.requestTimeoutSeconds
            )
        )
    }

    deinit {
        timeoutWorkItem?.cancel()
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

    func start(timeout: TimeInterval = defaultListenerTimeoutSeconds) {
        transport.queue.async { [weak self] in
            self?.startOnQueue(timeout: timeout)
        }
    }

    func stop() {
        transport.stop { [weak self] in
            self?.cancelTimeoutOnQueue()
        }
    }

    func stopSynchronously() {
        transport.stopSynchronously {
            cancelTimeoutOnQueue()
        }
    }

    private func startOnQueue(timeout: TimeInterval) {
        stopOnQueue()
        didDeliverResult = false
        transport.startOnQueue(handlers: makeTransportHandlers())

        guard !didDeliverResult else { return }
        let timeoutItem = DispatchWorkItem { [weak self] in
            self?.deliverError("Timed out waiting for browser OAuth callback.")
        }
        timeoutWorkItem = timeoutItem
        transport.queue.asyncAfter(deadline: .now() + max(5, timeout), execute: timeoutItem)
    }

    private func makeTransportHandlers() -> LoopbackHTTPTransport.Handlers {
        let expectedPath = expectedPath
        let expectedState = expectedState
        let onAcceptTarget: (String) -> Void = { [weak self] target in
            self?.deliverCallback(target)
        }
        return LoopbackHTTPTransport.Handlers(
            onReady: { [weak self] boundPort in
                guard let self else { return }
                guard let port = boundPort, port > 0 else {
                    deliverError("Failed to allocate loopback port for OAuth callback.")
                    return
                }
                onReady(port)
            },
            onFailure: { [weak self] error in
                self?.deliverError(ZMeterLogger.redact(error.localizedDescription))
            },
            shouldAcceptConnection: { [weak self] in
                guard let self else { return false }
                return !didDeliverResult
            },
            onRequest: { request in
                Self.handleCallbackRequest(
                    request,
                    expectedPath: expectedPath,
                    expectedState: expectedState,
                    onAcceptTarget: onAcceptTarget
                )
            },
            onParseFailure: { _ in
                Self.htmlPayload(
                    statusLine: "400 Bad Request",
                    title: "Invalid Request",
                    body: "Malformed OAuth callback."
                )
            },
            onTimeout: {
                Self.htmlPayload(
                    statusLine: "408 Request Timeout",
                    title: "Timed Out",
                    body: "Sign-in request timed out."
                )
            },
            onIncompleteEOF: { nil }
        )
    }

    private func stopOnQueue() {
        cancelTimeoutOnQueue()
        transport.stopOnQueue()
    }

    private func cancelTimeoutOnQueue() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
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

    private static func handleCallbackRequest(
        _ request: LocalHTTPRequest,
        expectedPath: String,
        expectedState: String,
        onAcceptTarget: @escaping (String) -> Void
    ) -> LoopbackHTTPResponsePayload {
        guard request.method.uppercased() == "GET" else {
            return htmlPayload(
                statusLine: "405 Method Not Allowed",
                title: "Method Not Allowed",
                body: "Expected GET callback."
            )
        }
        let decision = evaluateCallbackTarget(
            request.target,
            expectedPath: expectedPath,
            expectedState: expectedState
        )
        switch decision {
        case let .reject(statusLine, title, body):
            return htmlPayload(statusLine: statusLine, title: title, body: body)
        case let .acceptError(target, statusLine, title, body):
            return htmlPayload(statusLine: statusLine, title: title, body: body) {
                onAcceptTarget(target)
            }
        case let .acceptSuccess(target):
            return htmlPayload(
                statusLine: "200 OK",
                title: "ZMeter Sign-In Received",
                body: "Authentication response received. You can close this browser tab and return to ZMeter."
            ) {
                onAcceptTarget(target)
            }
        }
    }

    private static func htmlPayload(
        statusLine: String,
        title: String,
        body: String,
        afterSend: (() -> Void)? = nil
    ) -> LoopbackHTTPResponsePayload {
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
        return LoopbackHTTPResponsePayload(data: payload, afterSend: afterSend)
    }
}
