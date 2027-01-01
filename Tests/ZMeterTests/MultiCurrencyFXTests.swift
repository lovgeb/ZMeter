import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private actor MockExchangeRateTransport: ExchangeRateTransport {
    enum Mode: Sendable {
        case data(Data)
        case error(Error)
    }

    private(set) var callCount = 0
    private var mode: Mode

    init(mode: Mode) {
        self.mode = mode
    }

    func setMode(_ next: Mode) {
        mode = next
    }

    func fetchRatesData(from _: URL) async throws -> Data {
        callCount += 1
        switch mode {
        case let .data(data):
            return data
        case let .error(error):
            throw error
        }
    }
}

final class MultiCurrencyFXTests: XCTestCase {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.zmeter.tests.fx.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("Failed to create isolated UserDefaults suite")
        }
        return (defaults, suiteName)
    }

    func testSubscriptionCurrencyDecodingAndLocaleMatching() throws {
        let decoder = JSONDecoder()

        XCTAssertEqual(try decoder.decode(SubscriptionCurrency.self, from: Data("\"cny\"".utf8)), .cny)
        XCTAssertEqual(try decoder.decode(SubscriptionCurrency.self, from: Data("\"usd\"".utf8)), .usd)
        XCTAssertEqual(try decoder.decode(SubscriptionCurrency.self, from: Data("\"EUR\"".utf8)), .eur)
        XCTAssertEqual(try decoder.decode(SubscriptionCurrency.self, from: Data("\"try\"".utf8)), .try)
        XCTAssertEqual(try decoder.decode(SubscriptionCurrency.self, from: Data("\"VND\"".utf8)), .vnd)
        XCTAssertThrowsError(try decoder.decode(SubscriptionCurrency.self, from: Data("\"XXX\"".utf8)))

        XCTAssertEqual(SubscriptionCurrency.cny.symbol, "¥")
        XCTAssertEqual(SubscriptionCurrency.usd.symbol, "$")
        XCTAssertEqual(SubscriptionCurrency.eur.symbol, "€")
        XCTAssertEqual(SubscriptionCurrency.gbp.symbol, "£")
        XCTAssertEqual(SubscriptionCurrency.jpy.symbol, "¥")
        XCTAssertEqual(SubscriptionCurrency.try.symbol, "₺")

        XCTAssertTrue(SubscriptionCurrency.jpy.usesZeroDecimals)
        XCTAssertTrue(SubscriptionCurrency.krw.usesZeroDecimals)
        XCTAssertTrue(SubscriptionCurrency.idr.usesZeroDecimals)
        XCTAssertTrue(SubscriptionCurrency.vnd.usesZeroDecimals)
        XCTAssertFalse(SubscriptionCurrency.usd.usesZeroDecimals)
        XCTAssertFalse(SubscriptionCurrency.eur.usesZeroDecimals)

        XCTAssertEqual(SubscriptionCurrency.matchedCurrency(for: Locale(identifier: "de_DE")), .eur)
        XCTAssertEqual(SubscriptionCurrency.matchedCurrency(for: Locale(identifier: "ja_JP")), .jpy)
        XCTAssertEqual(SubscriptionCurrency.matchedCurrency(for: Locale(identifier: "en_GB")), .gbp)
        XCTAssertEqual(SubscriptionCurrency.matchedCurrency(for: Locale(identifier: "en_US")), .usd)
    }

    func testZeroDecimalAndMultiCurrencyFormatting() {
        let rates = ExchangeRateTable(
            rates: [.eur: 0.90, .jpy: 150.0, .krw: 1400.0, .idr: 16000.0, .vnd: 25000.0],
            updatedAt: Date(timeIntervalSince1970: 1_750_000_000),
            source: .live
        )

        XCTAssertEqual(Fmt.currency(10.0, currency: .eur, exchangeRates: rates), "€9.00")
        XCTAssertEqual(Fmt.currencySigned(10.0, currency: .eur, exchangeRates: rates), "+€9.00")
        XCTAssertEqual(Fmt.currencyCompact(10.0, currency: .eur, exchangeRates: rates), "€9.00")
        XCTAssertEqual(Fmt.currencyCompact(100.0, currency: .eur, exchangeRates: rates), "€90")

        // Zero-decimal currencies omit fractional cents in standard, signed, and compact formats.
        XCTAssertEqual(Fmt.currency(10.0, currency: .jpy, exchangeRates: rates), "¥1500")
        XCTAssertEqual(Fmt.currencySigned(10.0, currency: .jpy, exchangeRates: rates), "+¥1500")
        XCTAssertEqual(Fmt.currencySigned(-10.0, currency: .jpy, exchangeRates: rates), "-¥1500")
        XCTAssertEqual(Fmt.currencyCompact(5.0, currency: .jpy, exchangeRates: rates), "¥750")
        XCTAssertEqual(Fmt.currencyCompact(10.0, currency: .jpy, exchangeRates: rates), "¥1.5K")
        XCTAssertEqual(Fmt.amount(0, currency: .jpy), "¥0")
        XCTAssertEqual(Fmt.amount(0, currency: .krw), "₩0")
        XCTAssertEqual(Fmt.amount(0, currency: .idr), "Rp0")
        XCTAssertEqual(Fmt.amount(0, currency: .vnd), "₫0")
        XCTAssertEqual(SubscriptionFmt.amount(1999.6, currency: .jpy), "¥2000")

        // Totals order puts preferred currency first, followed by all other active currencies.
        let ordered = SubscriptionFmt.formatCurrencyTotals(
            [(.usd, 20), (.eur, 18), (.gbp, 15)],
            unit: "/mo",
            preferredCurrency: .eur
        )
        XCTAssertEqual(ordered, "€18 + $20 + £15 /mo")
    }

    func testExchangeRateStoreCacheTTLAndOfflineFallback() async throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let payloadJSON = """
        {"result":"success","base_code":"USD","rates":{"USD":1.0,"EUR":0.885,"GBP":0.78,"JPY":152.5,"CNY":7.2}}
        """
        let transport = MockExchangeRateTransport(mode: .data(Data(payloadJSON.utf8)))
        let store = ExchangeRateStore(defaults: defaults, ttl: 86400, transport: transport)

        // Initially falls back to bundled static rates.
        XCTAssertEqual(store.loadCached().source, .bundledFallback)

        // First refresh fetches live rates and caches them.
        let liveResult = await store.refreshIfNeeded(force: false, now: baseTime)
        XCTAssertNil(liveResult.failure)
        XCTAssertEqual(liveResult.table.source, .live)
        XCTAssertEqual(liveResult.table.rate(for: .eur), 0.885, accuracy: 0.0001)
        let countAfterFirst = await transport.callCount
        XCTAssertEqual(countAfterFirst, 1)

        // Within 24h TTL, returns cached table without calling transport.
        let withinTTLResult = await store.refreshIfNeeded(force: false, now: baseTime.addingTimeInterval(3600))
        XCTAssertNil(withinTTLResult.failure)
        XCTAssertEqual(withinTTLResult.table.source, .cached)
        XCTAssertEqual(withinTTLResult.table.rate(for: .eur), 0.885, accuracy: 0.0001)
        let countWithinTTL = await transport.callCount
        XCTAssertEqual(countWithinTTL, 1)

        // After 24h TTL, malformed payload keeps last cached table and reports invalidPayload.
        await transport.setMode(.data(Data("{\"invalid\":true}".utf8)))
        let afterMalformed = await store.refreshIfNeeded(force: false, now: baseTime.addingTimeInterval(90000))
        XCTAssertEqual(afterMalformed.failure, .invalidPayload)
        XCTAssertEqual(afterMalformed.table.source, .cached)
        XCTAssertEqual(afterMalformed.table.rate(for: .eur), 0.885, accuracy: 0.0001)
        let countAfterMalformed = await transport.callCount
        XCTAssertEqual(countAfterMalformed, 2)

        // Network failure keeps last cached table and reports HTTP status too.
        await transport.setMode(.error(ExchangeRateError.httpStatus(503)))
        let afterNetworkError = await store.refreshIfNeeded(force: true, now: baseTime.addingTimeInterval(90100))
        XCTAssertEqual(afterNetworkError.failure, .httpStatus(503))
        XCTAssertEqual(afterNetworkError.table.source, .cached)
        XCTAssertEqual(afterNetworkError.table.rate(for: .eur), 0.885, accuracy: 0.0001)

        // Freshness labels for same-day live/cached vs offline fallback.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        XCTAssertEqual(
            liveResult.table.freshnessLabel(now: baseTime, calendar: utc, chinese: false),
            "Daily rates · Updated today"
        )
        XCTAssertEqual(
            ExchangeRateTable.fallback.freshnessLabel(now: baseTime, calendar: utc, chinese: false),
            "Offline fallback rates"
        )
    }

    func testConvertedSubscriptionROIForNonUSDPlan() {
        let rates = ExchangeRateTable(
            rates: [.eur: 0.885, .cny: 7.2, .jpy: 150.0],
            updatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            source: .live
        )

        // Non-USD EUR plan: €17.70 == $20.00 at 0.885 EUR/USD.
        let eurItems = [
            AllocatedSubscription(
                subscription: AgentSubscription(amount: 17.70, currency: .eur, cycle: .monthly),
                allocatedAmount: 17.70
            )
        ]
        let eurROI = SubscriptionROI.evaluate(
            items: eurItems,
            estimatedAPIUSD: 100.0,
            exchangeRates: rates
        )
        XCTAssertTrue(eurROI.isComparable)
        XCTAssertTrue(eurROI.isFXConverted)
        XCTAssertEqual(eurROI.paidUSD ?? 0, 20.0, accuracy: 0.01)
        XCTAssertEqual(eurROI.netSavingsUSD ?? 0, 80.0, accuracy: 0.01)
        XCTAssertEqual(eurROI.valueMultiple ?? 0, 5.0, accuracy: 0.01)
        XCTAssertEqual(
            eurROI.headerSubtitle(currency: .eur, exchangeRates: rates, chinese: false)?.text,
            "+€70.80 saved (5.0x)"
        )
        XCTAssertEqual(
            eurROI.rowDeltaLabel(currency: .eur, exchangeRates: rates, chinese: false)?.text,
            "+€70.80 value"
        )
    }

    func testConvertedSubscriptionROIForMixedPlansAndHeatmap() {
        let rates = ExchangeRateTable(
            rates: [.eur: 0.885, .cny: 7.2, .jpy: 150.0],
            updatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            source: .live
        )

        // Mixed EUR + USD plans: €20 (~$22.60) + $20 = $42.60 vs $100 API.
        let mixedItems = [
            AllocatedSubscription(
                subscription: AgentSubscription(amount: 20.0, currency: .eur, cycle: .monthly),
                allocatedAmount: 20.0
            ),
            AllocatedSubscription(
                subscription: AgentSubscription(amount: 20.0, currency: .usd, cycle: .monthly),
                allocatedAmount: 20.0
            )
        ]
        let mixedROI = SubscriptionROI.evaluate(
            items: mixedItems,
            estimatedAPIUSD: 100.0,
            exchangeRates: rates
        )
        XCTAssertTrue(mixedROI.isComparable)
        XCTAssertTrue(mixedROI.isFXConverted)
        XCTAssertEqual(mixedROI.paidUSD ?? 0, 42.5989, accuracy: 0.01)
        XCTAssertEqual(mixedROI.netSavingsUSD ?? 0, 57.4011, accuracy: 0.01)
        XCTAssertEqual(mixedROI.valueMultiple ?? 0, 2.347, accuracy: 0.01)
        XCTAssertEqual(
            mixedROI.headerSubtitle(currency: .eur, exchangeRates: rates, chinese: false)?.text,
            "+€50.80 saved (2.3x)"
        )

        // Heatmap normalizedMagnitude converts currencies to USD using active FX table.
        XCTAssertEqual(
            SubscriptionLedgerBuilder.normalizedMagnitude(720, currency: .cny, exchangeRates: rates),
            100.0,
            accuracy: 0.01
        )
        XCTAssertEqual(
            SubscriptionLedgerBuilder.normalizedMagnitude(15000, currency: .jpy, exchangeRates: rates),
            100.0,
            accuracy: 0.01
        )
    }

    func testQuotaDisplaySettingsPreferredCurrencyBackwardCompatibility() throws {
        // Legacy payload without preferredCurrency decodes cleanly to .auto.
        let legacyJSON = Data("{\"statusBarStyle\":\"rings\",\"refreshInterval\":\"auto\"}".utf8)
        let decodedLegacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.preferredCurrency, .auto)

        // Invalid preferredCurrency string falls back safely to .auto.
        let invalidCurrencyJSON = Data("{\"preferredCurrency\":\"BOGUS\"}".utf8)
        let decodedInvalid = try JSONDecoder().decode(QuotaDisplaySettings.self, from: invalidCurrencyJSON)
        XCTAssertEqual(decodedInvalid.preferredCurrency, .auto)

        // Explicit currency round-trips through Codable and counts in PortablePreferencesImportPreview.
        var updated = QuotaDisplaySettings.default
        updated.setPreferredCurrency(.fixed(.eur))
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(roundTripped.preferredCurrency, .fixed(.eur))

        let bundle = PortablePreferencesBundle(
            quotaSettings: updated,
            subscriptions: [:]
        )
        let preview = PortablePreferencesImportPreview(
            fileURL: URL(filePath: "/tmp/backup.json"),
            bundle: bundle,
            currentSettings: .default,
            currentSubscriptions: [:]
        )
        XCTAssertEqual(preview.displayChangeCount, 1)
    }
}

extension MultiCurrencyFXTests {
    private func makeStubFXSession() -> URLSession {
        let config = URLSessionExchangeRateTransport.makeDefaultSessionConfiguration(timeout: 2.0)
        config.protocolClasses = [StubExchangeRateURLProtocol.self]
        return URLSession(configuration: config)
    }

    func testExchangeRateTransportHardenedSessionAndURLValidation() async throws {
        let config = URLSessionExchangeRateTransport.makeDefaultSessionConfiguration(timeout: 7.0)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertEqual(config.timeoutIntervalForRequest, 7.0)
        XCTAssertEqual(config.timeoutIntervalForResource, 7.0)

        let transport = URLSessionExchangeRateTransport(session: makeStubFXSession())
        let invalidURLs = try [
            XCTUnwrap(URL(string: "http://open.er-api.com/v6/latest/USD")),
            XCTUnwrap(URL(string: "https://localhost/v6/latest/USD")),
            XCTUnwrap(URL(string: "https://127.0.0.1/v6/latest/USD")),
            XCTUnwrap(URL(string: "https://user:pass@open.er-api.com/v6/latest/USD"))
        ]
        for url in invalidURLs {
            do {
                _ = try await transport.fetchRatesData(from: url)
                XCTFail("Expected invalidURL for \(url)")
            } catch let error as ExchangeRateError {
                XCTAssertEqual(error, .invalidURL)
            }
        }
    }

    func testExchangeRateTransportEnforcesRedirectPolicyAndHopLimit() async throws {
        let host = "fx-\(UUID().uuidString.lowercased()).example"
        defer { StubExchangeRateURLProtocol.unregister(host: host) }

        let origin = try XCTUnwrap(URL(string: "https://\(host)/v6/latest/USD"))
        let sameHost = try XCTUnwrap(URL(string: "https://\(host)/v6/latest/USD/"))
        let validBody = Data(#"{"result":"success","base_code":"USD","rates":{"EUR":0.91}}"#.utf8)
        StubExchangeRateURLProtocol.register(host: host) { request in
            request.url == origin
                ? .redirect(statusCode: 301, location: sameHost)
                : .response(statusCode: 200, headers: ["Content-Type": "application/json"], chunks: [validBody])
        }
        let transport = URLSessionExchangeRateTransport(session: makeStubFXSession(), maxRedirects: 1)
        let data = try await transport.fetchRatesData(from: origin)
        XCTAssertEqual(data, validBody)
        XCTAssertEqual(StubExchangeRateURLProtocol.recordedURLs(for: host), [origin, sameHost])

        let blockedTargets = try [
            XCTUnwrap(URL(string: "https://evil.example/v6/latest/USD")),
            XCTUnwrap(URL(string: "http://\(host)/v6/latest/USD")),
            XCTUnwrap(URL(string: "https://127.0.0.1/v6/latest/USD"))
        ]
        for target in blockedTargets {
            StubExchangeRateURLProtocol.register(host: host) { _ in .redirect(statusCode: 302, location: target) }
            do {
                _ = try await transport.fetchRatesData(from: origin)
                XCTFail("Expected disallowedRedirect for \(target)")
            } catch let error as ExchangeRateError {
                XCTAssertEqual(error, .disallowedRedirect)
            }
            XCTAssertEqual(StubExchangeRateURLProtocol.recordedURLs(for: host), [origin])
        }

        let hop2 = try XCTUnwrap(URL(string: "https://\(host)/hop2"))
        StubExchangeRateURLProtocol.register(host: host) { request in
            .redirect(statusCode: 302, location: request.url == origin ? sameHost : hop2)
        }
        do {
            _ = try await transport.fetchRatesData(from: origin)
            XCTFail("Expected disallowedRedirect when hop limit exceeded")
        } catch let error as ExchangeRateError {
            XCTAssertEqual(error, .disallowedRedirect)
        }
        XCTAssertEqual(StubExchangeRateURLProtocol.recordedURLs(for: host), [origin, sameHost])
    }

    func testExchangeRateTransportSizeCapsAndStoreFallback() async throws {
        let host = "fx-\(UUID().uuidString.lowercased()).example"
        defer { StubExchangeRateURLProtocol.unregister(host: host) }
        let url = try XCTUnwrap(URL(string: "https://\(host)/v6/latest/USD"))
        let transport = URLSessionExchangeRateTransport(session: makeStubFXSession(), maxResponseBytes: 64)

        StubExchangeRateURLProtocol.register(host: host) { _ in
            .response(statusCode: 200, headers: ["Content-Length": "256"], chunks: [Data(repeating: 0x61, count: 16)])
        }
        do {
            _ = try await transport.fetchRatesData(from: url)
            XCTFail("Expected responseTooLarge for declared Content-Length")
        } catch let error as ExchangeRateError {
            XCTAssertEqual(error, .responseTooLarge(maxBytes: 64))
        }

        StubExchangeRateURLProtocol.register(host: host) { _ in
            .response(
                statusCode: 200,
                headers: [:],
                chunks: [Data(repeating: 0x61, count: 40), Data(repeating: 0x62, count: 40)]
            )
        }
        do {
            _ = try await transport.fetchRatesData(from: url)
            XCTFail("Expected responseTooLarge for streamed oversized body")
        } catch let error as ExchangeRateError {
            XCTAssertEqual(error, .responseTooLarge(maxBytes: 64))
        }

        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = ExchangeRateStore(defaults: defaults, endpointURL: url, transport: transport)
        let fallback = await store.refreshIfNeeded(force: true)
        XCTAssertEqual(fallback.table.source, .bundledFallback)
        XCTAssertEqual(fallback.failure, .invalidPayload)
    }
}
