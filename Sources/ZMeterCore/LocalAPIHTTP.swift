import Foundation

public enum LocalAPIHTTPConstants {
    /// Maximum allowed HTTP request size (headers + body), 64 KiB.
    public static let maxRequestBytes = 65536
    /// Maximum allowed HTTP header section size, 16 KiB.
    public static let maxHeaderBytes = 16384
    /// Maximum per-connection receive timeout in seconds to mitigate slowloris.
    public static let requestTimeoutSeconds: TimeInterval = 5
}

public struct LocalHTTPRequest: Equatable, Sendable {
    public let method: String
    public let target: String
    public let routePath: String
    public let queryItems: [String: String]
    public let httpVersion: String
    public let headers: [String: String]
    public let body: Data

    public init(
        method: String,
        target: String,
        routePath: String,
        queryItems: [String: String] = [:],
        httpVersion: String = "HTTP/1.1",
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.method = method
        self.target = target
        self.routePath = routePath
        self.queryItems = queryItems
        self.httpVersion = httpVersion
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

public struct LocalHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let headers: [String: String]
    public let body: Data

    public init(
        statusCode: Int,
        reasonPhrase: String,
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase
        self.headers = headers
        self.body = body
    }

    public static func json(
        statusCode: Int = 200,
        reasonPhrase: String = "OK",
        body: Data,
        extraHeaders: [String: String] = [:]
    ) -> LocalHTTPResponse {
        var combined = extraHeaders
        combined["Content-Type"] = "application/json; charset=utf-8"
        return LocalHTTPResponse(
            statusCode: statusCode,
            reasonPhrase: reasonPhrase,
            headers: combined,
            body: body
        )
    }

    public static func error(
        statusCode: Int,
        reasonPhrase: String,
        message: String,
        extraHeaders: [String: String] = [:]
    ) -> LocalHTTPResponse {
        let payload = ["error": message]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
        return json(
            statusCode: statusCode,
            reasonPhrase: reasonPhrase,
            body: data,
            extraHeaders: extraHeaders
        )
    }

    public static func accepted() -> LocalHTTPResponse {
        LocalHTTPResponse(statusCode: 202, reasonPhrase: "Accepted")
    }

    public static func methodNotAllowed(allow: String) -> LocalHTTPResponse {
        error(
            statusCode: 405,
            reasonPhrase: "Method Not Allowed",
            message: "Method not allowed. Allowed: \(allow)",
            extraHeaders: ["Allow": allow]
        )
    }

    public func serialized() -> Data {
        var lines: [String] = [
            "HTTP/1.1 \(statusCode) \(reasonPhrase)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "Cache-Control: no-store",
            "X-Content-Type-Options: nosniff"
        ]
        for key in headers.keys.sorted() {
            guard let value = headers[key] else { continue }
            lines.append("\(key): \(value)")
        }
        var output = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        output.append(body)
        return output
    }
}

public enum LocalHTTPParseState: Equatable, Sendable {
    case incomplete
    case complete(LocalHTTPRequest)
    case failed(LocalHTTPResponse)
}

/// Strict, bounded HTTP/1.1 incremental request parser.
public enum LocalHTTPParser {
    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])

    private struct ParsedHead {
        let method: String
        let target: String
        let routePath: String
        let queryItems: [String: String]
        let version: String
        let headers: [String: String]
        let contentLength: Int
    }

    public static func parseIncremental(
        _ buffer: Data,
        maxBytes: Int = LocalAPIHTTPConstants.maxRequestBytes,
        maxHeaderBytes: Int = LocalAPIHTTPConstants.maxHeaderBytes
    ) -> LocalHTTPParseState {
        if buffer.count > maxBytes {
            return .failed(LocalHTTPResponse.error(
                statusCode: 413,
                reasonPhrase: "Payload Too Large",
                message: "Request exceeds maximum size of \(maxBytes) bytes."
            ))
        }
        guard let delimiterRange = buffer.range(of: headerDelimiter) else {
            if buffer.count > maxHeaderBytes {
                return .failed(LocalHTTPResponse.error(
                    statusCode: 431,
                    reasonPhrase: "Request Header Fields Too Large",
                    message: "Request headers exceed maximum allowed size."
                ))
            }
            return .incomplete
        }
        if delimiterRange.lowerBound > maxHeaderBytes {
            return .failed(LocalHTTPResponse.error(
                statusCode: 431,
                reasonPhrase: "Request Header Fields Too Large",
                message: "Request headers exceed maximum allowed size."
            ))
        }

        let headerData = buffer.subdata(in: buffer.startIndex ..< delimiterRange.lowerBound)
        let parsedHeadResult = parseHead(headerData)
        switch parsedHeadResult {
        case let .failure(response):
            return .failed(response)
        case let .success(head):
            return assembleRequest(
                head: head,
                bodyStart: delimiterRange.upperBound,
                buffer: buffer,
                maxBytes: maxBytes
            )
        }
    }

    private static func assembleRequest(
        head: ParsedHead,
        bodyStart: Data.Index,
        buffer: Data,
        maxBytes: Int
    ) -> LocalHTTPParseState {
        guard bodyStart <= maxBytes, head.contentLength <= maxBytes - bodyStart else {
            return .failed(LocalHTTPResponse.error(
                statusCode: 413,
                reasonPhrase: "Payload Too Large",
                message: "Request exceeds maximum size of \(maxBytes) bytes."
            ))
        }
        let totalNeeded = bodyStart + head.contentLength
        guard buffer.count >= totalNeeded else {
            return .incomplete
        }
        let body = buffer.subdata(in: bodyStart ..< totalNeeded)
        return .complete(LocalHTTPRequest(
            method: head.method,
            target: head.target,
            routePath: head.routePath,
            queryItems: head.queryItems,
            httpVersion: head.version,
            headers: head.headers,
            body: body
        ))
    }

    private enum ParsedHeadOutcome {
        case success(ParsedHead)
        case failure(LocalHTTPResponse)
    }

    private static func parseHead(_ headerData: Data) -> ParsedHeadOutcome {
        guard let headerText = String(bytes: headerData, encoding: .utf8) else {
            return .failure(badRequest("Invalid UTF-8 in HTTP request headers."))
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .failure(badRequest("Missing HTTP request line."))
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            return .failure(badRequest("Malformed HTTP request line."))
        }
        let method = String(parts[0])
        let target = String(parts[1])
        let version = String(parts[2])
        let validVersion = version == "HTTP/1.1" || version == "HTTP/1.0"
        guard !method.isEmpty, target.hasPrefix("/"), validVersion else {
            return .failure(badRequest("Unsupported or malformed HTTP request line."))
        }
        guard let headers = parseHeaders(Array(lines.dropFirst())) else {
            return .failure(badRequest("Malformed HTTP header field."))
        }
        if headers["transfer-encoding"] != nil {
            return .failure(LocalHTTPResponse.error(
                statusCode: 501,
                reasonPhrase: "Not Implemented",
                message: "Transfer-Encoding is not supported."
            ))
        }
        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = parseContentLength(rawLength) else {
                return .failure(badRequest("Invalid Content-Length header."))
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }
        let (routePath, queryItems) = parseTarget(target)
        return .success(ParsedHead(
            method: method,
            target: target,
            routePath: routePath,
            queryItems: queryItems,
            version: version,
            headers: headers,
            contentLength: contentLength
        ))
    }

    private static func parseHeaders(_ lines: [String]) -> [String: String]? {
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colonIndex = line.firstIndex(of: ":") else {
                return nil
            }
            let name = line[..<colonIndex]
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            guard !name.isEmpty else { return nil }
            let value = line[line.index(after: colonIndex)...]
                .trimmingCharacters(in: .whitespaces)
            if let existing = headers[name] {
                if name == "host" || name == "origin" || name == "content-type" {
                    return nil
                }
                if name == "content-length", existing != value {
                    return nil
                }
            }
            headers[name] = value
        }
        return headers
    }

    private static func parseContentLength(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy(\.isASCII), trimmed.allSatisfy(\.isNumber), let parsed = Int(
                  trimmed
              ),
              parsed >= 0 else { return nil }
        return parsed
    }

    private static func parseTarget(_ target: String) -> (String, [String: String]) {
        let rawPath: String = if let queryStart = target.firstIndex(of: "?") {
            String(target[..<queryStart])
        } else {
            target
        }
        let normalizedPath = rawPath.isEmpty ? "/" : rawPath
        guard let components = URLComponents(string: "http://127.0.0.1" + target) else {
            return (normalizedPath, [:])
        }
        var items: [String: String] = [:]
        for item in components.queryItems ?? [] where !item.name.isEmpty {
            items[item.name] = item.value ?? ""
        }
        return (normalizedPath, items)
    }

    private static func badRequest(_ message: String) -> LocalHTTPResponse {
        LocalHTTPResponse.error(statusCode: 400, reasonPhrase: "Bad Request", message: message)
    }
}

/// Validates HTTP `Host` and `Origin` headers to mitigate DNS rebinding and cross-origin attacks.
public enum LocalHTTPHostValidator {
    private static let allowedHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    public static func isAllowedHost(
        _ rawHost: String?,
        expectedPort: Int? = nil,
        requirePort: Bool = false
    ) -> Bool {
        guard let rawHost else { return false }
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, let (host, portString) = splitHostAndPort(trimmed) else {
            return false
        }
        guard allowedHosts.contains(host) else { return false }
        if let portString {
            return isValidPort(portString, expectedPort: expectedPort)
        }
        return !requirePort
    }

    private static func splitHostAndPort(_ trimmed: String) -> (String, String?)? {
        if trimmed.hasPrefix("[") {
            guard let closingBracket = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex) ..< closingBracket])
            let remainder = trimmed[trimmed.index(after: closingBracket)...]
            if remainder.isEmpty { return (host, nil) }
            if remainder.hasPrefix(":") { return (host, String(remainder.dropFirst())) }
            return nil
        }
        if let colonIndex = trimmed.firstIndex(of: ":") {
            let afterColon = trimmed[trimmed.index(after: colonIndex)...]
            if afterColon.contains(":") { return nil }
            return (String(trimmed[..<colonIndex]), String(afterColon))
        }
        return (trimmed, nil)
    }

    private static func isValidPort(_ portString: String, expectedPort: Int?) -> Bool {
        let isASCIIDigits = !portString.isEmpty && portString.allSatisfy { $0.isASCII && $0.isNumber }
        guard isASCIIDigits, let parsedPort = Int(portString), (1 ... 65535).contains(parsedPort) else {
            return false
        }
        if let expectedPort, parsedPort != expectedPort {
            return false
        }
        return true
    }

    public static func isAllowedOrigin(_ rawOrigin: String?) -> Bool {
        guard let rawOrigin else { return true }
        let trimmed = rawOrigin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil,
              components.password == nil,
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/",
              components.query == nil,
              components.fragment == nil,
              let host = components.host?.lowercased() else { return false }
        return allowedHosts.contains(host)
    }
}
