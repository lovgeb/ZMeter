import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
import ZMeterShared

private final class QuotaBackoffTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        current = initial
    }

    func now() -> Date { lock.withLock { current } }
    func advance(by interval: TimeInterval) { lock.withLock { current = current.addingTimeInterval(interval) } }
}

final class QuotaBackoffTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suiteName = "ZMeterTests.QuotaBackoff.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterQuotaBackoffTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0, condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    func testParseRetryAfterSupportsDeltaSecondsHTTPDatesAndIgnoresInvalidValues() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        XCTAssertEqual(DirectAPIHTTPTransport.parseRetryAfter("0", now: now), 0)
        XCTAssertEqual(DirectAPIHTTPTransport.parseRetryAfter(" 120 ", now: now), 120)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let futureHeader = formatter.string(from: now.addingTimeInterval(180))
        let parsedFuture = DirectAPIHTTPTransport.parseRetryAfter(futureHeader, now: now)
        XCTAssertEqual(parsedFuture ?? -1, 180, accuracy: 1.0)

        let pastHeader = formatter.string(from: now.addingTimeInterval(-30))
        XCTAssertEqual(DirectAPIHTTPTransport.parseRetryAfter(pastHeader, now: now), 0)

        XCTAssertNil(DirectAPIHTTPTransport.parseRetryAfter(nil, now: now))
        XCTAssertNil(DirectAPIHTTPTransport.parseRetryAfter("", now: now))
        XCTAssertNil(DirectAPIHTTPTransport.parseRetryAfter("-15", now: now))
        XCTAssertNil(DirectAPIHTTPTransport.parseRetryAfter("12.5", now: now))
        XCTAssertNil(DirectAPIHTTPTransport.parseRetryAfter("not-a-date", now: now))

        let cap = DirectAPIHTTPTransport.maxRetryAfterSeconds
        XCTAssertEqual(DirectAPIHTTPTransport.parseRetryAfter("9223372036854775807", now: now), cap)
        XCTAssertEqual(DirectAPIHTTPTransport.parseRetryAfter("99999999999999999999999999999", now: now), cap)
        XCTAssertEqual(DirectAPIHTTPTransport.parseRetryAfter("00000000000000000000000000000000", now: now), 0)
        XCTAssertEqual(DirectAPIHTTPTransport.parseRetryAfter("00000000000000000000000000000120", now: now), 120)
        XCTAssertEqual(DirectAPIHTTPTransport.parseRetryAfter("Fri, 31 Dec 9999 23:59:59 GMT", now: now), cap)
        XCTAssertNil(DirectAPIHTTPTransport.clampRetryAfter(.infinity))
        XCTAssertNil(DirectAPIHTTPTransport.clampRetryAfter(.nan))
        XCTAssertEqual(DirectAPIHTTPTransport.clampRetryAfter(-10), 0)
    }

    func testRateLimitedRedactedDescriptionHandlesOverflowAndNonFiniteValues() {
        let desc = { (val: TimeInterval?) in DirectAPIBalanceError.rateLimited(retryAfter: val).redactedDescription }
        let maxExpected = "HTTP 429 rate limited (retry after \(Int.max)s)"
        XCTAssertEqual(desc(9_223_372_036_854_775_808.0), maxExpected)
        XCTAssertEqual(desc(.greatestFiniteMagnitude), maxExpected)
        XCTAssertEqual(desc(75.2), "HTTP 429 rate limited (retry after 76s)")
        for fallback: TimeInterval? in [nil, 0, -5, .infinity, -.infinity, .nan] {
            XCTAssertEqual(desc(fallback), "HTTP 429 rate limited")
        }
    }

    func testQuotaBackoffStoreCapsExtremeRetryAfterAndHealsPoisonedDeadlines() throws {
        let defaults = try makeIsolatedDefaults()
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let source = QuotaSource.directAPI(provider: "deepseek")
        let cap = QuotaBackoffStore.maxRetryAfterSeconds
        let capDeadline = baseDate.addingTimeInterval(cap)

        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 1, retryAfter: cap * 10), cap)
        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 1, retryAfter: .infinity), 60)
        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 1, retryAfter: .nan), 60)

        let entry = QuotaBackoffStore.Entry(consecutive429Count: 3, retryAfterDeadline: .distantFuture)
        let encoded = try JSONEncoder().encode([source.rawValue: entry])
        defaults.set(encoded, forKey: QuotaBackoffStore.defaultsKey)

        let healed = QuotaBackoffStore(defaults: defaults, now: baseDate)
        XCTAssertEqual(healed.entry(for: source)?.retryAfterDeadline, capDeadline)
        XCTAssertEqual(healed.remainingBackoff(for: source, at: baseDate), cap)
        XCTAssertEqual(healed.activeBackoffEntries(at: baseDate)[source.rawValue]?.retryAfterDeadline, capDeadline)
        XCTAssertFalse(healed.isInBackoff(for: source, at: capDeadline))

        let reloaded = QuotaBackoffStore(defaults: defaults, now: baseDate.addingTimeInterval(600))
        XCTAssertEqual(reloaded.entry(for: source)?.retryAfterDeadline, capDeadline)
    }

    func testDirectAPIHTTPTransportCapturesRetryAfterHeaderOnStreamingPath() async throws {
        let stubID = UUID().uuidString
        defer { StubProviderStatusURLProtocol.unregister(id: stubID) }

        let url = try XCTUnwrap(URL(string: "https://api.example.com/v1/balance"))
        StubProviderStatusURLProtocol.register(id: stubID) { _ in
            .response(
                statusCode: 429,
                headers: ["Retry-After": "95"],
                chunks: [Data(#"{"error":"rate_limited"}"#.utf8)]
            )
        }

        let config = DirectAPIHTTPTransport.makeSessionConfiguration(timeout: 2.0)
        config.protocolClasses = [StubProviderStatusURLProtocol.self]
        var request = URLRequest(url: url, timeoutInterval: 2.0)
        request.setValue(stubID, forHTTPHeaderField: StubProviderStatusURLProtocol.stubIDHeader)

        let response = try await DirectAPIHTTPTransport.performRequestAsync(request, configuration: config)
        XCTAssertEqual(response.statusCode, 429)
        XCTAssertEqual(response.retryAfter, 95)
    }

    func testHTTP429MapsToRateLimitedErrorAndCategory() throws {
        do {
            _ = try DirectAPIBalancePoller.fetchDeepSeekBalance(
                apiKey: "sk-test-deepseek",
                timeout: 5,
                runner: { _ in DirectAPIHTTPResponse(statusCode: 429, body: Data(), retryAfter: 75) }
            )
            XCTFail("Expected DirectAPIBalanceError.rateLimited")
        } catch let error as DirectAPIBalanceError {
            XCTAssertEqual(error, .rateLimited(retryAfter: 75))
            let categorized = try XCTUnwrap(DirectAPIBalancePoller.categorizeError(error))
            XCTAssertEqual(categorized.category, .rateLimited)
            XCTAssertEqual(categorized.exitCode, 429)
            XCTAssertNotEqual(categorized.category, .executionFailed)
        }

        do {
            _ = try DirectAPIBalancePoller.fetchOpenRouterBalance(
                apiKey: "sk-test-openrouter",
                timeout: 5,
                runner: { _ in DirectAPIHTTPResponse(statusCode: 429, body: Data(), retryAfter: 0) }
            )
            XCTFail("Expected OpenRouter HTTP 429 to throw rateLimited")
        } catch let error as DirectAPIBalanceError {
            XCTAssertEqual(error, .rateLimited(retryAfter: 0))
            let info = QuotaErrorCategory.categorize(error)
            XCTAssertEqual(info.category, .rateLimited)
            XCTAssertEqual(info.exitCode, 429)
        }
    }

    func testQuotaBackoffStoreExponentialProgressionFloorRaiserPersistenceAndReset() throws {
        let defaults = try makeIsolatedDefaults()
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let source = QuotaSource.webSession(provider: "claude")

        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 1, retryAfter: nil), 60)
        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 2, retryAfter: nil), 120)
        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 3, retryAfter: nil), 240)
        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 4, retryAfter: nil), 480)
        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 5, retryAfter: nil), 900)
        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 8, retryAfter: nil), 900)

        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 1, retryAfter: 0), 60)
        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 2, retryAfter: 30), 120)
        XCTAssertEqual(QuotaBackoffStore.backoffDelay(consecutive429Count: 1, retryAfter: 180), 180)

        let store = QuotaBackoffStore(defaults: defaults)
        let first = store.recordRateLimit(for: source, retryAfter: 0, at: baseDate)
        XCTAssertEqual(first.consecutive429Count, 1)
        XCTAssertEqual(first.retryAfterDeadline, baseDate.addingTimeInterval(60))

        let second = store.recordRateLimit(for: source, retryAfter: 0, at: baseDate)
        XCTAssertEqual(second.consecutive429Count, 2)
        XCTAssertEqual(second.retryAfterDeadline, baseDate.addingTimeInterval(120))

        let reloaded = QuotaBackoffStore(defaults: defaults)
        XCTAssertTrue(reloaded.isInBackoff(for: source, at: baseDate.addingTimeInterval(30)))
        XCTAssertEqual(reloaded.entry(for: source)?.consecutive429Count, 2)
        XCTAssertEqual(reloaded.remainingBackoff(for: source, at: baseDate.addingTimeInterval(30)), 90)
        XCTAssertFalse(reloaded.isInBackoff(for: source, at: baseDate.addingTimeInterval(120)))

        reloaded.recordSuccess(for: source)
        XCTAssertNil(reloaded.entry(for: source))
        XCTAssertNil(QuotaBackoffStore(defaults: defaults).entry(for: source))
    }

    func testDirectAPIBalancePollerSkipsBackedOffProviderAndPollsUnaffectedProviders() throws {
        let defaults = try makeIsolatedDefaults()
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let backoffStore = QuotaBackoffStore(defaults: defaults)
        backoffStore.recordRateLimit(for: .directAPI(provider: "deepseek"), retryAfter: nil, at: baseDate)

        let keychain = DirectAPIMockKeychain()
        keychain.saveKey("sk-deepseek-key", account: KeychainStore.providerAccount(for: "deepseek"))
        keychain.saveKey("sk-openrouter-key", account: KeychainStore.providerAccount(for: "openrouter"))

        let calledURLs = LockedList<String>()
        let missingConfig = FileManager.default.temporaryDirectory
            .appending(component: "missing-config-\(UUID().uuidString).json", directoryHint: .notDirectory)

        let results = DirectAPIBalancePoller.pollAll(
            keychain: keychain,
            environment: [:],
            localConfigURL: missingConfig,
            runner: { request in
                calledURLs.append(request.url?.absoluteString ?? "")
                let body = #"{"data":{"total_credits":20.0,"total_usage":5.0}}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(body.utf8))
            },
            backoffStore: backoffStore,
            ignoreBackoff: false,
            now: baseDate.addingTimeInterval(10)
        )

        let urls = calledURLs.snapshot()
        XCTAssertFalse(urls.contains { $0.contains("deepseek") })
        XCTAssertTrue(urls.contains { $0.contains("openrouter") })

        if case let .failure(error) = results.first(where: { $0.provider == "deepseek" })?.result {
            XCTAssertEqual(error as? DirectAPIBalanceError, .rateLimited(retryAfter: 50))
        } else {
            XCTFail("Expected skipped deepseek provider to return rateLimited failure")
        }

        if case let .success(quotas) = results.first(where: { $0.provider == "openrouter" })?.result {
            XCTAssertEqual(quotas.first?.canonicalKey, "openrouter")
        } else {
            XCTFail("Expected unaffected openrouter provider to succeed")
        }
    }

    func testWebSessionQuotaPollerSkipsBackedOffProviderAndPollsUnaffectedProviders() throws {
        let defaults = try makeIsolatedDefaults()
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let backoffStore = QuotaBackoffStore(defaults: defaults)
        backoffStore.recordRateLimit(for: .webSession(provider: "claude"), retryAfter: nil, at: baseDate)

        let keychain = DirectAPIMockKeychain()
        keychain.saveSessionKey("claude-session-token", forProvider: "claude")
        keychain.saveSessionKey("codex-session-token", forProvider: "codex")

        let calledURLs = LockedList<String>()
        let results = WebSessionQuotaPoller.pollAll(
            keychain: keychain,
            runner: { request in
                calledURLs.append(request.url?.absoluteString ?? "")
                let codexBody = #"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":25}}}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(codexBody.utf8))
            },
            backoffStore: backoffStore,
            ignoreBackoff: false,
            now: baseDate.addingTimeInterval(15)
        )

        let urls = calledURLs.snapshot()
        XCTAssertFalse(urls.contains { $0.contains("claude.ai") })
        XCTAssertTrue(urls.contains { $0.contains("chatgpt.com") })

        if case let .failure(error) = results.first(where: { $0.provider == "claude" })?.result {
            XCTAssertEqual(error as? DirectAPIBalanceError, .rateLimited(retryAfter: 45))
        } else {
            XCTFail("Expected skipped claude provider to return rateLimited failure")
        }

        if case let .success(quotas) = results.first(where: { $0.provider == "codex" })?.result {
            XCTAssertEqual(quotas.first?.canonicalKey, "codex")
        } else {
            XCTFail("Expected unaffected codex provider to succeed")
        }
    }
}

@MainActor
extension QuotaBackoffTests {
    private func makeLaunchBackoffStore(
        defaults: UserDefaults,
        dir: URL,
        clock: QuotaBackoffTestClock,
        calledURLs: LockedList<String>
    ) -> (Store, TokscaleService) {
        let keychain = DirectAPIMockKeychain()
        keychain.saveKey("sk-deepseek-key", account: KeychainStore.providerAccount(for: "deepseek"))
        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: dir.appending(component: "missing-config.json", directoryHint: .notDirectory),
            userDefaults: defaults,
            now: { clock.now() },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                if argv.contains("graph") {
                    return Data(#"{"summary":{"totalTokens":0},"contributions":[]}"#.utf8)
                }
                return argv.contains("usage") ? Data("[]".utf8) : Data()
            },
            directAPIResponseRunner: { request in
                calledURLs.append(request.url?.absoluteString ?? "")
                let json = #"{"is_available":true,"balance_infos":[{"currency":"USD","total_balance":"10.00"}]}"#
                return DirectAPIHTTPResponse(statusCode: 200, body: Data(json.utf8))
            }
        )
        let store = Store(
            service: service,
            defaults: defaults,
            installedAgentDetector: InstalledAgentDetector(
                appDirs: [],
                extraPathDirs: [],
                extensionDirs: [],
                useLoginShellPATH: false,
                useLaunchServices: false
            ),
            now: { clock.now() },
            snapshotCache: SnapshotCache(
                cacheURL: dir.appending(component: "snapshot.json", directoryHint: .notDirectory)
            ),
            widgetSnapshotStore: WidgetSnapshotStore(
                fileURL: dir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
            ),
            widgetReloader: DebouncedWidgetReloader(debounceInterval: 0) {}
        )
        return (store, service)
    }

    func testStartSchedulerHonorsPersisted429DeadlineAndPreservesCachedQuotas() throws {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        let clock = QuotaBackoffTestClock(baseDate)
        let defaults = try makeIsolatedDefaults()
        let dir = try makeTempDir()
        let calledURLs = LockedList<String>()

        QuotaBackoffStore(defaults: defaults)
            .recordRateLimit(for: .directAPI(provider: "deepseek"), retryAfter: nil, at: baseDate)
        clock.advance(by: 10)

        let (store, service) = makeLaunchBackoffStore(
            defaults: defaults,
            dir: dir,
            clock: clock,
            calledURLs: calledURLs
        )
        store.quotas = [
            ProviderQuota(
                provider: "DeepSeek",
                canonicalKey: "deepseek",
                plan: "API",
                sessionRemainingPercent: nil,
                sessionResetsAt: nil,
                weeklyRemainingPercent: nil,
                weeklyResetsAt: nil,
                metrics: [QuotaMetricItem(
                    label: "Balance",
                    remainingPercent: nil,
                    remainingLabel: "$12.00",
                    resetsAt: nil
                )]
            )
        ]

        store.startScheduler()
        waitUntil { !store.loading && !store.isQuotaRefreshing }

        XCTAssertTrue(calledURLs.snapshot().isEmpty)
        XCTAssertEqual(store.quotas.first?.canonicalKey, "deepseek")
        XCTAssertEqual(store.quotas.first?.metrics.first?.remainingLabel, "$12.00")
        XCTAssertTrue(
            store.quotaHealth.failedSources.contains {
                $0.source == .directAPI(provider: "deepseek") && $0.errorCategory == .rateLimited
            }
        )

        store.refresh(force: true)
        waitUntil { !store.loading && !store.isQuotaRefreshing && !calledURLs.snapshot().isEmpty }
        XCTAssertTrue(calledURLs.snapshot().contains { $0.contains("deepseek") })
        XCTAssertNil(service.backoffStore.entry(for: .directAPI(provider: "deepseek")))
    }
}
