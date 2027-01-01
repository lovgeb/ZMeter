import Foundation
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class StructuredModelQuotaAndCreditsTests: XCTestCase {
    private static let claudeRichPayload = """
    {
      "five_hour": {"utilization": 26.0, "resets_at": "2026-12-31T22:00:00Z"},
      "seven_day": {"utilization": 42.0, "resets_at": "2027-01-07T10:00:00Z"},
      "seven_day_opus": {"utilization": 78.0, "resets_at": "2027-01-07T10:00:00Z"},
      "seven_day_sonnet": {"utilization": 32.0, "resets_at": "2027-01-07T10:00:00Z"},
      "seven_day_routines": {"utilization": 15.0, "resets_at": "2027-01-07T10:00:00Z"},
      "seven_day_cowork": {"utilization": 20.0, "resets_at": "2027-01-07T10:00:00Z"},
      "limits": [
        {
          "model": "fable",
          "weekly_scoped": {"utilization": 55.0, "resets_at": "2027-01-07T10:00:00Z"}
        },
        {
          "model": "sonnet",
          "weekly_scoped": {"utilization": 32.0, "resets_at": "2027-01-07T10:00:00Z"}
        }
      ],
      "extra_usage": {
        "is_enabled": true,
        "used_credits": 1840,
        "monthly_limit": 5000,
        "utilization": 36.8,
        "currency": "USD"
      }
    }
    """

    private static let codexRichPayload = """
    {
      "plan_type": "pro",
      "rate_limit": {
        "primary_window": {
          "used_percent": 59,
          "limit_window_seconds": 18000,
          "reset_after_seconds": 3900
        },
        "secondary_window": {
          "used_percent": 36,
          "limit_window_seconds": 604800,
          "reset_after_seconds": 172800
        }
      },
      "additional_rate_limits": [
        {
          "limit_name": "GPT-5.3-Codex-Spark",
          "metered_feature": "codex_spark",
          "rate_limit": {
            "primary_window": {
              "used_percent": 20,
              "limit_window_seconds": 18000,
              "reset_after_seconds": 3600
            },
            "secondary_window": {
              "used_percent": 70,
              "limit_window_seconds": 604800,
              "reset_after_seconds": 259200
            }
          }
        }
      ],
      "code_review_rate_limit": {
        "primary_window": {
          "used_percent": 15,
          "limit_window_seconds": 604800,
          "reset_after_seconds": 86400
        }
      },
      "credits": {
        "has_credits": true,
        "unlimited": false,
        "balance": "24.50"
      }
    }
    """

    func testParseClaudeUsageResponseParsesStructuredModelWindowsAndExtraUsage() throws {
        let quota = try WebSessionQuotaPoller.parseClaudeUsageResponse(Data(Self.claudeRichPayload.utf8))
        XCTAssertEqual(quota.canonicalKey, "claude")
        XCTAssertEqual(quota.sessionRemainingPercent ?? -1, 74.0, accuracy: 0.01)
        XCTAssertEqual(quota.weeklyRemainingPercent ?? -1, 58.0, accuracy: 0.01)

        let models = try XCTUnwrap(quota.modelQuotas)
        XCTAssertEqual(models.map(\.label), ["Opus 7d", "Sonnet 7d", "Routines 7d", "Cowork 7d", "Fable 7d"])
        XCTAssertEqual(models[0].remainingPercent, 22.0, accuracy: 0.01)
        XCTAssertEqual(models[1].remainingPercent, 68.0, accuracy: 0.01)
        XCTAssertEqual(models[2].remainingPercent, 85.0, accuracy: 0.01)
        XCTAssertEqual(models[3].remainingPercent, 80.0, accuracy: 0.01)
        XCTAssertEqual(models[4].remainingPercent, 45.0, accuracy: 0.01)

        let extra = try XCTUnwrap(quota.spendOverage)
        XCTAssertEqual(extra.label, "Extra Usage")
        XCTAssertEqual(extra.spent, 18.40, accuracy: 0.01)
        XCTAssertEqual(extra.limit ?? -1, 50.0, accuracy: 0.01)
        XCTAssertEqual(extra.utilizationPercent ?? -1, 36.8, accuracy: 0.01)
        XCTAssertEqual(extra.remainingPercent ?? -1, 63.2, accuracy: 0.01)
        XCTAssertEqual(extra.formattedSummary(), "$18.40 / $50.00")

        XCTAssertEqual(
            quota.metrics.map(\.label),
            ["5h", "7d", "Opus 7d", "Sonnet 7d", "Routines 7d", "Cowork 7d", "Fable 7d", "Extra Usage"]
        )
        XCTAssertEqual(quota.metrics.last?.remainingLabel, "$18.40 / $50.00")
    }

    func testParseClaudeUsageResponseFallsBackToOAuthAppsAndIgnoresMalformedOptionalFields() throws {
        let json = """
        {
          "five_hour": {"utilization": 10.0, "resets_at": "2026-12-31T22:00:00Z"},
          "seven_day": null,
          "seven_day_oauth_apps": {"utilization": 35.0, "resets_at": "2027-01-07T10:00:00Z"},
          "seven_day_opus": {"utilization": "invalid"},
          "limits": [{"model": "broken", "weekly_scoped": null}],
          "extra_usage": {"is_enabled": false, "used_credits": 9900, "monthly_limit": 10000}
        }
        """

        let quota = try WebSessionQuotaPoller.parseClaudeUsageResponse(Data(json.utf8))
        XCTAssertEqual(quota.sessionRemainingPercent ?? -1, 90.0, accuracy: 0.01)
        XCTAssertEqual(quota.weeklyRemainingPercent ?? -1, 65.0, accuracy: 0.01)
        XCTAssertNil(quota.modelQuotas)
        XCTAssertNil(quota.spendOverage)
        XCTAssertEqual(quota.metrics.map(\.label), ["5h", "7d"])
    }

    func testParseCodexUsageResponseParsesCreditsSparkAndCodeReviewLimits() throws {
        let now = Date(timeIntervalSince1970: 1_767_200_000)
        let quota = try WebSessionQuotaPoller.parseCodexUsageResponse(Data(Self.codexRichPayload.utf8), now: now)
        XCTAssertEqual(quota.canonicalKey, "codex")
        XCTAssertEqual(quota.plan, "Pro")
        XCTAssertEqual(quota.sessionRemainingPercent ?? -1, 41.0, accuracy: 0.01)
        XCTAssertEqual(quota.weeklyRemainingPercent ?? -1, 64.0, accuracy: 0.01)
        XCTAssertEqual(quota.sessionWindowDuration, 18000)
        XCTAssertEqual(quota.weeklyWindowDuration, 604_800)

        let models = try XCTUnwrap(quota.modelQuotas)
        XCTAssertEqual(models.map(\.label), ["Spark 5h", "Spark 7d", "Code Review"])
        XCTAssertEqual(models[0].remainingPercent, 80.0, accuracy: 0.01)
        XCTAssertEqual(models[1].remainingPercent, 30.0, accuracy: 0.01)
        XCTAssertEqual(models[2].remainingPercent, 85.0, accuracy: 0.01)

        let credits = try XCTUnwrap(quota.creditBalance)
        XCTAssertFalse(credits.isUnlimited)
        XCTAssertEqual(credits.balance ?? -1, 24.50, accuracy: 0.01)
        XCTAssertEqual(credits.formattedBalance(includeRemainingSuffix: true, chinese: false), "$24.50 left")

        XCTAssertEqual(
            quota.metrics.map(\.label),
            ["5h", "7d", "Spark 5h", "Spark 7d", "Code Review", "Credits"]
        )
        XCTAssertEqual(quota.metrics.last?.remainingLabel, "$24.50 left")
    }

    func testParseCodexUsageResponseHandlesUnlimitedAndMissingOptionalFieldsGracefully() throws {
        let now = Date(timeIntervalSince1970: 1_767_200_000)
        let unlimitedJSON = """
        {
          "plan_type": "enterprise",
          "rate_limit": {
            "primary_window": {"used_percent": 12, "reset_after_seconds": 1200}
          },
          "additional_rate_limits": null,
          "code_review_rate_limit": {},
          "credits": {"has_credits": true, "unlimited": true, "balance": null}
        }
        """

        let quota = try WebSessionQuotaPoller.parseCodexUsageResponse(Data(unlimitedJSON.utf8), now: now)
        XCTAssertEqual(quota.sessionRemainingPercent ?? -1, 88.0, accuracy: 0.01)
        XCTAssertNil(quota.weeklyRemainingPercent)
        XCTAssertNil(quota.modelQuotas)
        let credits = try XCTUnwrap(quota.creditBalance)
        XCTAssertTrue(credits.isUnlimited)
        XCTAssertEqual(credits.formattedBalance(includeRemainingSuffix: true, chinese: false), "Unlimited")

        let noCreditsJSON = """
        {
          "plan_type": "plus",
          "rate_limit": {
            "primary_window": {"used_percent": 25},
            "secondary_window": {"used_percent": 50}
          },
          "credits": {"has_credits": false, "unlimited": false, "balance": "0"}
        }
        """
        let plusQuota = try WebSessionQuotaPoller.parseCodexUsageResponse(Data(noCreditsJSON.utf8), now: now)
        XCTAssertNil(plusQuota.creditBalance)
        XCTAssertEqual(plusQuota.metrics.map(\.label), ["5h", "7d"])
    }
}

extension StructuredModelQuotaAndCreditsTests {
    func testLegacyProviderQuotaAndWidgetSnapshotDecodeWithoutBreakingSchema() throws {
        let legacyQuotaJSON = """
        {
          "canonicalKey": "claude",
          "accountKey": "claude",
          "provider": "Claude",
          "plan": "Max",
          "sessionRemainingPercent": 74.0,
          "weeklyRemainingPercent": 58.0,
          "metrics": [
            {"label": "5h", "remainingPercent": 74.0},
            {"label": "7d", "remainingPercent": 58.0}
          ]
        }
        """
        let decodedLegacy = try JSONDecoder().decode(ProviderQuota.self, from: Data(legacyQuotaJSON.utf8))
        XCTAssertEqual(decodedLegacy.provider, "Claude")
        XCTAssertNil(decodedLegacy.spendOverage)
        XCTAssertNil(decodedLegacy.creditBalance)
        XCTAssertNil(decodedLegacy.modelQuotas)

        let enriched = ProviderQuota(
            provider: "Codex",
            canonicalKey: "codex",
            plan: "Pro",
            sessionRemainingPercent: 41.0,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 64.0,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 41.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 64.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Spark 7d", remainingPercent: 30.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Credits", remainingPercent: nil, remainingLabel: "$24.50 left", resetsAt: nil)
            ],
            creditBalance: ProviderCreditBalance(balance: 24.50),
            modelQuotas: [ProviderModelQuota(label: "Spark 7d", remainingPercent: 30.0)]
        )
        let tagged = enriched.withAccount(accountKey: "codex#work", accountLabel: "Work")
        XCTAssertEqual(tagged.creditBalance, enriched.creditBalance)
        XCTAssertEqual(tagged.modelQuotas, enriched.modelQuotas)

        let snapshot = WidgetSnapshot(
            tokenTotals: nil,
            quotas: [tagged],
            displaySettings: QuotaDisplaySettings()
        )
        let encoded = try JSONEncoder().encode(snapshot)
        let roundTripped = try JSONDecoder().decode(WidgetSnapshot.self, from: encoded)
        XCTAssertEqual(roundTripped.schemaVersion, WidgetSnapshot.currentSchemaVersion)
        XCTAssertEqual(roundTripped.quotas.first?.creditBalance?.balance ?? -1, 24.50, accuracy: 0.01)
        XCTAssertEqual(roundTripped.quotas.first?.modelQuotas?.first?.label, "Spark 7d")
    }

    func testQuotaSettingsMetricsSummaryDoesNotTruncateAtThreeItems() {
        let quota = ProviderQuota(
            provider: "Codex",
            canonicalKey: "codex",
            plan: "Pro",
            sessionRemainingPercent: 41.0,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 64.0,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 41.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 64.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Spark 7d", remainingPercent: 30.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Code Review", remainingPercent: 85.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Credits", remainingPercent: nil, remainingLabel: "$24.50 left", resetsAt: nil)
            ]
        )

        let summary = QuotaSettingsView.metricsSummary(for: quota, orientation: .remaining, chinese: false)
        XCTAssertTrue(summary.contains("5h 41% left"))
        XCTAssertTrue(summary.contains("7d 64% left"))
        XCTAssertTrue(summary.contains("Spark 7d 30% left"))
        XCTAssertTrue(summary.contains("Code Review 85% left"))
        XCTAssertTrue(summary.contains("Credits $24.50 left"))
    }

    func testWidgetExtendedQuotaSummarySelectsTightestCodexModelAndCredits() throws {
        let codex = ProviderQuota(
            provider: "Codex",
            canonicalKey: "codex",
            plan: "Pro",
            sessionRemainingPercent: 41.0,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 64.0,
            weeklyResetsAt: nil,
            metrics: [],
            creditBalance: ProviderCreditBalance(balance: 24.50),
            modelQuotas: [
                ProviderModelQuota(label: "Spark 5h", remainingPercent: 80.0),
                ProviderModelQuota(label: "Spark 7d", remainingPercent: 30.0),
                ProviderModelQuota(label: "Code Review", remainingPercent: 85.0)
            ]
        )

        let codexSummary = try XCTUnwrap(
            WidgetExtendedQuotaSummary.build(from: codex, orientation: .remaining, chinese: false)
        )
        XCTAssertEqual(codexSummary.leadingLabel, "Spark 7d")
        XCTAssertEqual(codexSummary.leadingValue, "30%")
        XCTAssertEqual(codexSummary.leadingTone, .warning)
        XCTAssertEqual(codexSummary.trailingLabel, "Credits")
        XCTAssertEqual(codexSummary.trailingValue, "$24.50")
    }

    func testWidgetExtendedQuotaSummarySelectsTightestClaudeModelAndExtraUsage() throws {
        let claude = ProviderQuota(
            provider: "Claude",
            canonicalKey: "claude",
            plan: "Max",
            sessionRemainingPercent: 74.0,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 58.0,
            weeklyResetsAt: nil,
            metrics: [],
            spendOverage: ProviderSpendOverage(spent: 18.40, limit: 50.0),
            modelQuotas: [
                ProviderModelQuota(label: "Opus 7d", remainingPercent: 22.0),
                ProviderModelQuota(label: "Sonnet 7d", remainingPercent: 68.0)
            ]
        )
        let claudeSummary = try XCTUnwrap(
            WidgetExtendedQuotaSummary.build(from: claude, orientation: .remaining, chinese: false)
        )
        XCTAssertEqual(claudeSummary.leadingLabel, "Opus 7d")
        XCTAssertEqual(claudeSummary.leadingValue, "22%")
        XCTAssertEqual(claudeSummary.trailingLabel, "Extra")
        XCTAssertEqual(claudeSummary.trailingValue, "$18.40/$50.00")

        let plain = ProviderQuota(
            provider: "Z.ai",
            canonicalKey: "z.ai",
            plan: "Pro",
            sessionRemainingPercent: 80.0,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 60.0,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 80.0, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 60.0, remainingLabel: nil, resetsAt: nil)
            ]
        )
        XCTAssertNil(WidgetExtendedQuotaSummary.build(from: plain, orientation: .remaining, chinese: false))
    }
}
