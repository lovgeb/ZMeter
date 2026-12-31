import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class StubExchangeRateURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var handlers: [String: @Sendable (URLRequest) -> StubTransportAction] = [:]
    private static var requestedURLs: [String: [URL]] = [:]

    static func register(
        host: String,
        handler: @escaping @Sendable (URLRequest) -> StubTransportAction
    ) {
        lock.lock()
        handlers[host.lowercased()] = handler
        requestedURLs[host.lowercased()] = []
        lock.unlock()
    }

    static func unregister(host: String) {
        lock.lock()
        handlers.removeValue(forKey: host.lowercased())
        requestedURLs.removeValue(forKey: host.lowercased())
        lock.unlock()
    }

    static func recordedURLs(for host: String) -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return requestedURLs[host.lowercased()] ?? []
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host?.lowercased() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        Self.requestedURLs[host, default: []].append(url)
        let handler = Self.handlers[host]
        Self.lock.unlock()
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        switch handler(request) {
        case let .redirect(statusCode, location):
            deliverRedirect(from: url, statusCode: statusCode, location: location)
        case let .response(statusCode, headers, chunks):
            deliverResponse(from: url, statusCode: statusCode, headers: headers, chunks: chunks)
        case .nonHTTPResponse, .hang:
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        }
    }

    private func deliverRedirect(from url: URL, statusCode: Int, location: URL) {
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": location.absoluteString]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        var redirected = request
        redirected.url = location
        client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
    }

    private func deliverResponse(
        from url: URL,
        statusCode: Int,
        headers: [String: String],
        chunks: [Data]
    ) {
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in chunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
