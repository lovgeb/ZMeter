import Foundation
import XCTest
@testable import ZMeterCore
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

private final class ProbeOffloadMemoryKeyStore: APIKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func readKey(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    @discardableResult
    func saveKey(_ value: String, account: String) -> Bool {
        lock.lock()
        storage[account] = value
        lock.unlock()
        return true
    }

    @discardableResult
    func deleteKey(account: String) -> Bool {
        lock.lock()
        storage.removeValue(forKey: account)
        lock.unlock()
        return true
    }
}

private final class ProbeOffloadLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        value = initial
    }

    func read() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private final class AsyncResponseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<DirectAPIHTTPResponse, Error>?
    private var pendingResponse: DirectAPIHTTPResponse?
    private let entered = DispatchSemaphore(value: 0)

    func waitForEntry(timeout: TimeInterval) -> Bool {
        entered.wait(timeout: .now() + timeout) == .success
    }

    func suspend() async throws -> DirectAPIHTTPResponse {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if let response = pendingResponse {
                pendingResponse = nil
                lock.unlock()
                entered.signal()
                cont.resume(returning: response)
                return
            }
            continuation = cont
            lock.unlock()
            entered.signal()
        }
    }

    func release(returning response: DirectAPIHTTPResponse) {
        lock.lock()
        if let cont = continuation {
            continuation = nil
            lock.unlock()
            cont.resume(returning: response)
            return
        }
        pendingResponse = response
        lock.unlock()
    }
}

final class ProbeOffloadConcurrencyTests: XCTestCase {
    private static let fixedNow = Date(timeIntervalSince1970: 1_700_050_000)
    private static let kimiQuotaJSON = Data(
        #"[{"provider":"kimi","plan":"Pro","metrics":[{"label":"5h","remaining_percent":88}]}]"#.utf8
    )
    private static let zaiQuotaJSON = Data(
        #"[{"provider":"z.ai","plan":"Pro","metrics":[{"label":"5h","remaining_percent":77}]}]"#.utf8
    )
    private static let cursorUsageJSON = Data(
        #"{"membershipType":"pro","individualUsage":{"plan":{"used":120,"limit":500,"remaining":380}}}"#.utf8
    )
    private static let copilotUserJSON = Data(
        #"{"copilot_plan":"pro","quota_snapshots":{"premium_interactions":{"percent_remaining":85}}}"#.utf8
    )

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suite = "ZMeterTests.ProbeOffload.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeService(
        keychain: ProbeOffloadMemoryKeyStore,
        commandRunner: (([String], [String: String], TimeInterval, String) throws -> Data)? = nil,
        directAPIAsyncResponseRunner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil
    ) throws -> TokscaleService {
        let defaults = try makeIsolatedDefaults()
        let extDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-probe-offload-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: extDir) }

        return TokscaleService(
            keychain: keychain,
            localConfigURL: extDir.appending(component: "missing-zcode.json"),
            extensionsDirectoryURL: extDir,
            userDefaults: defaults,
            now: { Self.fixedNow },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: commandRunner,
            directAPIAsyncResponseRunner: directAPIAsyncResponseRunner
        )
    }

    private func measureElapsedSeconds(_ work: () -> Void) -> TimeInterval {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        let end = DispatchTime.now().uptimeNanoseconds
        return TimeInterval(end - start) / 1_000_000_000
    }

    func testProfileQuotaOffloadsCLIAndDoesNotBlockKeychainSaveOrFetchQuota() throws {
        let keychain = ProbeOffloadMemoryKeyStore()
        let slot = KeychainStore.glmAccount(forProfileID: "team")
        XCTAssertTrue(keychain.saveKey("zai-team-key", account: slot))

        let profileEntered = DispatchSemaphore(value: 0)
        let profileRelease = DispatchSemaphore(value: 0)
        let service = try makeService(
            keychain: keychain,
            commandRunner: { _, env, _, _ in
                if env["GLM_API_KEY"] == "zai-team-key" {
                    profileEntered.signal()
                    _ = profileRelease.wait(timeout: .now() + 5)
                }
                return Self.zaiQuotaJSON
            }
        )

        let profile = AccountProfile(
            id: "team",
            providerKey: "z.ai",
            label: "Team",
            credentialSource: .keychainSlot(slot)
        )
        let profileDone = expectation(description: "profile quota test finishes")
        let profileResult = ProbeOffloadLockedBox<Result<[ProviderQuota], Error>?>(nil)
        service.testProfileQuota(profile) { result in
            profileResult.withLock { $0 = result }
            profileDone.fulfill()
        }

        XCTAssertEqual(profileEntered.wait(timeout: .now() + 2), .success)

        let saveDone = expectation(description: "keychain save completes while profile test is blocked")
        let saveElapsed = measureElapsedSeconds {
            service.saveSessionKeyToKeychain("session-cookie-123", forProvider: "claude") { saved, _ in
                XCTAssertTrue(saved)
                saveDone.fulfill()
            }
            wait(for: [saveDone], timeout: 1.0)
        }
        XCTAssertLessThan(saveElapsed, 0.25)

        let fetchDone = expectation(description: "fetchQuota completes while profile test is blocked")
        service.fetchQuota { result in
            if case let .failure(error) = result {
                XCTFail("Expected fetchQuota to succeed while profile test is blocked: \(error)")
            }
            fetchDone.fulfill()
        }
        wait(for: [fetchDone], timeout: 2.0)

        profileRelease.signal()
        wait(for: [profileDone], timeout: 2.0)
        let quotas = try XCTUnwrap(profileResult.read()).get()
        XCTAssertEqual(quotas.first?.accountKey, "z.ai:team")
    }

    func testProviderConnectionBuiltInOffloadsCLIAndLeavesQuotaQueueUnblocked() throws {
        let keychain = ProbeOffloadMemoryKeyStore()
        XCTAssertTrue(keychain.saveKey("kimi-key", account: KeychainStore.providerAccount(for: "kimi")))

        let probeEntered = DispatchSemaphore(value: 0)
        let probeRelease = DispatchSemaphore(value: 0)
        let service = try makeService(
            keychain: keychain,
            commandRunner: { _, _, _, _ in
                probeEntered.signal()
                _ = probeRelease.wait(timeout: .now() + 5)
                return Self.kimiQuotaJSON
            }
        )

        let probeDone = expectation(description: "built-in probe finishes")
        let probeResult = ProbeOffloadLockedBox<Result<ProviderConnectionProbeResult, Error>?>(nil)
        service.testProviderConnection(forProvider: "kimi") { result in
            probeResult.withLock { $0 = result }
            probeDone.fulfill()
        }

        XCTAssertEqual(probeEntered.wait(timeout: .now() + 2), .success)

        let saveDone = expectation(description: "keychain save completes while built-in probe is blocked")
        let saveElapsed = measureElapsedSeconds {
            service.saveSessionKeyToKeychain("session-cookie-456", forProvider: "claude") { saved, _ in
                XCTAssertTrue(saved)
                saveDone.fulfill()
            }
            wait(for: [saveDone], timeout: 1.0)
        }
        XCTAssertLessThan(saveElapsed, 0.25)

        probeRelease.signal()
        wait(for: [probeDone], timeout: 2.0)
        let probe = try XCTUnwrap(probeResult.read()).get()
        XCTAssertEqual(probe.status, .connectedWithQuota)
        XCTAssertEqual(probe.source, .keychain)
    }

    func testProviderConnectionCursorUsesAsyncHTTPAndLeavesQuotaQueueUnblocked() throws {
        let keychain = ProbeOffloadMemoryKeyStore()
        XCTAssertTrue(
            keychain.saveKey(
                "WorkosCursorSessionToken=saved-token",
                account: KeychainStore.providerAccount(for: "cursor")
            )
        )

        let gate = AsyncResponseGate()
        let service = try makeService(
            keychain: keychain,
            directAPIAsyncResponseRunner: { _ in
                try await gate.suspend()
            }
        )

        let probeDone = expectation(description: "cursor probe finishes")
        let probeResult = ProbeOffloadLockedBox<Result<ProviderConnectionProbeResult, Error>?>(nil)
        service.testProviderConnection(forProvider: "cursor", authMode: .apiKey) { result in
            probeResult.withLock { $0 = result }
            probeDone.fulfill()
        }

        XCTAssertTrue(gate.waitForEntry(timeout: 2.0))

        let saveDone = expectation(description: "keychain save completes while cursor probe is in flight")
        let saveElapsed = measureElapsedSeconds {
            service.saveSessionKeyToKeychain("session-cookie-789", forProvider: "claude") { saved, _ in
                XCTAssertTrue(saved)
                saveDone.fulfill()
            }
            wait(for: [saveDone], timeout: 1.0)
        }
        XCTAssertLessThan(saveElapsed, 0.25)

        gate.release(returning: DirectAPIHTTPResponse(statusCode: 200, body: Self.cursorUsageJSON))
        wait(for: [probeDone], timeout: 2.0)
        let probe = try XCTUnwrap(probeResult.read()).get()
        XCTAssertEqual(probe.providerKey, "cursor")
        XCTAssertEqual(probe.source, .keychain)
        XCTAssertEqual(probe.status, .connectedWithQuota)
    }

    func testDraftProbeRunsBuiltInOnWorkerQueueAndUsesAsyncHTTPForCopilotAndCursor() async throws {
        let keychain = ProbeOffloadMemoryKeyStore()
        let queueKey = DispatchSpecificKey<String>()
        let workerQueueMatched = ProbeOffloadLockedBox(false)
        let cliCalls = ProbeOffloadLockedBox(0)
        let asyncURLs = ProbeOffloadLockedBox<[String]>([])

        let service = try makeService(
            keychain: keychain,
            commandRunner: { _, _, _, _ in
                cliCalls.withLock { $0 += 1 }
                if DispatchQueue.getSpecific(key: queueKey) == "quotaWorkerQueue" {
                    workerQueueMatched.withLock { $0 = true }
                }
                return Self.kimiQuotaJSON
            },
            directAPIAsyncResponseRunner: { request in
                let urlString = request.url?.absoluteString ?? ""
                asyncURLs.withLock { $0.append(urlString) }
                if urlString.contains("copilot_internal") {
                    return DirectAPIHTTPResponse(statusCode: 200, body: Self.copilotUserJSON)
                }
                return DirectAPIHTTPResponse(statusCode: 200, body: Self.cursorUsageJSON)
            }
        )
        service.quotaWorkerQueue.setSpecific(key: queueKey, value: "quotaWorkerQueue")

        let kimiProbe = try await service.runDraftProviderConnectionProbeAsync(
            providerKey: "kimi",
            rawOverrideKey: "kimi-draft-key"
        ).get()
        XCTAssertEqual(kimiProbe.status, .connectedWithQuota)
        XCTAssertTrue(workerQueueMatched.read(), "Built-in draft probe must run on quotaWorkerQueue")
        XCTAssertEqual(cliCalls.read(), 1)

        let copilotProbe = try await service.runDraftProviderConnectionProbeAsync(
            providerKey: "copilot",
            rawOverrideKey: "gho_draft_token"
        ).get()
        XCTAssertEqual(copilotProbe.status, .connectedWithQuota)
        XCTAssertEqual(cliCalls.read(), 1, "Copilot draft probe must not invoke CLI commandRunner")

        let cursorProbe = try await service.runDraftProviderConnectionProbeAsync(
            providerKey: "cursor",
            rawOverrideKey: "WorkosCursorSessionToken=draft-token"
        ).get()
        XCTAssertEqual(cursorProbe.status, .connectedWithQuota)
        XCTAssertEqual(cliCalls.read(), 1, "Cursor draft probe must not invoke CLI commandRunner")

        let recordedURLs = asyncURLs.read()
        XCTAssertTrue(recordedURLs.contains { $0.contains("copilot_internal/user") })
        XCTAssertTrue(recordedURLs.contains { $0.contains("cursor.com/api/usage-summary") })
    }
}

extension ProbeOffloadConcurrencyTests {
    func testQuotaQueueWaitLatencyBenchmarkDropsNearZeroComparedToSerialBaseline() throws {
        let probeDuration: TimeInterval = 0.25
        let baselineQueue = DispatchQueue(label: "test.zmeter.probe.baseline", qos: .utility)
        let baselineStarted = DispatchSemaphore(value: 0)
        baselineQueue.async {
            baselineStarted.signal()
            Thread.sleep(forTimeInterval: probeDuration)
        }
        XCTAssertEqual(baselineStarted.wait(timeout: .now() + 1), .success)

        let baselineWait = measureElapsedSeconds {
            let done = DispatchSemaphore(value: 0)
            baselineQueue.async { done.signal() }
            XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
        }
        XCTAssertGreaterThanOrEqual(baselineWait, probeDuration * 0.7)

        let keychain = ProbeOffloadMemoryKeyStore()
        XCTAssertTrue(keychain.saveKey("kimi-slow-key", account: KeychainStore.providerAccount(for: "kimi")))
        let probeEntered = DispatchSemaphore(value: 0)
        let service = try makeService(
            keychain: keychain,
            commandRunner: { _, _, _, _ in
                probeEntered.signal()
                Thread.sleep(forTimeInterval: probeDuration)
                return Self.kimiQuotaJSON
            }
        )

        let probeDone = expectation(description: "slow built-in probe completes")
        service.testProviderConnection(forProvider: "kimi") { _ in probeDone.fulfill() }
        XCTAssertEqual(probeEntered.wait(timeout: .now() + 2), .success)

        let postFixWait = measureElapsedSeconds {
            let done = DispatchSemaphore(value: 0)
            service.quotaQueue.async { done.signal() }
            XCTAssertEqual(done.wait(timeout: .now() + 1), .success)
        }

        XCTAssertLessThan(postFixWait, 0.05)
        XCTAssertLessThan(postFixWait, baselineWait / 4)
        wait(for: [probeDone], timeout: 2.0)
    }
}
