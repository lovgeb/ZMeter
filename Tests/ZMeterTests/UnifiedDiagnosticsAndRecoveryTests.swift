import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore

final class UnifiedDiagnosticsAndRecoveryTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_760_000_000)

    // MARK: - Local Runtimes Typed Diagnostics

    func testLocalRuntimeSnapshotDecodesLegacyJSONWithoutStatusReason() throws {
        let runningJSON = """
        {
          "kind": "ollama",
          "port": 11434,
          "isRunning": true,
          "loadedModels": [],
          "availableModelCount": 2,
          "lastCheckedAt": 1760000000
        }
        """
        let stoppedJSON = """
        {
          "kind": "lmstudio",
          "port": 1234,
          "isRunning": false,
          "loadedModels": [],
          "availableModelCount": 0,
          "lastCheckedAt": 1760000000
        }
        """

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let running = try decoder.decode(LocalRuntimeSnapshot.self, from: Data(runningJSON.utf8))
        let stopped = try decoder.decode(LocalRuntimeSnapshot.self, from: Data(stoppedJSON.utf8))

        XCTAssertEqual(running.statusReason, .running)
        XCTAssertEqual(stopped.statusReason, .stopped)
    }

    func testLocalRuntimeSnapshotRoundTripsTypedStatusReasons() throws {
        let reasons: [LocalRuntimeStatusReason] = [
            .running,
            .stopped,
            .httpError(statusCode: 503),
            .timedOut,
            .invalidResponse
        ]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for reason in reasons {
            let snapshot = LocalRuntimeSnapshot(
                kind: .ollama,
                port: 11434,
                isRunning: reason == .running,
                statusReason: reason,
                loadedModels: [],
                availableModelCount: 0,
                lastCheckedAt: fixedNow
            )
            let data = try encoder.encode(snapshot)
            let decoded = try decoder.decode(LocalRuntimeSnapshot.self, from: data)
            XCTAssertEqual(decoded.statusReason, reason)
        }
    }

    func testLocalRuntimeCollectorPopulatesTypedStatusReasons() async {
        let config = LocalRuntimeSettings(
            enabled: true,
            ollamaPort: 11434,
            lmStudioPort: 1234,
            omlxPort: 8000,
            pollIntervalSeconds: 30
        )

        let collector = LocalRuntimeCollector(
            detailedTransport: { url, _ in
                switch url.port {
                case 11434:
                    return .httpError(statusCode: 502)
                case 1234:
                    return .timedOut
                case 8000:
                    return .success(Data("not-json".utf8))
                default:
                    return .unreachable
                }
            }
        )

        let snapshots = await collector.poll(settings: config, now: fixedNow)
        let byKind = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.kind, $0) })

        XCTAssertEqual(byKind[.ollama]?.statusReason, .httpError(statusCode: 502))
        XCTAssertEqual(byKind[.ollama]?.isRunning, false)
        XCTAssertEqual(byKind[.lmstudio]?.statusReason, .timedOut)
        XCTAssertEqual(byKind[.omlx]?.statusReason, .invalidResponse)
    }

    func testLocalRuntimesCardViewFormatsTypedStatusLabels() {
        XCTAssertEqual(
            LocalRuntimesCardView.statusLabel(for: .timedOut, chinese: false),
            "Timed out"
        )
        XCTAssertEqual(
            LocalRuntimesCardView.statusLabel(for: .timedOut, chinese: true),
            "连接超时"
        )
        XCTAssertEqual(
            LocalRuntimesCardView.statusLabel(for: .httpError(statusCode: 502), chinese: false),
            "HTTP 502"
        )
        XCTAssertEqual(
            LocalRuntimesCardView.statusLabel(for: .invalidResponse, chinese: false),
            "Invalid response"
        )
        XCTAssertEqual(
            LocalRuntimesCardView.statusLabel(for: .invalidResponse, chinese: true),
            "响应无效"
        )
        XCTAssertTrue(
            LocalRuntimesCardView.statusTooltip(for: .timedOut, port: 11434, chinese: false)
                .contains("11434")
        )
    }

    // MARK: - Custom Pricing Diagnostics & Inline Recovery

    func testCustomPricingSubtitleAndInlineDiagnostics() {
        XCTAssertEqual(
            CustomPricingSectionView.statusSubtitle(
                for: .loaded(count: 3, skippedCount: 0),
                chinese: false
            ),
            "3 custom rates loaded · custom-pricing.json"
        )
        XCTAssertEqual(
            CustomPricingSectionView.statusSubtitle(
                for: .loaded(count: 2, skippedCount: 1),
                chinese: false
            ),
            "2 custom rates loaded (1 skipped) · custom-pricing.json"
        )
        XCTAssertTrue(
            CustomPricingSectionView.statusSubtitle(
                for: .loaded(count: 2, skippedCount: 1),
                chinese: true
            ).contains("已跳过 1 条")
        )

        let invalidMessage = CustomPricingSectionView.inlineDiagnosticMessage(
            for: .invalid("Invalid JSON at /Users/alice/secret.json"),
            fileNotice: nil,
            chinese: false
        )
        XCTAssertNotNil(invalidMessage)
        XCTAssertFalse(invalidMessage?.contains("/Users/alice") ?? true)

        let skippedMessage = CustomPricingSectionView.inlineDiagnosticMessage(
            for: .loaded(count: 1, skippedCount: 2),
            fileNotice: nil,
            chinese: false
        )
        XCTAssertEqual(skippedMessage, "Skipped 2 invalid entries in custom-pricing.json.")

        let fileNotice = Store.CustomPricingFileNotice(message: "Could not open custom-pricing.json.")
        let noticeMessage = CustomPricingSectionView.inlineDiagnosticMessage(
            for: .missing,
            fileNotice: fileNotice,
            chinese: false
        )
        XCTAssertEqual(noticeMessage, "Could not open custom-pricing.json.")
    }

    @MainActor
    func testOpenCustomPricingFileCapturesPrepareFailureAndOpenFailure() async throws {
        let dir = try makeTempDirectory()
        let pricingDir = dir.appending(component: "pricing", directoryHint: .isDirectory)
        let pricingFile = pricingDir.appending(
            component: LocalPricingResolver.fileName,
            directoryHint: .notDirectory
        )
        let store = try makeTestStore(dir: dir, pricingDir: pricingDir, pricingFile: pricingFile)

        // 1. Preparation throws an error
        store.customPricingFilePreparer = { _, _ in
            throw NSError(
                domain: "ZMeterTest",
                code: 13,
                userInfo: [NSLocalizedDescriptionKey: "Permission denied at /Users/alice/custom-pricing.json"]
            )
        }
        store.openCustomPricingFile()
        try await waitUntil { store.customPricingFileNotice != nil }
        let prepareNotice = try XCTUnwrap(store.customPricingFileNotice)
        XCTAssertTrue(prepareNotice.canRevealInFinder)
        XCTAssertFalse(prepareNotice.message.contains("/Users/alice"))

        // 2. Opener returns false
        store.dismissCustomPricingFileNotice()
        XCTAssertNil(store.customPricingFileNotice)

        store.customPricingFilePreparer = { _, _ in false }
        store.customPricingFileOpener = { _ in false }
        store.openCustomPricingFile()
        try await waitUntil { store.customPricingFileNotice != nil }
        XCTAssertNotNil(store.customPricingFileNotice)

        // 3. Reveal in Finder delegates to revealer
        var revealedURLs: [URL] = []
        store.customPricingFileRevealer = { urls in revealedURLs = urls }
        store.revealCustomPricingFileInFinder()
        XCTAssertEqual(revealedURLs, [pricingDir])
    }

    // MARK: - Terminal Launch & Automation Permission Recovery

    @MainActor
    func testRunInTerminalRunsOffMainActorAndCapturesAutomationDenial() async throws {
        let dir = try makeTempDirectory()
        let pricingDir = dir.appending(component: "pricing", directoryHint: .isDirectory)
        let pricingFile = pricingDir.appending(
            component: LocalPricingResolver.fileName,
            directoryHint: .notDirectory
        )
        let store = try makeTestStore(dir: dir, pricingDir: pricingDir, pricingFile: pricingFile)

        let ranOnMainLock = NSLock()
        var ranOnMainThread = true
        var copiedCommands: [String] = []
        var openedSettingsURLs: [URL] = []

        store.terminalScriptRunner = { _ in
            let isMain = Thread.isMainThread
            ranOnMainLock.withLock { ranOnMainThread = isMain }
            return Store.TerminalCommandOutput(
                exitCode: 1,
                stderr: "execution error: Not authorized to send Apple events to Terminal. (-1743)"
            )
        }
        store.pasteboardCopier = { command in copiedCommands.append(command) }
        store.automationSettingsOpener = { url in
            openedSettingsURLs.append(url)
            return true
        }

        store.runAllowedCommandInTerminal("claude login")
        try await waitUntil { store.terminalLaunchNotice != nil }

        XCTAssertFalse(ranOnMainLock.withLock { ranOnMainThread })
        XCTAssertEqual(copiedCommands, ["claude login"])
        let notice = try XCTUnwrap(store.terminalLaunchNotice)
        XCTAssertEqual(notice.command, "claude login")
        XCTAssertTrue(notice.isAutomationDenied)

        XCTAssertTrue(store.openAutomationSettings())
        XCTAssertEqual(openedSettingsURLs.map(\.absoluteString), [Store.automationSettingsURLString])

        store.dismissTerminalLaunchNotice()
        XCTAssertNil(store.terminalLaunchNotice)
    }

    // MARK: - Direct API Metric Labels & Error Guidance

    func testDirectAPIMetricLabelsLocalizeInEnglishAndChinese() {
        XCTAssertEqual(DirectAPIMetricLabel.localizedLabel(for: "Balance", chinese: false), "Balance")
        XCTAssertEqual(DirectAPIMetricLabel.localizedLabel(for: "Balance", chinese: true), "余额")
        XCTAssertEqual(DirectAPIMetricLabel.localizedLabel(for: "Paid", chinese: true), "充值")
        XCTAssertEqual(DirectAPIMetricLabel.localizedLabel(for: "Granted", chinese: true), "赠送")
        XCTAssertEqual(DirectAPIMetricLabel.localizedLabel(for: "Used", chinese: true), "已用")
        XCTAssertEqual(DirectAPIMetricLabel.localizedLabel(for: "5h", chinese: true), "5h")
    }

    func testDirectAPIBalanceErrorLocalizedGuidance() {
        XCTAssertEqual(
            DirectAPIBalanceError.authenticationFailed(statusCode: 401).localizedUserMessage(chinese: false),
            "API key rejected (HTTP 401) — check your key in Settings"
        )
        XCTAssertEqual(
            DirectAPIBalanceError.authenticationFailed(statusCode: 401).localizedUserMessage(chinese: true),
            "API 密钥无效或已过期（HTTP 401）— 请在设置中检查密钥"
        )
        XCTAssertEqual(
            DirectAPIBalanceError.httpStatus(429).localizedUserMessage(chinese: false),
            "Rate limited by provider — try again shortly"
        )
        XCTAssertEqual(
            DirectAPIBalanceError.httpStatus(429).localizedUserMessage(chinese: true),
            "服务商触发限流 — 请稍后重试"
        )
        XCTAssertEqual(
            DirectAPIBalanceError.httpStatus(503).localizedUserMessage(chinese: false),
            "Provider service error (HTTP 503) — try again later"
        )
        XCTAssertEqual(
            DirectAPIBalanceError.timedOut.localizedUserMessage(chinese: true),
            "请求超时 — 请检查网络后重试"
        )
        XCTAssertEqual(
            DirectAPIBalanceError.malformedResponse("bad json").localizedUserMessage(chinese: false),
            "Unexpected response format from provider"
        )
    }

    func testSourceHealthSummaryLocalizesDirectAPIFailures() {
        let authHealth = SourceHealth.failed(
            source: .directAPI(provider: "deepseek"),
            error: DirectAPIBalanceError.authenticationFailed(statusCode: 401),
            at: fixedNow
        )
        XCTAssertEqual(
            authHealth.summaryText(chinese: false),
            "DeepSeek API: API key rejected (HTTP 401) — check your key in Settings"
        )
        XCTAssertEqual(
            authHealth.summaryText(chinese: true),
            "DeepSeek API：API 密钥无效或已过期（HTTP 401）— 请在设置中检查密钥"
        )

        let rateLimitHealth = SourceHealth.failed(
            source: .directAPI(provider: "openrouter"),
            error: DirectAPIBalanceError.httpStatus(429),
            at: fixedNow
        )
        XCTAssertEqual(
            rateLimitHealth.summaryText(chinese: true),
            "OpenRouter API：服务商触发限流 — 请稍后重试"
        )
    }

    @MainActor
    func testStoreConciseQuotaErrorMessageTranslatesDirectAPIErrors() {
        let authMessage = Store.conciseQuotaErrorMessage(
            from: DirectAPIBalanceError.authenticationFailed(statusCode: 401),
            apiKeySource: .keychain,
            chinese: false
        )
        XCTAssertEqual(
            authMessage,
            DirectAPIBalanceError.authenticationFailed(statusCode: 401).localizedUserMessage(chinese: false)
        )
        let rateLimitMessage = Store.conciseQuotaErrorMessage(
            from: DirectAPIBalanceError.httpStatus(429),
            apiKeySource: .keychain,
            chinese: true
        )
        XCTAssertEqual(
            rateLimitMessage,
            DirectAPIBalanceError.httpStatus(429).localizedUserMessage(chinese: true)
        )
    }

    func testDashboardOtherQuotaTooltipLocalizesDirectAPILabelsInChinese() {
        let quota = ProviderQuota(
            provider: "DeepSeek",
            plan: "API",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "Balance", remainingPercent: nil, remainingLabel: "$12.50"),
                QuotaMetricItem(label: "Paid", remainingPercent: nil, remainingLabel: "$10.00"),
                QuotaMetricItem(label: "Granted", remainingPercent: nil, remainingLabel: "$2.50")
            ]
        )

        let tooltip = DashboardView.otherQuotaTooltip(quota, chinese: true)
        XCTAssertTrue(tooltip.contains("余额"))
        XCTAssertTrue(tooltip.contains("充值"))
        XCTAssertTrue(tooltip.contains("赠送"))
    }
}

private extension UnifiedDiagnosticsAndRecoveryTests {
    func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-diag-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func makeIsolatedDefaults() throws -> UserDefaults {
        let suite = "ZMeterTests.UnifiedDiagnostics.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    @MainActor
    func makeTestStore(dir: URL, pricingDir: URL, pricingFile: URL) throws -> Store {
        let defaults = try makeIsolatedDefaults()
        let service = TokscaleService(
            keychain: InMemoryProfileKeyStore(),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )
        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [],
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: false
        )
        return Store(
            service: service,
            defaults: defaults,
            installedAgentDetector: detector,
            snapshotCache: SnapshotCache(cacheURL: dir.appending(component: "snap.json")),
            quotaHistoryStore: QuotaHistoryStore(
                historyURL: dir.appending(component: "quota-history.json")
            ),
            customPricingFileURL: pricingFile,
            customPricingDirectoryURL: pricingDir
        )
    }

    @MainActor
    func waitUntil(
        timeout: TimeInterval = 2.0,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
