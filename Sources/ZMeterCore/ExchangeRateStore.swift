import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Provenance of the active USD-base FX rate table.
public enum ExchangeRateSource: String, Codable, Equatable, Hashable, Sendable {
    case live
    case cached
    case bundledFallback
}

/// Immutable USD-base exchange rate table mapping each currency to units per 1 USD.
public struct ExchangeRateTable: Codable, Equatable, Hashable, Sendable {
    public let base: SubscriptionCurrency
    public let rates: [SubscriptionCurrency: Double]
    public let updatedAt: Date?
    public let source: ExchangeRateSource

    public init(
        base: SubscriptionCurrency = .usd,
        rates: [SubscriptionCurrency: Double],
        updatedAt: Date?,
        source: ExchangeRateSource
    ) {
        self.base = base
        var cleaned = Self.bundledRates
        for (currency, rate) in rates where Self.isValidRate(rate) {
            cleaned[currency] = rate
        }
        cleaned[.usd] = 1.0
        self.rates = cleaned
        self.updatedAt = updatedAt
        self.source = source
    }

    /// Bundled static USD-base reference rates used when offline or before the first live fetch.
    public static let fallback = ExchangeRateTable(
        base: .usd,
        rates: bundledRates,
        updatedAt: nil,
        source: .bundledFallback
    )

    public static let bundledRates: [SubscriptionCurrency: Double] = [
        .usd: 1.0,
        .eur: 0.92,
        .gbp: 0.79,
        .jpy: 155.0,
        .cny: 7.25,
        .cad: 1.38,
        .aud: 1.54,
        .chf: 0.88,
        .hkd: 7.80,
        .sgd: 1.34,
        .krw: 1380.0,
        .inr: 84.0,
        .twd: 32.5,
        .nzd: 1.68,
        .sek: 10.6,
        .nok: 10.9,
        .dkk: 6.86,
        .pln: 4.02,
        .brl: 5.75,
        .mxn: 19.8,
        .zar: 18.2,
        .thb: 34.5,
        .idr: 15800.0,
        .vnd: 25400.0,
        .uah: 41.3,
        .ils: 3.72,
        .try: 34.2
    ]

    public static func isValidRate(_ value: Double) -> Bool {
        value.isFinite && value > 0 && value < 1_000_000
    }

    public func rate(for currency: SubscriptionCurrency) -> Double {
        if currency == .usd { return 1.0 }
        if let value = rates[currency], Self.isValidRate(value) {
            return value
        }
        return Self.bundledRates[currency] ?? 1.0
    }

    public func convertFromUSD(_ usdAmount: Double, to currency: SubscriptionCurrency) -> Double {
        guard usdAmount.isFinite else { return 0 }
        if currency == .usd { return usdAmount }
        return usdAmount * rate(for: currency)
    }

    public func convertToUSD(_ amount: Double, from currency: SubscriptionCurrency) -> Double {
        guard amount.isFinite else { return 0 }
        if currency == .usd { return amount }
        let fxRate = rate(for: currency)
        return fxRate > 0 ? (amount / fxRate) : amount
    }

    public func isStale(
        now: Date = Date(),
        ttl: TimeInterval = ExchangeRateStore.defaultTTL
    ) -> Bool {
        guard source != .bundledFallback, let updatedAt else { return true }
        let age = now.timeIntervalSince(updatedAt)
        return !age.isFinite || age >= ttl || age < -3600
    }

    public func freshnessLabel(
        now: Date = Date(),
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) -> String {
        guard source != .bundledFallback, let updatedAt else {
            return L("Offline fallback rates", chinese: chinese)
        }
        if calendar.isDate(updatedAt, inSameDayAs: now) {
            return L("Daily rates · Updated today", chinese: chinese)
        }
        let dayKey = SubscriptionFmt.dateKey(from: updatedAt, calendar: calendar)
        let shortDate = Fmt.shortDay(dayKey)
        return chinese
            ? "每日汇率 · 更新于 \(shortDate)"
            : "Daily rates · Updated \(shortDate)"
    }

    public func asCached() -> ExchangeRateTable {
        guard source == .live else { return self }
        return ExchangeRateTable(
            base: base,
            rates: rates,
            updatedAt: updatedAt,
            source: .cached
        )
    }
}

/// Transport abstraction for fetching daily FX payloads.
public protocol ExchangeRateTransport: Sendable {
    func fetchRatesData(from url: URL) async throws -> Data
}

public struct URLSessionExchangeRateTransport: ExchangeRateTransport {
    public static let defaultTimeout: TimeInterval = 10
    public static let defaultMaxResponseBytes = 256 * 1024
    public static let defaultMaxRedirects = URLSessionProviderStatusTransport.defaultMaxRedirects

    private static let sharedSessionPool = ProxyAwareSessionPool {
        makeDefaultSessionConfiguration(timeout: defaultTimeout)
    }

    static var sharedSession: URLSession {
        sharedSessionPool.currentSession
    }

    private let timeout: TimeInterval
    private let customSession: URLSession?
    private let maxResponseBytes: Int
    private let maxRedirects: Int

    var session: URLSession {
        if let customSession {
            return customSession
        }
        if timeout <= Self.defaultTimeout {
            return Self.sharedSession
        }
        return URLSession(configuration: Self.makeDefaultSessionConfiguration(timeout: timeout))
    }

    public init(
        timeout: TimeInterval = defaultTimeout,
        session: URLSession? = nil,
        maxResponseBytes: Int = defaultMaxResponseBytes,
        maxRedirects: Int = defaultMaxRedirects
    ) {
        self.timeout = timeout
        customSession = session
        self.maxResponseBytes = max(0, maxResponseBytes)
        self.maxRedirects = max(0, maxRedirects)
    }

    public static func makeDefaultSessionConfiguration(
        timeout: TimeInterval = defaultTimeout
    ) -> URLSessionConfiguration {
        BoundedHTTPTransport.makeHardenedSessionConfiguration(timeout: timeout)
    }

    public func fetchRatesData(from url: URL) async throws -> Data {
        guard DirectAPIHTTPTransport.isAllowedRequestURL(url) else {
            throw ExchangeRateError.invalidURL
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let ownsSession = customSession == nil && timeout > Self.defaultTimeout
        let activeSession = session
        defer {
            if ownsSession {
                activeSession.finishTasksAndInvalidate()
            }
        }

        #if canImport(FoundationNetworking)
            return try await fetchBuffered(request, session: activeSession)
        #else
            return try await fetchStreaming(request, session: activeSession)
        #endif
    }

    #if canImport(FoundationNetworking)
        private func fetchBuffered(_ request: URLRequest, session: URLSession) async throws -> Data {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ExchangeRateError.invalidPayload
            }
            if http.expectedContentLength > Int64(maxResponseBytes) || data.count > maxResponseBytes {
                throw ExchangeRateError.responseTooLarge(maxBytes: maxResponseBytes)
            }
            guard (200 ... 299).contains(http.statusCode) else {
                throw ExchangeRateError.httpStatus(http.statusCode)
            }
            return data
        }
    #else
        private func fetchStreaming(_ request: URLRequest, session: URLSession) async throws -> Data {
            let delegate = BoundedHTTPStreamingDelegate(
                maxResponseBytes: maxResponseBytes,
                redirectPolicy: .sameHostHTTPS(maxRedirects: maxRedirects)
            )
            let task = session.dataTask(with: request)
            task.delegate = delegate

            let response: BoundedHTTPResponse
            do {
                response = try await BoundedHTTPTransport.executeAsync(
                    task: task,
                    delegate: delegate,
                    timeout: timeout
                )
            } catch let error as BoundedHTTPStreamingError {
                throw Self.mapStreamingError(error)
            }
            guard (200 ... 299).contains(response.statusCode) else {
                throw ExchangeRateError.httpStatus(response.statusCode)
            }
            return response.body
        }

        private static func mapStreamingError(_ error: BoundedHTTPStreamingError) -> Error {
            switch error {
            case .invalidResponse, .noResponse:
                ExchangeRateError.invalidPayload
            case .disallowedRedirect:
                ExchangeRateError.disallowedRedirect
            case let .responseTooLarge(maxBytes):
                ExchangeRateError.responseTooLarge(maxBytes: maxBytes)
            case .timedOut:
                URLError(.timedOut)
            }
        }
    #endif
}

public enum ExchangeRateError: Error, Equatable, Sendable {
    case invalidURL
    case httpStatus(Int)
    case invalidPayload
    case disallowedRedirect
    case responseTooLarge(maxBytes: Int)
}

private struct RawExchangeRatePayload: Decodable {
    let result: String?
    let base: String?
    let baseCode: String?
    let rates: [String: Double]?

    private enum CodingKeys: String, CodingKey {
        case result
        case base
        case baseCode = "base_code"
        case rates
    }
}

/// Parses daily USD-base FX JSON payloads from open.er-api.com or Frankfurter-compatible endpoints.
public enum ExchangeRatePayloadParser {
    public static func parse(_ data: Data, fetchedAt: Date = Date()) -> ExchangeRateTable? {
        guard !data.isEmpty, let decoded = try? JSONDecoder().decode(RawExchangeRatePayload.self, from: data),
              let rawRates = decoded.rates else { return nil }
        if let result = decoded.result, result.lowercased() != "success" {
            return nil
        }
        if let baseCode = (decoded.baseCode ?? decoded.base)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !baseCode.isEmpty,
           baseCode.uppercased() != "USD"
        {
            return nil
        }

        var parsed: [SubscriptionCurrency: Double] = [.usd: 1.0]
        var matchedCount = 0
        for (code, rate) in rawRates {
            guard let currency = SubscriptionCurrency.from(isoCode: code),
                  ExchangeRateTable.isValidRate(rate) else { continue }
            parsed[currency] = rate
            if currency != .usd {
                matchedCount += 1
            }
        }
        guard matchedCount >= 1 else { return nil }
        return ExchangeRateTable(
            base: .usd,
            rates: parsed,
            updatedAt: fetchedAt,
            source: .live
        )
    }
}

/// Daily USD-base exchange-rate cache backed by `UserDefaults` with a 24-hour TTL
/// and bundled static fallback when offline or when upstream payloads fail.
public final class ExchangeRateStore: @unchecked Sendable {
    public static let defaultsKey = "exchangeRateTableV1"
    public static let defaultTTL: TimeInterval = 24 * 60 * 60
    public static let defaultEndpointURL: URL = {
        guard let url = URL(string: "https://open.er-api.com/v6/latest/USD") else {
            preconditionFailure("Invalid default FX endpoint URL")
        }
        return url
    }()

    let defaults: UserDefaults
    let defaultsKey: String
    private let endpointURL: URL
    private let ttl: TimeInterval
    private let transport: any ExchangeRateTransport
    let lock = NSLock()
    var backoffEntry: FailureBackoffEntry?

    public init(
        defaults: UserDefaults = ZMeterDefaults.shared,
        defaultsKey: String = ExchangeRateStore.defaultsKey,
        endpointURL: URL = ExchangeRateStore.defaultEndpointURL,
        ttl: TimeInterval = ExchangeRateStore.defaultTTL,
        transport: any ExchangeRateTransport = URLSessionExchangeRateTransport()
    ) {
        self.defaults = defaults
        self.defaultsKey = defaultsKey
        self.endpointURL = endpointURL
        self.ttl = ttl
        self.transport = transport
        backoffEntry = Self.loadBackoffEntry(from: defaults, key: Self.backoffDefaultsKey(for: defaultsKey))
    }

    public func loadCached() -> ExchangeRateTable {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: defaultsKey), let decoded = try? JSONDecoder().decode(
            ExchangeRateTable.self,
            from: data
        ), decoded.base == .usd else { return .fallback }
        return decoded.asCached()
    }

    public func save(_ table: ExchangeRateTable) {
        guard table.source != .bundledFallback, let data = try? JSONEncoder().encode(table.asCached()) else { return }
        lock.lock()
        defaults.set(data, forKey: defaultsKey)
        lock.unlock()
    }

    public func refreshIfNeeded(
        force: Bool = false,
        now: Date = Date()
    ) async -> ExchangeRateRefreshResult {
        let cached = loadCached()
        if !force, !cached.isStale(now: now, ttl: ttl) || isInFailureBackoff(now: now) {
            return ExchangeRateRefreshResult(table: cached)
        }
        do {
            let data = try await transport.fetchRatesData(from: endpointURL)
            guard let live = ExchangeRatePayloadParser.parse(data, fetchedAt: now) else {
                recordFailure(at: now)
                return ExchangeRateRefreshResult(table: cached, failure: .invalidPayload)
            }
            save(live)
            clearFailureBackoff()
            return ExchangeRateRefreshResult(table: live)
        } catch {
            recordFailure(at: now)
            return ExchangeRateRefreshResult(table: cached, failure: ExchangeRateRefreshFailure.from(error))
        }
    }
}
