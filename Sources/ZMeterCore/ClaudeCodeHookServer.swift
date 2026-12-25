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
/// Rejects bodies larger than 64 KB (`65_536` bytes) with HTTP 413.
public final class ClaudeCodeHookServer: @unchecked Sendable {
    public static let loopbackHost = "127.0.0.1"
    public static let maxPayloadBytes = 65536
    private static let clientReadTimeoutSeconds = 2

    public typealias PayloadHandler = @Sendable (ClaudeCodeHookPayload) -> Void
    public typealias StateChangeHandler = @Sendable (ClaudeCodeHookServerState) -> Void

    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "com.zmeter.claude-hooks.listener", qos: .utility)
    private let clientQueue = DispatchQueue(
        label: "com.zmeter.claude-hooks.client",
        qos: .utility,
        attributes: .concurrent
    )
    private var listenFD: Int32 = -1
    private var readSource: DispatchSourceRead?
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
        let boundPort = ClaudeCodeHookHTTP.resolveBoundPort(socketFD: socketFD) ?? port
        let flags = Darwin.fcntl(socketFD, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(socketFD, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: socketFD, queue: listenerQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections(listenFD: socketFD)
        }
        source.setCancelHandler {
            Darwin.close(socketFD)
        }

        lock.withLock {
            listenFD = socketFD
            readSource = source
        }
        source.resume()
        publishState(.listening(host: Self.loopbackHost, port: boundPort))
        return boundPort
    }

    public func stop() {
        let sourceToCancel: DispatchSourceRead? = lock.withLock {
            let existing = readSource
            readSource = nil
            listenFD = -1
            return existing
        }
        sourceToCancel?.cancel()
        publishState(.stopped)
    }

    private func createAndBindSocket(port: UInt16) throws -> Int32 {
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

        guard Darwin.listen(socketFD, 16) == 0 else {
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

    private func acceptPendingConnections(listenFD: Int32) {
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
            clientQueue.async { [weak self] in
                self?.handleClient(clientFD: clientFD)
            }
        }
    }

    private func handleClient(clientFD: Int32) {
        defer { Darwin.close(clientFD) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: Self.clientReadTimeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let outcome = ClaudeCodeHookHTTP.readRequest(
            from: clientFD,
            maxPayloadBytes: Self.maxPayloadBytes
        )
        switch outcome {
        case let .parsed(request):
            let response = route(request)
            ClaudeCodeHookHTTP.sendResponse(response, to: clientFD)
        case let .error(status, reason):
            let response = ClaudeCodeHookHTTP.Response(statusCode: status, reason: reason, body: "{\"ok\":false}")
            ClaudeCodeHookHTTP.sendResponse(response, to: clientFD)
        }
    }

    private func route(_ request: ClaudeCodeHookHTTP.Request) -> ClaudeCodeHookHTTP.Response {
        guard request.method == "POST" else {
            return .init(statusCode: 405, reason: "Method Not Allowed", body: "{\"ok\":false}")
        }
        let pathOnly = request.target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.target
        guard pathOnly == "/hook" || pathOnly == "/hook/" else {
            return .init(statusCode: 404, reason: "Not Found", body: "{\"ok\":false}")
        }
        guard request.body.count <= Self.maxPayloadBytes else {
            return .init(statusCode: 413, reason: "Payload Too Large", body: "{\"ok\":false}")
        }
        guard let payload = ClaudeCodeHookPayload.parse(jsonData: request.body, headers: request.headers) else {
            return .init(statusCode: 400, reason: "Bad Request", body: "{\"ok\":false}")
        }
        onPayload(payload)
        return .init(statusCode: 200, reason: "OK", body: "{\"ok\":true}")
    }
}

private enum ClaudeCodeHookHTTP {
    static let maxHeaderBytes = 16384
    private static let headerTerminator = Data("\r\n\r\n".utf8)

    struct Request {
        let method: String
        let target: String
        let headers: [String: String]
        let body: Data
    }

    struct Response {
        let statusCode: Int
        let reason: String
        let body: String
    }

    enum ReadOutcome {
        case parsed(Request)
        case error(Int, String)
    }

    private struct HeaderBlock {
        let method: String
        let target: String
        let headers: [String: String]
        let contentLength: Int?
    }

    static func readRequest(from socketFD: Int32, maxPayloadBytes: Int) -> ReadOutcome {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var headerEndRange: Range<Data.Index>?
        var expectedBodyLength: Int?

        while true {
            let received = Darwin.recv(socketFD, &chunk, chunk.count, 0)
            if received <= 0 { break }
            buffer.append(chunk, count: received)

            if headerEndRange == nil {
                if let error = inspectHeader(
                    in: buffer,
                    maxPayloadBytes: maxPayloadBytes,
                    headerEndRange: &headerEndRange,
                    expectedBodyLength: &expectedBodyLength
                ) {
                    return error
                }
            }

            if let range = headerEndRange, let expected = expectedBodyLength {
                let bodyCount = buffer.count - range.upperBound
                if bodyCount > maxPayloadBytes { return .error(413, "Payload Too Large") }
                if bodyCount >= expected { break }
            }
        }

        return finalizeRequest(
            buffer: buffer,
            headerEndRange: headerEndRange,
            expectedBodyLength: expectedBodyLength,
            maxPayloadBytes: maxPayloadBytes
        )
    }

    private static func inspectHeader(
        in buffer: Data,
        maxPayloadBytes: Int,
        headerEndRange: inout Range<Data.Index>?,
        expectedBodyLength: inout Int?
    ) -> ReadOutcome? {
        guard let range = buffer.range(of: headerTerminator) else {
            return buffer.count > maxHeaderBytes ? .error(431, "Request Header Fields Too Large") : nil
        }
        headerEndRange = range
        guard let parsed = parseHeaderBlock(buffer[..<range.lowerBound]) else {
            return .error(400, "Bad Request")
        }
        guard let length = parsed.contentLength else {
            expectedBodyLength = 0
            return nil
        }
        if length < 0 { return .error(400, "Bad Request") }
        if length > maxPayloadBytes { return .error(413, "Payload Too Large") }
        expectedBodyLength = length
        return nil
    }

    private static func finalizeRequest(
        buffer: Data,
        headerEndRange: Range<Data.Index>?,
        expectedBodyLength: Int?,
        maxPayloadBytes: Int
    ) -> ReadOutcome {
        guard let range = headerEndRange else {
            return .error(400, "Bad Request")
        }
        let headerData = buffer[..<range.lowerBound]
        guard let parsed = parseHeaderBlock(headerData) else {
            return .error(400, "Bad Request")
        }
        let bodySlice = buffer[range.upperBound...]
        if bodySlice.count > maxPayloadBytes {
            return .error(413, "Payload Too Large")
        }
        let bodyData = if let expected = expectedBodyLength, bodySlice.count > expected {
            Data(bodySlice.prefix(expected))
        } else {
            Data(bodySlice)
        }
        return .parsed(
            Request(method: parsed.method, target: parsed.target, headers: parsed.headers, body: bodyData)
        )
    }

    private static func parseHeaderBlock(_ data: Data.SubSequence) -> HeaderBlock? {
        guard let text = String(data: Data(data), encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colonIndex]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { headers[key] = value }
        }
        return HeaderBlock(
            method: String(parts[0]).uppercased(),
            target: String(parts[1]),
            headers: headers,
            contentLength: headers["content-length"].flatMap { Int($0) }
        )
    }

    static func sendResponse(_ response: Response, to socketFD: Int32) {
        let bodyBytes = Array(response.body.utf8)
        let header = [
            "HTTP/1.1 \(response.statusCode) \(response.reason)",
            "Content-Type: application/json",
            "Content-Length: \(bodyBytes.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var payload = Array(header.utf8)
        payload.append(contentsOf: bodyBytes)
        _ = payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return 0 }
            return Darwin.send(socketFD, base, rawBuf.count, 0)
        }
    }

    static func resolveBoundPort(socketFD: Int32) -> UInt16? {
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
