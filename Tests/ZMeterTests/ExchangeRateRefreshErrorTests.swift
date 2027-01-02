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

extension ExchangeRateRefreshErrorTests {
    func testExchangeRateStoreExponentialBackoffScheduleAndPersistence() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(ExchangeRateStore.backoffDelay(consecutiveFailureCount: 0), 60)
        XCTAssertEqual(ExchangeRateStore.backoffDelay(consecutiveFailureCount: 1), 60)
        XCTAssertEqual(ExchangeRateStore.backoffDelay(consecutiveFailureCount: 2), 120)
        XCTAssertEqual(ExchangeRateStore.backoffDelay(consecutiveFailureCount: 3), 240)
        XCTAssertEqual(ExchangeRateStore.backoffDelay(consecutiveFailureCount: 4), 480)
        XCTAssertEqual(ExchangeRateStore.backoffDelay(consecutiveFailureCount: 5), 960)
        XCTAssertEqual(ExchangeRateStore.backoffDelay(consecutiveFailureCount: 6), 1920)
        XCTAssertEqual(ExchangeRateStore.backoffDelay(consecutiveFailureCount: 7), 3600)
        XCTAssertEqual(ExchangeRateStore.backoffDelay(consecutiveFailureCount: 8), 3600)

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let transport = ControlledExchangeRateTransport(mode: .error(URLError(.notConnectedToInternet)))
        let store = ExchangeRateStore(defaults: defaults, ttl: 86400, transport: transport)

        // First failure sets 60s cooldown.
        let first = await store.refreshIfNeeded(force: false, now: baseTime)
        XCTAssertEqual(first.failure, .offline)
        XCTAssertEqual(store.failureBackoffEntry()?.consecutiveFailureCount, 1)
        XCTAssertEqual(store.failureBackoffEntry()?.retryAfterDeadline, baseTime.addingTimeInterval(60))

        // Automatic call during active cooldown short-circuits without invoking transport.
        let skipped = await store.refreshIfNeeded(force: false, now: baseTime.addingTimeInterval(30))
        XCTAssertNil(skipped.failure)
        XCTAssertEqual(skipped.table.source, .bundledFallback)
        let countDuringCooldown = await transport.callCount
        XCTAssertEqual(countDuringCooldown, 1)

        // Second failure (HTTP 503) at deadline advances cooldown to 120s; third (invalid payload) to 240s.
        await transport.setMode(.error(ExchangeRateError.httpStatus(503)))
        let second = await store.refreshIfNeeded(force: false, now: baseTime.addingTimeInterval(60))
        XCTAssertEqual(second.failure, .httpStatus(503))
        XCTAssertEqual(store.failureBackoffEntry()?.consecutiveFailureCount, 2)
        XCTAssertEqual(store.failureBackoffEntry()?.retryAfterDeadline, baseTime.addingTimeInterval(180))

        await transport.setMode(.data(Data("{\"invalid\":true}".utf8)))
        let third = await store.refreshIfNeeded(force: false, now: baseTime.addingTimeInterval(180))
        XCTAssertEqual(third.failure, .invalidPayload)
        XCTAssertEqual(store.failureBackoffEntry()?.consecutiveFailureCount, 3)
        XCTAssertEqual(store.failureBackoffEntry()?.retryAfterDeadline, baseTime.addingTimeInterval(420))

        // A new ExchangeRateStore backed by the same UserDefaults honors the persisted deadline.
        let reloadedTransport = ControlledExchangeRateTransport(mode: .error(URLError(.timedOut)))
        let reloadedStore = ExchangeRateStore(defaults: defaults, ttl: 86400, transport: reloadedTransport)
        XCTAssertTrue(reloadedStore.isInFailureBackoff(now: baseTime.addingTimeInterval(300)))
        let reloadedSkipped = await reloadedStore.refreshIfNeeded(force: false, now: baseTime.addingTimeInterval(300))
        XCTAssertNil(reloadedSkipped.failure)
        let reloadedCalls = await reloadedTransport.callCount
        XCTAssertEqual(reloadedCalls, 0)
    }

    func testExchangeRateStoreForceBypassesBackoffAndResetsOnSuccess() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let transport = ControlledExchangeRateTransport(mode: .error(URLError(.timedOut)))
        let store = ExchangeRateStore(defaults: defaults, ttl: 86400, transport: transport)

        _ = await store.refreshIfNeeded(force: false, now: baseTime)
        XCTAssertTrue(store.isInFailureBackoff(now: baseTime.addingTimeInterval(10)))

        // Forced call during active cooldown reaches transport and surfaces failure.
        let forcedFailure = await store.refreshIfNeeded(force: true, now: baseTime.addingTimeInterval(10))
        XCTAssertEqual(forcedFailure.failure, .timedOut)
        XCTAssertEqual(store.failureBackoffEntry()?.consecutiveFailureCount, 2)
        let callsAfterForcedFailure = await transport.callCount
        XCTAssertEqual(callsAfterForcedFailure, 2)

        // Forced call with valid payload succeeds and clears persisted backoff state.
        let liveJSON = #"{"result":"success","base_code":"USD","rates":{"USD":1.0,"EUR":0.91}}"#
        await transport.setMode(.data(Data(liveJSON.utf8)))
        let recovered = await store.refreshIfNeeded(force: true, now: baseTime.addingTimeInterval(20))
        XCTAssertNil(recovered.failure)
        XCTAssertEqual(recovered.table.source, .live)
        XCTAssertNil(store.failureBackoffEntry())
        XCTAssertFalse(store.isInFailureBackoff(now: baseTime.addingTimeInterval(20)))
        XCTAssertNil(defaults.data(forKey: ExchangeRateStore.backoffDefaultsKey))
        XCTAssertNil(ExchangeRateStore(defaults: defaults, transport: transport).failureBackoffEntry())
    }

    func testExchangeRateStoreClockSkewBackwardExpiresBackoff() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let transport = ControlledExchangeRateTransport(mode: .error(URLError(.notConnectedToInternet)))
        let store = ExchangeRateStore(defaults: defaults, ttl: 86400, transport: transport)

        _ = await store.refreshIfNeeded(force: false, now: baseTime)
        XCTAssertTrue(store.isInFailureBackoff(now: baseTime.addingTimeInterval(10)))

        // Moving the clock backward by more than maxBackoffSeconds (3600s) expires the cooldown.
        let skewedNow = baseTime.addingTimeInterval(-(ExchangeRateStore.maxBackoffSeconds + 1))
        XCTAssertFalse(store.isInFailureBackoff(now: skewedNow))
        XCTAssertNil(store.failureBackoffEntry())

        let afterSkew = await store.refreshIfNeeded(force: false, now: skewedNow)
        XCTAssertEqual(afterSkew.failure, .offline)
        let callCountAfterSkew = await transport.callCount
        XCTAssertEqual(callCountAfterSkew, 2)
    }

    func testExchangeRateStoreOfflineHourlyRefreshBackoffBenchmark() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let transport = ControlledExchangeRateTransport(mode: .error(URLError(.notConnectedToInternet)))
        let store = ExchangeRateStore(defaults: defaults, ttl: 86400, transport: transport)

        // Simulate 60 automatic 60-second refresh cycles in hour 1 (minutes 0..<60).
        for minute in 0 ..< 60 {
            let cycleNow = baseTime.addingTimeInterval(TimeInterval(minute * 60))
            _ = await store.refreshIfNeeded(force: false, now: cycleNow)
        }
        let hourOneCalls = await transport.callCount
        XCTAssertLessThanOrEqual(hourOneCalls, 6)
        XCTAssertEqual(hourOneCalls, 6)

        // Simulate 60 automatic 60-second refresh cycles in hour 2 (minutes 60..<120).
        for minute in 60 ..< 120 {
            let cycleNow = baseTime.addingTimeInterval(TimeInterval(minute * 60))
            _ = await store.refreshIfNeeded(force: false, now: cycleNow)
        }
        let totalCalls = await transport.callCount
        let hourTwoCalls = totalCalls - hourOneCalls
        XCTAssertLessThanOrEqual(hourTwoCalls, 1)
        XCTAssertEqual(hourTwoCalls, 1)
    }

    @MainActor
    func testStoreAutomaticRefreshSkipsTaskDuringFailureBackoffWhileManualBypasses() async {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        var currentNow = baseTime
        let transport = ControlledExchangeRateTransport(mode: .error(URLError(.notConnectedToInternet)))
        let rateStore = ExchangeRateStore(defaults: defaults, ttl: 86400, transport: transport)
        let store = Store(defaults: defaults, now: { currentNow }, exchangeRateStore: rateStore)

        // Initial automatic refresh fails silently and activates 60s backoff.
        store.maybeRefreshExchangeRates(force: false)
        await store.exchangeRateTask?.value
        XCTAssertFalse(store.isRefreshingExchangeRates)
        XCTAssertNil(store.exchangeRateRefreshError)
        let callsAfterFirst = await transport.callCount
        XCTAssertEqual(callsAfterFirst, 1)

        // Subsequent automatic refresh within cooldown must not spawn a task or flip isRefreshingExchangeRates.
        currentNow = baseTime.addingTimeInterval(30)
        store.exchangeRateTask = nil
        store.maybeRefreshExchangeRates(force: false)
        XCTAssertFalse(store.isRefreshingExchangeRates)
        XCTAssertNil(store.exchangeRateTask)
        let callsDuringBackoff = await transport.callCount
        XCTAssertEqual(callsDuringBackoff, 1)

        // Manual refresh (force: true) bypasses backoff, spawns a task, and surfaces failure.
        store.maybeRefreshExchangeRates(force: true)
        XCTAssertNotNil(store.exchangeRateTask)
        await store.exchangeRateTask?.value
        XCTAssertEqual(store.exchangeRateRefreshError, .offline)
        let callsAfterManual = await transport.callCount
        XCTAssertEqual(callsAfterManual, 2)

        // Manual retry with valid payload clears both UI error and persisted backoff state.
        let liveJSON = #"{"result":"success","base_code":"USD","rates":{"USD":1.0,"EUR":0.92}}"#
        await transport.setMode(.data(Data(liveJSON.utf8)))
        store.maybeRefreshExchangeRates(force: true)
        await store.exchangeRateTask?.value
        XCTAssertNil(store.exchangeRateRefreshError)
        XCTAssertEqual(store.exchangeRates.source, .live)
        XCTAssertNil(rateStore.failureBackoffEntry())
    }
}
