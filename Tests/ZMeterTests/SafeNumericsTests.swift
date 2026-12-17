import Foundation
import SQLite3
import XCTest
@testable import ZMeter

final class SafeNumericsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ZMeterSafeNumericsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func localDayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = Calendar.current.timeZone
        return formatter.string(from: date)
    }

    private func utcISOString(for date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone(identifier: "UTC")
        return iso.string(from: date)
    }

    func testSafeNumericsHelpers() {
        XCTAssertEqual(SafeNumerics.clampNonNegative(-1), 0)
        XCTAssertEqual(SafeNumerics.clampNonNegative(Int.min), 0)
        XCTAssertEqual(SafeNumerics.clampNonNegative(0), 0)
        XCTAssertEqual(SafeNumerics.clampNonNegative(42), 42)
        XCTAssertEqual(SafeNumerics.clampNonNegative(Int.max), Int.max)

        XCTAssertEqual(SafeNumerics.addingSaturating(Int.max, 1), Int.max)
        XCTAssertEqual(SafeNumerics.addingSaturating(Int.max, Int.max), Int.max)
        XCTAssertEqual(SafeNumerics.addingSaturating(Int.min, 5), 5)
        XCTAssertEqual(SafeNumerics.addingSaturating(-10, -20), 0)
        XCTAssertEqual(SafeNumerics.addingSaturating(100, 250), 350)

        XCTAssertEqual(SafeNumerics.sumSaturating([Int.max, 1, 2]), Int.max)
        XCTAssertEqual(SafeNumerics.sumSaturating([-5, 10, 20]), 30)
        XCTAssertEqual(SafeNumerics.sumSaturating([Int]()), 0)

        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(Int.max, -1), Int.max)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(Int.max, Int.min), Int.max)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(Int.min, 1), 0)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(Int.min, Int.max), 0)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(500, 200), 300)
        XCTAssertEqual(SafeNumerics.subtractingClampedToZero(100, 200), 0)

        XCTAssertNil(SafeNumerics.safeRoundedInt(.nan))
        XCTAssertNil(SafeNumerics.safeRoundedInt(.infinity))
        XCTAssertNil(SafeNumerics.safeRoundedInt(-.infinity))
        XCTAssertNil(SafeNumerics.safeRoundedInt(1e20))
        XCTAssertNil(SafeNumerics.safeRoundedInt(-1e20))
        XCTAssertNil(SafeNumerics.safeRoundedInt(9_223_372_036_854_775_808.0))
        XCTAssertEqual(SafeNumerics.safeRoundedInt(-9_223_372_036_854_775_808.0), Int.min)
        XCTAssertEqual(SafeNumerics.safeRoundedInt(42.6), 43)
        XCTAssertEqual(SafeNumerics.safeRoundedInt(-42.6), -43)
        XCTAssertEqual(SafeNumerics.safeRoundedInt(0.0), 0)

        XCTAssertNil(SafeNumerics.safeSaturatingRoundedInt(.nan))
        XCTAssertNil(SafeNumerics.safeSaturatingRoundedInt(.infinity))
        XCTAssertEqual(SafeNumerics.safeSaturatingRoundedInt(1e20), Int.max)
        XCTAssertEqual(SafeNumerics.safeSaturatingRoundedInt(-1e20), 0)
        XCTAssertEqual(SafeNumerics.safeSaturatingRoundedInt(42.6), 43)

        XCTAssertNil(SafeNumerics.clampedPercent(.nan))
        XCTAssertNil(SafeNumerics.clampedPercent(.infinity))
        XCTAssertNil(SafeNumerics.clampedPercent(-.infinity))
        XCTAssertEqual(SafeNumerics.clampedPercent(1e20), 100)
        XCTAssertEqual(SafeNumerics.clampedPercent(-15), 0)
        XCTAssertEqual(SafeNumerics.clampedPercent(73.5), 73.5)

        XCTAssertNil(SafeNumerics.clampedRoundedPercent(.nan))
        XCTAssertNil(SafeNumerics.clampedRoundedPercent(.infinity))
        XCTAssertEqual(SafeNumerics.clampedRoundedPercent(1e20), 100)
        XCTAssertEqual(SafeNumerics.clampedRoundedPercent(-15), 0)
        XCTAssertEqual(SafeNumerics.clampedRoundedPercent(73.6), 74)
    }

    func testDayModelUsageAndReaderHourStatsSaturate() {
        var usage = DayModelUsage(
            messages: Int.max,
            input: Int.max,
            output: 1,
            cacheRead: 2,
            cacheWrite: 3,
            reasoning: 4
        )
        XCTAssertEqual(usage.tokens, Int.max)

        usage.add(DayModelUsage(
            messages: 1,
            input: 1,
            output: Int.max,
            cacheRead: Int.max,
            cacheWrite: Int.max,
            reasoning: Int.max
        ))
        XCTAssertEqual(usage.messages, Int.max)
        XCTAssertEqual(usage.input, Int.max)
        XCTAssertEqual(usage.output, Int.max)
        XCTAssertEqual(usage.cacheRead, Int.max)
        XCTAssertEqual(usage.cacheWrite, Int.max)
        XCTAssertEqual(usage.reasoning, Int.max)
        XCTAssertEqual(usage.tokens, Int.max)

        var hour = ReaderHourStats(tokens: Int.max, messages: Int.max)
        hour.add(ReaderHourStats(tokens: 1, messages: 1))
        XCTAssertEqual(hour.tokens, Int.max)
        XCTAssertEqual(hour.messages, Int.max)
    }

    func testT3ReaderHandlesSubtractionOverflowAndNegativeColumns() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appendingPathComponent("statev2.sqlite")
        let cacheName = "test-t3-overflow-\(UUID().uuidString).json"
        let cacheURL = ReaderDiskCache.cacheDir.appendingPathComponent(cacheName)
        addTeardownBlock { try? FileManager.default.removeItem(at: cacheURL) }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let schema = """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT,
            provider TEXT,
            updated_at TEXT,
            payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT,
            provider_session_id TEXT,
            provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            provider_thread_id TEXT,
            started_at TEXT,
            completed_at TEXT,
            payload_json TEXT
        );
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        let now = Date()
        let stamp = utcISOString(for: now.addingTimeInterval(-30))
        let dayKey = localDayString(for: now)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func exec(_ sql: String, _ params: [String]) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            for (idx, val) in params.enumerated() {
                sqlite3_bind_text(stmt, Int32(idx + 1), val, -1, transient)
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        exec(
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            ["ps-1", "antigravity", stamp, #"{"model":"gemini-4-pro"}"#]
        )
        exec(
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            ["pt-1", "ps-1", "antigravity"]
        )
        let extremePayload = """
        {"turnTokenUsage":{"inputTokens":9223372036854775807,"outputTokens":10,\
        "cachedInputTokens":-1,"cacheCreationTokens":-5,"reasoningTokens":5}}
        """
        exec(
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
            ["pt-1", stamp, stamp, extremePayload]
        )

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let summary = reader.summarySync()
        let dayUsage = summary.daily[dayKey]?["gemini-4-pro"]
        XCTAssertEqual(dayUsage?.input, Int.max)
        XCTAssertEqual(dayUsage?.output, 10)
        XCTAssertEqual(dayUsage?.cacheRead, 0)
        XCTAssertEqual(dayUsage?.cacheWrite, 0)
        XCTAssertEqual(dayUsage?.reasoning, 5)
        XCTAssertEqual(dayUsage?.tokens, Int.max)
    }

    func testOmpReaderAndAutoClawReaderSaturateExtremeTokens() throws {
        let now = Date()
        let stamp = utcISOString(for: now)
        let dayKey = localDayString(for: now)

        // OmpReader with Int.max + 1 and negative values
        let ompDir = try makeTempDir()
        let ompFile = ompDir.appendingPathComponent("session.jsonl")
        let ompLine = """
        {"timestamp":"\(stamp)","message":{"model":"claude-opus-4","usage":\
        {"input":9223372036854775807,"output":1,"cacheRead":-10,"cacheWrite":5}}}
        """
        try Data((ompLine + "\n").utf8).write(to: ompFile)
        let ompSummary = OmpReader(sessionRoot: ompDir).summarySync()
        XCTAssertEqual(ompSummary.liveModels, ["claude-opus-4"])

        // AutoClawReader with Int.max + 1 in the current hour
        let acDir = try makeTempDir()
        let traceDir = acDir
            .appendingPathComponent("acct1/runtime/traces/run1", isDirectory: true)
        try FileManager.default.createDirectory(at: traceDir, withIntermediateDirectories: true)
        let acFile = traceDir.appendingPathComponent("transcript-run1.jsonl")
        let acLine = """
        {"entryType":"assistant","committedAt":"\(stamp)","payload":{"data":\
        {"model":{"model":"glm-5"},"usage":{"input":9223372036854775807,"output":1,\
        "cacheRead":2,"cacheWrite":3}}}}
        """
        try Data((acLine + "\n").utf8).write(to: acFile)
        let acSummary = AutoClawReader(traceRoots: [acDir], cacheName: nil).summarySync()
        XCTAssertEqual(acSummary.daily[dayKey]?["glm-5"]?.tokens, Int.max)
        XCTAssertEqual(acSummary.currentHour?.tokens, Int.max)
    }

    func testOmpUsageParserRemainingLabelHandlesExtremeFloats() throws {
        let json = """
        {
          "reports": [
            {
              "provider": "anthropic",
              "plan": "Max",
              "limits": [
                {
                  "id": "extreme-pair",
                  "label": "Requests",
                  "amount": {
                    "remainingFraction": 0.5,
                    "remaining": 1e20,
                    "limit": 1e20,
                    "unit": "requests"
                  }
                },
                {
                  "id": "extreme-single",
                  "label": "Credits",
                  "amount": {
                    "remainingFraction": 0.25,
                    "remaining": 1e20,
                    "unit": "credits"
                  }
                },
                {
                  "id": "normal-pair",
                  "label": "Normal",
                  "amount": {
                    "remainingFraction": 0.426,
                    "remaining": 42.6,
                    "limit": 100.0,
                    "unit": "calls"
                  }
                }
              ]
            }
          ]
        }
        """
        let parsed = try OmpUsageParser.parse(data: Data(json.utf8))
        let quota = try XCTUnwrap(parsed.quotas.first)
        let byLabel = Dictionary(uniqueKeysWithValues: quota.metrics.map { ($0.label, $0) })
        XCTAssertNil(byLabel["Requests"]?.remainingLabel)
        XCTAssertNil(byLabel["Credits"]?.remainingLabel)
        XCTAssertEqual(byLabel["Normal"]?.remainingLabel, "43/100 calls")
    }

    func testQuotaParserBuildAllClampsRemainingPercent() {
        let entry = UsageEntry(
            provider: "claude",
            plan: "Pro",
            metrics: [
                UsageMetric(label: "5h", remaining_percent: 1e20, remaining_label: nil, resets_at: nil),
                UsageMetric(label: "Weekly", remaining_percent: -15, remaining_label: nil, resets_at: nil),
                UsageMetric(label: "NaNMetric", remaining_percent: .nan, remaining_label: "fallback", resets_at: nil),
                UsageMetric(label: "InfMetric", remaining_percent: .infinity, remaining_label: nil, resets_at: nil),
                UsageMetric(label: "Normal", remaining_percent: 73.5, remaining_label: nil, resets_at: nil)
            ]
        )

        let quotas = QuotaParser.buildAll(from: [entry])
        XCTAssertEqual(quotas.count, 1)
        guard let quota = quotas.first else {
            XCTFail("Expected one quota")
            return
        }
        XCTAssertEqual(quota.sessionRemainingPercent, 100)
        XCTAssertEqual(quota.weeklyRemainingPercent, 0)

        let byLabel = Dictionary(uniqueKeysWithValues: quota.metrics.map { ($0.label, $0) })
        XCTAssertEqual(byLabel["5h"]?.remainingPercent, 100)
        XCTAssertEqual(byLabel["Weekly"]?.remainingPercent, 0)
        XCTAssertNil(byLabel["NaNMetric"]?.remainingPercent)
        XCTAssertNil(byLabel["InfMetric"]?.remainingPercent)
        XCTAssertEqual(byLabel["Normal"]?.remainingPercent, 73.5)
    }

    func testGraphJSONAndSnapshotBuilderSaturate() throws {
        let hourly = HourlyJSON.Entry(
            hour: "10",
            clients: ["claude"],
            models: ["claude-opus-4"],
            input: Int.max,
            output: 1,
            cacheRead: 2,
            cacheWrite: 3,
            messageCount: 1
        )
        XCTAssertEqual(hourly.tokens, Int.max)

        let breakdown = GraphJSON.TokenBreakdown(
            input: Int.max,
            output: 1,
            cacheRead: 2,
            cacheWrite: 3,
            reasoning: 4
        )
        XCTAssertEqual(breakdown.total, Int.max)

        var bucket = Bucket()
        bucket.add(tokens: Int.max, input: Int.max, output: 1, cacheRead: 1, reasoning: 1, pricedTokens: Int.max)
        bucket.add(tokens: 1, input: 1, output: Int.max, cacheRead: Int.max, reasoning: Int.max, pricedTokens: 1)
        XCTAssertEqual(bucket.tokens, Int.max)
        XCTAssertEqual(bucket.input, Int.max)
        XCTAssertEqual(bucket.output, Int.max)
        XCTAssertEqual(bucket.cacheRead, Int.max)
        XCTAssertEqual(bucket.reasoning, Int.max)
        XCTAssertEqual(bucket.unpricedTokens, 0)

        let now = Date()
        let todayKey = localDayString(for: now)
        let row = GraphJSON.ClientRow(
            client: "claude",
            modelId: "claude-opus-4",
            tokens: GraphJSON.TokenBreakdown(
                input: Int.max,
                output: 1,
                cacheRead: 0,
                cacheWrite: Int.max,
                reasoning: 0
            )
        )
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: Int.max),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: Int.max, messages: Int.max),
                    clients: [row, row]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: graph, now: now)
        XCTAssertEqual(snapshot.today.tokens, Int.max)
        XCTAssertEqual(snapshot.period(.day).cacheWriteTokens, Int.max)
    }

    func testMonthlyReportAndProjectionHandleExtremeValues() throws {
        var agentA = MonthlyAgentAcc()
        agentA.tokens = Int.max
        agentA.input = Int.max
        agentA.dayTokens["2026-04-01"] = Int.max
        agentA.models["claude-opus-4"] = MonthlyModelAcc(
            tokens: Int.max,
            input: Int.max,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            reasoning: 0,
            days: ["2026-04-01"]
        )

        var agentB = MonthlyAgentAcc()
        agentB.tokens = 1
        agentB.input = 1
        agentB.dayTokens["2026-04-01"] = 1
        agentB.models["claude-opus-4"] = MonthlyModelAcc(
            tokens: 1,
            input: 1,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            reasoning: 0,
            days: ["2026-04-01"]
        )

        let months = MonthlyBuilder.finalize(
            ["2026-04": ["claude": agentA, "codex": agentB]],
            monthMessages: ["2026-04": Int.max]
        )
        let month = try XCTUnwrap(months.first)
        XCTAssertEqual(month.tokens, Int.max)
        XCTAssertEqual(month.days.first?.totalTokens, Int.max)

        let years = YearlyBuilder.finalize(from: [month, month])
        let year = try XCTUnwrap(years.first)
        XCTAssertEqual(year.tokens, Int.max)
        XCTAssertEqual(year.messages, Int.max)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let generatedAt = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 1)))

        let extremeProjection = ReportProjection.calculate(
            tokens: Int.max,
            key: "2026-04",
            at: generatedAt,
            calendar: calendar
        )
        XCTAssertEqual(extremeProjection?.paceTokens, Int.max)
        XCTAssertEqual(extremeProjection?.projectedTotal, Int.max)

        let normalDate = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 10)))
        let normalProjection = ReportProjection.calculate(
            tokens: 300_000,
            key: "2026-04",
            at: normalDate,
            calendar: calendar
        )
        XCTAssertEqual(normalProjection?.paceTokens, 30_000)
        XCTAssertEqual(normalProjection?.projectedTotal, 900_000)
    }

    func testQuotaFormattersHandleExtremeAndNonFinitePercents() {
        let extremeQuota = ProviderQuota(
            provider: "Claude",
            plan: "Pro",
            sessionRemainingPercent: 1e20,
            sessionResetsAt: nil,
            weeklyRemainingPercent: .nan,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 1e20, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Weekly", remainingPercent: .nan, remainingLabel: "fallback", resetsAt: nil),
                QuotaMetricItem(label: "Extra", remainingPercent: .infinity, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Neg", remainingPercent: -10, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Normal", remainingPercent: 73.6, remainingLabel: nil, resetsAt: nil)
            ]
        )

        let emptyGraph = GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        let snapshot = SnapshotBuilder.build(from: emptyGraph)

        let tooltip = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [extremeQuota],
            activeQuotas: [extremeQuota],
            statusBarStyle: .rings,
            chinese: false
        )
        XCTAssertTrue(tooltip.contains("5h 100% left"))
        XCTAssertTrue(tooltip.contains("Weekly fallback"))
        XCTAssertFalse(tooltip.contains("Extra"))
        XCTAssertTrue(tooltip.contains("Neg 0% left"))
        XCTAssertTrue(tooltip.contains("Normal 74% left"))

        let accessibility = StatusBarView.accessibilityText(
            tokens: "0",
            quotas: [extremeQuota],
            chinese: false
        )
        XCTAssertTrue(accessibility.contains("5h 100% remaining"))
        XCTAssertFalse(accessibility.contains("weekly"))

        let otherTooltip = DashboardView.otherQuotaTooltip(extremeQuota, chinese: false)
        XCTAssertTrue(otherTooltip.contains("5h 100%"))
        XCTAssertTrue(otherTooltip.contains("Neg 0%"))
        XCTAssertTrue(otherTooltip.contains("Normal 74%"))

        let lowEvent = QuotaAlertEvent(
            providerKey: "claude",
            providerName: "Claude",
            window: .session,
            kind: .low(remainingPercent: .nan, thresholdPercent: 20, resetsAt: nil)
        )
        let alertContent = QuotaNotificationContentBuilder.content(for: lowEvent, chinese: false)
        XCTAssertTrue(alertContent.title.contains("0% left"))
    }
}
