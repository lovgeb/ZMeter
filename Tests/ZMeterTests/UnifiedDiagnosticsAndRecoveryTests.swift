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
          "lastPolledAt": 1760000000
        }
        """
        let stoppedJSON = """
        {
          "kind": "lmstudio",
          "port": 1234,
          "isRunning": false,
          "loadedModels": [],
          "availableModelCount": 0,
          "lastPolledAt": 1760000000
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
                lastPolledAt: fixedNow
            )
            let data = try encoder.encode(snapshot)
            let decoded = try decoder.decode(LocalRuntimeSnapshot.self, from: data)
            XCTAssertEqual(decoded.statusReason, reason)
        }
    }

    func testLocalRuntimeCollectorPopulatesTypedStatusReasons() async {
        let targets = [
            LocalRuntimeTarget(kind: .ollama, port: 11434, isMonitored: true),
            LocalRuntimeTarget(kind: .lmstudio, port: 1234, isMonitored: true),
            LocalRuntimeTarget(kind: .omlx, port: 8000, isMonitored: true)
        ]

        let collector = LocalRuntimeCollector(
            detailedTransport: { url, _ in
                switch url.port {
                case 11434:
                    .response(Data("{}".utf8), 502)
                case 1234:
                    .timedOut
                case 8000:
                    .response(Data("not-json".utf8), 200)
                default:
                    .connectionFailed
                }
            }
        )

        let snapshots = await collector.poll(targets: targets)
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
        let tooltip = LocalRuntimesCardView.statusTooltip(for: .timedOut, port: 11434, chinese: false)
        XCTAssertTrue(tooltip?.contains("11434") == true)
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
                QuotaMetricItem(label: "Balance", remainingPercent: nil, remainingLabel: "$12.50", resetsAt: nil),
                QuotaMetricItem(label: "Paid", remainingPercent: nil, remainingLabel: "$10.00", resetsAt: nil),
                QuotaMetricItem(label: "Granted", remainingPercent: nil, remainingLabel: "$2.50", resetsAt: nil)
            ]
        )

        let tooltip = DashboardView.otherQuotaTooltip(quota, chinese: true)
        XCTAssertTrue(tooltip.contains("余额"))
        XCTAssertTrue(tooltip.contains("充值"))
        XCTAssertTrue(tooltip.contains("赠送"))
    }
}
