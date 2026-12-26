import Foundation
import ZMeterCore

enum WebhookDeliveryStatus: Equatable, Sendable {
    case succeeded(date: Date)
    case failed(message: String, date: Date)
}

enum QuotaWebhookDeliveryResult: Equatable, Sendable {
    case success(statusCode: Int, date: Date)
    case failure(message: String, date: Date)

    var deliveryStatus: WebhookDeliveryStatus {
        switch self {
        case let .success(_, date):
            .succeeded(date: date)
        case let .failure(message, date):
            .failed(message: message, date: date)
        }
    }
}

private final class HeaderOnlyWebhookTaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var hasResumed = false

    init(continuation: CheckedContinuation<(Data, URLResponse), Error>) {
        self.continuation = continuation
    }

    private func finish(_ result: Result<(Data, URLResponse), Error>) {
        lock.lock()
        guard !hasResumed else {
            lock.unlock()
            return
        }
        hasResumed = true
        let activeContinuation = continuation
        continuation = nil
        lock.unlock()
        activeContinuation?.resume(with: result)
    }

    func failCancelled() {
        finish(.failure(CancellationError()))
    }

    func urlSession(
        _: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
        task.cancel()
        finish(.success((Data(), response)))
    }

    func urlSession(
        _: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        completionHandler(.cancel)
        dataTask.cancel()
        finish(.success((Data(), response)))
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            finish(.failure(error))
        } else {
            finish(.failure(URLError(.badServerResponse)))
        }
    }
}

/// Asynchronous HTTP POST client for delivering quota alerts to Slack and JSON webhooks.
/// Runs with bounded request timeouts and never logs or surfaces webhook URLs in errors.
final class QuotaWebhookDeliveryClient: Sendable {
    typealias RequestHandler = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let defaultTimeout: TimeInterval = 10

    private let timeout: TimeInterval
    private let requestHandler: RequestHandler
    private let clock: @Sendable () -> Date

    init(
        timeout: TimeInterval = QuotaWebhookDeliveryClient.defaultTimeout,
        session: URLSession? = nil,
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        self.timeout = timeout
        self.clock = clock
        let resolvedSession = session ?? Self.makeDefaultSession(timeout: timeout)
        requestHandler = { request in
            let task = resolvedSession.dataTask(with: request)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let delegate = HeaderOnlyWebhookTaskDelegate(continuation: continuation)
                    task.delegate = delegate
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        }
    }

    init(
        timeout: TimeInterval = QuotaWebhookDeliveryClient.defaultTimeout,
        clock: @escaping @Sendable () -> Date = Date.init,
        requestHandler: @escaping RequestHandler
    ) {
        self.timeout = timeout
        self.clock = clock
        self.requestHandler = requestHandler
    }

    func deliver(
        event: QuotaAlertEvent,
        to destination: WebhookDestination,
        url: URL,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) async -> QuotaWebhookDeliveryResult {
        do {
            let body = try QuotaWebhookPayloadBuilder.encodeBody(
                for: event,
                format: destination.format,
                now: now,
                chinese: chinese
            )
            return await post(body: body, to: url, chinese: chinese)
        } catch {
            return .failure(message: L("Network request failed", chinese: chinese), date: clock())
        }
    }

    func sendTest(
        to destination: WebhookDestination,
        url: URL,
        thresholdPercent: Int,
        now: Date = Date(),
        chinese: Bool = prefersChinese
    ) async -> QuotaWebhookDeliveryResult {
        do {
            let body = try QuotaWebhookPayloadBuilder.encodeTestBody(
                for: destination,
                thresholdPercent: thresholdPercent,
                now: now,
                chinese: chinese
            )
            return await post(body: body, to: url, chinese: chinese)
        } catch {
            return .failure(message: L("Network request failed", chinese: chinese), date: clock())
        }
    }

    private func post(body: Data, to url: URL, chinese: Bool) async -> QuotaWebhookDeliveryResult {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("ZMeter", forHTTPHeaderField: "User-Agent")
        request.httpBody = body

        do {
            let (_, response) = try await requestHandler(request)
            let timestamp = clock()
            guard let http = response as? HTTPURLResponse else {
                return .failure(message: L("Invalid server response", chinese: chinese), date: timestamp)
            }
            if (200 ..< 300).contains(http.statusCode) {
                return .success(statusCode: http.statusCode, date: timestamp)
            }
            return .failure(message: "HTTP \(http.statusCode)", date: timestamp)
        } catch {
            return .failure(message: Self.conciseNetworkError(error, chinese: chinese), date: clock())
        }
    }

    private static func makeDefaultSession(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config)
    }

    private static func conciseNetworkError(_ error: Error, chinese: Bool) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return L("Request timed out", chinese: chinese)
            case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
                return L("Cannot connect to host", chinese: chinese)
            case .cannotFindHost, .dnsLookupFailed:
                return L("Host not found", chinese: chinese)
            default:
                return L("Network request failed", chinese: chinese)
            }
        }
        return L("Network request failed", chinese: chinese)
    }
}
