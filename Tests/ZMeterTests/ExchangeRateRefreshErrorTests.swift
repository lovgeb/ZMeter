import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private actor ControlledExchangeRateTransport: ExchangeRateTransport {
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

final class ExchangeRateRefreshErrorTests: XCTestCase {
    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.zmeter.tests.fxerror.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("Failed to create isolated UserDefaults suite")
        }
        return (defaults, suiteName)
    }

    func testFailureMappingCoversTransportAndPayloadErrors() {
        XCTAssertEqual(ExchangeRateRefreshFailure.from(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(ExchangeRateRefreshFailure.from(URLError(.cannotFindHost)), .offline)
        XCTAssertEqual(ExchangeRateRefreshFailure.from(URLError(.timedOut)), .timedOut)
        XCTAssertEqual(ExchangeRateRefreshFailure.from(ExchangeRateError.httpStatus(503)), .httpStatus(503))
        XCTAssertEqual(ExchangeRateRefreshFailure.from(ExchangeRateError.invalidPayload), .invalidPayload)
        XCTAssertEqual(
            ExchangeRateRefreshFailure.from(ExchangeRateError.responseTooLarge(maxBytes: 64)),
            .invalidPayload
        )
        XCTAssertEqual(ExchangeRateRefreshFailure.from(ExchangeRateError.disallowedRedirect), .requestFailed)
        XCTAssertEqual(ExchangeRateRefreshFailure.from(ExchangeRateError.invalidURL), .requestFailed)
    }

    func testLocalizedMessagesDistinguishSavedAndFallbackRates() {
        XCTAssertEqual(
            ExchangeRateRefreshFailure.offline.localizedMessage(usingFallback: false, chinese: false),
            "Couldn't reach the rate service. Using saved rates."
        )
        XCTAssertEqual(
            ExchangeRateRefreshFailure.offline.localizedMessage(usingFallback: true, chinese: false),
            "Couldn't reach the rate service. Using offline fallback rates."
        )
        XCTAssertEqual(
            ExchangeRateRefreshFailure.timedOut.localizedMessage(usingFallback: false, chinese: false),
            "Exchange rate request timed out. Using saved rates."
        )
        XCTAssertEqual(
            ExchangeRateRefreshFailure.httpStatus(503).localizedMessage(usingFallback: true, chinese: false),
            "Rate service returned HTTP 503. Using offline fallback rates."
        )
        XCTAssertEqual(
            ExchangeRateRefreshFailure.invalidPayload.localizedMessage(usingFallback: false, chinese: false),
            "Received an invalid rate response. Using saved rates."
        )

        XCTAssertEqual(
            ExchangeRateRefreshFailure.offline.localizedMessage(usingFallback: false, chinese: true),
            "无法连接汇率服务。当前仍使用已保存的汇率。"
        )
        XCTAssertEqual(
            ExchangeRateRefreshFailure.httpStatus(503).localizedMessage(usingFallback: true, chinese: true),
            "汇率服务返回 HTTP 503。当前仍使用离线备用汇率。"
        )
    }

    func testStoreManualRefreshFailurePublishesErrorAndRetryRecoveryClearsIt() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let transport = ControlledExchangeRateTransport(mode: .error(URLError(.notConnectedToInternet)))
        let rateStore = ExchangeRateStore(defaults: defaults, ttl: 86400, transport: transport)

        let store = await MainActor.run {
            Store(defaults: defaults, now: { baseTime }, exchangeRateStore: rateStore)
        }

        // Background refresh failure stays silent.
        await MainActor.run { store.maybeRefreshExchangeRates(force: false) }
        let backgroundTask = await MainActor.run { store.exchangeRateTask }
        await backgroundTask?.value
        await MainActor.run {
            XCTAssertFalse(store.isRefreshingExchangeRates)
            XCTAssertNil(store.exchangeRateRefreshError)
            XCTAssertEqual(store.exchangeRates.source, .bundledFallback)
        }

        // Manual refresh failure publishes error while retaining fallback rates.
        await MainActor.run { store.maybeRefreshExchangeRates(force: true) }
        let manualFailureTask = await MainActor.run { store.exchangeRateTask }
        await manualFailureTask?.value
        await MainActor.run {
            XCTAssertFalse(store.isRefreshingExchangeRates)
            XCTAssertEqual(store.exchangeRateRefreshError, .offline)
            XCTAssertEqual(store.exchangeRates.source, .bundledFallback)
        }

        // Retry with working payload clears error and applies live rates.
        let liveJSON = #"{"result":"success","base_code":"USD","rates":{"USD":1.0,"EUR":0.91}}"#
        await transport.setMode(.data(Data(liveJSON.utf8)))
        await MainActor.run { store.maybeRefreshExchangeRates(force: true) }
        let retryTask = await MainActor.run { store.exchangeRateTask }
        await retryTask?.value
        await MainActor.run {
            XCTAssertFalse(store.isRefreshingExchangeRates)
            XCTAssertNil(store.exchangeRateRefreshError)
            XCTAssertEqual(store.exchangeRates.source, .live)
            XCTAssertEqual(store.exchangeRates.rate(for: .eur), 0.91, accuracy: 0.0001)
        }
    }

    func testStoreDismissAndPreferredCurrencyChangeClearRefreshError() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let transport = ControlledExchangeRateTransport(mode: .error(ExchangeRateError.httpStatus(502)))
        let rateStore = ExchangeRateStore(defaults: defaults, ttl: 86400, transport: transport)

        let store = await MainActor.run {
            Store(defaults: defaults, now: { baseTime }, exchangeRateStore: rateStore)
        }

        await MainActor.run { store.maybeRefreshExchangeRates(force: true) }
        let firstTask = await MainActor.run { store.exchangeRateTask }
        await firstTask?.value
        await MainActor.run {
            XCTAssertEqual(store.exchangeRateRefreshError, .httpStatus(502))
            store.dismissExchangeRateRefreshError()
            XCTAssertNil(store.exchangeRateRefreshError)
        }

        await transport.setMode(.data(Data("{\"invalid\":true}".utf8)))
        await MainActor.run { store.maybeRefreshExchangeRates(force: true) }
        let secondTask = await MainActor.run { store.exchangeRateTask }
        await secondTask?.value
        await MainActor.run {
            XCTAssertEqual(store.exchangeRateRefreshError, .invalidPayload)
            store.setPreferredCurrency(.fixed(.eur))
            XCTAssertNil(store.exchangeRateRefreshError)
        }
    }
}
