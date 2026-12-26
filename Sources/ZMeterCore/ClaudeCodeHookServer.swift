import Darwin
import Foundation

public enum ClaudeCodeHookServerState: Equatable, Sendable {
    case stopped
    case listening(host: String, port: UInt16)
    case failed(reason: String)

    public var isListening: Bool {
        if case .listening = self { return true }
        return false
    }

    public var boundPort: UInt16? {
        if case let .listening(_, port) = self { return port }
        return nil
    }
}

public enum ClaudeCodeHookServerError: Error, LocalizedError, Equatable, Sendable {
    case socketFailed(Int32)
    case bindFailed(port: UInt16, code: Int32)
    case listenFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case let .socketFailed(code):
            "Socket creation failed (errno \(code))"
        case let .bindFailed(port, code):
            "Could not bind 127.0.0.1:\(port) (errno \(code))"
        case let .listenFailed(code):
            "Socket listen failed (errno \(code))"
        }
    }
}

/// Loopback-only (`127.0.0.1`) HTTP receiver for Claude Code hook POST payloads.
/// Reuses `LocalHTTPParser` and `LocalHTTPHostValidator` for strict request parsing,
/// enforces `Host` / `Origin` / `Content-Type: application/json` validation, caps
/// concurrent connections and total request duration, and rejects bodies > 64 KB with 413.
public final class ClaudeCodeHookServer: @unchecked Sendable {
    public static let loopbackHost = "127.0.0.1"
    public static let maxPayloadBytes = 65536
    public static let maxConcurrentConnections = 32
    public static let requestTimeoutSeconds: TimeInterval = LocalAPIHTTPConstants.requestTimeoutSeconds
    private static let maxTotalRequestBytes = maxPayloadBytes + LocalAPIHTTPConstants.maxHeaderBytes
    private static let clientSendTimeoutSeconds = 2
    private static let listenerQueueKey = DispatchSpecificKey<Bool>()

    public typealias PayloadHandler = @Sendable (ClaudeCodeHookPayload) -> Void
    public typealias StateChangeHandler = @Sendable (ClaudeCodeHookServerState) -> Void

    private let lock = NSLock()
    private let listenerQueue: DispatchQueue
    private let clientQueue = DispatchQueue(
        label: "com.zmeter.claude-hooks.client",
        qos: .utility,
        attributes: .concurrent
    )
    private var listenFD: Int32 = -1
    private var boundPort: UInt16 = 0
    private var readSource: DispatchSourceRead?
    private var cancelSemaphore: DispatchSemaphore?
    private var activeConnectionCount = 0
    private var _state: ClaudeCodeHookServerState = .stopped
    private let onPayload: PayloadHandler
    private let onStateChange: StateChangeHandler?

    public var state: ClaudeCodeHookServerState {
        lock.withLock { _state }
    }

    public init(
        onPayload: @escaping PayloadHandler,
        onStateChange: StateChangeHandler? = nil
    ) {
        let queue = DispatchQueue(label: "com.zmeter.claude-hooks.listener", qos: .utility)
        queue.setSpecific(key: Self.listenerQueueKey, value: true)
        listenerQueue = queue
        self.onPayload = onPayload
        self.onStateChange = onStateChange
    }

    deinit {
        stop()
    }

    @discardableResult
    public func start(port: UInt16 = UInt16(QuotaDisplaySettings.defaultClaudeHooksPort)) throws -> UInt16 {
        stop()

        let socketFD = try createAndBindSocket(port: port)
        let resolvedPort = Self.resolveBoundPort(socketFD: socketFD) ?? port
        let flags = Darwin.fcntl(socketFD, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(socketFD, F_SETFL, flags | O_NONBLOCK)
        }

        let closeSemaphore = DispatchSemaphore(value: 0)
        let source = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: listenerQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections(listenFD: socketFD, port: resolvedPort)
        }
        source.setCancelHandler {
            Darwin.close(socketFD)
            closeSemaphore.signal()
        }

        lock.withLock {
            listenFD = socketFD
            boundPort = resolvedPort
            readSource = source
            cancelSemaphore = closeSemaphore
        }
        source.resume()
        publishState(.listening(host: Self.loopbackHost, port: resolvedPort))
        return resolvedPort
    }

    /// Synchronously cancels the listener source and waits for the listening socket
    /// file descriptor to close so an immediate restart never races with `EADDRINUSE`.
    public func stop() {
        let (sourceToCancel, semaphore): (DispatchSourceRead?, DispatchSemaphore?) = lock.withLock {
            let existingSource = readSource
            let existingSemaphore = cancelSemaphore
            readSource = nil
            cancelSemaphore = nil
            listenFD = -1
            boundPort = 0
            return (existingSource, existingSemaphore)
        }
        if let sourceToCancel {
            sourceToCancel.cancel()
            if DispatchQueue.getSpecific(key: Self.listenerQueueKey) != true {
                semaphore?.wait()
            }
        }
        publishState(.stopped)
    }

    /// Pure request router exposed internally for deterministic unit testing.
    static func route(
        _ request: LocalHTTPRequest,
        expectedPort: Int,
        onPayload: PayloadHandler
    ) -> LocalHTTPResponse {
        guard LocalHTTPHostValidator.isAllowedHost(request.header("host"), expectedPort: expectedPort) else {
            return LocalHTTPResponse.error(
                statusCode: 403,
                reasonPhrase: "Forbidden",
                message: "Forbidden Host header."
            )
        }
        guard request.header("origin") == nil else {
            return LocalHTTPResponse.error(
                statusCode: 403,
                reasonPhrase: "Forbidden",
                message: "Cross-origin requests are not allowed."
            )
        }
        guard request.method == "POST" else {
            return LocalHTTPResponse.methodNotAllowed(allow: "POST")
        }
        guard request.routePath == "/hook" || request.routePath == "/hook/" else {
            return LocalHTTPResponse.error(
                statusCode: 404,
                reasonPhrase: "Not Found",
                message: "Route not found."
            )
        }
        guard isJSONContentType(request.header("content-type")) else {
            return LocalHTTPResponse.error(
                statusCode: 415,
                reasonPhrase: "Unsupported Media Type",
                message: "Content-Type must be application/json."
            )
        }
        guard request.body.count <= maxPayloadBytes else {
            return LocalHTTPResponse.error(
                statusCode: 413,
                reasonPhrase: "Payload Too Large",
                message: "Payload exceeds maximum size of \(maxPayloadBytes) bytes."
            )
        }
        guard let payload = ClaudeCodeHookPayload.parse(jsonData: request.body, headers: request.headers) else {
            return LocalHTTPResponse.error(
                statusCode: 400,
                reasonPhrase: "Bad Request",
                message: "Invalid Claude Code hook JSON payload."
            )
        }
        onPayload(payload)
        return LocalHTTPResponse.json(body: Data("{\"ok\":true}".utf8))
    }

    static func isJSONContentType(_ rawHeader: String?) -> Bool {
        guard let rawHeader else { return false }
        let mediaType = rawHeader
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return mediaType == "application/json"
    }
}

private extension ClaudeCodeHookServer {
    func createAndBindSocket(port: UInt16) throws -> Int32 {
        let socketFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socketFD >= 0 else {
            let error = ClaudeCodeHookServerError.socketFailed(errno)
            publishState(.failed(reason: error.localizedDescription))
            throw error
        }

        var reuseAddr: Int32 = 1
        _ = Darwin.setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &reuseAddr, socklen_t(MemoryLayout<Int32>.size))
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(socketFD, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let code = errno
            Darwin.close(socketFD)
            let error = ClaudeCodeHookServerError.bindFailed(port: port, code: code)
            publishState(.failed(reason: error.localizedDescription))
            throw error
        }

        guard Darwin.listen(socketFD, Int32(Self.maxConcurrentConnections)) == 0 else {
            let code = errno
            Darwin.close(socketFD)
            let error = ClaudeCodeHookServerError.listenFailed(code)
            publishState(.failed(reason: error.localizedDescription))
            throw error
        }
        return socketFD
    }

    private func publishState(_ next: ClaudeCodeHookServerState) {
        let changed: Bool = lock.withLock {
            guard _state != next else { return false }
            _state = next
            return true
        }
        if changed {
            onStateChange?(next)
        }
    }

    private func acceptPendingConnections(listenFD: Int32, port: UInt16) {
        while true {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                break
            }
            let admitted: Bool = lock.withLock {
                guard activeConnectionCount < Self.maxConcurrentConnections else { return false }
                activeConnectionCount += 1
                return true
            }
            guard admitted else {
                Darwin.close(clientFD)
                continue
            }
            clientQueue.async { [weak self] in
                guard let self else {
                    Darwin.close(clientFD)
                    return
                }
                handleClient(clientFD: clientFD, expectedPort: Int(port))
            }
        }
    }

    private func handleClient(clientFD: Int32, expectedPort: Int) {
        defer {
            Darwin.close(clientFD)
            lock.withLock { activeConnectionCount = max(0, activeConnectionCount - 1) }
        }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var sendTimeout = timeval(tv_sec: Self.clientSendTimeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))

        let response = readAndRouteRequest(from: clientFD, expectedPort: expectedPort)
        Self.sendResponse(response, to: clientFD)
    }

    private func readAndRouteRequest(from clientFD: Int32, expectedPort: Int) -> LocalHTTPResponse {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let deadline = ProcessInfo.processInfo.systemUptime + Self.requestTimeoutSeconds

        while true {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                return LocalHTTPResponse.error(
                    statusCode: 408,
                    reasonPhrase: "Request Timeout",
                    message: "HTTP request timed out."
                )
            }
            Self.applyReceiveTimeout(remaining, to: clientFD)

            let received = Darwin.recv(clientFD, &chunk, chunk.count, 0)
            if received < 0 {
                let code = errno
                if code == EINTR {
                    continue
                }
                if code == EAGAIN || code == EWOULDBLOCK {
                    return LocalHTTPResponse.error(
                        statusCode: 408,
                        reasonPhrase: "Request Timeout",
                        message: "HTTP request timed out."
                    )
                }
                return LocalHTTPResponse.error(
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    message: "Failed to read HTTP request."
                )
            }
            if received == 0 {
                return LocalHTTPResponse.error(
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    message: "Incomplete HTTP request."
                )
            }

            buffer.append(chunk, count: received)
            switch LocalHTTPParser.parseIncremental(buffer, maxBytes: Self.maxTotalRequestBytes) {
            case let .complete(request):
                return Self.route(request, expectedPort: expectedPort, onPayload: onPayload)
            case let .failed(errorResponse):
                return errorResponse
            case .incomplete:
                continue
            }
        }
    }

    private static func applyReceiveTimeout(_ seconds: TimeInterval, to socketFD: Int32) {
        let clamped = max(0.01, seconds)
        let wholeSeconds = Int(clamped)
        let microseconds = Int32((clamped - Double(wholeSeconds)) * 1_000_000)
        var timeout = timeval(tv_sec: wholeSeconds, tv_usec: microseconds)
        _ = Darwin.setsockopt(socketFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func sendResponse(_ response: LocalHTTPResponse, to socketFD: Int32) {
        let payload = response.serialized()
        payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            while totalSent < rawBuf.count {
                let written = Darwin.send(socketFD, base.advanced(by: totalSent), rawBuf.count - totalSent, 0)
                if written <= 0 {
                    if written < 0, errno == EINTR {
                        continue
                    }
                    break
                }
                totalSent += written
            }
        }
    }

    private static func resolveBoundPort(socketFD: Int32) -> UInt16? {
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(socketFD, sockPtr, &len)
            }
        }
        guard result == 0 else { return nil }
        return UInt16(bigEndian: addr.sin_port)
    }
}
