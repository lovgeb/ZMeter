import AppKit
import Combine
import ServiceManagement
import SQLite3
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore
@testable import ZMeterShared

final class ZMeterTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    func testModelNameCanonical() {
        XCTAssertEqual(ModelName.canonical("z-ai/glm-5.3-flash"), "glm-5.3-flash")
        XCTAssertEqual(ModelName.canonical("moonshotai/kimi-k3.1-pro"), "kimi-k3.1-pro")
        XCTAssertEqual(ModelName.canonical("antigravity/gemini-4-hydrogen-tiered-high"), "gemini-4-hydrogen")
        XCTAssertEqual(ModelName.canonical("gemini-4-neon-xhigh"), "gemini-4-neon")
        XCTAssertEqual(ModelName.canonical("claude-opus-5-5-medium"), "claude-opus-5-5")
        XCTAssertEqual(ModelName.canonical("gemini-4-argon-trial"), "gemini-4-argon")
        XCTAssertEqual(ModelName.canonical("gemini-3.8-flash-n"), "gemini-3.8-flash")
        XCTAssertEqual(ModelName.canonical("deepseek-v4:free"), "deepseek-v4")
        XCTAssertEqual(ModelName.canonical("hy4-flash-free"), "hy4-flash")
        XCTAssertEqual(ModelName.canonical("deepseek-v4-flash-0731"), "deepseek-v4-flash")
        XCTAssertEqual(ModelName.canonical("qwen3.8-max-20260902"), "qwen3.8-max")
        XCTAssertEqual(ModelName.canonical("k3.1-pro-highspeed"), "k3.1-pro-highspeed")
        XCTAssertEqual(ModelName.canonical("openrouter/auto"), "openrouter/auto")
        XCTAssertEqual(ModelName.canonical(#"{"default":"z-ai/glm-5.3-flash"}"#), "glm-5.3-flash")

        // Dated-pin boundary cases
        XCTAssertEqual(ModelName.canonical("model-123"), "model-123")
        XCTAssertEqual(ModelName.canonical("model-12345"), "model-12345")
        XCTAssertEqual(ModelName.canonical("model-1234567"), "model-1234567")
        XCTAssertEqual(ModelName.canonical("model-123456789"), "model-123456789")
        XCTAssertEqual(ModelName.canonical("model0731"), "model0731")
        XCTAssertEqual(ModelName.canonical("model20260902"), "model20260902")
        XCTAssertEqual(ModelName.canonical("-0731"), "-0731")
        XCTAssertEqual(ModelName.canonical("-20260902"), "-20260902")
        XCTAssertEqual(ModelName.canonical(""), "")
        XCTAssertEqual(ModelName.canonical("   "), "   ")
        XCTAssertEqual(ModelName.canonical("z-ai/glm-5.3-flash-20260902-high"), "glm-5.3-flash")
        XCTAssertEqual(ModelName.canonical("model-0731-1017"), "model-0731")
        XCTAssertEqual(ModelName.canonical("  ~Z-AI/GLM-5.3-Flash-0731  "), "glm-5.3-flash")
    }

    func testSubscriptionsFormattingAndTotals() {
        let yearly = AgentSubscription(amount: 240, currency: .cny, cycle: .yearly)
        XCTAssertEqual(yearly.monthlyAmount, 20, accuracy: 0.001)
        XCTAssertEqual(yearly.yearlyAmount, 240, accuracy: 0.001)
        XCTAssertEqual(SubscriptionFmt.amount(49.0, currency: .cny), "¥49")
        XCTAssertEqual(SubscriptionFmt.amount(19.9, currency: .usd), "$19.9")
        XCTAssertEqual(SubscriptionFmt.amount(29.99, currency: .usd), "$29.99")

        let subs: [String: [AgentSubscription]] = [
            "antigravity": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly),
                AgentSubscription(amount: 120, currency: .cny, cycle: .yearly)
            ],
            "zcode": [
                AgentSubscription(amount: 30, currency: .cny, cycle: .monthly)
            ]
        ]
        let combined = SubscriptionFmt.combinedSummary(subs["antigravity"] ?? [])
        XCTAssertTrue(combined.contains("$20"))
        XCTAssertTrue(combined.contains("¥120"))
        XCTAssertTrue(combined.contains(" + "))

        let monthly = SubscriptionFmt.monthlyTotal(subs)
        let yearlyTotal = SubscriptionFmt.yearlyTotal(subs)
        XCTAssertNotNil(monthly)
        XCTAssertNotNil(yearlyTotal)
        XCTAssertTrue(monthly?.contains("¥40") == true)
        XCTAssertTrue(monthly?.contains("$20") == true)
        XCTAssertTrue(yearlyTotal?.contains("¥480") == true)
        XCTAssertTrue(yearlyTotal?.contains("$240") == true)
    }

    func testSubscriptionPersistenceLegacyMigrationAndUnlimitedEntries() throws {
        let legacyJSON = """
        {
          "antigravity": { "amount": 20, "currency": "usd", "cycle": "monthly" },
          "zero": { "amount": 0, "currency": "cny", "cycle": "monthly" }
        }
        """
        let migrated = SubscriptionPersistence.decode(from: Data(legacyJSON.utf8))
        XCTAssertEqual(migrated["antigravity"]?.count, 1)
        XCTAssertEqual(migrated["antigravity"]?.first?.amount, 20)
        XCTAssertEqual(migrated["antigravity"]?.first?.currency, .usd)
        XCTAssertEqual(migrated["antigravity"]?.first?.cycle, .monthly)
        XCTAssertNil(migrated["antigravity"]?.first?.startDate)
        XCTAssertNil(migrated["zero"])

        let suiteName = "ZMeterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let many = (1 ... 32).map { idx in
            AgentSubscription(
                amount: Double(idx * 10),
                currency: .cny,
                cycle: .monthly,
                startDate: String(format: "2026-01-%02d", min(idx, 28))
            )
        }
        SubscriptionPersistence.save(["antigravity": many], to: defaults)

        let reloaded = SubscriptionPersistence.load(from: defaults)
        XCTAssertEqual(reloaded["antigravity"]?.count, 32)
        XCTAssertEqual(reloaded["antigravity"]?.first?.amount, 10)
        XCTAssertEqual(reloaded["antigravity"]?.first?.startDate, "2026-01-01")
        XCTAssertEqual(reloaded["antigravity"]?.last?.amount, 320)

        let negativeJSON = """
        {
          "claude": [
            { "amount": 140, "currency": "cny", "cycle": "monthly" },
            { "amount": -200, "currency": "cny", "cycle": "monthly", "startDate": "2026-12-01" },
            { "amount": -50, "currency": "cny", "cycle": "weekly" },
            { "amount": 80, "currency": "cny", "cycle": "daily" },
            { "amount": -30, "currency": "cny", "cycle": "monthly" }
          ],
          "zero": [
            { "amount": 0, "currency": "cny", "cycle": "monthly" }
          ]
        }
        """
        let decodedNeg = SubscriptionPersistence.decode(from: Data(negativeJSON.utf8))
        XCTAssertEqual(decodedNeg["claude"]?.map(\.amount), [140, -200, -50, 80, -30])
        XCTAssertEqual(decodedNeg["claude"]?[1].startDate, "2026-12-01")
        XCTAssertEqual(decodedNeg["claude"]?[2].cycle, .weekly)
        XCTAssertEqual(decodedNeg["claude"]?[3].cycle, .daily)
        XCTAssertNil(decodedNeg["zero"])

        SubscriptionPersistence.save([
            "codex": [
                AgentSubscription(amount: -120, currency: .cny, cycle: .monthly),
                AgentSubscription(amount: 0, currency: .cny, cycle: .monthly)
            ]
        ], to: defaults)
        let reloadedNeg = SubscriptionPersistence.load(from: defaults)
        XCTAssertEqual(reloadedNeg["codex"]?.map(\.amount), [-120])
    }

    func testNegativeSubscriptionsRentalIncomeFormattingAndTotals() {
        let mo = BillingCycle.monthly.shortUnit
        let yr = BillingCycle.yearly.shortUnit

        XCTAssertEqual(SubscriptionFmt.amount(-100, currency: .cny), "-¥100")
        XCTAssertEqual(SubscriptionFmt.amount(-20.5, currency: .usd), "-$20.5")
        XCTAssertEqual(SubscriptionFmt.amount(-0.0, currency: .cny), "¥0")
        XCTAssertEqual(SubscriptionFmt.amount(-0.004, currency: .cny), "¥0")

        XCTAssertEqual(SubscriptionFmt.parseAmount("49"), 49)
        XCTAssertEqual(SubscriptionFmt.parseAmount("-100"), -100)
        XCTAssertEqual(SubscriptionFmt.parseAmount("−50"), -50)
        XCTAssertEqual(SubscriptionFmt.parseAmount("－99.5"), -99.5)
        XCTAssertEqual(SubscriptionFmt.parseAmount("-19,9"), -19.9)
        XCTAssertEqual(SubscriptionFmt.parseAmount("19,95"), 19.95)
        XCTAssertEqual(SubscriptionFmt.parseAmount("0,125"), 0.125)
        XCTAssertEqual(SubscriptionFmt.parseAmount("-0,125"), -0.125)
        XCTAssertEqual(SubscriptionFmt.parseAmount("1,200"), 1200)
        XCTAssertEqual(SubscriptionFmt.parseAmount("-1,200"), -1200)
        XCTAssertEqual(SubscriptionFmt.parseAmount("1,200.50"), 1200.5)
        XCTAssertEqual(SubscriptionFmt.parseAmount("-1,200.50"), -1200.5)
        XCTAssertEqual(SubscriptionFmt.parseAmount("1,000,000"), 1_000_000)
        XCTAssertEqual(SubscriptionFmt.parseAmount("1,000,000.75"), 1_000_000.75)
        XCTAssertEqual(SubscriptionFmt.parseAmount("1.200,50"), 1200.5)
        XCTAssertEqual(SubscriptionFmt.parseAmount("-1.200,50"), -1200.5)
        XCTAssertEqual(SubscriptionFmt.parseAmount("1.000.000"), 1_000_000)
        XCTAssertEqual(SubscriptionFmt.parseAmount("1.000.000,75"), 1_000_000.75)
        XCTAssertNil(SubscriptionFmt.parseAmount(""))
        XCTAssertNil(SubscriptionFmt.parseAmount("-"))
        XCTAssertNil(SubscriptionFmt.parseAmount("0"))
        XCTAssertNil(SubscriptionFmt.parseAmount("-0"))
        XCTAssertNil(SubscriptionFmt.parseAmount("0.001"))
        XCTAssertNil(SubscriptionFmt.parseAmount("-0.001"))
        XCTAssertNil(SubscriptionFmt.parseAmount("1,23,456"))
        XCTAssertNil(SubscriptionFmt.parseAmount("12,34.50"))
        XCTAssertNil(SubscriptionFmt.parseAmount("1,2345"))
        XCTAssertNil(SubscriptionFmt.parseAmount("1234,567"))
        XCTAssertNil(SubscriptionFmt.parseAmount("1.2.3"))
        XCTAssertNil(SubscriptionFmt.parseAmount("1,,000"))
        XCTAssertNil(SubscriptionFmt.parseAmount("1,200."))
        XCTAssertNil(SubscriptionFmt.parseAmount("1.200,"))
        XCTAssertNil(SubscriptionFmt.parseAmount("0,000.50"))
        XCTAssertNil(SubscriptionFmt.parseAmount("1,200.50.25"))
        XCTAssertNil(SubscriptionFmt.parseAmount("abc"))

        XCTAssertEqual(
            SubscriptionFmt.combinedSummary([
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly),
                AgentSubscription(amount: -200, currency: .cny, cycle: .monthly)
            ]),
            "¥140\(mo) - ¥200\(mo)"
        )
        XCTAssertEqual(
            SubscriptionFmt.combinedSummary([
                AgentSubscription(amount: -200, currency: .cny, cycle: .monthly),
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly)
            ]),
            "-¥200\(mo) + ¥140\(mo)"
        )
        XCTAssertEqual(
            SubscriptionFmt.combinedSummary([
                AgentSubscription(amount: -200, currency: .cny, cycle: .monthly),
                AgentSubscription(amount: -50, currency: .cny, cycle: .monthly)
            ]),
            "-¥200\(mo) - ¥50\(mo)"
        )
        XCTAssertEqual(
            SubscriptionFmt.combinedSummary([
                AgentSubscription(amount: -80, currency: .cny, cycle: .monthly)
            ]),
            "-¥80\(mo)"
        )

        let netProfitSubs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly),
                AgentSubscription(amount: -200, currency: .cny, cycle: .monthly)
            ]
        ]
        XCTAssertEqual(SubscriptionFmt.monthlyTotal(netProfitSubs), "-¥60\(mo)")
        XCTAssertEqual(SubscriptionFmt.yearlyTotal(netProfitSubs), "-¥720\(yr)")

        let breakEvenSubs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 100, currency: .cny, cycle: .monthly),
                AgentSubscription(amount: -100, currency: .cny, cycle: .monthly)
            ]
        ]
        XCTAssertEqual(SubscriptionFmt.monthlyTotal(breakEvenSubs), "¥0\(mo)")
        XCTAssertEqual(SubscriptionFmt.yearlyTotal(breakEvenSubs), "¥0\(yr)")

        let oneBreakEvenPlusUSD: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 100, currency: .cny, cycle: .monthly),
                AgentSubscription(amount: -100, currency: .cny, cycle: .monthly)
            ],
            "codex": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly)
            ]
        ]
        XCTAssertEqual(SubscriptionFmt.monthlyTotal(oneBreakEvenPlusUSD), "$20\(mo)")

        let mixedOpposite: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 40, currency: .cny, cycle: .monthly)],
            "codex": [AgentSubscription(amount: -20, currency: .usd, cycle: .monthly)]
        ]
        let mixedMonthly = SubscriptionFmt.monthlyTotal(mixedOpposite)
        XCTAssertTrue(mixedMonthly == "¥40 - $20 \(mo)" || mixedMonthly == "-$20 + ¥40 \(mo)")

        XCTAssertTrue(SubscriptionFmt.isNetIncome(["claude": [AgentSubscription(
            amount: -50,
            currency: .cny,
            cycle: .monthly
        )]]))
        XCTAssertTrue(SubscriptionFmt.isNetIncome(netProfitSubs))
        XCTAssertFalse(SubscriptionFmt.isNetIncome(["claude": [AgentSubscription(
            amount: 50,
            currency: .cny,
            cycle: .monthly
        )]]))
        XCTAssertFalse(SubscriptionFmt.isNetIncome(breakEvenSubs))
        XCTAssertFalse(SubscriptionFmt.isNetIncome(mixedOpposite))
    }

    @MainActor
    func testReportCSVIncludesNegativeOnlySubscriptions() {
        let todayKey = localDayString(for: Date())
        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 100),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 100, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 60, output: 40, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: base)
        let subs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: -150, currency: .cny, cycle: .monthly)]
        ]
        let csv = String(decoding: ReportExporter.csvData(for: snapshot.months, subscriptions: subs), as: UTF8.self)
        XCTAssertTrue(csv.contains(prefersChinese ? ",订阅" : ",Subscription"))
        XCTAssertTrue(csv.contains("-¥150\(BillingCycle.monthly.shortUnit)"))
    }

    func testAntigravityReaderTailingDedupAndResumedWatermark() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        let manifestURL = root.appending(component: "manifest.json")

        let now = Date()
        let t1 = now.addingTimeInterval(-120)
        let t2 = now.addingTimeInterval(-60)
        let t3 = now.addingTimeInterval(-30)
        let dayKey = localDayString(for: t1)

        // Session A: uncached, has PLANNER_RESPONSE + CHECKPOINT (no model)
        let sessADir = brain.appending(path: "sess-a/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessADir, withIntermediateDirectories: true)
        let sessAFile = sessADir.appending(component: "transcript.jsonl")

        let line1 = """
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(utcISOString(for: t1))","model":"gemini-4-hydrogen-xhigh","input_tokens":100,"cache_read_tokens":200,"output_tokens":50}
        """
        let line2 = """
        {"step_index":2,"source":"SYSTEM","type":"CHECKPOINT","status":"DONE","created_at":"\(utcISOString(for: t2))","input_tokens":10,"cache_read_tokens":20,"output_tokens":5}
        """
        try (line1 + "\n" + line2 + "\n").write(to: sessAFile, atomically: true, encoding: .utf8)

        // Session B: cached in manifest up to t1; only steps after t1+1s should count when mtime > t1+1s
        let sessBDir = brain.appending(path: "sess-b/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessBDir, withIntermediateDirectories: true)
        let sessBFile = sessBDir.appending(component: "transcript.jsonl")
        let oldLine = """
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(utcISOString(for: t1.addingTimeInterval(-10)))","model":"gemini-4-neon-high","input_tokens":999,"cache_read_tokens":0,"output_tokens":1}
        """
        let newLine = """
        {"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(utcISOString(for: t3))","model":"gemini-4-neon-high","input_tokens":40,"cache_read_tokens":60,"output_tokens":10}
        """
        try (oldLine + "\n" + newLine + "\n").write(to: sessBFile, atomically: true, encoding: .utf8)

        let t1Ms = Int64(t1.timeIntervalSince1970 * 1000)
        let manifestJSON = """
        {"version":1,"sessions":[{"sessionId":"sess-b","lastModifiedMs":\(t1Ms)}]}
        """
        try manifestJSON.write(to: manifestURL, atomically: true, encoding: .utf8)

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: manifestURL,
            summariesDBURL: root.appending(component: "missing.db"),
            cacheName: nil
        )

        let first = reader.summarySync()
        XCTAssertEqual(first.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 385)
        XCTAssertEqual(first.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.messages, 2)
        // Session B must exclude oldLine (1000) and count only newLine (110)
        XCTAssertEqual(first.daily[dayKey]?["gemini-4-neon-high"]?.tokens, 110)
        XCTAssertEqual(first.daily[dayKey]?["gemini-4-neon-high"]?.messages, 1)

        // Append a third line to Session A and verify incremental tailing does not double-count
        let line3 = """
        {"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(utcISOString(for: t3))","model":"gemini-4-hydrogen-xhigh","input_tokens":15,"cache_read_tokens":0,"output_tokens":5}
        """
        let fh = try FileHandle(forUpdating: sessAFile)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data((line3 + "\n").utf8))
        try fh.close()

        let second = reader.summarySync()
        XCTAssertEqual(second.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 405)
        XCTAssertEqual(second.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.messages, 3)

        // Truncate/rewrite Session A smaller and verify full reset recovery
        try (line3 + "\n").write(to: sessAFile, atomically: true, encoding: .utf8)
        let third = reader.summarySync()
        XCTAssertEqual(third.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 20)
        XCTAssertEqual(third.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.messages, 1)
    }

    func testAntigravityReaderIdleSummariesDBSkipsCopyFallback() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        let manifestURL = root.appending(component: "manifest.json")
        let dbURL = root.appending(component: "conversation_summaries.db")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let schema = """
        CREATE TABLE conversation_summaries (
            status TEXT,
            not_fully_idle INTEGER,
            last_modified_time TEXT
        );
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)

        var copiedPrefixes: [String] = []
        ReadOnlySQLite.onCopy = { copiedPrefixes.append($0) }
        defer { ReadOnlySQLite.onCopy = nil }

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: manifestURL,
            summariesDBURL: dbURL,
            cacheName: nil
        )

        // Empty table: valid zero-row query should return idle without copying
        let emptySummary = reader.summarySync()
        XCTAssertNil(emptySummary.lastWrite)
        XCTAssertTrue(copiedPrefixes.isEmpty)

        // Only idle or stale rows: still idle without copying
        let idleRows = """
        INSERT INTO conversation_summaries VALUES ('CASCADE_RUN_STATUS_IDLE', 0, datetime('now'));
        INSERT INTO conversation_summaries VALUES ('CASCADE_RUN_STATUS_RUNNING', 1, datetime('now', '-30 minutes'));
        """
        XCTAssertEqual(sqlite3_exec(db, idleRows, nil, nil, nil), SQLITE_OK)
        let idleSummary = reader.summarySync()
        XCTAssertNil(idleSummary.lastWrite)
        XCTAssertTrue(copiedPrefixes.isEmpty)

        // Active running row: sets lastWrite without copying
        let activeRow = """
        INSERT INTO conversation_summaries VALUES ('CASCADE_RUN_STATUS_RUNNING', 0, datetime('now'));
        """
        XCTAssertEqual(sqlite3_exec(db, activeRow, nil, nil, nil), SQLITE_OK)
        let activeSummary = reader.summarySync()
        XCTAssertNotNil(activeSummary.lastWrite)
        XCTAssertTrue(copiedPrefixes.isEmpty)

        // Missing table (deterministic SQLITE_ERROR): fails without scratch copy
        let brokenDBURL = root.appending(component: "broken_summaries.db")
        var brokenDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(brokenDBURL.path(percentEncoded: false), &brokenDB), SQLITE_OK)
        defer { sqlite3_close(brokenDB) }
        XCTAssertEqual(sqlite3_exec(brokenDB, "CREATE TABLE other (id INTEGER);", nil, nil, nil), SQLITE_OK)

        let brokenReader = AntigravityReader(
            brainRoot: brain,
            manifestURL: manifestURL,
            summariesDBURL: brokenDBURL,
            cacheName: nil
        )
        let brokenSummary = brokenReader.summarySync()
        XCTAssertNil(brokenSummary.lastWrite)
        XCTAssertTrue(copiedPrefixes.isEmpty)

        let tempContents = try FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertFalse(tempContents.contains { $0.lastPathComponent.hasPrefix("zmeter-agy-sum-") })
    }

    func testAutoClawReaderTailingAndCacheWrite() throws {
        let root = try makeTempDir()
        let runDir = root.appending(path: "acc1/runtime/traces/run1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        let transcript = runDir.appending(component: "transcript-1.jsonl")

        let now = Date()
        let dayKey = localDayString(for: now)
        let line1 = """
        {"entryType":"user","committedAt":"\(utcISOString(for: now))","payload":{"text":"hi"}}
        {"entryType":"assistant","committedAt":"\(utcISOString(for: now))","payload":{"data":{"model":{"model":"zai_auto"},"usage":{"input":10,"output":20,"cacheRead":30,"cacheWrite":40}}}}
        """
        try (line1 + "\n").write(to: transcript, atomically: true, encoding: .utf8)

        let reader = AutoClawReader(traceRoots: [root], cacheName: nil)
        let first = reader.summarySync()
        XCTAssertEqual(first.daily[dayKey]?["zai_auto"]?.tokens, 100)
        XCTAssertEqual(first.daily[dayKey]?["zai_auto"]?.cacheWrite, 40)
        XCTAssertEqual(first.daily[dayKey]?["zai_auto"]?.messages, 1)

        let line2 = """
        {"entryType":"assistant","committedAt":"\(utcISOString(for: now))","payload":{"data":{"model":{"model":"zai_auto"},"usage":{"input":5,"output":5,"cacheRead":0,"cacheWrite":0}}}}
        """
        let fh = try FileHandle(forUpdating: transcript)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data((line2 + "\n").utf8))
        try fh.close()

        let second = reader.summarySync()
        XCTAssertEqual(second.daily[dayKey]?["zai_auto"]?.tokens, 110)
        XCTAssertEqual(second.daily[dayKey]?["zai_auto"]?.messages, 2)
    }

    func testSnapshotBuilderUnifiedMergeAndYearInvariant() {
        let todayKey = localDayString(for: Date())
        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 100),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 100, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "antigravity-cli",
                            modelId: "gemini-4-neon-xhigh",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 20, output: 10, cacheRead: 70, cacheWrite: 0, reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )

        var ac = AutoClawSummary()
        ac.daily[todayKey] = [
            "zai_auto": DayModelUsage(messages: 2, input: 30, output: 20, cacheRead: 150, cacheWrite: 0, reasoning: 0)
        ]

        var ag = AntigravitySummary()
        ag.daily[todayKey] = [
            "gemini-4-neon-high": DayModelUsage(
                messages: 3,
                input: 40,
                output: 10,
                cacheRead: 50,
                cacheWrite: 0,
                reasoning: 0
            )
        ]

        let snapshot = SnapshotBuilder.build(from: base, autoclaw: ac, deveco: nil, t3: nil, antigravity: ag)

        XCTAssertEqual(snapshot.today.tokens, 400)
        XCTAssertEqual(snapshot.all.tokens, 400)

        // antigravity (AntigravityReader) and antigravity-cli (tokscale) stay separate
        let agAgent = snapshot.agents.first { $0.id == "antigravity" }
        let agCliAgent = snapshot.agents.first { $0.id == "antigravity-cli" }
        XCTAssertEqual(agAgent?.today.tokens, 100)
        XCTAssertEqual(agCliAgent?.today.tokens, 100)

        // AutoClaw model enters modelTotals, recentDays, and modelClients
        let zai = snapshot.modelTotals.first { $0.model == "zai_auto" }
        XCTAssertEqual(zai?.tokens, 200)
        XCTAssertEqual(snapshot.modelClients["zai_auto"], ["autoclaw"])
        XCTAssertEqual(snapshot.modelClients["gemini-4-neon"], ["antigravity", "antigravity-cli"])

        // Yearly rollups agree with the sum of monthly rollups
        for year in snapshot.years {
            let yearMonthSum = snapshot.months
                .filter { $0.key.hasPrefix(year.key + "-") }
                .reduce(0) { $0 + $1.tokens }
            XCTAssertEqual(year.tokens, yearMonthSum)
        }
    }

    func testQuotaParserMultiProviderOrdering() throws {
        let json = """
        [
          {
            "provider": "Copilot",
            "plan": "Individual",
            "metrics": [
              {"label": "Chat", "remaining_percent": 100.0, "remaining_label": "200/200 left", "resets_at": "2027-01-01"},
              {"label": "Premium", "remaining_percent": 0.0, "remaining_label": "0/0 left", "resets_at": "2027-01-01"}
            ]
          },
          {
            "provider": "Z.ai",
            "plan": "GLM Coding Max",
            "metrics": [
              {"label": "Session", "remaining_percent": 99.0, "remaining_label": null, "resets_at": "2026-12-06T17:03:32.675+00:00"},
              {"label": "Weekly", "remaining_percent": 1.0, "remaining_label": null, "resets_at": "2026-12-07T15:00:04.999+00:00"}
            ]
          }
        ]
        """
        let entries = try JSONDecoder().decode([UsageEntry].self, from: Data(json.utf8))
        let all = QuotaParser.buildAll(from: entries)
        XCTAssertEqual(all.map(\.provider), ["Z.ai", "Copilot"])
        XCTAssertEqual(all.first?.sessionRemainingPercent, 99.0)
        XCTAssertEqual(all.first?.weeklyRemainingPercent, 1.0)
        XCTAssertEqual(all.last?.metrics.count, 2)
        XCTAssertEqual(QuotaParser.build(from: entries)?.provider, "Z.ai")
    }

    func testJSONLStreamReverseChunkBoundaries() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "reverse.jsonl")
        let content = "{\"n\":1,\"text\":\"first-line\"}\r\n{\"n\":2,\"text\":\"second-line\"}\n\n{\"n\":3,\"text\":\"third-no-newline\"}"
        try content.write(to: file, atomically: true, encoding: .utf8)

        var seen: [String] = []
        try JSONLStream.forEachLineReversed(in: file, chunkSize: 13) { data in
            if let text = String(data: data, encoding: .utf8) {
                seen.append(text)
            }
            return false
        }
        XCTAssertEqual(seen, [
            "{\"n\":3,\"text\":\"third-no-newline\"}",
            "{\"n\":2,\"text\":\"second-line\"}",
            "{\"n\":1,\"text\":\"first-line\"}"
        ])

        var stoppedEarly: [String] = []
        try JSONLStream.forEachLineReversed(in: file, chunkSize: 13) { data in
            if let text = String(data: data, encoding: .utf8) {
                stoppedEarly.append(text)
                return text.contains("\"n\":2")
            }
            return false
        }
        XCTAssertEqual(stoppedEarly, [
            "{\"n\":3,\"text\":\"third-no-newline\"}",
            "{\"n\":2,\"text\":\"second-line\"}"
        ])
    }

    func testDevecoReaderSkipsLargeUserRowsAndCachesWatermarks() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "deveco.db")
        let cacheName = "test-deveco-\(UUID().uuidString).json"
        addTeardownBlock {
            ReaderDiskCache.removePartitioned(name: cacheName)
        }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let createSQL = "CREATE TABLE message (session_id TEXT, time_created INTEGER, time_updated INTEGER, data TEXT);"
        XCTAssertEqual(sqlite3_exec(db, createSQL, nil, nil, nil), SQLITE_OK)

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let dayKey = localDayString(for: Date())
        let largeUserJSON = "{\"role\":\"user\",\"summary\":{\"diffs\":\"" + String(repeating: "x", count: 2_000_000) +
            "\"}}"
        let assistant1 = "{\"role\":\"assistant\",\"modelID\":\"glm-5.3\",\"tokens\":{\"input\":100,\"output\":20,\"cache\":{\"read\":300,\"write\":10},\"reasoning\":5}}"
        let assistant2 = "{\"role\":\"assistant\",\"modelID\":\"glm-5.3\",\"tokens\":{\"input\":50,\"output\":10,\"cache\":{\"read\":100,\"write\":0},\"reasoning\":0}}"

        func insertRow(_ sid: String, _ created: Int64, _ updated: Int64, _ json: String) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO message VALUES (?, ?, ?, ?)", -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, sid, -1, transient)
            sqlite3_bind_int64(stmt, 2, created)
            sqlite3_bind_int64(stmt, 3, updated)
            sqlite3_bind_text(stmt, 4, json, -1, transient)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        insertRow("ses-1", nowMs - 2000, 1000, largeUserJSON)
        insertRow("ses-1", nowMs - 1000, 2000, assistant1)
        insertRow("ses-1", nowMs, 3000, assistant2)

        let reader1 = DevecoReader(dbURL: dbURL, cacheName: cacheName)
        let first = reader1.summarySync()
        XCTAssertEqual(first.daily[dayKey]?["glm-5.3"]?.messages, 2)
        XCTAssertEqual(first.daily[dayKey]?["glm-5.3"]?.tokens, 595)

        // Second reader instance should load disk cache and keep identical totals on unchanged watermark
        let reader2 = DevecoReader(dbURL: dbURL, cacheName: cacheName)
        let second = reader2.summarySync()
        XCTAssertEqual(second.daily[dayKey]?["glm-5.3"]?.messages, 2)
        XCTAssertEqual(second.daily[dayKey]?["glm-5.3"]?.tokens, 595)
    }

    func testReadOnlySQLiteDirectAndWALCopyFallback() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "waltest.db")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE items (id INTEGER, name TEXT);", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "INSERT INTO items VALUES (1, 'alpha');", nil, nil, nil), SQLITE_OK)

        var copyPrefixes: [String] = []
        ReadOnlySQLite.onCopyAttempt = { copyPrefixes.append($0) }
        defer { ReadOnlySQLite.onCopyAttempt = nil }

        var directName: String?
        let directOK = try ReadOnlySQLite.withDatabase(
            at: dbURL.path(percentEncoded: false),
            tempPrefix: "test-direct"
        ) { ro -> Bool in
            try ro.query("SELECT name FROM items WHERE id = 1") { stmt in
                directName = ReadOnlySQLite.text(stmt, 0)
            }
            return true
        }
        XCTAssertEqual(directOK, true)
        XCTAssertEqual(directName, "alpha")
        XCTAssertTrue(copyPrefixes.isEmpty)

        // Force first (direct) pass to throw a SQLiteError so copy fallback executes and reads WAL sidecar
        var attempts = 0
        var fallbackName: String?
        let fallbackOK = try ReadOnlySQLite.withDatabase(
            at: dbURL.path(percentEncoded: false),
            tempPrefix: "test-fallback"
        ) { ro -> Bool in
            attempts += 1
            if attempts == 1 {
                throw ReadOnlySQLite.SQLiteError.stepFailed(code: SQLITE_BUSY)
            }
            try ro.query("SELECT name FROM items WHERE id = 1") { stmt in
                fallbackName = ReadOnlySQLite.text(stmt, 0)
            }
            return true
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(fallbackOK, true)
        XCTAssertEqual(fallbackName, "alpha")
        XCTAssertEqual(copyPrefixes, ["test-fallback"])

        let tempContents = try FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertFalse(tempContents.contains { $0.lastPathComponent.hasPrefix("zmeter-test-fallback-") })
    }

    func testReadOnlySQLiteExistsTriStateAndNoCopyOnEmpty() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "exists-test.db")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE items (id INTEGER);", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "INSERT INTO items VALUES (1);", nil, nil, nil), SQLITE_OK)

        var copiedPrefixes: [String] = []
        ReadOnlySQLite.onCopy = { copiedPrefixes.append($0) }
        defer { ReadOnlySQLite.onCopy = nil }

        // Matching row -> true, single pass, no copy
        var foundAttempts = 0
        let foundResult = try ReadOnlySQLite.withDatabase(
            at: dbURL.path(percentEncoded: false),
            tempPrefix: "test-exists-found"
        ) { ro in
            foundAttempts += 1
            return try ro.exists("SELECT 1 FROM items WHERE id = 1 LIMIT 1")
        }
        XCTAssertEqual(foundResult, true)
        XCTAssertEqual(foundAttempts, 1)
        XCTAssertTrue(copiedPrefixes.isEmpty)

        // Zero matching rows -> false (non-nil), single pass, no copy
        var emptyAttempts = 0
        let emptyResult = try ReadOnlySQLite.withDatabase(
            at: dbURL.path(percentEncoded: false),
            tempPrefix: "test-exists-empty"
        ) { ro in
            emptyAttempts += 1
            return try ro.exists("SELECT 1 FROM items WHERE id = 999 LIMIT 1")
        }
        XCTAssertEqual(emptyResult, false)
        XCTAssertEqual(emptyAttempts, 1)
        XCTAssertTrue(copiedPrefixes.isEmpty)

        // Deterministic SQLite error (missing table) -> throws immediately with zero copies
        var errorAttempts = 0
        XCTAssertThrowsError(
            try ReadOnlySQLite
                .withDatabase(at: dbURL.path(percentEncoded: false), tempPrefix: "test-exists-error") { ro in
                    errorAttempts += 1
                    return try ro.exists("SELECT 1 FROM missing_table LIMIT 1")
                }
        )
        XCTAssertEqual(errorAttempts, 1)
        XCTAssertTrue(copiedPrefixes.isEmpty)

        let tempContents = try FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertFalse(tempContents.contains { $0.lastPathComponent.hasPrefix("zmeter-test-exists-") })
    }

    func testT3ReaderHostedMergeAndDiskCache() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let cacheName = "test-t3-\(UUID().uuidString).json"
        addTeardownBlock {
            ReaderDiskCache.removePartitioned(name: cacheName)
        }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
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
        let recentStamp = utcISOString(for: now.addingTimeInterval(-30))
        let staleStamp = utcISOString(for: now.addingTimeInterval(-3600))
        let dayKey = localDayString(for: now)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func exec(_ sql: String, _ params: [String]) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            for (i, val) in params.enumerated() {
                sqlite3_bind_text(stmt, Int32(i + 1), val, -1, transient)
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        exec(
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            ["ps-agy", "antigravity", recentStamp, #"{"model":"gemini-4-neon-high"}"#]
        )
        exec(
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            ["ps-claude", "claudeAgent", staleStamp, #"{"model":"claude-opus-5"}"#]
        )
        exec(
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            ["pt-agy", "ps-agy", "antigravity"]
        )
        exec(
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            ["pt-claude", "ps-claude", "claudeAgent"]
        )
        // Gross input 1000, cached 400 -> net input 600, output 100, cacheWrite 50, reasoning 25 => total 1175
        exec(
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
            [
                "pt-agy",
                recentStamp,
                recentStamp,
                #"{"turnTokenUsage":{"inputTokens":1000,"outputTokens":100,"cachedInputTokens":400,"cacheCreationTokens":50,"reasoningTokens":25}}"#
            ]
        )
        // claudeAgent must be excluded from T3 merge because tokscale already counts it
        exec(
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
            [
                "pt-claude",
                staleStamp,
                staleStamp,
                #"{"turnTokenUsage":{"inputTokens":9999,"outputTokens":1,"cachedInputTokens":0,"cacheCreationTokens":0,"reasoningTokens":0}}"#
            ]
        )

        let reader1 = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let first = reader1.summarySync()
        XCTAssertEqual(first.hosted.map(\.agentID), ["antigravity"])
        XCTAssertEqual(first.hosted.first?.model, "gemini-4-neon-high")
        let agyUsage = first.daily[dayKey]?["gemini-4-neon-high"]
        XCTAssertEqual(agyUsage?.input, 600)
        XCTAssertEqual(agyUsage?.cacheRead, 400)
        XCTAssertEqual(agyUsage?.output, 100)
        XCTAssertEqual(agyUsage?.cacheWrite, 50)
        XCTAssertEqual(agyUsage?.reasoning, 25)
        XCTAssertEqual(agyUsage?.tokens, 1175)
        XCTAssertNil(first.daily[dayKey]?["claude-opus-5"])

        let reader2 = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let second = reader2.summarySync()
        XCTAssertEqual(second.daily[dayKey]?["gemini-4-neon-high"]?.tokens, 1175)
    }

    func testT3ReaderStaleSessionPromotedByFreshTurn() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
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
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        isoFrac.timeZone = TimeZone(identifier: "UTC")

        let olderStale = utcISOString(for: now.addingTimeInterval(-7200))
        let newerStale = utcISOString(for: now.addingTimeInterval(-3600))
        let freshTurn = isoFrac.string(from: now.addingTimeInterval(-30))
        let boundaryTurn = isoFrac.string(from: now.addingTimeInterval(-(T3Reader.activeWindow - 2)))
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func exec(_ sql: String, _ params: [String?]) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            for (i, val) in params.enumerated() {
                if let val {
                    sqlite3_bind_text(stmt, Int32(i + 1), val, -1, transient)
                } else {
                    sqlite3_bind_null(stmt, Int32(i + 1))
                }
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        // Provider with two stale sessions promoted by a fresh turn — must pick newest session model
        exec("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
             ["ps-agy-1", "antigravity", olderStale, #"{"model":"gemini-old"}"#])
        exec("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
             ["ps-agy-2", "antigravity", newerStale, #"{"model":"gemini-current"}"#])
        exec("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
             ["pt-agy", "ps-agy-2", "antigravity"])
        exec("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
             ["pt-agy", freshTurn, nil, #"{"turnTokenUsage":{"inputTokens":10,"outputTokens":5}}"#])

        // Provider with fractional-second turn just inside activeWindow boundary
        exec("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
             ["ps-qwen", "qwen-code", newerStale, #"{"model":"qwen3-coder"}"#])
        exec("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
             ["pt-qwen", "ps-qwen", "qwen-code"])
        exec("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
             ["pt-qwen", boundaryTurn, boundaryTurn, #"{"turnTokenUsage":{"inputTokens":10,"outputTokens":5}}"#])

        // Inactive provider with only stale session and stale turn
        exec("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
             ["ps-glm", "glm-acp-agent", olderStale, #"{"model":"glm-5"}"#])
        exec("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
             ["pt-glm", "ps-glm", "glm-acp-agent"])
        exec("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
             ["pt-glm", olderStale, olderStale, #"{"turnTokenUsage":{"inputTokens":10,"outputTokens":5}}"#])

        let summary = T3Reader(dbURL: dbURL, cacheName: nil).summarySync()
        XCTAssertEqual(summary.hosted.map(\.agentID), ["antigravity", "qwen"])
        XCTAssertEqual(summary.hosted.first?.model, "gemini-current")
        XCTAssertEqual(summary.hosted.last?.model, "qwen3-coder")
    }

    func testT3ReaderIncrementalAppendAndPendingCompletion() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let cacheName = "test-t3-inc-\(UUID().uuidString).json"
        addTeardownBlock {
            ReaderDiskCache.removePartitioned(name: cacheName)
        }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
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
        let t1 = utcISOString(for: now.addingTimeInterval(-300))
        let t2 = utcISOString(for: now.addingTimeInterval(-200))
        let t2Done = utcISOString(for: now.addingTimeInterval(-150))
        let t3 = utcISOString(for: now.addingTimeInterval(-100))
        let t4 = utcISOString(for: now.addingTimeInterval(-50))
        let dayKey = localDayString(for: now)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func exec(_ sql: String, _ params: [String?]) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            for (i, val) in params.enumerated() {
                if let val {
                    sqlite3_bind_text(stmt, Int32(i + 1), val, -1, transient)
                } else {
                    sqlite3_bind_null(stmt, Int32(i + 1))
                }
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        exec("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
             ["ps-agy", "antigravity", t1, #"{"model":"gemini-4-neon"}"#])
        exec("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
             ["pt-agy", "ps-agy", "antigravity"])

        // Turn 1: completed (gross 1000, cached 400 -> net 600, output 100 => total 1100)
        exec("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
             ["pt-agy", t1, t1, #"{"turnTokenUsage":{"inputTokens":1000,"outputTokens":100,"cachedInputTokens":400}}"#])
        // Turn 2: pending (completed_at IS NULL, partial tokens => total 60)
        exec("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
             ["pt-agy", t2, nil, #"{"turnTokenUsage":{"inputTokens":50,"outputTokens":10}}"#])

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let first = reader.summarySync().daily[dayKey]?["gemini-4-neon"]
        XCTAssertEqual(first?.messages, 2)
        XCTAssertEqual(first?.tokens, 1160)

        // Turn 3: incremental append (completed => total 250)
        exec("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
             ["pt-agy", t3, t3, #"{"turnTokenUsage":{"inputTokens":200,"outputTokens":50}}"#])

        let second = reader.summarySync().daily[dayKey]?["gemini-4-neon"]
        XCTAssertEqual(second?.messages, 3)
        XCTAssertEqual(second?.tokens, 1410)

        // Complete Turn 2 out-of-order (t2Done < t3) with final token count 600 (replaces 60)
        exec("UPDATE orchestration_v2_projection_provider_turns SET completed_at = ?, payload_json = ? WHERE rowid = 2",
             [t2Done, #"{"turnTokenUsage":{"inputTokens":500,"outputTokens":100}}"#])

        let third = reader.summarySync().daily[dayKey]?["gemini-4-neon"]
        XCTAssertEqual(third?.messages, 3)
        XCTAssertEqual(third?.tokens, 1950)

        // Reload disk cache in a fresh reader and append Turn 4 (total 300)
        let reader2 = T3Reader(dbURL: dbURL, cacheName: cacheName)
        XCTAssertEqual(reader2.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 1950)

        exec("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
             ["pt-agy", t4, t4, #"{"turnTokenUsage":{"inputTokens":250,"outputTokens":50}}"#])

        let fourth = reader2.summarySync().daily[dayKey]?["gemini-4-neon"]
        XCTAssertEqual(fourth?.messages, 4)
        XCTAssertEqual(fourth?.tokens, 2250)
    }

    func testT3ReaderExcludedProviderDoesNotInvalidateCache() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let cacheName = "test-t3-excl-\(UUID().uuidString).json"
        let coldCacheURL = ReaderDiskCache.coldURL(for: cacheName)
        let hotCacheURL = ReaderDiskCache.hotURL(for: cacheName)
        addTeardownBlock {
            ReaderDiskCache.removePartitioned(name: cacheName)
        }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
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
        let stamp = utcISOString(for: now.addingTimeInterval(-60))
        let laterStamp = utcISOString(for: now.addingTimeInterval(-10))
        let dayKey = localDayString(for: now)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func exec(_ sql: String, _ params: [String]) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            for (i, val) in params.enumerated() {
                sqlite3_bind_text(stmt, Int32(i + 1), val, -1, transient)
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        exec("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
             ["ps-agy", "antigravity", stamp, #"{"model":"gemini-4-neon"}"#])
        exec("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
             ["pt-agy", "ps-agy", "antigravity"])
        exec("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
             ["pt-agy", stamp, stamp, #"{"turnTokenUsage":{"inputTokens":400,"outputTokens":100}}"#])

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        XCTAssertEqual(reader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 500)
        XCTAssertEqual(reader.dailyRecomputeCount, 1)

        // Backdate cold cache mtime to verify excluded turns do not rewrite the cold partition
        let coldSentinel = Date(timeIntervalSinceNow: -120)
        try FileManager.default.setAttributes(
            [.modificationDate: coldSentinel],
            ofItemAtPath: coldCacheURL.path(percentEncoded: false)
        )

        // Insert excluded provider turns (claudeAgent, opencode, codebuddy-code)
        for (idx, provider) in ["claudeAgent", "opencode", "codebuddy-code", "ClaudeAgent_work"].enumerated() {
            exec("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
                 ["ps-ex-\(idx)", provider, laterStamp, #"{"model":"excluded-\#(idx)"}"#])
            exec("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
                 ["pt-ex-\(idx)", "ps-ex-\(idx)", provider])
            exec("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
                 [
                     "pt-ex-\(idx)",
                     laterStamp,
                     laterStamp,
                     #"{"turnTokenUsage":{"inputTokens":9999,"outputTokens":999}}"#
                 ])
        }

        let after = reader.summarySync()
        XCTAssertEqual(after.daily[dayKey]?.count, 1)
        XCTAssertEqual(after.daily[dayKey]?["gemini-4-neon"]?.tokens, 500)
        XCTAssertEqual(reader.dailyRecomputeCount, 1)

        let coldAttrsAfterExcl = try FileManager.default.attributesOfItem(
            atPath: coldCacheURL.path(percentEncoded: false)
        )
        let coldMtimeAfterExcl = try XCTUnwrap(coldAttrsAfterExcl[.modificationDate] as? Date)
        XCTAssertEqual(coldMtimeAfterExcl.timeIntervalSince1970, coldSentinel.timeIntervalSince1970, accuracy: 2.0)

        // Backdate both cache file mtimes to verify subsequent idle refresh skips rewriting them
        let sentinelDate = Date(timeIntervalSinceNow: -120)
        for url in [coldCacheURL, hotCacheURL] {
            try FileManager.default.setAttributes(
                [.modificationDate: sentinelDate],
                ofItemAtPath: url.path(percentEncoded: false)
            )
        }
        _ = reader.summarySync()
        XCTAssertEqual(reader.databaseOpenCount, 2)

        for url in [coldCacheURL, hotCacheURL] {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            let mtime = try XCTUnwrap(attrs[.modificationDate] as? Date)
            XCTAssertEqual(mtime.timeIntervalSince1970, sentinelDate.timeIntervalSince1970, accuracy: 2.0)
        }
        XCTAssertEqual(reader.dailyRecomputeCount, 1)
    }

    func testT3ReaderShrinkAndWithoutRowIDFallback() throws {
        let dir = try makeTempDir()
        let now = Date()
        let stamp1 = utcISOString(for: now.addingTimeInterval(-120))
        let stamp2 = utcISOString(for: now.addingTimeInterval(-60))
        let dayKey = localDayString(for: now)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func exec(_ db: OpaquePointer?, _ sql: String, _ params: [String] = []) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            for (i, val) in params.enumerated() {
                sqlite3_bind_text(stmt, Int32(i + 1), val, -1, transient)
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        // Part A: Database shrink rebuilds full daily totals
        let shrinkURL = dir.appending(component: "shrink.sqlite")
        var shrinkDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(shrinkURL.path(percentEncoded: false), &shrinkDB), SQLITE_OK)
        defer { sqlite3_close(shrinkDB) }

        XCTAssertEqual(sqlite3_exec(shrinkDB, """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT, provider TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, provider_session_id TEXT, provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            provider_thread_id TEXT, started_at TEXT, completed_at TEXT, payload_json TEXT
        );
        """, nil, nil, nil), SQLITE_OK)

        exec(shrinkDB, "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
             ["ps-1", "antigravity", stamp1, #"{"model":"gemini-4-neon"}"#])
        exec(shrinkDB, "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
             ["pt-1", "ps-1", "antigravity"])
        for _ in 0 ..< 3 {
            exec(shrinkDB, "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
                 ["pt-1", stamp1, stamp1, #"{"turnTokenUsage":{"inputTokens":80,"outputTokens":20}}"#])
        }

        let shrinkReader = T3Reader(dbURL: shrinkURL, cacheName: nil)
        XCTAssertEqual(shrinkReader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 300)

        exec(shrinkDB, "DELETE FROM orchestration_v2_projection_provider_turns WHERE rowid > 1")
        let afterShrink = shrinkReader.summarySync().daily[dayKey]?["gemini-4-neon"]
        XCTAssertEqual(afterShrink?.messages, 1)
        XCTAssertEqual(afterShrink?.tokens, 100)

        // Part B: WITHOUT ROWID table falls back to full provider-filtered scan
        let noRowIDURL = dir.appending(component: "without_rowid.sqlite")
        var noRowIDDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(noRowIDURL.path(percentEncoded: false), &noRowIDDB), SQLITE_OK)
        defer { sqlite3_close(noRowIDDB) }

        XCTAssertEqual(sqlite3_exec(noRowIDDB, """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT, provider TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, provider_session_id TEXT, provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            turn_id TEXT PRIMARY KEY,
            provider_thread_id TEXT,
            started_at TEXT,
            completed_at TEXT,
            payload_json TEXT
        ) WITHOUT ROWID;
        """, nil, nil, nil), SQLITE_OK)

        exec(noRowIDDB, "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
             ["ps-1", "antigravity", stamp1, #"{"model":"gemini-4-neon"}"#])
        exec(noRowIDDB, "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
             ["pt-1", "ps-1", "antigravity"])
        exec(noRowIDDB, "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?, ?)",
             ["t-1", "pt-1", stamp1, stamp1, #"{"turnTokenUsage":{"inputTokens":120,"outputTokens":30}}"#])

        let noRowIDReader = T3Reader(dbURL: noRowIDURL, cacheName: nil)
        XCTAssertEqual(noRowIDReader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 150)

        exec(noRowIDDB, "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?, ?)",
             ["t-2", "pt-1", stamp2, stamp2, #"{"turnTokenUsage":{"inputTokens":200,"outputTokens":50}}"#])
        XCTAssertEqual(noRowIDReader.summarySync().daily[dayKey]?["gemini-4-neon"]?.tokens, 400)
    }

    func testT3ReaderMultiThousandRowRefreshPerformance() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "perf.sqlite")
        let cacheName = "test-t3-perf-\(UUID().uuidString).json"
        addTeardownBlock {
            ReaderDiskCache.removePartitioned(name: cacheName)
        }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        XCTAssertEqual(sqlite3_exec(db, """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT, provider TEXT, updated_at TEXT, payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT, provider_session_id TEXT, provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            provider_thread_id TEXT, started_at TEXT, completed_at TEXT, payload_json TEXT
        );
        """, nil, nil, nil), SQLITE_OK)

        let now = Date()
        let staleStamp = utcISOString(for: now.addingTimeInterval(-7200))
        let recentStamp = utcISOString(for: now.addingTimeInterval(-15))
        let staleDay = localDayString(for: now.addingTimeInterval(-7200))
        let recentDay = localDayString(for: now.addingTimeInterval(-15))
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        XCTAssertEqual(sqlite3_exec(db, "BEGIN TRANSACTION", nil, nil, nil), SQLITE_OK)

        var sessionStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(
            db, "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)", -1, &sessionStmt, nil
        ), SQLITE_OK)
        for i in 0 ..< 500 {
            let provider = (i % 2 == 0) ? "antigravity" : "claudeAgent"
            let modelJSON = (i % 2 == 0) ? #"{"model":"gemini-4-neon"}"# : #"{"model":"claude-opus-5"}"#
            sqlite3_reset(sessionStmt)
            sqlite3_bind_text(sessionStmt, 1, "ps-\(i)", -1, transient)
            sqlite3_bind_text(sessionStmt, 2, provider, -1, transient)
            sqlite3_bind_text(sessionStmt, 3, staleStamp, -1, transient)
            sqlite3_bind_text(sessionStmt, 4, modelJSON, -1, transient)
            XCTAssertEqual(sqlite3_step(sessionStmt), SQLITE_DONE)
        }
        sqlite3_finalize(sessionStmt)

        var threadStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(
            db, "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)", -1, &threadStmt, nil
        ), SQLITE_OK)
        for (tid, sid, provider) in [("pt-agy", "ps-0", "antigravity"), ("pt-claude", "ps-1", "claudeAgent")] {
            sqlite3_reset(threadStmt)
            sqlite3_bind_text(threadStmt, 1, tid, -1, transient)
            sqlite3_bind_text(threadStmt, 2, sid, -1, transient)
            sqlite3_bind_text(threadStmt, 3, provider, -1, transient)
            XCTAssertEqual(sqlite3_step(threadStmt), SQLITE_DONE)
        }
        sqlite3_finalize(threadStmt)

        let historicalPerProvider = 2500
        let payload = #"{"turnTokenUsage":{"inputTokens":100,"outputTokens":50,"cachedInputTokens":20}}"#
        var turnStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(
            db, "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)", -1, &turnStmt, nil
        ), SQLITE_OK)
        for i in 0 ..< (historicalPerProvider * 2) {
            let tid = (i % 2 == 0) ? "pt-agy" : "pt-claude"
            sqlite3_reset(turnStmt)
            sqlite3_bind_text(turnStmt, 1, tid, -1, transient)
            sqlite3_bind_text(turnStmt, 2, staleStamp, -1, transient)
            sqlite3_bind_text(turnStmt, 3, staleStamp, -1, transient)
            sqlite3_bind_text(turnStmt, 4, payload, -1, transient)
            XCTAssertEqual(sqlite3_step(turnStmt), SQLITE_DONE)
        }
        sqlite3_finalize(turnStmt)
        XCTAssertEqual(sqlite3_exec(db, "COMMIT", nil, nil, nil), SQLITE_OK)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let cold = reader.summarySync()
        XCTAssertTrue(cold.hosted.isEmpty)
        XCTAssertEqual(cold.daily[staleDay]?["gemini-4-neon"]?.messages, historicalPerProvider)
        XCTAssertEqual(cold.daily[staleDay]?["gemini-4-neon"]?.tokens, historicalPerProvider * 150)

        // Append one fresh turn and measure incremental refresh latency
        var appendStmt: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(
            db, "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)", -1, &appendStmt, nil
        ), SQLITE_OK)
        sqlite3_bind_text(appendStmt, 1, "pt-agy", -1, transient)
        sqlite3_bind_text(appendStmt, 2, recentStamp, -1, transient)
        sqlite3_bind_text(appendStmt, 3, recentStamp, -1, transient)
        sqlite3_bind_text(appendStmt, 4, payload, -1, transient)
        XCTAssertEqual(sqlite3_step(appendStmt), SQLITE_DONE)
        sqlite3_finalize(appendStmt)

        let incStart = Date()
        let incremental = reader.summarySync()
        let incElapsed = Date().timeIntervalSince(incStart)

        XCTAssertEqual(incremental.hosted.map(\.agentID), ["antigravity"])
        XCTAssertEqual(incremental.hosted.first?.model, "gemini-4-neon")
        let totalMessages = incremental.daily.values.compactMap { $0["gemini-4-neon"]?.messages }.reduce(0, +)
        let totalTokens = incremental.daily.values.compactMap { $0["gemini-4-neon"]?.tokens }.reduce(0, +)
        XCTAssertEqual(totalMessages, historicalPerProvider + 1)
        XCTAssertEqual(totalTokens, (historicalPerProvider + 1) * 150)
        XCTAssertNotNil(incremental.daily[recentDay]?["gemini-4-neon"])
        XCTAssertLessThan(incElapsed, 2.0)

        // Idle refresh should hit cache with no row scan
        let idleStart = Date()
        let idle = reader.summarySync()
        let idleElapsed = Date().timeIntervalSince(idleStart)
        let idleTokens = idle.daily.values.compactMap { $0["gemini-4-neon"]?.tokens }.reduce(0, +)
        XCTAssertEqual(idleTokens, (historicalPerProvider + 1) * 150)
        XCTAssertLessThan(idleElapsed, 2.0)
    }

    func testOpenChamberReaderLiveSessions() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "opencode.db")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        XCTAssertEqual(
            sqlite3_exec(db, "CREATE TABLE session_v2 (model TEXT, time_updated INTEGER);", nil, nil, nil),
            SQLITE_OK
        )
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func insert(_ modelJSON: String, _ ms: Int64) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO session_v2 VALUES (?, ?)", -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, modelJSON, -1, transient)
            sqlite3_bind_int64(stmt, 2, ms)
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        insert(#"{"id":"glm-5.3"}"#, nowMs)
        insert(#"{"id":"glm-5.3"}"#, nowMs - 60000) // duplicate model should collapse
        insert(#"{"id":"kimi-k3"}"#, nowMs - 120_000)
        insert(#"{"id":"old-model"}"#, nowMs - 2_000_000) // outside liveWindow (15m)

        let summary = OpenChamberReader(dbURL: dbURL).summarySync()
        XCTAssertEqual(summary.hosted.map(\.model), ["glm-5.3", "kimi-k3"])
        XCTAssertEqual(summary.hosted.map(\.agentID), ["opencode", "opencode"])
    }

    func testOpenChamberReaderEmptyTableSkipsCopyFallback() throws {
        let dir = try makeTempDir()
        let emptyDBURL = dir.appending(component: "empty-opencode.db")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(emptyDBURL.path(percentEncoded: false), &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(
            sqlite3_exec(db, "CREATE TABLE session_v2 (model TEXT, time_updated INTEGER);", nil, nil, nil),
            SQLITE_OK
        )

        var copiedPrefixes: [String] = []
        ReadOnlySQLite.onCopy = { copiedPrefixes.append($0) }
        defer { ReadOnlySQLite.onCopy = nil }

        // Empty session_v2 table returns empty summary on a single read without copying
        let emptySummary = OpenChamberReader(dbURL: emptyDBURL).summarySync()
        XCTAssertTrue(emptySummary.hosted.isEmpty)
        XCTAssertNil(emptySummary.lastActivity)
        XCTAssertTrue(copiedPrefixes.isEmpty)

        // Missing session_v2 table (deterministic SQLITE_ERROR) fails immediately without copying
        let brokenDBURL = dir.appending(component: "broken-opencode.db")
        var brokenDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(brokenDBURL.path(percentEncoded: false), &brokenDB), SQLITE_OK)
        defer { sqlite3_close(brokenDB) }
        XCTAssertEqual(sqlite3_exec(brokenDB, "CREATE TABLE other (id INTEGER);", nil, nil, nil), SQLITE_OK)

        let brokenSummary = OpenChamberReader(dbURL: brokenDBURL).summarySync()
        XCTAssertTrue(brokenSummary.hosted.isEmpty)
        XCTAssertNil(brokenSummary.lastActivity)
        XCTAssertTrue(copiedPrefixes.isEmpty)

        let tempContents = try FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory,
            includingPropertiesForKeys: nil
        )
        XCTAssertFalse(tempContents.contains { $0.lastPathComponent.hasPrefix("zmeter-openchamber-") })
    }

    func testJSONLStreamForEachLineChunkBoundariesAndIncompleteTail() throws {
        let dir = try makeTempDir()
        let file = dir.appending(component: "forward.jsonl")
        let initial = "{\"n\":1,\"text\":\"first-line\"}\r\n{\"n\":2,\"text\":\"partial"
        try initial.write(to: file, atomically: true, encoding: .utf8)

        var seen: [String] = []
        let offset1 = try JSONLStream.forEachLine(in: file, fromOffset: 0, chunkSize: 8) { data in
            let text = String(data: data, encoding: .utf8) ?? ""
            if text.hasSuffix("\"") || text.hasSuffix("}") {
                seen.append(text)
                return true
            }
            return false // reject incomplete tail
        }
        XCTAssertEqual(seen, ["{\"n\":1,\"text\":\"first-line\"}"])

        // Finish writing the second line without newline; retry from offset1
        let fh = try FileHandle(forUpdating: file)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data("-complete\"}\n{\"n\":3}".utf8))
        try fh.close()

        var resumed: [String] = []
        let offset2 = try JSONLStream.forEachLine(in: file, fromOffset: offset1, chunkSize: 8) { data in
            resumed.append(String(data: data, encoding: .utf8) ?? "")
            return true
        }
        XCTAssertEqual(resumed, ["{\"n\":2,\"text\":\"partial-complete\"}", "{\"n\":3}"])
        XCTAssertGreaterThan(offset2, offset1)
    }

    @MainActor
    func testMonthlyAndYearlyReportsPreserveReasoningAndCSVEscaping() {
        let todayKey = localDayString(for: Date())
        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 150),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 150, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "model,\"quoted\"",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 20, output: 30, cacheRead: 40, cacheWrite: 10, reasoning: 50
                            )
                        )
                    ]
                )
            ]
        )

        let snapshot = SnapshotBuilder.build(from: base)
        XCTAssertEqual(snapshot.months.first?.reasoning, 50)
        XCTAssertEqual(snapshot.years.first?.reasoning, 50)
        XCTAssertEqual(snapshot.months.first?.models.first?.reasoning, 50)
        XCTAssertEqual(snapshot.years.first?.models.first?.reasoning, 50)

        let csvData = ReportExporter.csvData(for: snapshot.months)
        let csv = String(decoding: csvData, as: UTF8.self)
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(csv.contains("\"model,\"\"quoted\"\"\""))
        XCTAssertTrue(csv.contains(",20,30,40,10,50,150"))

        let yearCsv = String(decoding: ReportExporter.yearCSVData(for: snapshot.years), as: UTF8.self)
        XCTAssertTrue(yearCsv.contains(",20,30,40,10,50,150"))
    }

    func testBundledIconsRegisteredInAgentBrand() throws {
        let testFile = URL(filePath: #filePath)
        let repoRoot = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let iconsDir = repoRoot.appending(path: "Resources/icons", directoryHint: .isDirectory)
        let files = try FileManager.default.contentsOfDirectory(at: iconsDir, includingPropertiesForKeys: nil)
        let stems = files
            .filter { ["png", "svg"].contains($0.pathExtension.lowercased()) }
            .map { $0.deletingPathExtension().lastPathComponent }
        XCTAssertFalse(stems.isEmpty)
        for stem in stems {
            XCTAssertTrue(
                AgentBrand.mono.contains(stem) || AgentBrand.full.contains(stem),
                "Bundled icon '\(stem)' is missing from AgentBrand.mono / AgentBrand.full"
            )
        }
    }

    func testFmtTokensFormatting() {
        XCTAssertEqual(Fmt.tokens(0), "0")
        XCTAssertEqual(Fmt.tokens(999), "999")
        XCTAssertEqual(Fmt.tokens(1000), "1.0K")
        XCTAssertEqual(Fmt.tokens(999_949), "999.9K")
        XCTAssertEqual(Fmt.tokens(999_950), "1.0M")
        XCTAssertEqual(Fmt.tokens(1_000_000), "1.0M")
        XCTAssertEqual(Fmt.tokens(99_949_999), "99.9M")
        XCTAssertEqual(Fmt.tokens(99_950_000), "100M")
        XCTAssertEqual(Fmt.tokens(100_000_000), "100M")
        XCTAssertEqual(Fmt.tokens(999_499_999), "999M")
        XCTAssertEqual(Fmt.tokens(999_500_000), "1.00B")
        XCTAssertEqual(Fmt.tokens(1_000_000_000), "1.00B")

        XCTAssertEqual(Fmt.tokens(-999), "-999")
        XCTAssertEqual(Fmt.tokens(-1000), "-1.0K")
        XCTAssertEqual(Fmt.tokens(-999_949), "-999.9K")
        XCTAssertEqual(Fmt.tokens(-999_950), "-1.0M")
        XCTAssertEqual(Fmt.tokens(-99_950_000), "-100M")
        XCTAssertEqual(Fmt.tokens(-999_500_000), "-1.00B")
        XCTAssertEqual(Fmt.tokens(Int.min), "-9223372036.85B")
    }

    func testStackedBarsHeightBudgetNeverOverflows() {
        var segments: [ModelSegment] = [
            ModelSegment(
                model: "m-lead-1",
                tokens: 50000,
                input: 0,
                output: 0,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            ),
            ModelSegment(
                model: "m-lead-2",
                tokens: 30000,
                input: 0,
                output: 0,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            ),
            ModelSegment(
                model: "m-lead-3",
                tokens: 15000,
                input: 0,
                output: 0,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            )
        ]
        for i in 4 ... 35 {
            segments.append(ModelSegment(
                model: "m-tail-\(i)", tokens: 200,
                input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
            ))
        }

        let barHeight: CGFloat = 84
        let gap: CGFloat = 1
        let slices = StackedBars.layoutSegments(segments, totalBarHeight: barHeight, minSliceHeight: 1.5, gap: gap)
        XCTAssertFalse(slices.isEmpty)
        XCTAssertTrue(slices.allSatisfy { $0.height >= 1.5 })
        XCTAssertLessThanOrEqual(slices.filter(\.isTail).count, 1)

        let totalRendered = slices.reduce(0) { $0 + $1.height } + CGFloat(max(0, slices.count - 1)) * gap
        XCTAssertLessThanOrEqual(totalRendered, barHeight + 0.01)

        // Tiny 2pt bar must collapse cleanly to a single slice within 2pt
        let tiny = StackedBars.layoutSegments(segments, totalBarHeight: 2, minSliceHeight: 1.5, gap: gap)
        XCTAssertEqual(tiny.count, 1)
        XCTAssertEqual(tiny[0].height, 2, accuracy: 0.001)
    }

    func testAgentStyleDarkLuminanceDetection() {
        XCTAssertTrue(AgentStyle.isDark("zcode"))
        XCTAssertTrue(AgentStyle.isDark("dsh"))
        XCTAssertTrue(AgentStyle.isDark("glm"))
        XCTAssertFalse(AgentStyle.isDark("kimi"))
        XCTAssertFalse(AgentStyle.isDark("claude"))
    }

    func testAntigravityAndCliStaySeparateInDisplayAndSubscriptions() throws {
        XCTAssertEqual(AgentStyle.displayName(for: "antigravity"), "Antigravity")
        XCTAssertEqual(AgentStyle.displayName(for: "antigravity-cli"), "Antigravity CLI")

        let json = """
        {
          "antigravity": [
            { "amount": 20, "currency": "usd", "cycle": "monthly" }
          ],
          "antigravity-cli": [
            { "amount": 50, "currency": "cny", "cycle": "monthly" }
          ]
        }
        """
        let decoded = SubscriptionPersistence.decode(from: Data(json.utf8))
        XCTAssertEqual(decoded["antigravity"]?.map(\.amount), [20])
        XCTAssertEqual(decoded["antigravity-cli"]?.map(\.amount), [50])

        let suiteName = "ZMeterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        SubscriptionPersistence.save(decoded, to: defaults)
        let reloaded = SubscriptionPersistence.load(from: defaults)
        XCTAssertEqual(reloaded["antigravity"]?.map(\.amount), [20])
        XCTAssertEqual(reloaded["antigravity-cli"]?.map(\.amount), [50])
    }

    func testTimePeriodBoundariesAndRollups() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 2 // Monday
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))

        func contrib(_ date: String, client: String = "omp", model: String = "glm-5.3", tokens: Int) -> GraphJSON
            .Contribution
        {
            GraphJSON.Contribution(
                date: date,
                totals: GraphJSON.Totals(tokens: tokens, messages: 1),
                clients: [
                    GraphJSON.ClientRow(
                        client: client,
                        modelId: model,
                        providerId: "zhipu-coding-plan",
                        tokens: GraphJSON.TokenBreakdown(
                            input: tokens / 2,
                            output: tokens / 4,
                            cacheRead: tokens - (tokens / 2) - (tokens / 4),
                            cacheWrite: 0,
                            reasoning: 0
                        )
                    )
                ]
            )
        }

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 1000 + 500 + 200 + 100 + 50 + 25),
            contributions: [
                contrib("2025-12-31", tokens: 1000), // prior year
                contrib("2026-10-15", tokens: 500), // same year, outside 30d
                contrib("2026-11-12", tokens: 200), // within 30d (Nov 10 .. Dec 9), prior month
                contrib("2026-12-01", tokens: 100), // same month, prior week
                contrib("2026-12-07", tokens: 50), // Monday of current week
                contrib("2026-12-09", tokens: 25) // today (Wednesday)
            ]
        )

        let snapshot = SnapshotBuilder.build(from: json, now: now, calendar: calendar)

        let day = snapshot.period(.day)
        XCTAssertEqual(day.granularity, .singleDay)
        XCTAssertEqual(day.bucket.tokens, 25)
        XCTAssertEqual(day.activeDays, 1)
        XCTAssertEqual(day.modelBars.count, 1)

        let week = snapshot.period(.week)
        XCTAssertEqual(week.granularity, .daily)
        XCTAssertEqual(week.startKey, "2026-12-07")
        XCTAssertEqual(week.bucket.tokens, 75) // Dec 7 (50) + Dec 9 (25)
        XCTAssertEqual(week.activeDays, 2)
        XCTAssertEqual(week.spanDays, 3)
        XCTAssertEqual(week.modelBars.count, 7)

        let month = snapshot.period(.month)
        XCTAssertEqual(month.granularity, .daily)
        XCTAssertEqual(month.bucket.tokens, 175) // Dec 1 + Dec 7 + Dec 9
        XCTAssertEqual(month.activeDays, 3)
        XCTAssertEqual(month.spanDays, 9)
        XCTAssertEqual(month.modelBars.count, 9)

        let year = snapshot.period(.year)
        XCTAssertEqual(year.granularity, .daily)
        XCTAssertEqual(year.startKey, "2026-01-01")
        XCTAssertEqual(year.endKey, "2026-12-09")
        XCTAssertEqual(year.bucket.tokens, 875) // 500 + 200 + 100 + 50 + 25
        XCTAssertEqual(year.activeDays, 5)
        XCTAssertEqual(year.modelBars.count, 343)
    }

    func testWeekAlwaysStartsOnMondayEvenWithSundayCalendar() throws {
        var sundayCalendar = Calendar(identifier: .gregorian)
        sundayCalendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        sundayCalendar.firstWeekday = 1 // Sunday

        func contrib(_ date: String, tokens: Int) -> GraphJSON.Contribution {
            GraphJSON.Contribution(
                date: date,
                totals: GraphJSON.Totals(tokens: tokens, messages: 1),
                clients: [
                    GraphJSON.ClientRow(
                        client: "omp",
                        modelId: "glm-5.3",
                        tokens: GraphJSON.TokenBreakdown(
                            input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                        )
                    )
                ]
            )
        }

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 1000),
            contributions: [
                contrib("2026-12-06", tokens: 400), // prior Sunday
                contrib("2026-12-07", tokens: 100), // Monday
                contrib("2026-12-13", tokens: 200), // Sunday
                contrib("2026-12-14", tokens: 300) // next Monday
            ]
        )

        // On Sunday 2026-12-13, the week must still be Mon 12-07 .. Sun 12-13
        let sundayNow = try XCTUnwrap(sundayCalendar.date(from: DateComponents(
            year: 2026,
            month: 12,
            day: 13,
            hour: 19
        )))
        let sundaySnap = SnapshotBuilder.build(from: json, now: sundayNow, calendar: sundayCalendar)
        let sundayWeek = sundaySnap.period(.week)
        XCTAssertEqual(sundayWeek.startKey, "2026-12-07")
        XCTAssertEqual(sundayWeek.endKey, "2026-12-13")
        XCTAssertEqual(sundayWeek.spanDays, 7)
        XCTAssertEqual(sundayWeek.previousStartKey, "2026-11-30")
        XCTAssertEqual(sundayWeek.previousEndKey, "2026-12-06")
        XCTAssertEqual(sundayWeek.bucket.tokens, 300) // 12-07 (100) + 12-13 (200)
        XCTAssertEqual(sundaySnap.week.tokens, 300)
        XCTAssertEqual(sundayWeek.previousTokens, 400) // 12-06 (400)

        // On Monday 2026-12-14, a new week Mon 12-14 .. Sun 12-20 begins
        let mondayNow = try XCTUnwrap(sundayCalendar.date(from: DateComponents(
            year: 2026,
            month: 12,
            day: 14,
            hour: 9
        )))
        let mondaySnap = SnapshotBuilder.build(from: json, now: mondayNow, calendar: sundayCalendar)
        let mondayWeek = mondaySnap.period(.week)
        XCTAssertEqual(mondayWeek.startKey, "2026-12-14")
        XCTAssertEqual(mondayWeek.endKey, "2026-12-20")
        XCTAssertEqual(mondayWeek.spanDays, 1)
        XCTAssertEqual(mondayWeek.previousStartKey, "2026-12-07")
        XCTAssertEqual(mondayWeek.previousEndKey, "2026-12-07")
        XCTAssertEqual(mondayWeek.bucket.tokens, 300) // 12-14 (300) only
        XCTAssertEqual(mondaySnap.week.tokens, 300)
        XCTAssertEqual(mondayWeek.previousTokens, 100) // 12-07 (100)
    }

    func testModelsByAgentPerPeriod() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))

        func row(_ client: String, _ model: String, _ tokens: Int) -> GraphJSON.ClientRow {
            GraphJSON.ClientRow(
                client: client,
                modelId: model,
                tokens: GraphJSON.TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
            )
        }

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 1000),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-08",
                    totals: GraphJSON.Totals(tokens: 600, messages: 3),
                    clients: [
                        row("omp", "z-ai/glm-5.3", 300),
                        row("omp", "gemini-4-neon-xhigh", 200),
                        row("zcode", "glm-5.3", 100)
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-09",
                    totals: GraphJSON.Totals(tokens: 400, messages: 2),
                    clients: [
                        row("omp", "glm-5.3-flash", 250),
                        row("zcode", "glm-5.4", 150)
                    ]
                )
            ]
        )

        let snapshot = SnapshotBuilder.build(from: json, now: now, calendar: calendar)
        let month = snapshot.period(.month)

        let ompModels = month.modelsByAgent["omp"] ?? []
        XCTAssertEqual(ompModels.map(\.model), ["glm-5.3", "glm-5.3-flash", "gemini-4-neon"])
        XCTAssertEqual(ompModels.map(\.tokens), [300, 250, 200])
        XCTAssertEqual(
            ompModels.reduce(0) { $0 + $1.tokens },
            month.agentTotals.first { $0.model == "omp" }?.tokens
        )

        let zcodeModels = month.modelsByAgent["zcode"] ?? []
        XCTAssertEqual(zcodeModels.map(\.model), ["glm-5.4", "glm-5.3"])
        XCTAssertEqual(zcodeModels.map(\.tokens), [150, 100])
        XCTAssertEqual(
            zcodeModels.reduce(0) { $0 + $1.tokens },
            month.agentTotals.first { $0.model == "zcode" }?.tokens
        )

        let ompBars = month.modelBars(forAgent: "omp")
        XCTAssertEqual(ompBars.count, 9)
        XCTAssertEqual(ompBars.first { $0.date == "2026-12-08" }?.totalTokens, 500)
        XCTAssertEqual(ompBars.first { $0.date == "2026-12-08" }?.segments.map(\.model), ["glm-5.3", "gemini-4-neon"])
        XCTAssertEqual(ompBars.first { $0.date == "2026-12-09" }?.totalTokens, 250)
    }

    @MainActor
    func testStatusBarQuotaModeAndBarFillHeight() throws {
        let json = """
        [
          {
            "provider": "Copilot",
            "plan": "Individual",
            "metrics": [
              {"label": "Chat", "remaining_percent": 100.0, "remaining_label": "200/200 left", "resets_at": "2027-01-01"}
            ]
          },
          {
            "provider": "Claude",
            "plan": "Max",
            "metrics": [
              {"label": "5h", "remaining_percent": 80.0, "remaining_label": null, "resets_at": null},
              {"label": "7d", "remaining_percent": 40.0, "remaining_label": null, "resets_at": null}
            ]
          },
          {
            "provider": "Z.ai",
            "plan": "GLM Coding Max",
            "metrics": [
              {"label": "Session", "remaining_percent": 95.0, "remaining_label": null, "resets_at": null},
              {"label": "Weekly", "remaining_percent": 12.0, "remaining_label": null, "resets_at": null}
            ]
          },
          {
            "provider": "Codex",
            "plan": "Plus",
            "metrics": [
              {"label": "5-hour", "remaining_percent": 60.0, "remaining_label": null, "resets_at": null},
              {"label": "Week", "remaining_percent": 50.0, "remaining_label": null, "resets_at": null}
            ]
          }
        ]
        """
        let entries = try JSONDecoder().decode([UsageEntry].self, from: Data(json.utf8))
        let all = QuotaParser.buildAll(from: entries)
        let copilot = try XCTUnwrap(all.first { $0.provider == "Copilot" })
        let zai = try XCTUnwrap(all.first { $0.provider == "Z.ai" })
        let claude = try XCTUnwrap(all.first { $0.provider == "Claude" })
        let codex = try XCTUnwrap(all.first { $0.provider == "Codex" })

        XCTAssertFalse(copilot.hasWindowQuota)
        XCTAssertTrue(zai.hasWindowQuota)
        XCTAssertEqual(claude.sessionRemainingPercent, 80.0)
        XCTAssertEqual(claude.weeklyRemainingPercent, 40.0)
        XCTAssertEqual(codex.sessionRemainingPercent, 60.0)
        XCTAssertEqual(codex.weeklyRemainingPercent, 50.0)

        XCTAssertEqual(StatusBarQuotaMode.resolve(from: []), .rings([], style: .rainbowSegments))
        XCTAssertEqual(StatusBarQuotaMode.resolve(from: [copilot]), .rings([], style: .rainbowSegments))
        XCTAssertEqual(StatusBarQuotaMode.resolve(from: [zai, copilot]), .rings([zai], style: .rainbowSegments))
        XCTAssertEqual(StatusBarQuotaMode.resolve(from: [zai, claude]), .rings([claude], style: .rainbowSegments))
        XCTAssertEqual(
            StatusBarQuotaMode.resolve(
                from: [zai, claude],
                context: QuotaDefaultContext(subscribedProviderKeys: ["z.ai"])
            ),
            .rings([zai], style: .rainbowSegments)
        )
        XCTAssertEqual(StatusBarQuotaMode.resolve(from: [claude, codex]), .rings([claude], style: .rainbowSegments))

        let threeCustom = QuotaDisplaySettings(
            statusBarStyle: .bars,
            statusBarProviderKeys: ["z.ai", "claude", "codex"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )
        XCTAssertEqual(
            StatusBarQuotaMode.resolve(from: [zai, copilot, claude, codex], settings: threeCustom),
            .bars([zai, claude, codex])
        )

        let ringsMulti = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .progressiveRainbow,
            statusBarProviderKeys: ["claude", "z.ai"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )
        XCTAssertEqual(
            StatusBarQuotaMode.resolve(from: [zai, claude, codex], settings: ringsMulti),
            .rings([claude, zai], style: .progressiveRainbow)
        )

        let ringsClassic = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .monochrome,
            statusBarProviderKeys: ["z.ai"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )
        XCTAssertEqual(
            StatusBarQuotaMode.resolve(from: [zai, claude], settings: ringsClassic),
            .rings([zai], style: .monochrome)
        )

        XCTAssertEqual(QuotaBars.fillHeight(percent: nil, totalHeight: 15), 0)
        XCTAssertEqual(QuotaBars.fillHeight(percent: 0, totalHeight: 15), 0)
        XCTAssertEqual(QuotaBars.fillHeight(percent: -10, totalHeight: 15), 0)
        XCTAssertEqual(QuotaBars.fillHeight(percent: 1, totalHeight: 15), 2, accuracy: 0.001)
        XCTAssertEqual(QuotaBars.fillHeight(percent: 50, totalHeight: 15), 7.5, accuracy: 0.001)
        XCTAssertEqual(QuotaBars.fillHeight(percent: 100, totalHeight: 15), 15, accuracy: 0.001)
        XCTAssertEqual(QuotaBars.fillHeight(percent: 150, totalHeight: 15), 15, accuracy: 0.001)

        // Reset countdown formatting
        let baseNow = Date(timeIntervalSince1970: 1_750_000_000)
        XCTAssertNil(Fmt.resetCountdown(until: nil, now: baseNow))
        XCTAssertEqual(Fmt.resetCountdown(until: baseNow.addingTimeInterval(-120), now: baseNow), "0m")
        XCTAssertEqual(Fmt.resetCountdown(until: baseNow, now: baseNow), "0m")
        XCTAssertEqual(Fmt.resetCountdown(until: baseNow.addingTimeInterval(30), now: baseNow), "1m")
        XCTAssertEqual(Fmt.resetCountdown(until: baseNow.addingTimeInterval(35 * 60), now: baseNow), "35m")
        XCTAssertEqual(
            Fmt.resetCountdown(until: baseNow.addingTimeInterval(4 * 3600 + 20 * 60), now: baseNow),
            "4h20m"
        )
        XCTAssertEqual(Fmt.resetCountdown(until: baseNow.addingTimeInterval(4 * 3600), now: baseNow), "4h")
        XCTAssertEqual(Fmt.resetCountdown(until: baseNow.addingTimeInterval(2 * 86400), now: baseNow), "2d")
        XCTAssertEqual(
            Fmt.resetCountdown(until: baseNow.addingTimeInterval(2 * 86400 + 5 * 3600), now: baseNow),
            "2d5h"
        )

        // Quota orientation conversion
        XCTAssertNil(StatusBarQuotaOrientation.remaining.displayedPercent(fromRemaining: nil))
        XCTAssertNil(StatusBarQuotaOrientation.used.displayedPercent(fromRemaining: .nan))
        XCTAssertEqual(
            try XCTUnwrap(StatusBarQuotaOrientation.remaining.displayedPercent(fromRemaining: 75)),
            75,
            accuracy: 0.001
        )
        XCTAssertEqual(
            try XCTUnwrap(StatusBarQuotaOrientation.used.displayedPercent(fromRemaining: 75)),
            25,
            accuracy: 0.001
        )
        XCTAssertEqual(
            try XCTUnwrap(StatusBarQuotaOrientation.used.displayedPercent(fromRemaining: -10)),
            100,
            accuracy: 0.001
        )
        XCTAssertEqual(
            try XCTUnwrap(StatusBarQuotaOrientation.used.displayedPercent(fromRemaining: 150)),
            0,
            accuracy: 0.001
        )
        let usedBarPercent = StatusBarQuotaOrientation.used.displayedPercent(fromRemaining: 75)
        XCTAssertEqual(QuotaBars.fillHeight(percent: usedBarPercent, totalHeight: 15), 3.75, accuracy: 0.001)

        // Readout modes & fallback behavior
        let quotaWithResets = ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 80,
            sessionResetsAt: baseNow.addingTimeInterval(4 * 3600 + 20 * 60),
            weeklyRemainingPercent: 40,
            weeklyResetsAt: baseNow.addingTimeInterval(2 * 86400),
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 80, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "7d", remainingPercent: 40, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let weeklyOnlyQuota = ProviderQuota(
            provider: "WeeklyOnly",
            plan: "Pro",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 35,
            weeklyResetsAt: baseNow.addingTimeInterval(2 * 86400),
            metrics: []
        )
        let pastResetQuota = ProviderQuota(
            provider: "Past",
            plan: "Pro",
            sessionRemainingPercent: 100,
            sessionResetsAt: baseNow.addingTimeInterval(-300),
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: []
        )

        let fullMode = StatusBarQuotaMode.rings([quotaWithResets])
        XCTAssertEqual(
            StatusBarView.readoutText(mode: fullMode, tokens: "12.3K", readoutMode: .tokens, now: baseNow),
            "12.3K"
        )
        XCTAssertEqual(
            StatusBarView.readoutText(
                mode: fullMode,
                tokens: "12.3K",
                readoutMode: .percent,
                quotaOrientation: .remaining,
                now: baseNow
            ),
            "80%"
        )
        XCTAssertEqual(
            StatusBarView.readoutText(
                mode: fullMode,
                tokens: "12.3K",
                readoutMode: .percent,
                quotaOrientation: .used,
                now: baseNow
            ),
            "20%"
        )
        XCTAssertEqual(
            StatusBarView.readoutText(mode: fullMode, tokens: "12.3K", readoutMode: .resetCountdown, now: baseNow),
            "4h20m"
        )
        XCTAssertEqual(
            StatusBarView.readoutText(
                mode: fullMode,
                tokens: "12.3K",
                readoutMode: .percentAndReset,
                quotaOrientation: .remaining,
                now: baseNow
            ),
            "80% · 4h20m"
        )
        XCTAssertEqual(
            StatusBarView.readoutText(
                mode: fullMode,
                tokens: "12.3K",
                readoutMode: .percentAndReset,
                quotaOrientation: .used,
                now: baseNow
            ),
            "20% · 4h20m"
        )
        XCTAssertNil(
            StatusBarView.readoutText(mode: fullMode, tokens: "12.3K", readoutMode: .iconOnly, now: baseNow)
        )

        let weeklyMode = StatusBarQuotaMode.rings([weeklyOnlyQuota])
        XCTAssertEqual(
            StatusBarView.readoutText(
                mode: weeklyMode,
                tokens: "12.3K",
                readoutMode: .percent,
                quotaOrientation: .used,
                now: baseNow
            ),
            "65%"
        )
        XCTAssertEqual(
            StatusBarView.readoutText(mode: weeklyMode, tokens: "12.3K", readoutMode: .resetCountdown, now: baseNow),
            "2d"
        )

        let pastMode = StatusBarQuotaMode.rings([pastResetQuota])
        XCTAssertEqual(
            StatusBarView.readoutText(mode: pastMode, tokens: "12.3K", readoutMode: .resetCountdown, now: baseNow),
            "0m"
        )

        let emptyMode = StatusBarQuotaMode.rings([])
        XCTAssertEqual(
            StatusBarView.readoutText(mode: emptyMode, tokens: "12.3K", readoutMode: .percent, now: baseNow),
            "—"
        )
        XCTAssertEqual(
            StatusBarView.readoutText(mode: emptyMode, tokens: "12.3K", readoutMode: .resetCountdown, now: baseNow),
            "—"
        )
        XCTAssertEqual(
            StatusBarView.readoutText(mode: emptyMode, tokens: "12.3K", readoutMode: .percentAndReset, now: baseNow),
            "—"
        )

        // Accessibility and tooltip orientation wording
        let a11yUsedEN = StatusBarView.accessibilityText(
            tokens: "12.3K",
            mode: fullMode,
            quotaOrientation: .used,
            now: baseNow,
            chinese: false
        )
        XCTAssertTrue(a11yUsedEN.contains("5h 20% used"))
        XCTAssertTrue(a11yUsedEN.contains("weekly 60% used"))
        let a11yUsedZH = StatusBarView.accessibilityText(
            tokens: "12.3K",
            mode: fullMode,
            quotaOrientation: .used,
            now: baseNow,
            chinese: true
        )
        XCTAssertTrue(a11yUsedZH.contains("5小时已用 20%"))
        XCTAssertTrue(a11yUsedZH.contains("本周已用 60%"))

        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 12300), contributions: [])
        )
        let usedTooltipEN = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [quotaWithResets],
            activeQuotas: [quotaWithResets],
            statusBarStyle: .bars,
            quotaOrientation: .used,
            chinese: false,
            now: baseNow
        )
        XCTAssertTrue(usedTooltipEN.contains(L("Bars used legend", chinese: false)))
        XCTAssertTrue(usedTooltipEN.contains("5h 20% used"))
        XCTAssertTrue(usedTooltipEN.contains("7d 60% used"))

        let usedTooltipZH = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [quotaWithResets],
            activeQuotas: [quotaWithResets],
            statusBarStyle: .rings,
            ringStyle: .monochrome,
            quotaOrientation: .used,
            chinese: true,
            now: baseNow
        )
        XCTAssertTrue(usedTooltipZH.contains(L("Rings used legend", chinese: true)))
        XCTAssertTrue(usedTooltipZH.contains("5h 已用 20%"))
        XCTAssertTrue(usedTooltipZH.contains("7d 已用 60%"))
    }

    func testSubscriptionSourceAttribution() throws {
        // Direct classification checks: Z.ai (Zhipu GLM)
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "zcode", rawModelId: "glm-5.4", canonicalModelId: "glm-5.4", providerId: "zhipu"),
            "z.ai"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "omp", rawModelId: "glm-5.3", canonicalModelId: "glm-5.3",
                          providerId: "zhipu-coding-plan"),
            "z.ai"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "claude", rawModelId: "glm-5.3", canonicalModelId: "glm-5.3", providerId: "zai"),
            "z.ai"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "dsh", rawModelId: "glm-5.3-flash", canonicalModelId: "glm-5.3-flash",
                          providerId: "zai-coding-cn"),
            "z.ai"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "opencode", rawModelId: "glm-5.3-flash", canonicalModelId: "glm-5.3-flash",
                          providerId: "zhipuai_coding_plan"),
            "z.ai"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "hermes", rawModelId: "glm-5.3-flash", canonicalModelId: "glm-5.3-flash",
                          providerId: "custom, zai"),
            "z.ai"
        )
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "hermes",
            rawModelId: "deepseek-v4-flash",
            canonicalModelId: "deepseek-v4-flash",
            providerId: "custom, zai"
        ))
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "autoclaw", rawModelId: "zai_auto", canonicalModelId: "zai_auto", providerId: nil),
            "z.ai"
        )
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "autoclaw",
            rawModelId: "qwen3.8-flash-next",
            canonicalModelId: "qwen3.8-flash-next",
            providerId: nil
        ))
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "deveco", rawModelId: "glm-5.3", canonicalModelId: "glm-5.3", providerId: nil),
            "z.ai"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "hermes",
                          rawModelId: #"{"base_url":"https://open.bigmodel.cn/api/coding/paas/v4","default":"glm-5.1"}"#,
                          canonicalModelId: "glm-5.1", providerId: "ollama_launch"),
            "z.ai"
        )

        // Direct classification checks: Google One
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "antigravity-cli", rawModelId: "gemini-4-neon", canonicalModelId: "gemini-4-neon",
                          providerId: "google"),
            "google-one"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "omp", rawModelId: "claude-opus-5-5", canonicalModelId: "claude-opus-5-5",
                          providerId: "google-antigravity"),
            "google-one"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "omp", rawModelId: "gemini-4-neon", canonicalModelId: "gemini-4-neon",
                          providerId: "google-ai-ultra"),
            "google-one"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "hermes", rawModelId: "gemini-4-hydrogen", canonicalModelId: "gemini-4-hydrogen",
                          providerId: "google, google_ai_ultra"),
            "google-one"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "antigravity", rawModelId: "claude-opus-5-5-high",
                          canonicalModelId: "claude-opus-5-5",
                          providerId: "anthropic"),
            "google-one"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "t3", rawModelId: "gemini-4-neon", canonicalModelId: "gemini-4-neon",
                          providerId: nil),
            "google-one"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "t3", rawModelId: "claude-opus-4-6", canonicalModelId: "claude-opus-4-6",
                          providerId: "google-antigravity"),
            "google-one"
        )

        // Direct classification checks: Claude (including T3 Claude with empty providerId)
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "claude", rawModelId: "claude-sonnet-4-5", canonicalModelId: "claude-sonnet-4-5",
                          providerId: "anthropic"),
            "claude"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "claude", rawModelId: "claude-sonnet-4-5", canonicalModelId: "claude-sonnet-4-5",
                          providerId: nil),
            "claude"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "opencode", rawModelId: "claude-sonnet-4-5", canonicalModelId: "claude-sonnet-4-5",
                          providerId: "anthropic"),
            "claude"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "t3", rawModelId: "claude-sonnet-4-5", canonicalModelId: "claude-sonnet-4-5",
                          providerId: nil),
            "claude"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "t3", rawModelId: "claude-opus-4-6", canonicalModelId: "claude-opus-4-6",
                          providerId: ""),
            "claude"
        )

        // Direct classification checks: Codex, Cursor, Copilot, Kimi, MiniMax, OpenCode Go, Cline, custom agents
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "codex", rawModelId: "gpt-5-codex", canonicalModelId: "gpt-5-codex",
                          providerId: "openai"),
            "codex"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "omp", rawModelId: "gpt-5-codex", canonicalModelId: "gpt-5-codex",
                          providerId: "openai-codex"),
            "codex"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "cursor", rawModelId: "claude-sonnet-4-5", canonicalModelId: "claude-sonnet-4-5",
                          providerId: nil),
            "cursor"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "cursor", rawModelId: "claude-sonnet-4-5", canonicalModelId: "claude-sonnet-4-5",
                          providerId: "anthropic"),
            "cursor"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "copilot", rawModelId: "gpt-4o", canonicalModelId: "gpt-4o",
                          providerId: "github-copilot"),
            "copilot"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "copilot", rawModelId: "claude-sonnet-4-5", canonicalModelId: "claude-sonnet-4-5",
                          providerId: nil),
            "copilot"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "kimi", rawModelId: "kimi-k2", canonicalModelId: "kimi-k2", providerId: nil),
            "kimi"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "omp", rawModelId: "kimi-k2", canonicalModelId: "kimi-k2", providerId: "kimi-code"),
            "kimi"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "omp", rawModelId: "minimax-m2", canonicalModelId: "minimax-m2",
                          providerId: "minimax"),
            "minimax"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "opencode", rawModelId: "glm-5", canonicalModelId: "glm-5",
                          providerId: "opencode-go"),
            "opencode-go"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "cline", rawModelId: "claude-sonnet-4-5", canonicalModelId: "claude-sonnet-4-5",
                          providerId: nil),
            "cline"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "cline", rawModelId: "claude-sonnet-4-5", canonicalModelId: "claude-sonnet-4-5",
                          providerId: "cline"),
            "cline"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "my-custom-agent", rawModelId: "custom-model", canonicalModelId: "custom-model",
                          providerId: nil),
            "my-custom-agent"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "my-custom-agent", rawModelId: "custom-model", canonicalModelId: "custom-model",
                          providerId: "my-custom-agent"),
            "my-custom-agent"
        )

        // Excluded third-party relays & web search
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "hermes",
            rawModelId: "z-ai/glm-5.3",
            canonicalModelId: "glm-5.3",
            providerId: "qiniu"
        ))
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "hermes",
            rawModelId: "zai-org/glm-5.2",
            canonicalModelId: "glm-5.2",
            providerId: "siliconflow"
        ))
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "omp",
            rawModelId: "cline-pass/glm-5.2",
            canonicalModelId: "glm-5.2",
            providerId: "clinepass"
        ))
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "pi",
            rawModelId: "auto/glm-5.3-flash",
            canonicalModelId: "glm-5.3-flash",
            providerId: "magpie"
        ))
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "hermes",
            rawModelId: "glm-5.2",
            canonicalModelId: "glm-5.2",
            providerId: "wecom_glm"
        ))
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "omp",
            rawModelId: "google",
            canonicalModelId: "google",
            providerId: "web"
        ))
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "cursor",
            rawModelId: "z-ai/glm-5.3",
            canonicalModelId: "glm-5.3",
            providerId: "qiniu"
        ))

        // Multi-provider precedence: Google One wins over Zhipu regardless of token order
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "hermes", rawModelId: "glm-5.3", canonicalModelId: "glm-5.3",
                          providerId: "zhipu, google"),
            "google-one"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "hermes", rawModelId: "glm-5.3", canonicalModelId: "glm-5.3",
                          providerId: "google, zhipu"),
            "google-one"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "hermes", rawModelId: "glm-5.3", canonicalModelId: "glm-5.3",
                          providerId: "zai-coding-cn, google-ai-ultra"),
            "google-one"
        )

        // Nil, empty, and whitespace/comma-only providerId handling & client fast paths
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "autoclaw", rawModelId: "glm-5.3", canonicalModelId: "glm-5.3", providerId: " , "),
            "z.ai"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "t3", rawModelId: "claude-opus-5-5", canonicalModelId: "claude-opus-5-5",
                          providerId: " , \n\t , "),
            "claude"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "t3", rawModelId: "gemini-4-neon", canonicalModelId: "gemini-4-neon",
                          providerId: " , \n\t , "),
            "google-one"
        )
        XCTAssertNil(SubscriptionAttribution.classify(
            client: "omp",
            rawModelId: "glm-5.3",
            canonicalModelId: "glm-5.3",
            providerId: " , "
        ))
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "hermes", rawModelId: "deepseek-v4", canonicalModelId: "deepseek-v4",
                          providerId: " , zai , "),
            "z.ai"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "  Gemini  ", rawModelId: "glm-5.3", canonicalModelId: "glm-5.3",
                          providerId: "zhipu"),
            "google-one"
        )
        XCTAssertEqual(
            SubscriptionAttribution
                .classify(client: "ANTIGRAVITY-CLI", rawModelId: "glm-5.3", canonicalModelId: "glm-5.3",
                          providerId: "zhipu"),
            "google-one"
        )

        // End-to-end SnapshotBuilder check
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))
        let todayKey = "2026-12-09"

        func clientRow(_ client: String, _ model: String, _ providerId: String?, _ tokens: Int) -> GraphJSON.ClientRow {
            GraphJSON.ClientRow(
                client: client,
                modelId: model,
                providerId: providerId,
                tokens: GraphJSON.TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
            )
        }

        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 2900),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 2900, messages: 8),
                    clients: [
                        clientRow("zcode", "glm-5.4", "zhipu", 500),
                        clientRow("omp", "claude-opus-5-5", "google-antigravity", 300),
                        clientRow("claude", "claude-sonnet-4-5", "anthropic", 600),
                        clientRow("t3", "claude-sonnet-4-5", nil, 350),
                        clientRow("opencode", "claude-sonnet-4-5", "anthropic", 250),
                        clientRow("hermes", "z-ai/glm-5.3", "qiniu", 900) // untracked relay
                    ]
                )
            ]
        )
        var ac = AutoClawSummary()
        ac.daily[todayKey] = [
            "zai_auto": DayModelUsage(messages: 1, input: 200, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0),
            "qwen3.8-flash-next": DayModelUsage(
                messages: 1,
                input: 100,
                output: 0,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            )
        ]
        var ag = AntigravitySummary()
        ag.daily[todayKey] = [
            "gemini-4-neon-high": DayModelUsage(
                messages: 1,
                input: 400,
                output: 0,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            )
        ]

        let snapshot = SnapshotBuilder.build(from: base, autoclaw: ac, antigravity: ag, now: now, calendar: calendar)
        let day = snapshot.period(.day)
        let zhipu = day.subscription(for: "z.ai")
        let google = day.subscription(for: "google-one")
        let claude = day.subscription(for: "claude")

        XCTAssertEqual(zhipu.bucket.tokens, 700) // zcode (500) + autoclaw zai_auto (200)
        XCTAssertEqual(day.subscription(for: "zcode").bucket.tokens, 700)
        XCTAssertEqual(zhipu.agents.map(\.model), ["zcode", "autoclaw"])

        XCTAssertEqual(google.bucket.tokens, 700) // antigravity (400) + omp google-antigravity (300); never T3 Claude
        XCTAssertEqual(google.agents.map(\.model), ["antigravity", "omp"])

        XCTAssertEqual(claude.bucket.tokens, 1200) // claude (600) + t3 (350) + opencode (250)
        XCTAssertEqual(claude.agents.map(\.model), ["claude", "t3", "opencode"])
        XCTAssertEqual(
            SubscriptionSectionView.contributingAgentsSummary(for: "claude", usage: claude),
            "Claude, T3, OpenCode"
        )
        // Multiple subscriptions mapped to the same canonical provider never double-count tokens.
        XCTAssertEqual(
            SubscriptionSectionView.deduplicatedAttributedTokens(for: ["zcode", "z.ai", "claude"], in: day),
            1900
        )

        XCTAssertEqual(day.bucket.tokens, 3600) // 2900 + 300 (autoclaw) + 400 (antigravity)

        // Zero-token rows keep subscriptionSource as nil
        let zeroTokenJSON = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 500),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 500, messages: 2),
                    clients: [
                        clientRow("zcode", "glm-5.4", "zhipu", 500),
                        clientRow("zcode", "glm-5.4", "zhipu", 0)
                    ]
                )
            ]
        )
        let zeroSnapshot = SnapshotBuilder.build(from: zeroTokenJSON, now: now, calendar: calendar)
        let rows = zeroSnapshot.dailyContributions.first?.rows ?? []
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].subscriptionSource, "z.ai")
        XCTAssertNil(rows[1].subscriptionSource)
    }

    func testTimePeriodDeltaPercent() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 2 // Monday
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))

        func contrib(_ date: String, _ tokens: Int) -> GraphJSON.Contribution {
            GraphJSON.Contribution(
                date: date,
                totals: GraphJSON.Totals(tokens: tokens, messages: 1),
                clients: [
                    GraphJSON.ClientRow(
                        client: "omp",
                        modelId: "glm-5.3",
                        tokens: GraphJSON.TokenBreakdown(
                            input: tokens,
                            output: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            reasoning: 0
                        )
                    )
                ]
            )
        }

        // Current windows on Wed 2026-12-09:
        // - day: 2026-12-09 (150) vs 2026-12-08 (100) => +50%
        // - week (Mon 12-07..Wed 12-09 = 150 + 50 = 200) vs prev Mon..Wed (11-30..12-02 = 300 + 100 = 400) => −50%
        //   (prev Fri 12-04 = 999 must be excluded from same-elapsed-week baseline)
        // - month (12-01..12-09 = 100 + 999 + 50 + 150 = 1299) vs Nov 1..9 (11-01 = 500, 11-09 = 500 = 1000) => +30%
        //   (11-15 = 8888 must be excluded from same-elapsed-month baseline)
        // - last30Days (11-10..12-09 = 8888 + 300 + 100 + 999 + 50 + 150 = 10487) vs (10-11..11-09 = 5000 + 500 + 500 =
        // 6000)
        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 16487),
            contributions: [
                contrib("2026-10-10", 7777), // outside prev 30d
                contrib("2026-10-15", 5000), // in prev 30d
                contrib("2026-11-01", 500), // in prev month & prev 30d
                contrib("2026-11-09", 500), // in prev month & prev 30d
                contrib("2026-11-15", 8888), // in current 30d, outside prev month same-elapsed
                contrib("2026-11-30", 300), // Monday of prev week
                contrib("2026-12-01", 100), // Tuesday of prev week & current month
                contrib("2026-12-04", 999), // Friday of prev week (excluded from week-to-date) & current month
                contrib("2026-12-08", 100), // yesterday & current week (zero on 12-09? no, 12-09 has 150 -> let's test)
                contrib("2026-12-09", 150) // today
            ]
        )

        let snapshot = SnapshotBuilder.build(from: json, now: now, calendar: calendar)

        let day = snapshot.period(.day)
        XCTAssertEqual(day.bucket.tokens, 150)
        XCTAssertEqual(day.previousTokens, 100)
        XCTAssertEqual(day.previousStartKey, "2026-12-08")
        XCTAssertEqual(day.previousEndKey, "2026-12-08")
        XCTAssertEqual(day.formattedDeltaPercent, "+50%")

        let week = snapshot.period(.week)
        XCTAssertEqual(week.bucket.tokens, 250) // 12-08 (100) + 12-09 (150)
        XCTAssertEqual(week.previousTokens, 400) // 11-30 (300) + 12-01 (100), excludes 12-04 (999)
        XCTAssertEqual(week.previousStartKey, "2026-11-30")
        XCTAssertEqual(week.previousEndKey, "2026-12-02")
        XCTAssertEqual(week.formattedDeltaPercent, "−38%") // (250-400)/400 = -37.5% -> −38%

        let month = snapshot.period(.month)
        XCTAssertEqual(month.bucket.tokens, 1349) // 12-01 (100) + 12-04 (999) + 12-08 (100) + 12-09 (150)
        XCTAssertEqual(month.previousTokens, 1000) // 11-01 (500) + 11-09 (500), excludes 11-15 (8888)
        XCTAssertEqual(month.previousStartKey, "2026-11-01")
        XCTAssertEqual(month.previousEndKey, "2026-11-09")
        XCTAssertEqual(month.formattedDeltaPercent, "+35%")

        let year = snapshot.period(.year)
        XCTAssertEqual(year.bucket.tokens, 24314)
        XCTAssertEqual(year.previousStartKey, "2025-01-01")
        XCTAssertEqual(year.previousEndKey, "2025-12-09")
        XCTAssertEqual(year.previousTokens, 0)
        XCTAssertNil(year.formattedDeltaPercent)

        // Month-end clamping: March 31 vs Feb 28 (non-leap 2026) + zero/flat/sub-1% formatting
        let mar31 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 31, hour: 12)))
        let clampJson = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 2005),
            contributions: [
                contrib("2026-02-28", 1000),
                contrib("2026-03-30", 1000),
                contrib("2026-03-31", 1005)
            ]
        )
        let clampSnap = SnapshotBuilder.build(from: clampJson, now: mar31, calendar: calendar)
        XCTAssertEqual(clampSnap.period(.month).previousStartKey, "2026-02-01")
        XCTAssertEqual(clampSnap.period(.month).previousEndKey, "2026-02-28")
        XCTAssertEqual(clampSnap.period(.month).previousTokens, 1000)
        XCTAssertEqual(clampSnap.period(.day).formattedDeltaPercent, "+<1%")
        XCTAssertNil(clampSnap.period(.week).formattedDeltaPercent) // zero baseline

        let flatSnap = SnapshotBuilder.build(
            from: GraphJSON(
                summary: GraphJSON.Summary(totalTokens: 200),
                contributions: [contrib("2026-12-08", 100), contrib("2026-12-09", 100)]
            ),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(flatSnap.period(.day).formattedDeltaPercent, "0%")
    }

    func testTreemapGridLayoutInvariantsAndSorting() {
        // 1. layoutReadable sorts descending and collapses tail past maxNamed or below minShare
        let wideBounds = CGRect(x: 0, y: 0, width: 1200, height: 600)
        let raw = [
            TreemapItem(id: "m-small", label: "m-small", tokens: 5, color: .gray), // < 1.5%
            TreemapItem(id: "m-mid", label: "m-mid", tokens: 200, color: .blue),
            TreemapItem(id: "m-big", label: "m-big", tokens: 790, color: .green),
            TreemapItem(id: "m-zero", label: "m-zero", tokens: 0, color: .red),
            TreemapItem(id: "m-tiny", label: "m-tiny", tokens: 5, color: .orange) // < 1.5%
        ]
        let prepared = TreemapGrid.layoutReadable(
            raw,
            in: wideBounds,
            maxNamed: 10,
            minShare: 0.015,
            otherLabel: "Other"
        ).map(\.item)
        XCTAssertEqual(prepared.map(\.id), ["m-big", "m-mid", TreemapGrid.tailID])
        XCTAssertEqual(prepared.map(\.tokens), [790, 200, 10])
        XCTAssertEqual(prepared.reduce(0) { $0 + $1.tokens }, 1000)
        XCTAssertTrue(prepared.last?.tooltip?.contains("m-small") == true)
        XCTAssertTrue(prepared.last?.tooltip?.contains("m-tiny") == true)

        // maxNamed cap also folds remaining items into Other
        let many = (1 ... 12).map { i in
            TreemapItem(id: "item-\(i)", label: "item-\(i)", tokens: 1000 - i * 10, color: .blue)
        }
        let capped = TreemapGrid.layoutReadable(
            many,
            in: wideBounds,
            maxNamed: 5,
            minShare: 0.01,
            otherLabel: "Other"
        ).map(\.item)
        XCTAssertEqual(capped.count, 6)
        XCTAssertEqual(capped.last?.id, TreemapGrid.tailID)
        XCTAssertEqual(capped.reduce(0) { $0 + $1.tokens }, many.reduce(0) { $0 + $1.tokens })

        // 2. Empty and single-item edge cases
        let bounds = CGRect(x: 0, y: 0, width: 316, height: 108)
        XCTAssertTrue(TreemapGrid.layout([], in: bounds).isEmpty)

        let single = [TreemapItem(id: "only", label: "only", tokens: 500, color: .blue)]
        let singleTiles = TreemapGrid.layout(single, in: bounds, gap: 2)
        XCTAssertEqual(singleTiles.count, 1)
        XCTAssertEqual(singleTiles[0].rect, bounds)

        // 3. Two equal items at gap = 0 split evenly
        let equal = [
            TreemapItem(id: "a", label: "a", tokens: 100, color: .blue),
            TreemapItem(id: "b", label: "b", tokens: 100, color: .green)
        ]
        let equalTiles = TreemapGrid.layout(equal, in: bounds, gap: 0)
        XCTAssertEqual(equalTiles.count, 2)
        XCTAssertEqual(equalTiles[0].rect.width, 158, accuracy: 0.01)
        XCTAssertEqual(equalTiles[0].rect.height, 108, accuracy: 0.01)
        XCTAssertEqual(equalTiles[1].rect.minX, 158, accuracy: 0.01)

        // 4. Multi-tile squarified layout invariants: area conservation, top-left largest, no overlap
        let multi = [
            TreemapItem(id: "1", label: "1", tokens: 500, color: .blue),
            TreemapItem(id: "2", label: "2", tokens: 260, color: .orange),
            TreemapItem(id: "3", label: "3", tokens: 120, color: .green),
            TreemapItem(id: "4", label: "4", tokens: 70, color: .pink),
            TreemapItem(id: "5", label: "5", tokens: 50, color: .purple)
        ]
        let gapZeroTiles = TreemapGrid.layout(multi, in: bounds, gap: 0)
        XCTAssertEqual(gapZeroTiles.count, 5)
        XCTAssertEqual(gapZeroTiles[0].rect.minX, 0, accuracy: 0.01)
        XCTAssertEqual(gapZeroTiles[0].rect.minY, 0, accuracy: 0.01)

        let boundsArea = Double(bounds.width * bounds.height)
        let areaSum = gapZeroTiles.reduce(0.0) { $0 + Double($1.rect.width * $1.rect.height) }
        XCTAssertEqual(areaSum, boundsArea, accuracy: 0.1)
        for tile in gapZeroTiles {
            let tileArea = Double(tile.rect.width * tile.rect.height)
            XCTAssertEqual(tileArea / boundsArea, tile.share, accuracy: 0.002)
        }

        let gappedTiles = TreemapGrid.layout(multi, in: bounds, gap: 2)
        XCTAssertEqual(gappedTiles.count, 5)
        for i in gappedTiles.indices {
            let r = gappedTiles[i].rect
            XCTAssertGreaterThanOrEqual(r.width, 1)
            XCTAssertGreaterThanOrEqual(r.height, 1)
            XCTAssertTrue(bounds.contains(r))
            for j in (i + 1) ..< gappedTiles.count {
                let inter = r.intersection(gappedTiles[j].rect)
                XCTAssertTrue(inter.isNull || inter.width <= 0.001 || inter.height <= 0.001)
            }
        }
    }

    func testTokenCompositionBarSegmentsAndWidths() {
        // Empty and negative edge cases
        XCTAssertTrue(TokenCompositionBar.segments(input: 0, output: 0, cacheRead: 0).isEmpty)
        XCTAssertTrue(TokenCompositionBar.segments(input: -10, output: 0, cacheRead: -5).isEmpty)
        XCTAssertTrue(TokenCompositionBar.widths(for: [], totalWidth: 300).isEmpty)

        // Single non-zero segment spans full width
        let single = TokenCompositionBar.segments(input: 0, output: 0, cacheRead: 500)
        XCTAssertEqual(single.count, 1)
        XCTAssertEqual(single[0].ratio, 1.0, accuracy: 0.0001)
        let singleWidths = TokenCompositionBar.widths(for: single, totalWidth: 300)
        XCTAssertEqual(singleWidths.count, 1)
        XCTAssertEqual(singleWidths[0], 300, accuracy: 0.01)

        // Extreme skew preserves minimum visible width and orders segments as cache -> in -> out
        let skewed = TokenCompositionBar.segments(input: 5, output: 1, cacheRead: 9994)
        XCTAssertEqual(skewed.map(\.id), ["cacheRead", "input", "output"])
        let withReasoning = TokenCompositionBar.segments(input: 100, output: 50, cacheRead: 700, reasoning: 40)
        XCTAssertEqual(withReasoning.map(\.id), ["cacheRead", "input", "reasoning", "output"])
        let withReasoningAndOther = TokenCompositionBar.segments(
            input: 100, output: 50, cacheRead: 700, reasoning: 40, other: 110
        )
        XCTAssertEqual(withReasoningAndOther.map(\.id), ["cacheRead", "input", "reasoning", "output", "other"])
        let gap: CGFloat = 1.5
        let widths = TokenCompositionBar.widths(for: skewed, totalWidth: 316, gap: gap, minSegmentWidth: 3)
        XCTAssertEqual(widths.count, 3)
        XCTAssertTrue(widths.allSatisfy { $0 >= 3 - 0.001 })
        let sum = widths.reduce(0, +) + CGFloat(widths.count - 1) * gap
        XCTAssertEqual(sum, 316, accuracy: 0.05)

        // Tiny container never produces negative widths or overflows
        let tiny = TokenCompositionBar.widths(for: skewed, totalWidth: 4, gap: gap, minSegmentWidth: 3)
        XCTAssertEqual(tiny.count, 3)
        XCTAssertTrue(tiny.allSatisfy { $0 >= 0 })
        XCTAssertLessThanOrEqual(tiny.reduce(0, +) + CGFloat(tiny.count - 1) * gap, 4.05)

        // Effective other filters <1% residual noise, excludes reasoning, keeps >=1% cacheWrite, and handles pure-other
        // totals
        XCTAssertEqual(TokenCompositionBar.effectiveOther(total: 1000, input: 100, output: 50, cacheRead: 845), 0)
        XCTAssertEqual(
            TokenCompositionBar.effectiveOther(total: 1000, input: 100, output: 50, cacheRead: 700, reasoning: 150),
            0
        )
        XCTAssertEqual(
            TokenCompositionBar.effectiveOther(total: 1000, input: 100, output: 50, cacheRead: 700, reasoning: 100),
            50
        )
        XCTAssertEqual(TokenCompositionBar.effectiveOther(total: 1000, input: 100, output: 50, cacheRead: 700), 150)
        XCTAssertEqual(TokenCompositionBar.effectiveOther(total: 500, input: 0, output: 0, cacheRead: 0), 500)
        XCTAssertEqual(TokenCompositionBar.effectiveOther(total: 0, input: 0, output: 0, cacheRead: 0), 0)
    }

    func testTreemapLabelLayoutTiers() {
        XCTAssertEqual(TreemapGrid.labelLayout(for: CGSize(width: 150, height: 100)), .full)
        XCTAssertEqual(TreemapGrid.labelLayout(for: CGSize(width: 72, height: 118)), .stacked)
        XCTAssertEqual(TreemapGrid.labelLayout(for: CGSize(width: 44, height: 44)), .compact)
        XCTAssertEqual(TreemapGrid.labelLayout(for: CGSize(width: 44, height: 32)), .compact)
        XCTAssertEqual(TreemapGrid.labelLayout(for: CGSize(width: 44, height: 31)), .percentOnly)
        XCTAssertEqual(TreemapGrid.labelLayout(for: CGSize(width: 75, height: 22)), .inlineStrip)
        XCTAssertEqual(TreemapGrid.labelLayout(for: CGSize(width: 24, height: 42)), .percentOnly)
        XCTAssertEqual(TreemapGrid.labelLayout(for: CGSize(width: 14, height: 12)), .none)
    }

    func testLocalizationEnglishDisambiguationAndChineseMapping() {
        XCTAssertEqual(L("Week (tab)", chinese: false), "Week")
        XCTAssertEqual(L("Month (tab)", chinese: false), "Month")
        XCTAssertEqual(L("cacheW (legend)", chinese: false), "cache write")
        XCTAssertEqual(L("reason (legend)", chinese: false), "reasoning")
        XCTAssertEqual(L("Week (tab)", chinese: true), "周")
        XCTAssertEqual(L("Month (tab)", chinese: true), "月")
        XCTAssertEqual(L("cacheW (legend)", chinese: true), "缓存写")
        XCTAssertEqual(L("reason (legend)", chinese: true), "推理")
        XCTAssertEqual(L("SETTINGS", chinese: true), "设置")
        XCTAssertEqual(L("Settings", chinese: true), "设置")
        XCTAssertEqual(L("POPOVER HEADER", chinese: true), "弹窗顶部栏")
        XCTAssertEqual(L("SETTINGS", chinese: false), "SETTINGS")
        XCTAssertEqual(L("Settings", chinese: false), "Settings")
        XCTAssertEqual(L("POPOVER HEADER", chinese: false), "POPOVER HEADER")
        XCTAssertEqual(L("Inner ring", chinese: false), "Inner ring")
        XCTAssertEqual(L("Segmented", chinese: false), "Segmented")
        XCTAssertEqual(L("Progressive", chinese: false), "Progressive")
        XCTAssertEqual(L("Classic", chinese: false), "Classic")
        XCTAssertEqual(L("Inner ring", chinese: true), "内环样式")
        XCTAssertEqual(L("Segmented", chinese: true), "彩虹七段")
        XCTAssertEqual(L("Progressive", chinese: true), "七色累加")
        XCTAssertEqual(L("Classic", chinese: true), "单色")
        XCTAssertEqual(L("Unpin", chinese: false), "Unpin")
        XCTAssertEqual(L("Pinned", chinese: false), "Pinned")
        XCTAssertEqual(L("Unpin", chinese: true), "取消固定")
        XCTAssertEqual(L("Pinned", chinese: true), "已固定")
    }

    @MainActor
    func testDashboardShareTextAndCountFormatting() {
        XCTAssertEqual(DashboardView.shareText(0, of: 0), "0%")
        XCTAssertEqual(DashboardView.shareText(0, of: 1000), "0%")
        XCTAssertEqual(DashboardView.shareText(5, of: 1000), "<1%")
        XCTAssertEqual(DashboardView.shareText(890, of: 1000), "89%")
        XCTAssertEqual(DashboardView.shareText(1000, of: 1000), "100%")
        XCTAssertEqual(DashboardView.countString(0), "0")
        XCTAssertTrue(DashboardView.countString(4006).contains("006"))
    }

    func testAgentStyleAntigravityCliContrastAndShortNames() {
        XCTAssertEqual(AgentStyle.shortName(for: "omp"), "OMP")
        XCTAssertEqual(AgentStyle.shortName(for: "antigravity"), "AG")
        XCTAssertEqual(AgentStyle.shortName(for: "antigravity-cli"), "AG CLI")
        XCTAssertEqual(AgentStyle.shortName(for: "claude"), "Claude")
        XCTAssertEqual(AgentStyle.shortName(for: "dsh"), "DSH")

        // Antigravity CLI must stay away from the muddy #999999 (~0.60) luminance cliff
        let cliRGB = NSColor(AgentStyle.color(for: "antigravity-cli")).usingColorSpace(.sRGB)
        XCTAssertNotNil(cliRGB)
        if let cliRGB {
            let lum = 0.299 * Double(cliRGB.redComponent)
                + 0.587 * Double(cliRGB.greenComponent)
                + 0.114 * Double(cliRGB.blueComponent)
            XCTAssertGreaterThan(lum, 0.24)
            XCTAssertLessThan(lum, 0.50)
        }
        // Antigravity CLI carries its own dark terminal disc fill, distinct from desktop Antigravity
        XCTAssertNotNil(AgentBrand.backgroundFills["antigravity-cli"])
        XCTAssertNil(AgentBrand.backgroundFills["antigravity"])
    }

    func testTreemapLayoutReadableFoldsBlankSliversAndResolvesShortLabels() {
        let bounds = CGRect(x: 0, y: 0, width: 316, height: 126)
        let skewed: [TreemapItem] = [
            TreemapItem(id: "a1", label: "Antigravity", shortLabel: "AG", tokens: 4500, color: .cyan),
            TreemapItem(id: "a2", label: "Claude Code", shortLabel: "Claude", tokens: 2000, color: .orange),
            TreemapItem(id: "a3", label: "ZCode", shortLabel: "ZCode", tokens: 1400, color: .black),
            TreemapItem(id: "a4", label: "Oh My Pi", shortLabel: "OMP", tokens: 800, color: .purple),
            TreemapItem(id: "a5", label: "Antigravity CLI", shortLabel: "AG CLI", tokens: 500, color: .teal),
            TreemapItem(id: "a6", label: "CodeBuddy", shortLabel: "Buddy", tokens: 300, color: .indigo),
            TreemapItem(id: "a7", label: "Hermes", shortLabel: "Hermes", tokens: 210, color: .pink),
            TreemapItem(id: "a8", label: "AutoClaw", shortLabel: "AutoClaw", tokens: 160, color: .green),
            TreemapItem(id: "a9", label: "DevEco", shortLabel: "DevEco", tokens: 80, color: .blue),
            TreemapItem(id: "a10", label: "Kimi", shortLabel: "Kimi", tokens: 50, color: .yellow)
        ]

        let tiles = TreemapGrid.layoutReadable(skewed, in: bounds, maxNamed: 10, minShare: 0.015, gap: 2.5)
        XCTAssertFalse(tiles.isEmpty)
        XCTAssertEqual(tiles.reduce(0) { $0 + $1.item.tokens }, skewed.reduce(0) { $0 + $1.tokens })
        for tile in tiles where !tile.item.isTail {
            XCTAssertNotEqual(
                TreemapGrid.labelLayout(for: tile.rect.size),
                .none,
                "Named tile '\(tile.item.label)' rendered as a blank sliver (\(tile.rect.size))"
            )
        }

        // Extreme 2-item skew folds unreadable sliver into Other
        let extreme = [
            TreemapItem(id: "lead", label: "Lead", tokens: 9970, color: .blue),
            TreemapItem(id: "tiny", label: "Tiny", tokens: 30, color: .pink)
        ]
        let extremeTiles = TreemapGrid.layoutReadable(extreme, in: bounds, maxNamed: 10, minShare: 0.001, gap: 2.5)
        XCTAssertEqual(extremeTiles.count, 2)
        XCTAssertTrue(extremeTiles.last?.item.isTail == true)

        // Short label substitution prevents mid-word truncation on narrow tiles
        let omp = TreemapItem(
            id: "omp",
            label: "Oh My Pi",
            shortLabel: "OMP",
            tokens: 100,
            color: .purple,
            iconClientID: "omp"
        )
        XCTAssertEqual(TreemapGrid.resolvedLabel(for: omp, size: CGSize(width: 40, height: 36), tier: .compact), "OMP")
        XCTAssertEqual(
            TreemapGrid.resolvedLabel(for: omp, size: CGSize(width: 120, height: 60), tier: .full),
            "Oh My Pi"
        )

        let agCli = TreemapItem(
            id: "antigravity-cli",
            label: "Antigravity CLI",
            shortLabel: "AG CLI",
            tokens: 100,
            color: .teal,
            iconClientID: "antigravity-cli"
        )
        XCTAssertEqual(
            TreemapGrid.resolvedLabel(for: agCli, size: CGSize(width: 54, height: 66), tier: .stacked),
            "AG CLI"
        )
        XCTAssertEqual(
            TreemapGrid.resolvedLabel(for: agCli, size: CGSize(width: 140, height: 64), tier: .full),
            "Antigravity CLI"
        )

        // Narrow-tall 31×59pt tile promotes AG CLI to compact (2-line "AG\nCLI" + pct)
        // while keeping unbroken long model names at percentOnly (never mid-word truncated)
        XCTAssertEqual(TreemapGrid.effectiveLabelLayout(for: agCli, size: CGSize(width: 31, height: 59)), .compact)
        XCTAssertEqual(
            TreemapGrid.resolvedLabel(for: agCli, size: CGSize(width: 31, height: 59), tier: .compact),
            "AG CLI"
        )
        let longModel = TreemapItem(id: "m1", label: "gemini-4-hydrogen", tokens: 100, color: .blue)
        XCTAssertEqual(
            TreemapGrid.effectiveLabelLayout(for: longModel, size: CGSize(width: 31, height: 59)),
            .percentOnly
        )

        // Sub-10pt blank Other tail sliver folds the smallest named tile into Other when head.count > 1
        let tinyTailCase = [
            TreemapItem(id: "a", label: "Alpha", tokens: 5000, color: .blue),
            TreemapItem(id: "b", label: "Beta", tokens: 4000, color: .green),
            TreemapItem(id: "c", label: "Gamma", tokens: 960, color: .orange),
            TreemapItem(id: "d", label: "Delta", tokens: 40, color: .pink)
        ]
        let tinyTailTiles = TreemapGrid.layoutReadable(
            tinyTailCase,
            in: bounds,
            maxNamed: 10,
            minShare: 0.015,
            gap: 2.5
        )
        XCTAssertEqual(tinyTailTiles.reduce(0) { $0 + $1.item.tokens }, 10000)
        for tile in tinyTailTiles {
            if tile.item.isTail {
                XCTAssertGreaterThanOrEqual(
                    tile.rect.width,
                    10,
                    "Tail tile rendered as sub-10pt sliver: \(tile.rect.size)"
                )
                XCTAssertGreaterThanOrEqual(
                    tile.rect.height,
                    10,
                    "Tail tile rendered as sub-10pt sliver: \(tile.rect.size)"
                )
            } else {
                XCTAssertNotEqual(TreemapGrid.effectiveLabelLayout(for: tile.item, size: tile.rect.size), .none)
            }
        }
    }

    func testTreemapTailFoldingAndNarrowPercent() {
        // Two dominant agents (~49% + ~46%) with a ~5% tail must keep both dominant tiles separate
        // instead of swallowing the 46% tile into Other.
        let cardBounds = CGRect(x: 0, y: 0, width: 312, height: 122)
        let twoDominantWithTail: [TreemapItem] = [
            TreemapItem(id: "antigravity", label: "Antigravity", shortLabel: "AG", tokens: 526_000_000, color: .cyan),
            TreemapItem(id: "deveco", label: "DevEco", shortLabel: "DevEco", tokens: 497_000_000, color: .blue),
            TreemapItem(id: "pi", label: "Pi", shortLabel: "Pi", tokens: 42_200_000, color: .red),
            TreemapItem(
                id: "antigravity-cli",
                label: "Antigravity CLI",
                shortLabel: "AG CLI",
                tokens: 14_200_000,
                color: .teal
            ),
            TreemapItem(id: "hermes", label: "Hermes", shortLabel: "Hermes", tokens: 697_600, color: .pink)
        ]
        let twoDominantTiles = TreemapGrid.layoutReadable(
            twoDominantWithTail,
            in: cardBounds,
            maxNamed: 10,
            minShare: 0.015,
            gap: 2.5
        )
        XCTAssertEqual(twoDominantTiles.map(\.id), ["antigravity", "deveco", TreemapGrid.tailID])
        XCTAssertEqual(twoDominantTiles.last?.share ?? 0, 57_097_600.0 / 1_080_097_600.0, accuracy: 0.001)
        if let tailTile = twoDominantTiles.last {
            XCTAssertTrue(TreemapGrid.fitsTailPercent("5%", size: tailTile.rect.size))
        }
        XCTAssertFalse(TreemapGrid.fitsTailPercent("5%", size: CGSize(width: 9, height: 119.5)))

        // Even when the tail bar is <10pt wide, a 49% named tile must never be folded into Other
        let twoEqualMajorAndTinyTail: [TreemapItem] = [
            TreemapItem(id: "a", label: "Alpha", tokens: 4900, color: .blue),
            TreemapItem(id: "b", label: "Beta", tokens: 4900, color: .green),
            TreemapItem(id: "c", label: "Gamma", tokens: 200, color: .orange)
        ]
        let protectedTiles = TreemapGrid.layoutReadable(
            twoEqualMajorAndTinyTail,
            in: cardBounds,
            maxNamed: 10,
            minShare: 0.015,
            gap: 2.5
        )
        XCTAssertEqual(protectedTiles.map(\.id), ["a", "b", TreemapGrid.tailID])
        XCTAssertEqual(protectedTiles.last?.share ?? 0, 0.02, accuracy: 0.001)
    }

    func testTreemapLayoutReadablePartitionsAndSortsWithoutFolding() {
        let wideBounds = CGRect(x: 0, y: 0, width: 1200, height: 600)
        let rawItems: [TreemapItem] = [
            TreemapItem(id: "tie-b", label: "Beta", tokens: 200, color: .green),
            TreemapItem(id: "tiny-one", label: "TinyOne", tokens: 10, color: .gray),
            TreemapItem(id: "top", label: "Alpha", tokens: 500, color: .blue),
            TreemapItem(id: "zero", label: "Zero", tokens: 0, color: .red),
            TreemapItem(id: "negative", label: "Negative", tokens: -25, color: .pink),
            TreemapItem(id: "tie-a", label: "Apex", tokens: 200, color: .cyan),
            TreemapItem(id: "overflow", label: "Overflow", tokens: 80, color: .orange),
            TreemapItem(id: "tiny-two", label: "TinyTwo", tokens: 10, color: .purple)
        ]

        let tiles = TreemapGrid.layoutReadable(
            rawItems,
            in: wideBounds,
            maxNamed: 3,
            minShare: 0.02,
            gap: 2.5,
            otherLabel: "Other"
        )

        XCTAssertEqual(tiles.map(\.item.id), ["top", "tie-a", "tie-b", TreemapGrid.tailID])
        XCTAssertEqual(tiles.map(\.item.tokens), [500, 200, 200, 100])
        XCTAssertEqual(tiles.reduce(0) { $0 + $1.item.tokens }, 1000)

        // Edge cases: non-positive tokens, non-positive bounds, and first item below minShare
        let nonPositive = [TreemapItem(id: "zero", label: "Zero", tokens: 0, color: .gray)]
        XCTAssertTrue(TreemapGrid.layoutReadable(nonPositive, in: wideBounds).isEmpty)
        XCTAssertTrue(TreemapGrid.layoutReadable(rawItems, in: .zero).isEmpty)

        let equalPair = [
            TreemapItem(id: "first", label: "First", tokens: 500, color: .blue),
            TreemapItem(id: "second", label: "Second", tokens: 500, color: .green)
        ]
        let highThresholdTiles = TreemapGrid.layoutReadable(
            equalPair,
            in: wideBounds,
            maxNamed: 2,
            minShare: 0.9,
            otherLabel: "Other"
        )
        XCTAssertEqual(highThresholdTiles.map(\.item.id), ["first", TreemapGrid.tailID])
        XCTAssertEqual(highThresholdTiles.map(\.item.tokens), [500, 500])
    }

    func testTreemapTileAppearanceContrastAndSeparation() throws {
        let agentIDs = [
            "antigravity", "antigravity-cli", "claude", "omp", "hermes",
            "zcode", "dsh", "kimi", "codex", "autoclaw", "deveco"
        ]
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            for (idx, color) in ModelColor.palette.enumerated() {
                let app = TreemapTileAppearance.resolve(color: color, isTail: false, colorScheme: scheme)
                let contrast = TreemapTileAppearance.wcagContrast(
                    app.effectiveSurfaceLuminance,
                    app.primaryTextLuminance
                )
                XCTAssertGreaterThanOrEqual(
                    contrast,
                    4.5,
                    "ModelColor.palette[\(idx)] contrast too low in \(scheme): \(contrast)"
                )
            }
            for id in agentIDs {
                let app = TreemapTileAppearance.resolve(
                    color: AgentStyle.color(for: id),
                    isTail: false,
                    colorScheme: scheme
                )
                let contrast = TreemapTileAppearance.wcagContrast(
                    app.effectiveSurfaceLuminance,
                    app.primaryTextLuminance
                )
                XCTAssertGreaterThanOrEqual(
                    contrast,
                    4.5,
                    "AgentStyle(\(id)) contrast too low in \(scheme): \(contrast)"
                )
            }

            let tail = TreemapTileAppearance.resolve(color: .gray, isTail: true, colorScheme: scheme)
            let tailContrast = TreemapTileAppearance.wcagContrast(
                tail.effectiveSurfaceLuminance,
                tail.primaryTextLuminance
            )
            XCTAssertGreaterThanOrEqual(tailContrast, 4.5, "Tail tile contrast too low in \(scheme): \(tailContrast)")

            let zcode = TreemapTileAppearance.resolve(
                color: AgentStyle.color(for: "zcode"),
                isTail: false,
                colorScheme: scheme
            )
            XCTAssertGreaterThan(
                abs(zcode.effectiveSurfaceLuminance - tail.effectiveSurfaceLuminance),
                0.015,
                "zcode should remain visually distinct from Other tail tile in \(scheme)"
            )

            let ag = TreemapTileAppearance.resolve(
                color: AgentStyle.color(for: "antigravity"),
                isTail: false,
                colorScheme: scheme
            )
            let agCli = TreemapTileAppearance.resolve(
                color: AgentStyle.color(for: "antigravity-cli"),
                isTail: false,
                colorScheme: scheme
            )
            let agTop = try XCTUnwrap(NSColor(ag.topFill).usingColorSpace(.sRGB))
            let agCliTop = try XCTUnwrap(NSColor(agCli.topFill).usingColorSpace(.sRGB))
            let dist = hypot(
                Double(agTop.redComponent - agCliTop.redComponent),
                hypot(
                    Double(agTop.greenComponent - agCliTop.greenComponent),
                    Double(agTop.blueComponent - agCliTop.blueComponent)
                )
            )
            XCTAssertGreaterThan(
                dist,
                0.06,
                "antigravity and antigravity-cli top fills should stay visually distinct in \(scheme) (dist=\(dist))"
            )
        }
    }

    @MainActor
    func testPeriodDeltaAndModelTooltipsLocalizationAndRounding() {
        let enDelta = DashboardView.formatPeriodDeltaTooltip(
            prefix: "vs yest",
            range: "12/11",
            previousTokens: 1_000_000,
            currentTokens: 1_250_000,
            deltaText: "+25%",
            chinese: false
        )
        XCTAssertEqual(enDelta, "vs yest (12/11): 1.0M → 1.3M (+25%)")
        XCTAssertFalse(enDelta.contains("（"))
        XCTAssertFalse(enDelta.contains("）"))

        let zhDelta = DashboardView.formatPeriodDeltaTooltip(
            prefix: "较昨日",
            range: "12/11",
            previousTokens: 1_000_000,
            currentTokens: 1_250_000,
            deltaText: "+25%",
            chinese: true
        )
        XCTAssertEqual(zhDelta, "较昨日（12/11）：1.0M → 1.3M（+25%）")

        // Rounding + <1% consistency (input 0.4% -> <1%, cacheRead 89.6% -> 90%, not truncated 0%/89%)
        let seg = ModelSegment(
            model: "gemini-4-neon",
            tokens: 1000,
            input: 4,
            output: 50,
            cacheRead: 896,
            cacheWrite: 40,
            reasoning: 10
        )
        let enModelTip = DashboardView.formatModelTooltip(seg, clients: ["antigravity-cli"], chinese: false)
        XCTAssertTrue(enModelTip.contains("Antigravity CLI"))
        XCTAssertTrue(enModelTip.contains("cache 896 (90%)"))
        XCTAssertTrue(enModelTip.contains("in 4 (<1%)"))
        XCTAssertTrue(enModelTip.contains("reasoning 10 (1%)"))
        XCTAssertTrue(enModelTip.contains("out 50 (5%)"))
        XCTAssertTrue(enModelTip.contains("cache write 40 (4%)"))
        let cIdx = enModelTip.range(of: "cache 896")?.lowerBound
        let iIdx = enModelTip.range(of: "in 4")?.lowerBound
        let rIdx = enModelTip.range(of: "reasoning 10")?.lowerBound
        let oIdx = enModelTip.range(of: "out 50")?.lowerBound
        if let cIdx, let iIdx, let rIdx, let oIdx {
            XCTAssertLessThan(cIdx, iIdx)
            XCTAssertLessThan(iIdx, rIdx)
            XCTAssertLessThan(rIdx, oIdx)
        } else {
            XCTFail("Expected cache, in, reasoning, and out ranges in model tooltip")
        }

        XCTAssertEqual(L("Net income", chinese: true), "净收益")
        XCTAssertEqual(L("other (legend)", chinese: false), "other")
        XCTAssertEqual(L("other (legend)", chinese: true), "其他")
        XCTAssertEqual(L("subscriptions (kpi)", chinese: false), "subscriptions")
        XCTAssertEqual(L("subscriptions (kpi)", chinese: true), "订阅费用")
    }

    @MainActor
    func testReportCardViewRendersMultiSlotSubsAndEmptyEdgeCase() {
        let report = MonthReport(
            key: "2026-12",
            tokens: 1_000_000,
            input: 100_000,
            output: 50000,
            cacheRead: 700_000,
            reasoning: 100_000,
            messages: 1234,
            agents: [
                MonthlyAgentRow(
                    id: "antigravity",
                    tokens: 600_000,
                    input: 60000,
                    output: 30000,
                    cacheRead: 420_000,
                    reasoning: 60000,
                    messages: 800,
                    activeDays: 10,
                    models: [
                        ModelSegment(
                            model: "gemini-4-neon",
                            tokens: 600_000,
                            input: 60000,
                            output: 30000,
                            cacheRead: 420_000,
                            cacheWrite: 30000,
                            reasoning: 60000
                        )
                    ]
                ),
                MonthlyAgentRow(
                    id: "zcode",
                    tokens: 400_000,
                    input: 40000,
                    output: 20000,
                    cacheRead: 280_000,
                    reasoning: 40000,
                    messages: nil,
                    activeDays: 8,
                    models: [
                        ModelSegment(
                            model: "glm-5.4",
                            tokens: 400_000,
                            input: 40000,
                            output: 20000,
                            cacheRead: 280_000,
                            cacheWrite: 20000,
                            reasoning: 40000
                        )
                    ]
                )
            ],
            models: [
                ModelSegment(
                    model: "gemini-4-neon",
                    tokens: 600_000,
                    input: 60000,
                    output: 30000,
                    cacheRead: 420_000,
                    cacheWrite: 30000,
                    reasoning: 60000
                ),
                ModelSegment(
                    model: "glm-5.4",
                    tokens: 400_000,
                    input: 40000,
                    output: 20000,
                    cacheRead: 280_000,
                    cacheWrite: 20000,
                    reasoning: 40000
                )
            ],
            days: [
                DayContribution(
                    date: "2026-12-10",
                    segments: [
                        ModelSegment(
                            model: "antigravity",
                            tokens: 600_000,
                            input: 0,
                            output: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            reasoning: 0
                        ),
                        ModelSegment(
                            model: "zcode",
                            tokens: 400_000,
                            input: 0,
                            output: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            reasoning: 0
                        )
                    ],
                    totalTokens: 1_000_000
                )
            ],
            prev: ReportPrev(key: "2026-11", tokens: 800_000, messages: 1000, activeDays: 20),
            colorOrder: ["antigravity", "zcode"]
        )
        let subs: [String: [AgentSubscription]] = [
            "antigravity": [
                AgentSubscription(amount: 480, currency: .cny, cycle: .monthly),
                AgentSubscription(amount: 280, currency: .cny, cycle: .monthly)
            ],
            "zcode": [
                AgentSubscription(amount: 375, currency: .cny, cycle: .monthly),
                AgentSubscription(amount: -385, currency: .cny, cycle: .monthly)
            ]
        ]

        let renderer = ImageRenderer(
            content: ReportCardView(data: report, generatedAt: Date(), subscriptions: subs)
        )
        renderer.scale = 2
        XCTAssertNotNil(renderer.nsImage)
        XCTAssertEqual(Int(renderer.nsImage?.size.width.rounded() ?? 0), 640)
        XCTAssertGreaterThan(renderer.nsImage?.size.height ?? 0, 200)

        // Yearly report with both multi-slot and single-slot monthly subscriptions
        let yearReport = YearReport(
            key: "2026",
            tokens: 1_500_000,
            input: 150_000,
            output: 75000,
            cacheRead: 1_050_000,
            reasoning: 150_000,
            messages: 2468,
            activeDays: 30,
            agents: report.agents + [
                MonthlyAgentRow(
                    id: "claude",
                    tokens: 500_000,
                    input: 50000,
                    output: 25000,
                    cacheRead: 350_000,
                    reasoning: 50000,
                    messages: 400,
                    activeDays: 12,
                    models: [
                        ModelSegment(
                            model: "claude-sonnet-4-6",
                            tokens: 500_000,
                            input: 50000,
                            output: 25000,
                            cacheRead: 350_000,
                            cacheWrite: 25000,
                            reasoning: 50000
                        )
                    ]
                )
            ],
            models: report.models + [
                ModelSegment(
                    model: "claude-sonnet-4-6",
                    tokens: 500_000,
                    input: 50000,
                    output: 25000,
                    cacheRead: 350_000,
                    cacheWrite: 25000,
                    reasoning: 50000
                )
            ],
            chart: [
                DayContribution(
                    date: "2026-12",
                    segments: [
                        ModelSegment(
                            model: "antigravity",
                            tokens: 600_000,
                            input: 0,
                            output: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            reasoning: 0
                        ),
                        ModelSegment(
                            model: "claude",
                            tokens: 500_000,
                            input: 0,
                            output: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            reasoning: 0
                        ),
                        ModelSegment(
                            model: "zcode",
                            tokens: 400_000,
                            input: 0,
                            output: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            reasoning: 0
                        )
                    ],
                    totalTokens: 1_500_000
                )
            ],
            prev: ReportPrev(key: "2025", tokens: 1_200_000, messages: 2000, activeDays: 100)
        )
        var yearSubs = subs
        yearSubs["claude"] = [AgentSubscription(amount: 140, currency: .cny, cycle: .monthly)]
        let yearRenderer = ImageRenderer(
            content: ReportCardView(data: yearReport, generatedAt: Date(), subscriptions: yearSubs)
        )
        yearRenderer.scale = 2
        XCTAssertNotNil(yearRenderer.nsImage)
        XCTAssertEqual(Int(yearRenderer.nsImage?.size.width.rounded() ?? 0), 640)

        if let auditDir = ProcessInfo.processInfo.environment["ZMETER_AUDIT_DIR"], !auditDir.isEmpty {
            let dir = URL(filePath: auditDir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, cg) in [
                ("synthetic-month-other.png", renderer.cgImage),
                ("synthetic-year-subs.png", yearRenderer.cgImage)
            ] {
                if let cg,
                   let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
                {
                    try? png.write(to: dir.appending(component: name))
                }
            }
        }

        // Empty edge case must render cleanly without division-by-zero
        let empty = MonthReport(key: "2026-12")
        let emptyRenderer = ImageRenderer(
            content: ReportCardView(data: empty, generatedAt: Date(), subscriptions: [:])
        )
        emptyRenderer.scale = 1
        XCTAssertNotNil(emptyRenderer.nsImage)
    }

    @MainActor
    func testDashboardEdgeStatesRenderEmptyPeriodsBannersAndLongQuotaLabels() {
        let store = Store()
        store.snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        )
        store.liveAgents = []
        store.subscriptions = [:]
        store.errorMessage = "Refresh failed: tokscale timed out after 30s"
        store.exportNotice = Store.ExportNotice(url: URL(filePath: "/tmp/ZMeter-2026-12.png"))
        store.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            statusBarProviderKeys: [],
            todayCardProviderKeys: ["enterprise gateway"],
            hasCustomized: true
        )
        store.quotas = [
            ProviderQuota(
                provider: "Enterprise Gateway",
                plan: "Pro",
                sessionRemainingPercent: nil,
                sessionResetsAt: nil,
                weeklyRemainingPercent: nil,
                weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(
                        label: "Chat",
                        remainingPercent: nil,
                        remainingLabel: "200 / 200 remaining",
                        resetsAt: nil
                    ),
                    QuotaMetricItem(
                        label: "Completions",
                        remainingPercent: nil,
                        remainingLabel: "1,250 / 5,000 requests",
                        resetsAt: nil
                    ),
                    QuotaMetricItem(label: "Premium", remainingPercent: 8, remainingLabel: "Low balance", resetsAt: nil)
                ]
            )
        ]

        let auditDir = ProcessInfo.processInfo.environment["ZMETER_AUDIT_DIR"]
        for (name, scheme, appearanceName) in [
            ("edge-dark", ColorScheme.dark, NSAppearance.Name.darkAqua),
            ("edge-light", ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let root = DashboardView()
                .environmentObject(store)
                .environment(\.colorScheme, scheme)
                .background(scheme == .dark ? Color(white: 0.14) : Color(white: 0.94))
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 1000)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            let size = NSSize(width: ZMetrics.popoverWidth, height: max(fit.height, 400))
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmap rep for \(name)")
                continue
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            XCTAssertGreaterThan(rep.pixelsWide, 300)
            XCTAssertGreaterThan(rep.pixelsHigh, 300)

            if let auditDir, !auditDir.isEmpty,
               let png = rep.representation(using: .png, properties: [:])
            {
                let dir = URL(filePath: auditDir)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? png.write(to: dir.appending(component: "\(name).png"))
            }
        }
    }

    @MainActor
    func testModelColorIconClientIDMapping() throws {
        // Google (Gemini vs Gemma)
        XCTAssertEqual(ModelColor.iconClientID(for: "gemini-4-hydrogen"), "gemini")
        XCTAssertEqual(ModelColor.iconClientID(for: "antigravity/gemini-4-neon"), "gemini")
        XCTAssertEqual(ModelColor.iconClientID(for: "gemma4:e4b"), "google")
        // Anthropic & OpenAI
        XCTAssertEqual(ModelColor.iconClientID(for: "claude-opus-5-5"), "claude")
        XCTAssertEqual(ModelColor.iconClientID(for: "openrouter/anthropic/claude-opus-4"), "claude")
        XCTAssertEqual(ModelColor.iconClientID(for: "gpt-5.5"), "codex")
        XCTAssertEqual(ModelColor.iconClientID(for: "o3-mini"), "codex")
        // Zhipu / Z.ai
        XCTAssertEqual(ModelColor.iconClientID(for: "glm-5.4"), "zai")
        XCTAssertEqual(ModelColor.iconClientID(for: "zai_auto"), "zai")
        XCTAssertEqual(ModelColor.iconClientID(for: "zai_glm-5.3-flash"), "zai")
        // DeepSeek (including gateway & abbreviated aliases)
        XCTAssertEqual(ModelColor.iconClientID(for: "deepseek-v4.1-flash"), "deepseek")
        XCTAssertEqual(ModelColor.iconClientID(for: "dsv4-flash-vision"), "deepseek")
        XCTAssertEqual(ModelColor.iconClientID(for: "sn-deepseek-v4-1-flash"), "deepseek")
        // Alibaba Qwen & Moonshot Kimi
        XCTAssertEqual(ModelColor.iconClientID(for: "qwen3.8-max"), "qwen")
        XCTAssertEqual(ModelColor.iconClientID(for: "qwq-32b"), "qwen")
        XCTAssertEqual(ModelColor.iconClientID(for: "kimi-k2.6"), "kimi")
        XCTAssertEqual(ModelColor.iconClientID(for: "k3"), "kimi")
        XCTAssertEqual(ModelColor.iconClientID(for: "k3.1-pro"), "kimi")
        // Tencent Hunyuan, NVIDIA, SenseTime, StepFun, MiniMax, iFlytek, Ant Group
        XCTAssertEqual(ModelColor.iconClientID(for: "hy4-flash"), "hunyuan")
        XCTAssertEqual(ModelColor.iconClientID(for: "hy4flash"), "hunyuan")
        XCTAssertEqual(ModelColor.iconClientID(for: "hy3"), "hunyuan")
        XCTAssertEqual(ModelColor.iconClientID(for: "nemotron-3.5-super-vl-120b-a12b"), "nvidia")
        XCTAssertEqual(ModelColor.iconClientID(for: "sensenova-6.8-flash-lite"), "sensenova")
        XCTAssertEqual(ModelColor.iconClientID(for: "sn-sensenova-6-8-flash-lite"), "sensenova")
        XCTAssertEqual(ModelColor.iconClientID(for: "step-3.7-flash"), "stepfun")
        XCTAssertEqual(ModelColor.iconClientID(for: "step-5-preview"), "stepfun")
        XCTAssertEqual(ModelColor.iconClientID(for: "minimax-m3"), "minimax")
        XCTAssertEqual(ModelColor.iconClientID(for: "astron-code-latest"), "spark")
        XCTAssertEqual(ModelColor.iconClientID(for: "ling-3.0-flash"), "ling")
        // Xiaomi, xAI, Meta, Mistral, ByteDance, Baidu, Cohere, Perplexity, OpenRouter, Liquid, Amazon, Meituan
        XCTAssertEqual(ModelColor.iconClientID(for: "mimo-v2"), "micode")
        XCTAssertEqual(ModelColor.iconClientID(for: "grok-4"), "grok")
        XCTAssertEqual(ModelColor.iconClientID(for: "llama-4-maverick"), "meta")
        XCTAssertEqual(ModelColor.iconClientID(for: "devstral-2"), "mistral")
        XCTAssertEqual(ModelColor.iconClientID(for: "doubao-1.5-pro"), "doubao")
        XCTAssertEqual(ModelColor.iconClientID(for: "ernie-4.5"), "wenxin")
        XCTAssertEqual(ModelColor.iconClientID(for: "command-a"), "cohere")
        XCTAssertEqual(ModelColor.iconClientID(for: "sonar-pro"), "perplexity")
        XCTAssertEqual(ModelColor.iconClientID(for: "openrouter/free"), "openrouter")
        XCTAssertEqual(ModelColor.iconClientID(for: "lfm-2.5-2.6b"), "liquid")
        XCTAssertEqual(ModelColor.iconClientID(for: "nova-pro"), "nova")
        XCTAssertEqual(ModelColor.iconClientID(for: "longcat-flash"), "longcat")
        // Unaffiliated generic model falls back cleanly to nil
        XCTAssertNil(ModelColor.iconClientID(for: "dots-3-note-preview"))

        // Verify every ModelVendor has a registered brand mark and non-blank icon asset
        let testFile = URL(filePath: #filePath)
        let iconsDir = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources/icons", directoryHint: .isDirectory)
        for vendor in ModelVendor.allCases {
            let id = vendor.iconID
            XCTAssertTrue(
                AgentBrand.mono.contains(id) || AgentBrand.full.contains(id),
                "ModelVendor \(vendor) iconID '\(id)' missing from AgentBrand"
            )
            let svgURL = iconsDir.appending(component: "\(id).svg")
            let pngURL = iconsDir.appending(component: "\(id).png")
            let assetURL = FileManager.default.fileExists(atPath: svgURL.path(percentEncoded: false)) ? svgURL : pngURL
            XCTAssertTrue(
                FileManager.default.fileExists(atPath: assetURL.path(percentEncoded: false)),
                "Missing icon asset for ModelVendor \(vendor) (\(id))"
            )
            let img = try XCTUnwrap(NSImage(contentsOf: assetURL), "Failed to load \(assetURL.lastPathComponent)")
            let canvas = 32
            let sRGB = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let ctx = try XCTUnwrap(CGContext(
                data: nil, width: canvas, height: canvas,
                bitsPerComponent: 8, bytesPerRow: canvas * 4, space: sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            img.draw(
                in: NSRect(x: 0, y: 0, width: canvas, height: canvas),
                from: .zero,
                operation: .sourceOver,
                fraction: 1
            )
            NSGraphicsContext.restoreGraphicsState()
            let data = try XCTUnwrap(ctx.data)
            let bytes = data.bindMemory(to: UInt8.self, capacity: canvas * canvas * 4)
            let opaquePixels = (0 ..< (canvas * canvas)).filter { bytes[$0 * 4 + 3] > 8 }.count
            XCTAssertGreaterThan(opaquePixels, 10, "Icon \(assetURL.lastPathComponent) rendered blank")
        }
    }

    func testOmpUsageParserAndMultiSourceMerge() throws {
        let ompJSON = """
        {
          "generatedAt": 1797150608126,
          "reports": [
            {
              "provider": "google-antigravity",
              "plan": "AI Ultra",
              "limits": [
                {
                  "id": "google-antigravity:google:default:gemini-5h",
                  "label": "Gemini",
                  "scope": { "provider": "google-antigravity", "windowId": "5h", "modelFamily": "gemini" },
                  "window": { "id": "5h", "label": "5 Hour", "durationMs": 18000000, "resetsAt": 1794491569000 },
                  "amount": { "usedFraction": 0.25, "remainingFraction": 0.75, "unit": "percent" },
                  "status": "ok"
                },
                {
                  "id": "google-antigravity:google:default:gemini-weekly",
                  "label": "Gemini",
                  "scope": { "provider": "google-antigravity", "windowId": "weekly", "modelFamily": "gemini" },
                  "window": { "id": "weekly", "label": "Weekly", "durationMs": 604800000, "resetsAt": 1794624894000 },
                  "amount": { "usedFraction": 0.80, "unit": "percent" },
                  "status": "ok"
                },
                {
                  "id": "google-antigravity:google-argon:default:gemini-argon-wtu-weekly",
                  "label": "Gemini (Argon)",
                  "scope": { "provider": "google-antigravity", "windowId": "weekly" },
                  "window": { "id": "weekly", "label": "Weekly", "durationMs": 604800000 },
                  "amount": { "usedFraction": 1.0, "unit": "percent" },
                  "status": "exhausted"
                },
                {
                  "id": "google-antigravity:openai:default:3p-weekly",
                  "label": "Claude & GPT (shared)",
                  "scope": { "provider": "google-antigravity", "windowId": "weekly" },
                  "window": { "id": "weekly", "label": "Weekly", "durationMs": 604800000 },
                  "amount": { "usedFraction": 1.0, "unit": "percent" },
                  "status": "exhausted"
                },
                {
                  "id": "google-antigravity:anthropic:default:3p-weekly",
                  "label": "Claude & GPT (shared)",
                  "scope": { "provider": "google-antigravity", "windowId": "weekly" },
                  "window": { "id": "weekly", "label": "Weekly", "durationMs": 604800000 },
                  "amount": { "usedFraction": 1.0, "unit": "percent" },
                  "status": "exhausted"
                }
              ]
            },
            {
              "provider": "zhipu-coding-plan",
              "plan": "GLM Max",
              "limits": [
                {
                  "id": "zhipu:5h",
                  "label": "5h",
                  "window": { "id": "5h", "label": "5h", "durationMs": 18000000 },
                  "amount": { "remainingFraction": 0.60, "unit": "percent" }
                }
              ]
            }
          ],
          "accountsWithoutUsage": [
            {
              "provider": "google-ai-ultra",
              "type": "oauth",
              "email": "secret@example.com",
              "accountId": "123456"
            },
            {
              "provider": "kimi-code",
              "type": "oauth",
              "email": "secret2@example.com"
            }
          ]
        }
        """

        let parsed = try OmpUsageParser.parse(data: Data(ompJSON.utf8))
        XCTAssertEqual(parsed.quotas.map(\.canonicalKey), ["google-one", "z.ai"])

        let google = try XCTUnwrap(parsed.quotas.first { $0.canonicalKey == "google-one" })
        XCTAssertEqual(google.provider, "Google One")
        XCTAssertEqual(google.plan, "AI Ultra")
        XCTAssertEqual(try XCTUnwrap(google.sessionRemainingPercent), 75.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(google.weeklyRemainingPercent), 20.0, accuracy: 0.01)
        XCTAssertEqual(google.sessionResetsAt?.timeIntervalSince1970 ?? 0, 1_794_491_569.0, accuracy: 0.1)
        XCTAssertEqual(google.weeklyResetsAt?.timeIntervalSince1970 ?? 0, 1_794_624_894.0, accuracy: 0.1)
        // Duplicate Claude & GPT (shared) across openai/anthropic is deduplicated
        XCTAssertEqual(google.metrics.count, 4)

        // google-one already produced a live report, so only Kimi remains in unavailableProviders (zero PII)
        XCTAssertEqual(parsed.unavailableProviders, ["Kimi"])

        let tokscaleZai = ProviderQuota(
            provider: "Z.ai",
            plan: "GLM Coding Max",
            sessionRemainingPercent: 99,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 10,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "Session", remainingPercent: 99, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Weekly", remainingPercent: 10, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let copilot = ProviderQuota(
            provider: "Copilot",
            plan: "Individual",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Chat", remainingPercent: 100, remainingLabel: nil, resetsAt: nil)]
        )

        let merged = QuotaParser.merge(tokscale: [copilot, tokscaleZai], omp: parsed.quotas)
        XCTAssertEqual(merged.map(\.canonicalKey), ["google-one", "z.ai", "copilot"])
        // tokscale wins on canonicalKey collision when both have window quota
        let mergedZai = try XCTUnwrap(merged.first { $0.canonicalKey == "z.ai" })
        XCTAssertEqual(try XCTUnwrap(mergedZai.sessionRemainingPercent), 99.0, accuracy: 0.01)
    }

    func testAgyUsageParserAndMergePriority() throws {
        let agyJSON = """
        {
          "conversation_id": "",
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.9233068823814392,
                      "reset_time": "2026-12-20T06:45:22Z"
                    },
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.9697921872138977,
                      "reset_time": "2026-12-13T17:21:17Z"
                    }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {
                      "id": "3p-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 1
                    },
                    {
                      "id": "3p-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 1
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let parsed = try XCTUnwrap(try AgyUsageParser.parse(data: Data(agyJSON.utf8)))
        XCTAssertEqual(parsed.canonicalKey, "google-one")
        XCTAssertEqual(parsed.provider, "Google One")
        XCTAssertEqual(try XCTUnwrap(parsed.sessionRemainingPercent), 96.9792, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(parsed.weeklyRemainingPercent), 92.3307, accuracy: 0.01)
        XCTAssertNotNil(parsed.sessionResetsAt)
        XCTAssertNotNil(parsed.weeklyResetsAt)
        XCTAssertEqual(
            parsed.metrics.map(\.label),
            ["5h", "Weekly", "Claude & GPT · 5h", "Claude & GPT · Weekly"]
        )

        let errorJSON = #"{"status":"ERROR","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.5}]}]}}}"#
        XCTAssertNil(try AgyUsageParser.parse(data: Data(errorJSON.utf8)))

        let emptyGroupsJSON = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#
        XCTAssertNil(try AgyUsageParser.parse(data: Data(emptyGroupsJSON.utf8)))

        let zai = ProviderQuota(
            provider: "Z.ai",
            plan: "GLM Coding Max",
            sessionRemainingPercent: 80,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 50,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Session", remainingPercent: 80, remainingLabel: nil, resetsAt: nil)]
        )
        let ompGoogle = ProviderQuota(
            provider: "Google One",
            plan: "AI Ultra",
            sessionRemainingPercent: 40,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 30,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: 40, remainingLabel: nil, resetsAt: nil)]
        )

        let merged = QuotaParser.merge(tokscale: [zai], omp: [ompGoogle], agy: [parsed])
        XCTAssertEqual(merged.map(\.canonicalKey), ["google-one", "z.ai"])
        let mergedGoogle = try XCTUnwrap(merged.first { $0.canonicalKey == "google-one" })
        XCTAssertEqual(try XCTUnwrap(mergedGoogle.sessionRemainingPercent), 96.9792, accuracy: 0.01)
    }

    func testQuotaDisplaySettingsConstraintsDeduplicationAndPersistence() throws {
        let zai = ProviderQuota(
            provider: "Z.ai", plan: "GLM",
            sessionRemainingPercent: 90, sessionResetsAt: nil,
            weeklyRemainingPercent: 40, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Session", remainingPercent: 90, remainingLabel: nil, resetsAt: nil)]
        )
        let google = ProviderQuota(
            provider: "Google One", plan: "AI Ultra",
            sessionRemainingPercent: 70, sessionResetsAt: nil,
            weeklyRemainingPercent: 25, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: 70, remainingLabel: nil, resetsAt: nil)]
        )
        let claude = ProviderQuota(
            provider: "Claude", plan: "Max",
            sessionRemainingPercent: 80, sessionResetsAt: nil,
            weeklyRemainingPercent: 50, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: 80, remainingLabel: nil, resetsAt: nil)]
        )
        let codex = ProviderQuota(
            provider: "Codex", plan: "Plus",
            sessionRemainingPercent: 60, sessionResetsAt: nil,
            weeklyRemainingPercent: 30, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5-hour", remainingPercent: 60, remainingLabel: nil, resetsAt: nil)]
        )
        let copilot = ProviderQuota(
            provider: "Copilot", plan: "Individual",
            sessionRemainingPercent: nil, sessionResetsAt: nil,
            weeklyRemainingPercent: nil, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Chat", remainingPercent: 100, remainingLabel: nil, resetsAt: nil)]
        )

        let detected = [zai, google, claude, codex, copilot]
        let zaiGoogleSubContext = QuotaDefaultContext(
            subscribedProviderKeys: ["zcode", "antigravity"],
            providerTokenUsage: ["z.ai": 5000, "google-one": 2000]
        )

        // 1. Default uncustomized ranks dynamically: configured subscriptions -> highest usage -> alphabetical
        var settings = QuotaDisplaySettings.default
        XCTAssertEqual(settings.resolvedStatusBarQuotas(from: detected).map(\.canonicalKey), ["claude"])
        XCTAssertEqual(
            settings.resolvedStatusBarQuotas(
                from: detected,
                context: QuotaDefaultContext(subscribedProviderKeys: ["codex", "claude"])
            ).map(\.canonicalKey),
            ["claude", "codex"]
        )
        XCTAssertEqual(
            settings.resolvedStatusBarQuotas(
                from: detected,
                context: QuotaDefaultContext(
                    subscribedProviderKeys: ["codex", "claude"],
                    providerTokenUsage: ["codex": 9000, "claude": 3000]
                )
            ).map(\.canonicalKey),
            ["codex", "claude"]
        )
        XCTAssertEqual(
            settings.resolvedStatusBarQuotas(
                from: detected,
                context: QuotaDefaultContext(
                    subscribedProviderKeys: [],
                    providerTokenUsage: ["codex": 8000, "google-one": 4000, "z.ai": 1000]
                )
            ).map(\.canonicalKey),
            ["codex", "google-one"]
        )
        XCTAssertEqual(
            settings.resolvedStatusBarQuotas(from: detected, context: zaiGoogleSubContext).map(\.canonicalKey),
            ["z.ai", "google-one"]
        )
        XCTAssertEqual(settings.resolvedTodayCardQuotas(from: detected, context: zaiGoogleSubContext), [])

        // Changing style, ringStyle, readoutMode, or quotaOrientation alone does not freeze the provider list
        XCTAssertEqual(settings.readoutMode, .tokens)
        XCTAssertEqual(settings.quotaOrientation, .remaining)
        settings.statusBarStyle = .bars
        settings.ringStyle = .progressiveRainbow
        settings.setReadoutMode(.percentAndReset)
        settings.setQuotaOrientation(.used)
        XCTAssertFalse(settings.hasCustomized)
        XCTAssertEqual(settings.ringStyle, .progressiveRainbow)
        XCTAssertEqual(settings.readoutMode, .percentAndReset)
        XCTAssertEqual(settings.quotaOrientation, .used)
        XCTAssertEqual(
            settings.resolvedStatusBarQuotas(from: detected, context: zaiGoogleSubContext).map(\.canonicalKey),
            ["z.ai", "google-one"]
        )

        // Fallback when subscriptions and usage are absent: picks first window provider alphabetically
        XCTAssertEqual(settings.resolvedStatusBarQuotas(from: [copilot, codex, claude]).map(\.canonicalKey), ["claude"])

        // 2. Adding up to 3 providers succeeds; 4th is rejected (and freezes hasCustomized = true)
        settings.toggleStatusBarProvider("claude", detected: detected, context: zaiGoogleSubContext)
        XCTAssertTrue(settings.hasCustomized)
        XCTAssertEqual(settings.statusBarProviderKeys, ["z.ai", "google-one", "claude"])
        settings.toggleStatusBarProvider("codex", detected: detected, context: zaiGoogleSubContext)
        XCTAssertEqual(settings.statusBarProviderKeys, ["z.ai", "google-one", "claude"])

        // Once customized, changing subscription/usage context does NOT overwrite user selections
        let otherContext = QuotaDefaultContext(
            subscribedProviderKeys: ["codex"],
            providerTokenUsage: ["codex": 999_999]
        )
        XCTAssertEqual(
            settings.resolvedStatusBarQuotas(from: detected, context: otherContext).map(\.canonicalKey),
            ["z.ai", "google-one", "claude"]
        )

        // 3. Reordering moves provider left/right in menu bar
        settings.moveStatusBarProvider("claude", offset: -1, detected: detected, context: zaiGoogleSubContext)
        XCTAssertEqual(
            settings.resolvedStatusBarQuotas(from: detected).map(\.canonicalKey),
            ["z.ai", "claude", "google-one"]
        )

        // 4. Today card strict deduplication: cannot opt in a provider already in menu bar
        settings.toggleTodayCardProvider("z.ai", detected: detected)
        XCTAssertFalse(settings.todayCardProviderKeys.contains("z.ai"))

        // Opting in codex + copilot succeeds while claude is in menu bar
        settings.toggleTodayCardProvider("codex", detected: detected)
        settings.toggleTodayCardProvider("copilot", detected: detected)
        XCTAssertEqual(settings.resolvedTodayCardQuotas(from: detected).map(\.canonicalKey), ["codex", "copilot"])

        // If claude was in Today card and later moves into menu bar, Today card hides it automatically
        settings.toggleStatusBarProvider("claude", detected: detected) // remove claude -> now 2
        settings.toggleTodayCardProvider("claude", detected: detected) // add claude to Today card
        XCTAssertEqual(
            settings.resolvedTodayCardQuotas(from: detected).map(\.canonicalKey),
            ["codex", "copilot", "claude"]
        )
        settings
            .toggleStatusBarProvider("claude",
                                     detected: detected) // re-add claude to menu bar -> Today card excludes it
        XCTAssertEqual(settings.resolvedTodayCardQuotas(from: detected).map(\.canonicalKey), ["codex", "copilot"])

        // 5. Removing down to 1 keeps the last active provider protected
        settings.toggleStatusBarProvider("claude", detected: detected)
        settings.toggleStatusBarProvider("google-one", detected: detected)
        XCTAssertEqual(settings.statusBarProviderKeys, ["z.ai"])
        settings.toggleStatusBarProvider("z.ai", detected: detected)
        XCTAssertEqual(settings.statusBarProviderKeys, ["z.ai"])

        // 6. Persistence round-trip + legacy v1 JSON compatibility without ringStyle/readoutMode/quotaOrientation
        settings.statusBarStyle = .bars
        settings.ringStyle = .progressiveRainbow
        settings.setReadoutMode(.iconOnly)
        settings.setQuotaOrientation(.used)
        let suiteName = "ZMeterQuotaTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        QuotaDisplayPersistence.save(settings, to: defaults)
        let loaded = QuotaDisplayPersistence.load(from: defaults)
        XCTAssertEqual(loaded, settings)
        XCTAssertEqual(loaded.ringStyle, .progressiveRainbow)
        XCTAssertEqual(loaded.readoutMode, .iconOnly)
        XCTAssertEqual(loaded.quotaOrientation, .used)

        let legacyJSON = """
        {"statusBarStyle":"rings","statusBarProviderKeys":["z.ai"],"todayCardProviderKeys":[],"hasCustomized":true}
        """
        let legacyDecoded = try? JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyDecoded?.ringStyle, .rainbowSegments)
        XCTAssertEqual(legacyDecoded?.readoutMode, .tokens)
        XCTAssertEqual(legacyDecoded?.quotaOrientation, .remaining)
        XCTAssertEqual(legacyDecoded?.statusBarStyle, .rings)
        XCTAssertEqual(legacyDecoded?.statusBarProviderKeys, ["z.ai"])
    }

    func testRefreshIntervalSchedulingAndLocalization() {
        // 1. nextRefreshInterval covers Auto (AC/battery × active/idle), fixed presets, and Manual
        XCTAssertEqual(Store.nextRefreshInterval(for: .auto, onBattery: false, isIdle: false), 60)
        XCTAssertEqual(Store.nextRefreshInterval(for: .auto, onBattery: false, isIdle: true), 180)
        XCTAssertEqual(Store.nextRefreshInterval(for: .auto, onBattery: true, isIdle: false), 180)
        XCTAssertEqual(Store.nextRefreshInterval(for: .auto, onBattery: true, isIdle: true), 540)

        for onBattery in [false, true] {
            for isIdle in [false, true] {
                XCTAssertEqual(
                    Store.nextRefreshInterval(for: .oneMinute, onBattery: onBattery, isIdle: isIdle),
                    60
                )
                XCTAssertEqual(
                    Store.nextRefreshInterval(for: .fiveMinutes, onBattery: onBattery, isIdle: isIdle),
                    300
                )
                XCTAssertEqual(
                    Store.nextRefreshInterval(for: .fifteenMinutes, onBattery: onBattery, isIdle: isIdle),
                    900
                )
                XCTAssertEqual(
                    Store.nextRefreshInterval(for: .thirtyMinutes, onBattery: onBattery, isIdle: isIdle),
                    1800
                )
                XCTAssertNil(
                    Store.nextRefreshInterval(for: .manual, onBattery: onBattery, isIdle: isIdle)
                )
            }
        }

        // 2. Localization labels cover both English and Chinese
        XCTAssertEqual(L("Refresh", chinese: false), "Refresh")
        XCTAssertEqual(L("Refresh", chinese: true), "刷新频率")
        XCTAssertEqual(RefreshInterval.auto.displayTitle(chinese: false), "Auto")
        XCTAssertEqual(RefreshInterval.auto.displayTitle(chinese: true), "自动")
        XCTAssertEqual(RefreshInterval.oneMinute.displayTitle(chinese: false), "1 min")
        XCTAssertEqual(RefreshInterval.oneMinute.displayTitle(chinese: true), "1 分钟")
        XCTAssertEqual(RefreshInterval.fiveMinutes.displayTitle(chinese: false), "5 min")
        XCTAssertEqual(RefreshInterval.fiveMinutes.displayTitle(chinese: true), "5 分钟")
        XCTAssertEqual(RefreshInterval.fifteenMinutes.displayTitle(chinese: false), "15 min")
        XCTAssertEqual(RefreshInterval.fifteenMinutes.displayTitle(chinese: true), "15 分钟")
        XCTAssertEqual(RefreshInterval.thirtyMinutes.displayTitle(chinese: false), "30 min")
        XCTAssertEqual(RefreshInterval.thirtyMinutes.displayTitle(chinese: true), "30 分钟")
        XCTAssertEqual(RefreshInterval.manual.displayTitle(chinese: false), "Manual")
        XCTAssertEqual(RefreshInterval.manual.displayTitle(chinese: true), "手动")
    }

    func testRefreshIntervalPersistenceAndLegacyDecoding() throws {
        // 1. Setting refresh interval does not flip hasCustomized and round-trips through persistence
        let suiteName = "ZMeterRefreshIntervalTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        for interval in RefreshInterval.allCases {
            var settings = QuotaDisplaySettings.default
            settings.setRefreshInterval(interval)
            XCTAssertFalse(settings.hasCustomized)
            XCTAssertEqual(settings.refreshInterval, interval)

            QuotaDisplayPersistence.save(settings, to: defaults)
            let reloaded = QuotaDisplayPersistence.load(from: defaults)
            XCTAssertEqual(reloaded, settings)
            XCTAssertEqual(reloaded.refreshInterval, interval)
            XCTAssertFalse(reloaded.hasCustomized)
        }

        // 2. Legacy JSON without refreshInterval decodes cleanly with default .auto
        let legacyJSON = """
        {
          "statusBarStyle": "rings",
          "ringStyle": "rainbowSegments",
          "statusBarProviderKeys": ["z.ai"],
          "todayCardProviderKeys": [],
          "hasCustomized": true
        }
        """
        let legacyDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyDecoded.refreshInterval, .auto)
        XCTAssertEqual(legacyDecoded.statusBarProviderKeys, ["z.ai"])
        XCTAssertTrue(legacyDecoded.hasCustomized)
    }

    @MainActor
    func testStatusBarAndQuotaSettingsViewsRenderCleanly() throws {
        let store = Store()
        store.snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 123_456), contributions: [])
        )
        store.quotas = [
            ProviderQuota(
                provider: "Z.ai", plan: "GLM",
                sessionRemainingPercent: 85, sessionResetsAt: nil,
                weeklyRemainingPercent: 40, weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "Session", remainingPercent: 85, remainingLabel: nil, resetsAt: nil),
                    QuotaMetricItem(label: "Weekly", remainingPercent: 40, remainingLabel: nil, resetsAt: nil)
                ]
            ),
            ProviderQuota(
                provider: "Google One", plan: "AI Ultra",
                sessionRemainingPercent: 60, sessionResetsAt: nil,
                weeklyRemainingPercent: 20, weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "5h", remainingPercent: 60, remainingLabel: nil, resetsAt: nil),
                    QuotaMetricItem(label: "Weekly", remainingPercent: 20, remainingLabel: nil, resetsAt: nil)
                ]
            ),
            ProviderQuota(
                provider: "Claude", plan: "Max",
                sessionRemainingPercent: 50, sessionResetsAt: nil,
                weeklyRemainingPercent: 75, weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "5h", remainingPercent: 50, remainingLabel: nil, resetsAt: nil),
                    QuotaMetricItem(label: "7d", remainingPercent: 75, remainingLabel: nil, resetsAt: nil)
                ]
            ),
            ProviderQuota(
                provider: "Copilot", plan: "Individual",
                sessionRemainingPercent: nil, sessionResetsAt: nil,
                weeklyRemainingPercent: nil, weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "Chat", remainingPercent: 100, remainingLabel: nil, resetsAt: nil)
                ]
            )
        ]

        // Render StatusBarView for 1, 2, 3 providers across all ring styles and bars
        // Width must grow strictly as provider count goes 1 -> 2 -> 3
        for ringStyle in StatusBarRingStyle.allCases {
            var widths: [CGFloat] = []
            for count in 1 ... 3 {
                let keys = Array(["z.ai", "google-one", "claude"].prefix(count))
                store.quotaSettings = QuotaDisplaySettings(
                    statusBarStyle: .rings,
                    ringStyle: ringStyle,
                    statusBarProviderKeys: keys,
                    todayCardProviderKeys: ["copilot"],
                    hasCustomized: true
                )
                let hosting = NSHostingView(rootView: StatusBarView(state: store.statusBarState))
                hosting.layoutSubtreeIfNeeded()
                let fit = hosting.fittingSize
                XCTAssertGreaterThan(fit.width, 25)
                XCTAssertGreaterThan(fit.height, 14)
                widths.append(fit.width)
            }
            XCTAssertLessThan(widths[0], widths[1])
            XCTAssertLessThan(widths[1], widths[2])
        }

        var barWidths: [CGFloat] = []
        for count in 1 ... 3 {
            let keys = Array(["z.ai", "google-one", "claude"].prefix(count))
            store.quotaSettings = QuotaDisplaySettings(
                statusBarStyle: .bars,
                statusBarProviderKeys: keys,
                todayCardProviderKeys: ["copilot"],
                hasCustomized: true
            )
            let hosting = NSHostingView(rootView: StatusBarView(state: store.statusBarState))
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            XCTAssertGreaterThan(fit.width, 25)
            XCTAssertGreaterThan(fit.height, 14)
            barWidths.append(fit.width)
        }
        XCTAssertLessThan(barWidths[0], barWidths[1])
        XCTAssertLessThan(barWidths[1], barWidths[2])

        // Icon-only mode omits the text readout and must be strictly narrower than tokens mode
        store.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            readoutMode: .tokens,
            statusBarProviderKeys: ["z.ai"],
            todayCardProviderKeys: ["copilot"],
            hasCustomized: true
        )
        let tokensHosting = NSHostingView(rootView: StatusBarView(state: store.statusBarState))
        tokensHosting.layoutSubtreeIfNeeded()
        let tokensWidth = tokensHosting.fittingSize.width

        store.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            readoutMode: .iconOnly,
            statusBarProviderKeys: ["z.ai"],
            todayCardProviderKeys: ["copilot"],
            hasCustomized: true
        )
        let iconOnlyHosting = NSHostingView(rootView: StatusBarView(state: store.statusBarState))
        iconOnlyHosting.layoutSubtreeIfNeeded()
        let iconOnlyWidth = iconOnlyHosting.fittingSize.width
        XCTAssertGreaterThan(iconOnlyWidth, 16)
        XCTAssertLessThan(iconOnlyWidth, tokensWidth)

        // Render QuotaSettingsView in Dark & Light across all 4 style combinations
        // (.rings x 3 ring styles + .bars); switching styles must produce zero width or height jump.
        XCTAssertTrue(L("Rings legend", chinese: true).contains("外环"))
        XCTAssertTrue(L("Rings rainbow legend", chinese: true).contains("彩虹七段"))
        XCTAssertTrue(L("Rings rainbow used legend", chinese: true).contains("亮已用"))
        XCTAssertTrue(L("Rings progressive legend", chinese: true).contains("每剩 1/7"))
        XCTAssertTrue(L("Rings progressive used legend", chinese: true).contains("每用 1/7"))
        XCTAssertTrue(L("Bars legend", chinese: true).contains("左条"))
        XCTAssertTrue(L("Rings legend", chinese: false).contains("Outer"))
        XCTAssertTrue(L("Rings rainbow legend", chinese: false).contains("7-day rainbow"))
        XCTAssertTrue(L("Rings rainbow used legend", chinese: false).contains("(used)"))
        XCTAssertTrue(L("Rings progressive legend", chinese: false).contains("1/7 left"))
        XCTAssertTrue(L("Rings progressive used legend", chinese: false).contains("1/7 used"))
        XCTAssertTrue(L("Bars legend", chinese: false).contains("Left"))

        let styleConfigs: [(StatusBarQuotaStyle, StatusBarRingStyle, [String: StatusBarProviderStyle])] =
            StatusBarRingStyle.allCases.map { (.rings, $0, [:]) }
                + [(.bars, .rainbowSegments, [:])]
                + [
                    (.rings, .rainbowSegments, ["google-one": .bars]),
                    (
                        .rings,
                        .rainbowSegments,
                        ["z.ai": .progressiveRings, "google-one": .monochromeRings, "claude": .bars]
                    ),
                    (.bars, .rainbowSegments, ["z.ai": .rainbowRings, "claude": .progressiveRings])
                ]

        for appearanceName in [NSAppearance.Name.darkAqua, NSAppearance.Name.aqua] {
            var sizes: [CGSize] = []
            for (style, ringStyle, overrides) in styleConfigs {
                store.quotaSettings = QuotaDisplaySettings(
                    statusBarStyle: style,
                    ringStyle: ringStyle,
                    providerStyles: overrides,
                    statusBarProviderKeys: ["z.ai", "google-one", "claude"],
                    todayCardProviderKeys: ["copilot"],
                    hasCustomized: true
                )
                let hosting = NSHostingView(
                    rootView: QuotaSettingsView()
                        .environmentObject(store)
                        .frame(width: ZMetrics.popoverWidth - ZMetrics.contentPadding * 2)
                )
                hosting.appearance = NSAppearance(named: appearanceName)
                hosting.layoutSubtreeIfNeeded()
                let fit = hosting.fittingSize
                XCTAssertGreaterThan(fit.width, 280)
                XCTAssertGreaterThan(fit.height, 180)
                sizes.append(fit)
            }
            for size in sizes.dropFirst() {
                XCTAssertEqual(sizes[0].width, size.width, accuracy: 0.5)
                XCTAssertEqual(sizes[0].height, size.height, accuracy: 0.5)
            }
        }

        // CapsuleSegmentedPicker with expandEqually=false must maintain constant width/height across active states
        for titles in [["彩虹七段", "七色累加", "单色"], ["7-Day", "7-Fill", "Classic"]] {
            var pickerSizes: [CGSize] = []
            for idx in 0 ..< titles.count {
                let hosting = NSHostingView(
                    rootView: CapsuleSegmentedPicker(
                        options: StatusBarRingStyle.allCases,
                        title: { option in
                            let i = StatusBarRingStyle.allCases.firstIndex(of: option) ?? 0
                            return titles[i]
                        },
                        selection: .constant(StatusBarRingStyle.allCases[idx]),
                        expandEqually: false
                    )
                )
                hosting.layoutSubtreeIfNeeded()
                pickerSizes.append(hosting.fittingSize)
            }
            for size in pickerSizes.dropFirst() {
                XCTAssertEqual(pickerSizes[0].width, size.width, accuracy: 0.5)
                XCTAssertEqual(pickerSizes[0].height, size.height, accuracy: 0.5)
            }
        }

        // CapsuleSegmentedToggle must maintain constant width/height across active states
        for (leftTitle, rightTitle) in [("双环", "竖状血条"), ("Rings", "Bars")] {
            var toggleSizes: [CGSize] = []
            for rightSelected in [false, true] {
                let hosting = NSHostingView(
                    rootView: CapsuleSegmentedToggle(
                        leftTitle: leftTitle,
                        rightTitle: rightTitle,
                        isRightSelected: .constant(rightSelected)
                    )
                )
                hosting.layoutSubtreeIfNeeded()
                toggleSizes.append(hosting.fittingSize)
            }
            XCTAssertEqual(toggleSizes[0].width, toggleSizes[1].width, accuracy: 0.5)
            XCTAssertEqual(toggleSizes[0].height, toggleSizes[1].height, accuracy: 0.5)
        }

        // Distilled Today header + settings panel + bottom Share/Settings footer render cleanly without horizontal
        // overflow
        let todayKey = localDayString(for: Date())
        let yesterdayKey = try localDayString(for: XCTUnwrap(Calendar.current.date(
            byAdding: .day,
            value: -1,
            to: Date()
        )))
        let populatedStore = Store()
        populatedStore.lastRefresh = Date()
        populatedStore.snapshot = SnapshotBuilder.build(
            from: GraphJSON(
                summary: GraphJSON.Summary(totalTokens: 2_500_000),
                contributions: [
                    GraphJSON.Contribution(
                        date: yesterdayKey,
                        totals: GraphJSON.Totals(tokens: 1_000_000, messages: 12),
                        clients: [
                            GraphJSON.ClientRow(
                                client: "omp",
                                modelId: "glm-5.3",
                                tokens: GraphJSON.TokenBreakdown(
                                    input: 400_000,
                                    output: 100_000,
                                    cacheRead: 500_000,
                                    cacheWrite: 0,
                                    reasoning: 0
                                )
                            )
                        ]
                    ),
                    GraphJSON.Contribution(
                        date: todayKey,
                        totals: GraphJSON.Totals(tokens: 1_500_000, messages: 18),
                        clients: [
                            GraphJSON.ClientRow(
                                client: "omp",
                                modelId: "glm-5.3",
                                tokens: GraphJSON.TokenBreakdown(
                                    input: 600_000,
                                    output: 150_000,
                                    cacheRead: 700_000,
                                    cacheWrite: 50000,
                                    reasoning: 0
                                )
                            )
                        ]
                    )
                ]
            )
        )
        populatedStore.quotas = store.quotas
        populatedStore.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            statusBarProviderKeys: ["z.ai"],
            todayCardProviderKeys: ["copilot"],
            hasCustomized: true
        )

        for (scheme, appearanceName) in [
            (ColorScheme.dark, NSAppearance.Name.darkAqua),
            (ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let hosting = NSHostingView(
                rootView: DashboardView()
                    .environmentObject(populatedStore)
                    .environment(\.colorScheme, scheme)
            )
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 800)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            XCTAssertEqual(fit.width, ZMetrics.popoverWidth, accuracy: 0.5)
            XCTAssertGreaterThan(fit.height, 300)
        }
    }

    @MainActor
    func testPopoverAnchorStaysFixedAcrossStyleToggles() throws {
        _ = NSApplication.shared
        let savedDefaults = UserDefaults.standard.data(forKey: QuotaDisplayPersistence.defaultsKey)
        defer {
            if let savedDefaults {
                UserDefaults.standard.set(savedDefaults, forKey: QuotaDisplayPersistence.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: QuotaDisplayPersistence.defaultsKey)
            }
        }

        let sampleQuota = ProviderQuota(
            provider: "Z.ai", plan: "GLM",
            sessionRemainingPercent: 85, sessionResetsAt: nil,
            weeklyRemainingPercent: 40, weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "Session", remainingPercent: 85, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Weekly", remainingPercent: 40, remainingLabel: nil, resetsAt: nil)
            ]
        )

        for initialStyle in [StatusBarQuotaStyle.bars, StatusBarQuotaStyle.rings] {
            let delegate = AppDelegate()
            delegate.store.snapshot = SnapshotBuilder.build(
                from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 123_456), contributions: [])
            )
            delegate.store.quotas = [sampleQuota]
            delegate.store.quotaSettings = QuotaDisplaySettings(
                statusBarStyle: initialStyle,
                statusBarProviderKeys: ["z.ai"],
                todayCardProviderKeys: [],
                hasCustomized: true
            )
            delegate.store.onUpdate = { [weak delegate] in
                delegate?.updateTitle()
            }
            delegate.setupStatusItem()
            delegate.setupPopover()
            delegate.popover.animates = false
            delegate.popover.behavior = .applicationDefined

            defer {
                delegate.popover.performClose(nil)
                if let item = delegate.statusItem {
                    NSStatusBar.system.removeStatusItem(item)
                    delegate.statusItem = nil
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            }

            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))

            let button = try XCTUnwrap(delegate.statusItem?.button)
            XCTAssertNotNil(button.window)
            delegate.presentPopover(relativeTo: button)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))

            XCTAssertTrue(delegate.popover.isShown)
            let contentView = try XCTUnwrap(delegate.popover.contentViewController?.view)
            let popoverWindow = try XCTUnwrap(contentView.window)
            let contentAppearance = contentView.effectiveAppearance
            XCTAssertTrue(contentAppearance.name == .darkAqua || contentAppearance.name == .aqua)
            var resolvedSecondaryAlpha: CGFloat = 1
            contentAppearance.performAsCurrentDrawingAppearance {
                resolvedSecondaryAlpha = NSColor.secondaryLabelColor.usingColorSpace(.sRGB)?.alphaComponent ?? 1
            }
            XCTAssertLessThan(resolvedSecondaryAlpha, 0.9)
            let baselineOrigin = popoverWindow.frame.origin

            var widthByStyle: [StatusBarQuotaStyle: CGFloat] = try [
                initialStyle: XCTUnwrap(delegate.statusItem?.length)
            ]
            let otherStyle: StatusBarQuotaStyle = (initialStyle == .bars) ? .rings : .bars

            for style in [otherStyle, initialStyle, otherStyle] {
                delegate.store.setStatusBarProviderStyle(
                    style == .bars ? .bars : .rainbowRings,
                    forProvider: "z.ai"
                )
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))

                XCTAssertTrue(delegate.popover.isShown)
                let currentOrigin = popoverWindow.frame.origin
                XCTAssertEqual(currentOrigin.x, baselineOrigin.x, accuracy: 0.5)
                XCTAssertEqual(currentOrigin.y, baselineOrigin.y, accuracy: 0.5)
                widthByStyle[style] = try XCTUnwrap(delegate.statusItem?.length)
            }

            let barsWidth = try XCTUnwrap(widthByStyle[.bars])
            let ringsWidth = try XCTUnwrap(widthByStyle[.rings])
            XCTAssertLessThan(barsWidth, ringsWidth)

            delegate.store.setStatusBarProviderStyle(.rainbowRings, forProvider: "z.ai")
            delegate.store.setStatusBarProviderStyle(.bars, forProvider: "z.ai")
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
            XCTAssertTrue(delegate.popover.isShown)
            XCTAssertEqual(popoverWindow.frame.origin.x, baselineOrigin.x, accuracy: 0.5)
            XCTAssertEqual(popoverWindow.frame.origin.y, baselineOrigin.y, accuracy: 0.5)
            XCTAssertEqual(try XCTUnwrap(delegate.statusItem?.length), barsWidth, accuracy: 0.5)
        }
    }

    func testPeriodSnapshotDerivedStatsAndPerAgentMetrics() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.timeZone = calendar.timeZone
        let now = Date(timeIntervalSince1970: 1_765_584_000) // 2025-12-13 UTC
        let day1 = try fmt.string(from: XCTUnwrap(calendar.date(byAdding: .day, value: -3, to: now)))
        let day2 = try fmt.string(from: XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now)))
        let day3 = fmt.string(from: now)

        func row(
            _ client: String,
            _ model: String,
            inTok: Int,
            outTok: Int,
            cacheR: Int,
            cacheW: Int = 0,
            reason: Int = 0
        ) -> GraphJSON.ClientRow {
            GraphJSON.ClientRow(
                client: client,
                modelId: model,
                tokens: GraphJSON.TokenBreakdown(
                    input: inTok,
                    output: outTok,
                    cacheRead: cacheR,
                    cacheWrite: cacheW,
                    reasoning: reason
                )
            )
        }

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 1600),
            contributions: [
                GraphJSON.Contribution(
                    date: day1,
                    totals: GraphJSON.Totals(tokens: 500, messages: 10),
                    clients: [
                        row("claude", "claude-opus-4-6", inTok: 100, outTok: 50, cacheR: 300, cacheW: 50)
                    ]
                ),
                GraphJSON.Contribution(
                    date: day2,
                    totals: GraphJSON.Totals(tokens: 600, messages: 12),
                    clients: [
                        row("claude", "claude-opus-4-6", inTok: 50, outTok: 50, cacheR: 200),
                        row("omp", "gemini-4-neon", inTok: 100, outTok: 50, cacheR: 100, cacheW: 30, reason: 20)
                    ]
                ),
                GraphJSON.Contribution(
                    date: day3,
                    totals: GraphJSON.Totals(tokens: 500, messages: 8),
                    clients: [
                        row("omp", "gemini-4-neon", inTok: 100, outTok: 100, cacheR: 250, reason: 50)
                    ]
                )
            ]
        )

        let snapshot = SnapshotBuilder.build(from: json, now: now, calendar: calendar)
        let recent = snapshot.period(.month)

        XCTAssertEqual(recent.activeDays, 3)
        XCTAssertEqual(SafeNumerics.sumSaturating(recent.modelTotals.map(\.cacheWrite)), 80)
        XCTAssertEqual(recent.dailyAverageTokens, 1600 / 3)
        XCTAssertEqual(recent.peakDay, MaxDayInfo(date: day2, tokens: 600))

        let claudeSeg = try XCTUnwrap(recent.agentSegment(for: "claude"))
        XCTAssertEqual(claudeSeg.tokens, 800)
        XCTAssertEqual(claudeSeg.cacheWrite, 50)
        XCTAssertEqual(recent.activeDays(forAgent: "claude"), 2)
        XCTAssertEqual(recent.dailyAverageTokens(forAgent: "claude"), 400)
        XCTAssertEqual(recent.peakDay(forAgent: "claude"), MaxDayInfo(date: day1, tokens: 500))

        // Tie on omp days (300 on day2 vs 500 on day3 -> day3 wins; verify tie-break prefers later date too)
        XCTAssertEqual(recent.activeDays(forAgent: "omp"), 2)
        XCTAssertEqual(recent.peakDay(forAgent: "omp"), MaxDayInfo(date: day3, tokens: 500))
        XCTAssertNil(recent.agentSegment(for: "nonexistent"))
        XCTAssertEqual(recent.dailyAverageTokens(forAgent: "nonexistent"), 0)
        XCTAssertNil(recent.peakDay(forAgent: "nonexistent"))
    }

    func testSubscriptionHasPositiveNetCost() {
        let paid = [AgentSubscription(amount: 200, currency: .cny, cycle: .monthly)]
        XCTAssertTrue(SubscriptionFmt.hasPositiveNetCost(for: paid))

        let incomeOnly = [AgentSubscription(amount: -150, currency: .cny, cycle: .monthly)]
        XCTAssertFalse(SubscriptionFmt.hasPositiveNetCost(for: incomeOnly))

        let mixedNetPositive = [
            AgentSubscription(amount: 200, currency: .cny, cycle: .monthly),
            AgentSubscription(amount: -120, currency: .cny, cycle: .monthly)
        ]
        XCTAssertTrue(SubscriptionFmt.hasPositiveNetCost(for: mixedNetPositive))

        let mixedNetNegative = [
            AgentSubscription(amount: 100, currency: .cny, cycle: .monthly),
            AgentSubscription(amount: -120, currency: .cny, cycle: .monthly)
        ]
        XCTAssertFalse(SubscriptionFmt.hasPositiveNetCost(for: mixedNetNegative))

        let multiCurrencyWithOnePaid = [
            AgentSubscription(amount: -50, currency: .cny, cycle: .monthly),
            AgentSubscription(amount: 20, currency: .usd, cycle: .monthly)
        ]
        XCTAssertTrue(SubscriptionFmt.hasPositiveNetCost(for: multiCurrencyWithOnePaid))
    }

    @MainActor
    func testDashboardCardInfoHelpersAndLocalization() {
        let enTip = DashboardView.formatTokenBreakdownTooltip(
            total: 1000,
            input: 100,
            output: 50,
            cacheRead: 800,
            cacheWrite: 30,
            reasoning: 20,
            chinese: false
        )
        XCTAssertTrue(enTip.contains("1.0K tok"))
        XCTAssertTrue(enTip.contains("cache 800 (80%)"))
        XCTAssertTrue(enTip.contains("in 100 (10%)"))
        XCTAssertTrue(enTip.contains("reasoning 20 (2%)"))
        XCTAssertTrue(enTip.contains("out 50 (5%)"))
        XCTAssertTrue(enTip.contains("cache write 30 (3%)"))
        if let cIdx = enTip.range(of: "cache 800")?.lowerBound,
           let iIdx = enTip.range(of: "in 100")?.lowerBound,
           let rIdx = enTip.range(of: "reasoning 20")?.lowerBound,
           let oIdx = enTip.range(of: "out 50")?.lowerBound
        {
            XCTAssertLessThan(cIdx, iIdx)
            XCTAssertLessThan(iIdx, rIdx)
            XCTAssertLessThan(rIdx, oIdx)
        } else {
            XCTFail("Expected cache, in, reasoning, and out ranges in token breakdown tooltip")
        }

        let zhTip = DashboardView.formatTokenBreakdownTooltip(
            total: 1000,
            input: 200,
            output: 100,
            cacheRead: 700,
            cacheWrite: 0,
            reasoning: 0,
            chinese: true
        )
        XCTAssertTrue(zhTip.contains("1.0K token"))
        XCTAssertTrue(zhTip.contains("输入 200 (20%)"))
        XCTAssertFalse(zhTip.contains("缓存写"))
        XCTAssertFalse(zhTip.contains("推理"))

        let tailBounds = CGRect(x: 0, y: 0, width: 316, height: 140)
        let tailItems = [
            TreemapItem(id: "a", label: "Alpha", tokens: 9700, color: .blue),
            TreemapItem(id: "b", label: "Beta", tokens: 150, color: .green),
            TreemapItem(id: "c", label: "Gamma", tokens: 150, color: .orange)
        ]
        let tiles = TreemapGrid.layoutReadable(tailItems, in: tailBounds, maxNamed: 1, minShare: 0.05)
        let tail = tiles.last
        XCTAssertEqual(tail?.item.isTail, true)
        XCTAssertNotNil(tail?.item.detail)

        XCTAssertEqual(L("No usage today", chinese: true), "今日暂无用量")
        XCTAssertEqual(L("Daily avg", chinese: true), "日均")
        XCTAssertEqual(L("Peak", chinese: true), "峰值")
        XCTAssertEqual(L("Cache share", chinese: true), "缓存占比")
        XCTAssertEqual(L("Output share", chinese: true), "输出占比")
        XCTAssertEqual(L("unused", chinese: true), "未使用")
        XCTAssertEqual(L("Last refreshed", chinese: true), "上次刷新")
        XCTAssertEqual(L("Click to inspect in By Agent", chinese: true), "点击在按 Agent 中查看")
        XCTAssertEqual(L("No usage this month", chinese: true), "本月暂无用量")
    }

    @MainActor
    func testDashboardOptimizedCardsRenderAcrossStates() throws {
        let now = Date()
        let today = localDayString(for: now)
        let yest = try localDayString(for: XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: now)))
        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 2_500_000),
            contributions: [
                GraphJSON.Contribution(
                    date: yest,
                    totals: GraphJSON.Totals(tokens: 1_500_000, messages: 42),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-opus-4-6",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 100_000,
                                output: 50000,
                                cacheRead: 1_200_000,
                                cacheWrite: 100_000,
                                reasoning: 50000
                            )
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: today,
                    totals: GraphJSON.Totals(tokens: 1_000_000, messages: 28),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "antigravity",
                            modelId: "gemini-4-neon",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 80000,
                                output: 40000,
                                cacheRead: 880_000,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let store = Store()
        store.snapshot = SnapshotBuilder.build(from: json, now: now)
        store.lastRefresh = now
        store.subscriptions = [
            "claude": [AgentSubscription(amount: 200, currency: .cny, cycle: .monthly)],
            "codex": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly)],
            "autoclaw": [AgentSubscription(amount: -100, currency: .cny, cycle: .monthly)]
        ]

        let live = try [
            LiveAgent(
                id: "antigravity",
                hour: LiveAgent.HourStat(tokens: 240_000, messages: 6),
                lastActivity: now.addingTimeInterval(-120),
                today: XCTUnwrap(store.snapshot?.agentByID["antigravity"]?.today),
                models: ["gemini-4-neon"]
            )
        ]

        let variants: [(String, DashboardView)] = [
            ("live", DashboardView(unclipped: true, isSnapshot: true, overrideLiveAgents: live)),
            ("idle", DashboardView(unclipped: true, isSnapshot: true, overrideLiveAgents: [])),
            (
                "drilldown",
                DashboardView(unclipped: true, isSnapshot: true, initialPeriod: .month, initialSelectedAgent: "claude")
            ),
            (
                "day-drilldown",
                DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    initialPeriod: .day,
                    initialSelectedAgent: "antigravity"
                )
            )
        ]

        for (label, view) in variants {
            for (scheme, appearanceName) in [(ColorScheme.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
                let hosting = NSHostingView(
                    rootView: view.environmentObject(store).environment(\.colorScheme, scheme)
                )
                hosting.appearance = NSAppearance(named: appearanceName)
                hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 1000)
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                hosting.layoutSubtreeIfNeeded()
                let fit = hosting.fittingSize
                XCTAssertEqual(fit.width, ZMetrics.popoverWidth, accuracy: 0.5, "Width drifted for \(label)")
                XCTAssertGreaterThan(fit.height, 400, "Height unexpectedly small for \(label)")
            }
        }
    }

    @MainActor
    func testStatusTooltipHidesUnusedAndUninstalledAgents() throws {
        let now = Date()
        let calendar = Calendar.current
        let todayKey = localDayString(for: now)
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now))
        let yesterdayKey = localDayString(for: yesterday)

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 132_000_000),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 122_000_000, messages: 12),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "antigravity-cli",
                            modelId: "gemini-4-neon",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 100_000_000,
                                output: 20_000_000,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        ),
                        GraphJSON.ClientRow(
                            client: "pi",
                            modelId: "glm-5.3-flash",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 1_000_000,
                                output: 500_000,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        ),
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-opus-5-5",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 400_000,
                                output: 100_000,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: yesterdayKey,
                    totals: GraphJSON.Totals(tokens: 10_000_000, messages: 3),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "omp",
                            modelId: "glm-5.3-flash",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 8_000_000,
                                output: 2_000_000,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: json, now: now, calendar: calendar)
        let inventory = InstalledAgentInventory(
            installedKnownIDs: ["antigravity-cli", "pi", "omp"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: now
        )
        let quota = ProviderQuota(
            provider: "Google One",
            plan: "",
            sessionRemainingPercent: 88,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 89,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 88, remainingLabel: nil, resetsAt: nil)
            ]
        )

        let tooltip = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: inventory,
            statusBarQuotas: [quota],
            activeQuotas: [quota],
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            errorMessage: nil,
            chinese: true,
            calendar: calendar
        )
        XCTAssertTrue(tooltip.contains("Antigravity CLI: 120M"))
        XCTAssertTrue(tooltip.contains("Pi: 1.5M"))
        XCTAssertFalse(tooltip.contains("Oh My Pi"))
        XCTAssertFalse(tooltip.contains("Claude Code"))
        XCTAssertTrue(tooltip.contains(L("Week", chinese: true)))
        XCTAssertTrue(tooltip.contains(L("Rings rainbow legend", chinese: true)))
        XCTAssertTrue(tooltip.contains("Google One"))

        let progressiveTooltip = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: inventory,
            statusBarQuotas: [quota],
            activeQuotas: [quota],
            statusBarStyle: .rings,
            ringStyle: .progressiveRainbow,
            errorMessage: nil,
            chinese: false,
            calendar: calendar
        )
        XCTAssertTrue(progressiveTooltip.contains(L("Rings progressive legend", chinese: false)))

        let classicTooltip = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: inventory,
            statusBarQuotas: [quota],
            activeQuotas: [quota],
            statusBarStyle: .rings,
            ringStyle: .monochrome,
            errorMessage: nil,
            chinese: true,
            calendar: calendar
        )
        XCTAssertTrue(classicTooltip.contains(L("Rings legend", chinese: true)))

        let barsTooltip = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: inventory,
            statusBarQuotas: [quota],
            activeQuotas: [quota],
            statusBarStyle: .bars,
            ringStyle: .rainbowSegments,
            errorMessage: nil,
            chinese: false,
            calendar: calendar
        )
        XCTAssertTrue(barsTooltip.contains(L("Bars legend", chinese: false)))

        let noneInstalledInventory = InstalledAgentInventory(
            installedKnownIDs: ["omp"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: now
        )
        let emptyTodayEN = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: noneInstalledInventory,
            statusBarQuotas: [],
            activeQuotas: [],
            statusBarStyle: .rings,
            errorMessage: nil,
            chinese: false,
            calendar: calendar
        )
        XCTAssertTrue(emptyTodayEN.hasPrefix("No usage today\n"))
        XCTAssertTrue(emptyTodayEN.contains("Week "))
    }

    func testInstalledAgentDetectorAppsCLIsExtensionsAndWordBoundaries() throws {
        let root = try makeTempDir()
        let appsDir = root.appending(component: "Applications", directoryHint: .isDirectory)
        let binDir = root.appending(component: "bin", directoryHint: .isDirectory)
        let extDir = root.appending(component: "extensions", directoryHint: .isDirectory)
        let trashDir = root.appending(component: ".Trash", directoryHint: .isDirectory)
        let zedDir = root.appending(component: "OtherApps", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: extDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: trashDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: zedDir, withIntermediateDirectories: true)

        func makeApp(_ dir: URL, name: String, bundleID: String?) throws -> URL {
            let appURL = dir.appending(component: "\(name).app", directoryHint: .isDirectory)
            let contents = appURL.appending(component: "Contents", directoryHint: .isDirectory)
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            if let bundleID {
                let plist = ["CFBundleIdentifier": bundleID]
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: contents.appending(component: "Info.plist"))
            }
            return appURL
        }

        _ = try makeApp(appsDir, name: "AutoClaw2", bundleID: "com.zhipuai.autoclaw2")
        _ = try makeApp(appsDir, name: "CodeBuddy CN", bundleID: nil)
        _ = try makeApp(appsDir, name: "DevEco-Studio", bundleID: nil)
        _ = try makeApp(appsDir, name: "Gemini", bundleID: "com.google.GeminiMacOS")
        _ = try makeApp(appsDir, name: "Pixelmator", bundleID: "com.pixelmatorteam.pixelmator")
        _ = try makeApp(appsDir, name: "CustomTool", bundleID: nil)

        let trashedClaude = try makeApp(trashDir, name: "Claude", bundleID: "com.anthropic.claudefordesktop")
        let validZed = try makeApp(zedDir, name: "Zed", bundleID: "dev.zed.Zed")

        let agyBin = binDir.appending(component: "agy")
        try Data("#!/bin/sh\n".utf8).write(to: agyBin)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agyBin.path(percentEncoded: false))

        // Directory named "pi" must not satisfy CLI binary detection.
        try fm.createDirectory(at: binDir.appending(component: "pi"), withIntermediateDirectories: true)
        try fm.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: binDir.appending(component: "pi").path(percentEncoded: false)
        )

        // Non-executable file named "codex" must not satisfy CLI binary detection.
        let nonExecCodex = binDir.appending(component: "codex")
        try Data("not executable".utf8).write(to: nonExecCodex)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExecCodex.path(percentEncoded: false))

        try fm.createDirectory(
            at: extDir.appending(component: "saoudrizwan.claude-dev-3.0.0"),
            withIntermediateDirectories: true
        )

        let detector = InstalledAgentDetector(
            appDirs: [appsDir],
            extraPathDirs: [binDir.path(percentEncoded: false)],
            extensionDirs: [extDir],
            useLoginShellPATH: false,
            useLaunchServices: false,
            launchServicesResolver: { bundleID in
                switch bundleID {
                case "com.anthropic.claudefordesktop": trashedClaude
                case "dev.zed.Zed": validZed
                default: nil
                }
            }
        )

        let inventory = detector.scanSync(additionalClientIDs: ["customtool", "missingtool"])
        XCTAssertTrue(inventory.isInstalled("autoclaw"))
        XCTAssertTrue(inventory.isInstalled("codebuddy"))
        XCTAssertTrue(inventory.isInstalled("deveco"))
        XCTAssertTrue(inventory.isInstalled("antigravity-cli"))
        XCTAssertTrue(inventory.isInstalled("cline"))
        XCTAssertTrue(inventory.isInstalled("zed"))
        XCTAssertTrue(inventory.isInstalled("customtool"))

        XCTAssertFalse(inventory.isInstalled("gemini"))
        XCTAssertFalse(inventory.isInstalled("pi"))
        XCTAssertFalse(inventory.isInstalled("codex"))
        XCTAssertFalse(inventory.isInstalled("claude"))
        XCTAssertFalse(inventory.isInstalled("missingtool"))
        XCTAssertFalse(detector.applicationsDirectoryChanged(since: inventory))

        _ = try makeApp(appsDir, name: "Hermes", bundleID: "com.nousresearch.hermes")
        try fm.setAttributes(
            [.modificationDate: Date().addingTimeInterval(2)],
            ofItemAtPath: appsDir.path(percentEncoded: false)
        )
        XCTAssertTrue(detector.applicationsDirectoryChanged(since: inventory))

        let rescanned = detector.scanSync(additionalClientIDs: ["customtool", "missingtool"])
        XCTAssertTrue(rescanned.isInstalled("hermes"))
    }

    func testLoginShellRunnerNormalExit() throws {
        let data = try XCTUnwrap(
            LoginShellRunner.run("printf 'zmeter-login-shell-ok'; printf 'ignored-stderr' >&2", timeout: 5)
        )
        let output = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(output.hasSuffix("zmeter-login-shell-ok"))
        XCTAssertFalse(output.contains("ignored-stderr"))
    }

    func testLoginShellRunnerNonZeroExit() {
        let data = LoginShellRunner.run("printf 'partial-output'; exit 7", timeout: 5)
        XCTAssertNil(data)
    }

    func testLoginShellRunnerTimeoutTermination() {
        let termStart = Date()
        let termResult = LoginShellRunner.run("exec sleep 10", timeout: 0.2)
        let termElapsed = Date().timeIntervalSince(termStart)
        XCTAssertNil(termResult)
        XCTAssertLessThan(termElapsed, 3.0)

        let killStart = Date()
        let killResult = LoginShellRunner.run(
            "trap '' TERM; while :; do :; done",
            timeout: 0.15,
            killGracePeriod: 0.15
        )
        let killElapsed = Date().timeIntervalSince(killStart)
        XCTAssertNil(killResult)
        XCTAssertLessThan(killElapsed, 3.0)
    }

    func testSubscriptionSuggestionsFilterUninstalledAgents() {
        let inventory = InstalledAgentInventory(
            installedKnownIDs: ["antigravity", "pi", "cline"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: Date()
        )
        let filtered = SubscriptionSectionView.extraAgentSuggestions(
            excluding: ["antigravity"],
            inventory: inventory
        )
        XCTAssertEqual(filtered, ["cline", "pi"])

        let fallback = SubscriptionSectionView.extraAgentSuggestions(
            excluding: ["antigravity"],
            inventory: nil
        )
        XCTAssertTrue(fallback.contains("claude"))
        XCTAssertFalse(fallback.contains("antigravity"))
    }

    func testSubscriptionComposerCustomAgentResolutionAndValidation() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        // Custom agent closed uses normalized draftAgentID.
        XCTAssertEqual(
            SubscriptionSectionView.resolvedComposerAgentID(
                draftAgentID: "  Claude ",
                showCustomAgentField: false,
                customAgentInput: "cursor-pro"
            ),
            "claude"
        )

        // Custom agent open resolves trimmed, lowercased customAgentInput directly without Apply.
        XCTAssertEqual(
            SubscriptionSectionView.resolvedComposerAgentID(
                draftAgentID: "claude",
                showCustomAgentField: true,
                customAgentInput: "  Cursor-Pro \n"
            ),
            "cursor-pro"
        )

        // Custom agent open with blank/whitespace input resolves empty.
        XCTAssertEqual(
            SubscriptionSectionView.resolvedComposerAgentID(
                draftAgentID: "claude",
                showCustomAgentField: true,
                customAgentInput: "   "
            ),
            ""
        )

        // Valid unapplied custom agent + thousands-separated amount + valid date can save.
        let validCustom = SubscriptionSectionView.validateComposer(
            draftAgentID: "claude",
            showCustomAgentField: true,
            customAgentInput: " Cursor-Pro ",
            draftAmount: "1,200.50",
            draftDateText: "2026-12-15",
            calendar: cal
        )
        XCTAssertEqual(validCustom.resolvedAgentID, "cursor-pro")
        XCTAssertEqual(validCustom.parsedAmount, 1200.5)
        XCTAssertEqual(validCustom.parsedDate, "2026-12-15")
        XCTAssertFalse(validCustom.isDateInvalid)
        XCTAssertFalse(validCustom.isAmountInvalid)
        XCTAssertFalse(validCustom.isCustomAgentMissing)
        XCTAssertTrue(validCustom.canSave)
        XCTAssertNil(validCustom.primaryIssue)

        // Empty amount disables Save without flagging isAmountInvalid.
        let emptyAmount = SubscriptionSectionView.validateComposer(
            draftAgentID: "claude",
            showCustomAgentField: false,
            customAgentInput: "",
            draftAmount: "",
            draftDateText: "2026-12-15",
            calendar: cal
        )
        XCTAssertFalse(emptyAmount.canSave)
        XCTAssertFalse(emptyAmount.isAmountInvalid)
        XCTAssertNil(emptyAmount.primaryIssue)

        // Invalid non-empty amount (e.g. "0") flags isAmountInvalid and reports .invalidAmount.
        let invalidAmount = SubscriptionSectionView.validateComposer(
            draftAgentID: "claude",
            showCustomAgentField: true,
            customAgentInput: "cursor-pro",
            draftAmount: "0",
            draftDateText: "2026-12-15",
            calendar: cal
        )
        XCTAssertFalse(invalidAmount.canSave)
        XCTAssertTrue(invalidAmount.isAmountInvalid)
        XCTAssertFalse(invalidAmount.isCustomAgentMissing)
        XCTAssertEqual(invalidAmount.primaryIssue, .invalidAmount)
        XCTAssertEqual(invalidAmount.primaryIssue?.localizationKey, "Invalid amount")

        // Open custom agent field with blank text disables Save and reports .missingCustomAgent.
        let missingCustomAgent = SubscriptionSectionView.validateComposer(
            draftAgentID: "claude",
            showCustomAgentField: true,
            customAgentInput: "  ",
            draftAmount: "20",
            draftDateText: "2026-12-15",
            calendar: cal
        )
        XCTAssertFalse(missingCustomAgent.canSave)
        XCTAssertTrue(missingCustomAgent.isCustomAgentMissing)
        XCTAssertFalse(missingCustomAgent.isAmountInvalid)
        XCTAssertEqual(missingCustomAgent.primaryIssue, .missingCustomAgent)
        XCTAssertEqual(missingCustomAgent.primaryIssue?.localizationKey, "Enter agent name")

        // Priority order: invalidDate > invalidAmount > missingCustomAgent.
        let allInvalid = SubscriptionSectionView.validateComposer(
            draftAgentID: "claude",
            showCustomAgentField: true,
            customAgentInput: "",
            draftAmount: "1,23,456",
            draftDateText: "2026-02-30",
            calendar: cal
        )
        XCTAssertFalse(allInvalid.canSave)
        XCTAssertTrue(allInvalid.isDateInvalid)
        XCTAssertTrue(allInvalid.isAmountInvalid)
        XCTAssertTrue(allInvalid.isCustomAgentMissing)
        XCTAssertEqual(allInvalid.primaryIssue, .invalidDate)
        XCTAssertEqual(allInvalid.primaryIssue?.localizationKey, "Invalid date")
    }

    func testTreemapTailAggregatesTokenBreakdown() {
        var items: [TreemapItem] = [
            TreemapItem(
                id: "m-top",
                label: "m-top",
                tokens: 5000,
                color: .blue,
                breakdown: TreemapTokenBreakdown(
                    input: 1000,
                    output: 500,
                    cacheRead: 3400,
                    cacheWrite: 50,
                    reasoning: 50
                )
            )
        ]
        // 12 additional items so maxNamed: 10 folds items #11-#13 into __tail__.
        for idx in 1 ... 12 {
            let base = 400 - idx * 20
            items.append(
                TreemapItem(
                    id: "m-\(idx)",
                    label: "m-\(idx)",
                    tokens: base,
                    color: .green,
                    breakdown: TreemapTokenBreakdown(
                        input: base / 4,
                        output: base / 10,
                        cacheRead: base / 2,
                        cacheWrite: idx * 3,
                        reasoning: idx * 2
                    )
                )
            )
        }

        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 600)
        let prepared = TreemapGrid.layoutReadable(items, in: bounds, maxNamed: 10, minShare: 0.01, otherLabel: "Other")
            .map(\.item)
        XCTAssertEqual(prepared.count, 11)
        let tail = prepared.last
        XCTAssertEqual(tail?.id, TreemapGrid.tailID)

        // Smallest 3 items (idx 10, 11, 12) were folded into tail.
        let folded = (10 ... 12).map { idx -> TreemapTokenBreakdown in
            let base = 400 - idx * 20
            return TreemapTokenBreakdown(
                input: base / 4, output: base / 10, cacheRead: base / 2, cacheWrite: idx * 3, reasoning: idx * 2
            )
        }
        XCTAssertEqual(tail?.breakdown, TreemapTokenBreakdown.sum(folded))
    }

    @MainActor
    func testTimeIdleFooterMetricsAndHoverBreakdown() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12)))
        let fmt = DateFormatter()
        fmt.calendar = cal
        fmt.timeZone = cal.timeZone
        fmt.dateFormat = "yyyy-MM-dd"
        let shortDay: (String) -> String = { key in
            guard let date = fmt.date(from: key) else { return key }
            let out = DateFormatter()
            out.calendar = cal
            out.timeZone = cal.timeZone
            out.dateFormat = "M/d"
            return out.string(from: date)
        }

        let dayWithPrevAnd30D = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 25000),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-01",
                    totals: GraphJSON.Totals(tokens: 10000, messages: 5),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "omp",
                            modelId: "glm-5.3-flash",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 2000,
                                output: 1000,
                                cacheRead: 7000,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-12",
                    totals: GraphJSON.Totals(tokens: 5000, messages: 4),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "pi",
                            modelId: "glm-5.3-flash",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 1000,
                                output: 500,
                                cacheRead: 3500,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-13",
                    totals: GraphJSON.Totals(tokens: 10000, messages: 8),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "antigravity-cli",
                            modelId: "gemini-4-neon",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 3000,
                                output: 1200,
                                cacheRead: 5500,
                                cacheWrite: 200,
                                reasoning: 100
                            )
                        ),
                        GraphJSON.ClientRow(
                            client: "pi",
                            modelId: "claude-opus-5",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 800,
                                output: 200,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snap1 = SnapshotBuilder.build(from: dayWithPrevAnd30D, now: now, calendar: cal)

        let dayEn = DashboardView.timeIdleFooterMetrics(
            period: snap1.period(.day),
            snapshot: snap1,
            shortDay: shortDay,
            chinese: false
        )
        XCTAssertEqual(dayEn.leading.label, "Yesterday")
        XCTAssertEqual(dayEn.trailing?.label, "30D avg")
        XCTAssertFalse(dayEn.leading.label.contains("Cache"))
        XCTAssertFalse(dayEn.trailing?.label.contains("Output") == true)

        let dayZh = DashboardView.timeIdleFooterMetrics(
            period: snap1.period(.day),
            snapshot: snap1,
            shortDay: shortDay,
            chinese: true
        )
        XCTAssertEqual(dayZh.leading.label, "昨日")
        XCTAssertEqual(dayZh.trailing?.label, "30天日均")

        // .day with previousTokens == 0 falls back to 30D avg + 30D peak when older 30D data exists.
        let noPrevJson = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 18000),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-01",
                    totals: GraphJSON.Totals(tokens: 12000, messages: 6),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "omp",
                            modelId: "glm-5.3-flash",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 4000,
                                output: 1000,
                                cacheRead: 7000,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-13",
                    totals: GraphJSON.Totals(tokens: 6000, messages: 3),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "pi",
                            modelId: "glm-5.3-flash",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 2000,
                                output: 1000,
                                cacheRead: 3000,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let noPrevSnap = SnapshotBuilder.build(from: noPrevJson, now: now, calendar: cal)
        let noPrevMetrics = DashboardView.timeIdleFooterMetrics(
            period: noPrevSnap.period(.day),
            snapshot: noPrevSnap,
            shortDay: shortDay,
            chinese: false
        )
        XCTAssertEqual(noPrevMetrics.leading.label, "30D avg")
        XCTAssertEqual(noPrevMetrics.trailing?.label, "30D peak")
        XCTAssertTrue(noPrevMetrics.trailing?.value.contains("12/1") == true)

        // Multi-day periods show Daily avg, Peak, and formatted message count in secondaryTrailing.
        let monthEn = DashboardView.timeIdleFooterMetrics(
            period: snap1.period(.month),
            snapshot: snap1,
            shortDay: shortDay,
            chinese: false
        )
        XCTAssertEqual(monthEn.leading.label, "Daily avg")
        XCTAssertEqual(monthEn.trailing?.label, "Peak")
        XCTAssertEqual(monthEn.secondaryTrailing, "17 msgs")

        let monthZh = DashboardView.timeIdleFooterMetrics(
            period: snap1.period(.month),
            snapshot: snap1,
            shortDay: shortDay,
            chinese: true
        )
        XCTAssertEqual(monthZh.leading.label, "日均")
        XCTAssertEqual(monthZh.trailing?.label, "峰值")
        XCTAssertEqual(monthZh.secondaryTrailing, "17 条消息")

        // modelClientDetail checks
        XCTAssertNil(DashboardView.modelClientDetail(clients: [], chinese: false))
        XCTAssertEqual(DashboardView.modelClientDetail(clients: ["antigravity-cli"], chinese: false), "AG CLI")
        XCTAssertEqual(DashboardView.modelClientDetail(clients: ["pi", "omp"], chinese: false), "2 agents")
        XCTAssertEqual(DashboardView.modelClientDetail(clients: ["pi", "omp"], chinese: true), "2 Agent")

        // resolvedBreakdown checks for named tile (live lookup from period.modelTotals) vs tail tile
        let dayPeriod = snap1.period(.day)
        let namedTile = TreemapTile(
            item: TreemapItem(
                id: "gemini-4-neon",
                label: "gemini-4-neon",
                tokens: 9900,
                color: .blue,
                breakdown: .zero // Should prefer live segment from dayPeriod.modelTotals
            ),
            rect: .zero,
            share: 0.9
        )
        let namedResolved = DashboardView.resolvedBreakdown(for: namedTile, in: dayPeriod)
        XCTAssertEqual(
            namedResolved,
            TreemapTokenBreakdown(input: 3000, output: 1200, cacheRead: 5500, cacheWrite: 200, reasoning: 100)
        )

        let tailBreakdown = TreemapTokenBreakdown(input: 120, output: 30, cacheRead: 50, cacheWrite: 5, reasoning: 10)
        let tailTile = TreemapTile(
            item: TreemapItem(
                id: TreemapGrid.tailID,
                label: "Other",
                tokens: 200,
                color: .gray,
                isTail: true,
                breakdown: tailBreakdown
            ),
            rect: .zero,
            share: 0.1
        )
        XCTAssertEqual(DashboardView.resolvedBreakdown(for: tailTile, in: dayPeriod), tailBreakdown)

        // Note: .day with previousTokens == 0 and avg30d == 0 falls back to Top model when modelTotals is non-empty.
        // Here we construct an empty-30d case by building a zero-day PeriodSnapshot for .day with a stubbed single
        // model in another check:
        let topModelPeriod = PeriodSnapshot(
            period: .day,
            granularity: .singleDay,
            startKey: "2026-12-13",
            endKey: "2026-12-13",
            spanDays: 1,
            activeDays: 1,
            bucket: Bucket(tokens: 1000, messages: 1, input: 600, output: 400, cacheRead: 0),
            previousTokens: 0,
            previousStartKey: "2026-12-12",
            previousEndKey: "2026-12-12",
            modelBars: [],
            agentBars: [],
            agentModelBars: [:],
            modelTotals: [ModelSegment(
                model: "gpt-test",
                tokens: 1000,
                input: 600,
                output: 400,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            )],
            modelClients: [:],
            agentTotals: [],
            modelsByAgent: [:],
            subscriptionUsage: [:]
        )
        let zeroSnap = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: []),
            now: now,
            calendar: cal
        )
        let topModelFallback = DashboardView.timeIdleFooterMetrics(
            period: topModelPeriod,
            snapshot: zeroSnap,
            shortDay: shortDay,
            chinese: false
        )
        XCTAssertEqual(topModelFallback.leading.label, "Top model")
        XCTAssertEqual(topModelFallback.leading.value, "gpt-test (100%)")
        XCTAssertNil(topModelFallback.trailing)
    }

    func testHistoricalPeriodOffsetsAcrossDayWeekMonthYear() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2 // Monday
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10)))

        func contrib(_ date: String, _ tokens: Int) -> GraphJSON.Contribution {
            GraphJSON.Contribution(
                date: date,
                totals: GraphJSON.Totals(tokens: tokens, messages: 1),
                clients: [
                    GraphJSON.ClientRow(
                        client: "omp",
                        modelId: "glm-5.3",
                        tokens: GraphJSON.TokenBreakdown(
                            input: tokens,
                            output: 0,
                            cacheRead: 0,
                            cacheWrite: 0,
                            reasoning: 0
                        )
                    )
                ]
            )
        }

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 10000),
            contributions: [
                contrib("2025-11-10", 500),
                contrib("2025-12-20", 700),
                contrib("2026-11-15", 400),
                contrib("2026-12-06", 200),
                contrib("2026-12-08", 300),
                contrib("2026-12-13", 150),
                contrib("2026-12-14", 250)
            ]
        )
        let snapshot = SnapshotBuilder.build(from: json, now: now, calendar: cal)

        let prevDay = snapshot.period(.day, offset: -1)
        XCTAssertEqual(prevDay.startKey, "2026-12-13")
        XCTAssertEqual(prevDay.bucket.tokens, 150)
        XCTAssertEqual(prevDay.previousStartKey, "2026-12-12")
        XCTAssertEqual(prevDay.previousTokens, 0)

        let twoDaysAgo = snapshot.period(.day, offset: -6)
        XCTAssertEqual(twoDaysAgo.startKey, "2026-12-08")
        XCTAssertEqual(twoDaysAgo.bucket.tokens, 300)

        let prevWeek = snapshot.period(.week, offset: -1)
        XCTAssertEqual(prevWeek.startKey, "2026-12-07")
        XCTAssertEqual(prevWeek.endKey, "2026-12-13")
        XCTAssertEqual(prevWeek.spanDays, 7)
        XCTAssertEqual(prevWeek.bucket.tokens, 450) // 12-08 (300) + 12-13 (150)
        XCTAssertEqual(prevWeek.previousStartKey, "2026-11-30")
        XCTAssertEqual(prevWeek.previousEndKey, "2026-12-06")
        XCTAssertEqual(prevWeek.previousTokens, 200)

        let prevMonth = snapshot.period(.month, offset: -1)
        XCTAssertEqual(prevMonth.startKey, "2026-11-01")
        XCTAssertEqual(prevMonth.endKey, "2026-11-30")
        XCTAssertEqual(prevMonth.spanDays, 30)
        XCTAssertEqual(prevMonth.bucket.tokens, 400)

        let curYear = snapshot.period(.year, offset: 0)
        XCTAssertEqual(curYear.startKey, "2026-01-01")
        XCTAssertEqual(curYear.endKey, "2026-12-14")
        XCTAssertEqual(curYear.bucket.tokens, 1300) // 400 + 200 + 300 + 150 + 250
        XCTAssertEqual(curYear.previousStartKey, "2025-01-01")
        XCTAssertEqual(curYear.previousEndKey, "2025-12-14")
        XCTAssertEqual(curYear.previousTokens, 500) // excludes 2025-12-20

        let prevYear = snapshot.period(.year, offset: -1)
        XCTAssertEqual(prevYear.startKey, "2025-01-01")
        XCTAssertEqual(prevYear.endKey, "2025-12-31")
        XCTAssertEqual(prevYear.spanDays, 365)
        XCTAssertEqual(prevYear.bucket.tokens, 1200) // 500 + 700
    }

    func testBuildAndBuildPeriodSnapshotOffsetZeroParityAcrossAllPeriods() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 1 // Sunday-first calendar to verify Monday week normalization in both paths
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 15)))

        func row(
            _ client: String,
            _ model: String,
            providerId: String? = nil,
            input: Int,
            output: Int,
            cacheRead: Int = 0,
            cacheWrite: Int = 0,
            reasoning: Int = 0
        ) -> GraphJSON.ClientRow {
            GraphJSON.ClientRow(
                client: client,
                modelId: model,
                providerId: providerId,
                tokens: GraphJSON.TokenBreakdown(
                    input: input,
                    output: output,
                    cacheRead: cacheRead,
                    cacheWrite: cacheWrite,
                    reasoning: reasoning
                )
            )
        }

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 2950),
            contributions: [
                GraphJSON.Contribution(
                    date: "2025-11-15",
                    totals: GraphJSON.Totals(tokens: 500, messages: 4),
                    clients: [
                        row(
                            "omp",
                            "z-ai/glm-5.3",
                            providerId: "zhipu-coding-plan",
                            input: 300,
                            output: 150,
                            cacheRead: 50
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-11-05",
                    totals: GraphJSON.Totals(tokens: 400, messages: 3),
                    clients: [
                        row("claude", "claude-opus-4-6", input: 200, output: 100, cacheRead: 80, cacheWrite: 20)
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-03",
                    totals: GraphJSON.Totals(tokens: 350, messages: 2),
                    clients: [
                        row("omp", "glm-5.3", providerId: "zhipu-coding-plan", input: 200, output: 100, cacheRead: 50)
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-07",
                    totals: GraphJSON.Totals(tokens: 600, messages: 6),
                    clients: [
                        row("claude", "claude-opus-4-6", input: 200, output: 100, cacheRead: 100),
                        row(
                            "omp",
                            "z-ai/glm-5.3",
                            providerId: "zhipu-coding-plan",
                            input: 100,
                            output: 50,
                            cacheRead: 30,
                            reasoning: 20
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-09",
                    totals: GraphJSON.Totals(tokens: 600, messages: 5),
                    clients: [
                        row(
                            "omp",
                            "glm-5.3",
                            providerId: "zhipu-coding-plan",
                            input: 300,
                            output: 150,
                            cacheRead: 100,
                            cacheWrite: 50
                        ),
                        row("codex", "gpt-5", input: 0, output: 0) // zero-token row
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-10",
                    totals: GraphJSON.Totals(tokens: 500, messages: 7),
                    clients: [
                        row("claude", "claude-opus-4-6", input: 150, output: 100, cacheRead: 50),
                        row("omp", "glm-5.3", providerId: "zhipu-coding-plan", input: 100, output: 50, cacheRead: 50)
                    ]
                )
            ]
        )

        func assertBucketsEqual(_ lhs: Bucket, _ rhs: Bucket, _ context: String) {
            XCTAssertEqual(lhs.tokens, rhs.tokens, "\(context) tokens")
            XCTAssertEqual(lhs.messages, rhs.messages, "\(context) messages")
            XCTAssertEqual(lhs.input, rhs.input, "\(context) input")
            XCTAssertEqual(lhs.output, rhs.output, "\(context) output")
            XCTAssertEqual(lhs.cacheRead, rhs.cacheRead, "\(context) cacheRead")
            XCTAssertEqual(lhs.reasoning, rhs.reasoning, "\(context) reasoning")
        }

        func assertSegmentsEqual(_ lhs: [ModelSegment], _ rhs: [ModelSegment], _ context: String) {
            XCTAssertEqual(lhs.count, rhs.count, "\(context) count")
            for (l, r) in zip(lhs, rhs) {
                XCTAssertEqual(l.model, r.model, "\(context) model")
                XCTAssertEqual(l.tokens, r.tokens, "\(context) tokens")
                XCTAssertEqual(l.input, r.input, "\(context) input")
                XCTAssertEqual(l.output, r.output, "\(context) output")
                XCTAssertEqual(l.cacheRead, r.cacheRead, "\(context) cacheRead")
                XCTAssertEqual(l.cacheWrite, r.cacheWrite, "\(context) cacheWrite")
                XCTAssertEqual(l.reasoning, r.reasoning, "\(context) reasoning")
            }
        }

        func assertBarsEqual(_ lhs: [DayContribution], _ rhs: [DayContribution], _ context: String) {
            XCTAssertEqual(lhs.count, rhs.count, "\(context) count")
            for (l, r) in zip(lhs, rhs) {
                XCTAssertEqual(l.date, r.date, "\(context) date")
                XCTAssertEqual(l.totalTokens, r.totalTokens, "\(context) totalTokens")
                assertSegmentsEqual(l.segments, r.segments, "\(context) [\(l.date)]")
            }
        }

        let snapshot = SnapshotBuilder.build(from: json, now: now, calendar: cal)

        for period in TimePeriod.allCases {
            let fromBuild = snapshot.period(period, offset: 0)
            let fromPeriodBuilder = SnapshotBuilder.buildPeriodSnapshot(
                period: period,
                offset: 0,
                days: snapshot.dailyContributions,
                now: now,
                calendar: cal
            )
            let ctx = "period=\(period.rawValue)"

            XCTAssertEqual(fromBuild.period, fromPeriodBuilder.period, ctx)
            XCTAssertEqual(fromBuild.offset, fromPeriodBuilder.offset, ctx)
            XCTAssertEqual(fromBuild.granularity, fromPeriodBuilder.granularity, ctx)
            XCTAssertEqual(fromBuild.startKey, fromPeriodBuilder.startKey, ctx)
            XCTAssertEqual(fromBuild.endKey, fromPeriodBuilder.endKey, ctx)
            XCTAssertEqual(fromBuild.calendarStartDate, fromPeriodBuilder.calendarStartDate, ctx)
            XCTAssertEqual(fromBuild.calendarEndDate, fromPeriodBuilder.calendarEndDate, ctx)
            XCTAssertEqual(fromBuild.spanDays, fromPeriodBuilder.spanDays, ctx)
            XCTAssertEqual(fromBuild.activeDays, fromPeriodBuilder.activeDays, ctx)
            assertBucketsEqual(fromBuild.bucket, fromPeriodBuilder.bucket, "\(ctx) bucket")
            XCTAssertEqual(fromBuild.previousTokens, fromPeriodBuilder.previousTokens, ctx)
            XCTAssertEqual(fromBuild.previousStartKey, fromPeriodBuilder.previousStartKey, ctx)
            XCTAssertEqual(fromBuild.previousEndKey, fromPeriodBuilder.previousEndKey, ctx)
            assertBarsEqual(fromBuild.modelBars, fromPeriodBuilder.modelBars, "\(ctx) modelBars")
            assertBarsEqual(fromBuild.agentBars, fromPeriodBuilder.agentBars, "\(ctx) agentBars")
            XCTAssertEqual(Set(fromBuild.agentModelBars.keys), Set(fromPeriodBuilder.agentModelBars.keys), ctx)
            for agentID in fromBuild.agentModelBars.keys.sorted() {
                assertBarsEqual(
                    fromBuild.modelBars(forAgent: agentID),
                    fromPeriodBuilder.modelBars(forAgent: agentID),
                    "\(ctx) agentModelBars[\(agentID)]"
                )
            }
            assertSegmentsEqual(fromBuild.modelTotals, fromPeriodBuilder.modelTotals, "\(ctx) modelTotals")
            XCTAssertEqual(fromBuild.modelClients, fromPeriodBuilder.modelClients, ctx)
            assertSegmentsEqual(fromBuild.agentTotals, fromPeriodBuilder.agentTotals, "\(ctx) agentTotals")
            XCTAssertEqual(Set(fromBuild.modelsByAgent.keys), Set(fromPeriodBuilder.modelsByAgent.keys), ctx)
            for agentID in fromBuild.modelsByAgent.keys.sorted() {
                assertSegmentsEqual(
                    fromBuild.modelsByAgent[agentID] ?? [],
                    fromPeriodBuilder.modelsByAgent[agentID] ?? [],
                    "\(ctx) modelsByAgent[\(agentID)]"
                )
            }
            XCTAssertEqual(Set(fromBuild.subscriptionUsage.keys), Set(fromPeriodBuilder.subscriptionUsage.keys), ctx)
            for source in fromBuild.subscriptionUsage.keys.sorted() {
                let lSub = fromBuild.subscription(for: source)
                let rSub = fromPeriodBuilder.subscription(for: source)
                assertBucketsEqual(lSub.bucket, rSub.bucket, "\(ctx) sub[\(source)]")
                assertSegmentsEqual(lSub.agents, rSub.agents, "\(ctx) sub[\(source)].agents")
            }
            XCTAssertEqual(fromBuild.peakDay, fromPeriodBuilder.peakDay, ctx)
        }

        // Empty input array remains supported (used by DashboardView before snapshot load).
        let emptyWeek = SnapshotBuilder.buildPeriodSnapshot(period: .week, offset: 0, days: [], now: now, calendar: cal)
        XCTAssertEqual(emptyWeek.bucket.tokens, 0)
        XCTAssertEqual(emptyWeek.activeDays, 0)
        XCTAssertEqual(emptyWeek.modelBars.count, 7)
        XCTAssertNil(emptyWeek.peakDay)
    }

    func testPeakDayHelperTieBreakingAndZeroTokenExclusion() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12)))

        func row(_ client: String, _ model: String, _ tokens: Int) -> GraphJSON.ClientRow {
            GraphJSON.ClientRow(
                client: client,
                modelId: model,
                tokens: GraphJSON.TokenBreakdown(input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
            )
        }

        let tiedJson = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 1000),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-08",
                    totals: GraphJSON.Totals(tokens: 500, messages: 2),
                    clients: [row("claude", "claude-opus-4-6", 300), row("omp", "glm-5.3", 200)]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-09",
                    totals: GraphJSON.Totals(tokens: 500, messages: 2),
                    clients: [row("claude", "claude-opus-4-6", 300), row("omp", "glm-5.3", 200)]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-10",
                    totals: GraphJSON.Totals(tokens: 0, messages: 0),
                    clients: []
                )
            ]
        )

        let tiedSnap = SnapshotBuilder.build(from: tiedJson, now: now, calendar: cal)
        let month = tiedSnap.period(.month)

        // All three peak-day helpers use `>=` so ties favor the latest date.
        XCTAssertEqual(month.peakDay, MaxDayInfo(date: "2026-12-09", tokens: 500))
        XCTAssertEqual(month.peakDay(forAgent: "claude"), MaxDayInfo(date: "2026-12-09", tokens: 300))
        XCTAssertEqual(month.peakDay(forAgent: "omp"), MaxDayInfo(date: "2026-12-09", tokens: 200))
        XCTAssertEqual(tiedSnap.recent30PeakDay, MaxDayInfo(date: "2026-12-09", tokens: 500))
        // UsageSnapshot.maxDay intentionally keeps strict `>` (earlier date wins on tie).
        XCTAssertEqual(tiedSnap.maxDay, MaxDayInfo(date: "2026-12-08", tokens: 500))

        // Zero-token-only data returns nil for peak-day helpers while maxDay still records 0.
        let zeroJson = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 0),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-10",
                    totals: GraphJSON.Totals(tokens: 0, messages: 0),
                    clients: []
                )
            ]
        )
        let zeroSnap = SnapshotBuilder.build(from: zeroJson, now: now, calendar: cal)
        XCTAssertNil(zeroSnap.period(.month).peakDay)
        XCTAssertNil(zeroSnap.period(.month).peakDay(forAgent: "claude"))
        XCTAssertNil(zeroSnap.recent30PeakDay)
        XCTAssertEqual(zeroSnap.maxDay, MaxDayInfo(date: "2026-12-10", tokens: 0))
    }

    func testDatedSubscriptionsProrationAndFiltering() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        XCTAssertEqual(SubscriptionFmt.parseDateKey("2026/12/5", calendar: cal), "2026-12-05")
        XCTAssertEqual(SubscriptionFmt.parseDateKey("2026.02.28", calendar: cal), "2026-02-28")
        XCTAssertNil(SubscriptionFmt.parseDateKey("2026-02-30", calendar: cal))
        XCTAssertNil(SubscriptionFmt.parseDateKey("not-a-date", calendar: cal))

        let decNow = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9)))
        let emptyJSON = GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
        let snapshot = SnapshotBuilder.build(from: emptyJSON, now: decNow, calendar: cal)

        let jan2027Now = try XCTUnwrap(cal.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 9)))
        let jan2027Snap = SnapshotBuilder.build(from: emptyJSON, now: jan2027Now, calendar: cal)

        let nov24 = snapshot.period(.day, offset: -20)
        let nov25 = snapshot.period(.day, offset: -19)
        let nov26 = snapshot.period(.day, offset: -18)
        let dec01 = snapshot.period(.day, offset: -13)
        let dec13 = snapshot.period(.day, offset: -1)
        let dec14 = snapshot.period(.day, offset: 0)

        let weekNov23 = snapshot.period(.week, offset: -3) // 2026-11-23 .. 2026-11-29
        let weekNov30 = snapshot.period(.week, offset: -2) // 2026-11-30 .. 2026-12-06
        let weekDec07 = snapshot.period(.week, offset: -1) // 2026-12-07 .. 2026-12-13
        let weekDec14 = snapshot.period(.week, offset: 0) // 2026-12-14 .. 2026-12-20

        let novPeriod = snapshot.period(.month, offset: -1)
        let decPeriod = snapshot.period(.month, offset: 0)
        let jan2027Period = jan2027Snap.period(.month, offset: 0)

        let year2025 = snapshot.period(.year, offset: -1)
        let year2026 = snapshot.period(.year, offset: 0)
        let year2027 = jan2027Snap.period(.year, offset: 0)

        // 1. Daily entry on 2026-11-24: belongs strictly to 11/24, week 11/23-29, Nov 2026, Year 2026.
        let dailyNov = AgentSubscription(amount: -36.78, currency: .cny, cycle: .daily, startDate: "2026-11-24")
        XCTAssertEqual(dailyNov.allocatedAmount(for: nov24, calendar: cal) ?? 0, -36.78, accuracy: 0.001)
        XCTAssertNil(dailyNov.allocatedAmount(for: nov25, calendar: cal))
        XCTAssertEqual(dailyNov.allocatedAmount(for: weekNov23, calendar: cal) ?? 0, -36.78, accuracy: 0.001)
        XCTAssertEqual(dailyNov.allocatedAmount(for: novPeriod, calendar: cal) ?? 0, -36.78, accuracy: 0.001)
        XCTAssertNil(dailyNov.allocatedAmount(for: decPeriod, calendar: cal))
        XCTAssertEqual(dailyNov.allocatedAmount(for: year2026, calendar: cal) ?? 0, -36.78, accuracy: 0.001)
        XCTAssertNil(dailyNov.allocatedAmount(for: year2025, calendar: cal))

        // 2. Weekly entry on 2026-11-26 (Thu): belongs strictly to week 11/23-29 and Nov 2026 (no Dec leak).
        let weeklyNov = AgentSubscription(amount: -249.1, currency: .cny, cycle: .weekly, startDate: "2026-11-26")
        XCTAssertEqual(weeklyNov.allocatedAmount(for: weekNov23, calendar: cal) ?? 0, -249.1, accuracy: 0.01)
        XCTAssertNil(weeklyNov.allocatedAmount(for: weekNov30, calendar: cal))
        XCTAssertEqual(weeklyNov.allocatedAmount(for: novPeriod, calendar: cal) ?? 0, -249.1, accuracy: 0.01)
        XCTAssertNil(weeklyNov.allocatedAmount(for: decPeriod, calendar: cal))
        XCTAssertEqual(weeklyNov.allocatedAmount(for: nov26, calendar: cal) ?? 0, -249.1 / 7.0, accuracy: 0.01)
        XCTAssertNil(weeklyNov.allocatedAmount(for: dec01, calendar: cal))

        // 3. Cross-month weekly entry on 2026-11-30 (Mon): week 11/30-12/06 belongs to Nov 2026, not Dec 2026;
        //    day view on 12/01 still receives 1/7 downward proration.
        let weeklyCross = AgentSubscription(amount: -140, currency: .cny, cycle: .weekly, startDate: "2026-11-30")
        XCTAssertEqual(weeklyCross.allocatedAmount(for: weekNov30, calendar: cal) ?? 0, -140.0, accuracy: 0.01)
        XCTAssertEqual(weeklyCross.allocatedAmount(for: novPeriod, calendar: cal) ?? 0, -140.0, accuracy: 0.01)
        XCTAssertNil(weeklyCross.allocatedAmount(for: decPeriod, calendar: cal))
        XCTAssertEqual(weeklyCross.allocatedAmount(for: dec01, calendar: cal) ?? 0, -20.0, accuracy: 0.01)

        // 4. Last-week weekly entry on 2026-12-08: full in week 12/07-13 and Dec 2026, nil in 12/14 & week 12/14-20.
        let weeklyDec = AgentSubscription(amount: -135, currency: .cny, cycle: .weekly, startDate: "2026-12-08")
        XCTAssertEqual(weeklyDec.allocatedAmount(for: weekDec07, calendar: cal) ?? 0, -135.0, accuracy: 0.01)
        XCTAssertEqual(weeklyDec.allocatedAmount(for: decPeriod, calendar: cal) ?? 0, -135.0, accuracy: 0.01)
        XCTAssertNil(weeklyDec.allocatedAmount(for: dec14, calendar: cal))
        XCTAssertNil(weeklyDec.allocatedAmount(for: weekDec14, calendar: cal))

        // 5. Monthly entry on 2026-12-15: full 310 in Dec 2026 & Year 2026; nil in Nov 2026 & Jan 2027;
        //    amortizes downward over Dec's 31 days for day (10) & week (70 full week / 60 cross-month week).
        let monthlyDec = AgentSubscription(amount: 310, currency: .cny, cycle: .monthly, startDate: "2026-12-15")
        XCTAssertEqual(monthlyDec.allocatedAmount(for: decPeriod, calendar: cal) ?? -1, 310.0, accuracy: 0.01)
        XCTAssertEqual(monthlyDec.allocatedAmount(for: year2026, calendar: cal) ?? -1, 310.0, accuracy: 0.01)
        XCTAssertNil(monthlyDec.allocatedAmount(for: novPeriod, calendar: cal))
        XCTAssertNil(monthlyDec.allocatedAmount(for: jan2027Period, calendar: cal))
        XCTAssertEqual(monthlyDec.allocatedAmount(for: dec14, calendar: cal) ?? 0, 10.0, accuracy: 0.01)
        XCTAssertEqual(monthlyDec.allocatedAmount(for: weekDec14, calendar: cal) ?? 0, 70.0, accuracy: 0.01)
        XCTAssertEqual(monthlyDec.allocatedAmount(for: weekNov30, calendar: cal) ?? 0, 60.0, accuracy: 0.01)

        // 6. Yearly entry on 2026-07-28: full 4502.4 in Year 2026, nil in 2025/2027;
        //    monthly downward allocation is amount / 12 (375.2) across all months of 2026, nil in Jan 2027;
        //    daily downward allocation is amount / 365.
        let yearly2026 = AgentSubscription(amount: 4502.4, currency: .cny, cycle: .yearly, startDate: "2026-07-28")
        XCTAssertEqual(yearly2026.allocatedAmount(for: year2026, calendar: cal) ?? 0, 4502.4, accuracy: 0.01)
        XCTAssertNil(yearly2026.allocatedAmount(for: year2025, calendar: cal))
        XCTAssertNil(yearly2026.allocatedAmount(for: year2027, calendar: cal))
        XCTAssertEqual(yearly2026.allocatedAmount(for: novPeriod, calendar: cal) ?? 0, 375.2, accuracy: 0.01)
        XCTAssertEqual(yearly2026.allocatedAmount(for: decPeriod, calendar: cal) ?? 0, 375.2, accuracy: 0.01)
        XCTAssertNil(yearly2026.allocatedAmount(for: jan2027Period, calendar: cal))
        XCTAssertEqual(yearly2026.allocatedAmount(for: dec14, calendar: cal) ?? 0, 4502.4 / 365.0, accuracy: 0.01)

        // 7. Daily USD entry on Dec 14 only shows on Dec 14, not Dec 13.
        let dailyPass = AgentSubscription(amount: 20, currency: .usd, cycle: .daily, startDate: "2026-12-14")
        XCTAssertEqual(dailyPass.allocatedAmount(for: dec14, calendar: cal) ?? 0, 20.0, accuracy: 0.001)
        XCTAssertNil(dailyPass.allocatedAmount(for: dec13, calendar: cal))

        let subs: [String: [AgentSubscription]] = [
            "zcode": [yearly2026, dailyNov, weeklyNov, weeklyCross, weeklyDec],
            "antigravity": [monthlyDec],
            "codex": [dailyPass]
        ]
        // Dec 2026: -135 + 310 + 375.2 = 550.2 CNY, plus $20 USD
        let decTotal = SubscriptionFmt.periodTotal(subs, in: decPeriod, calendar: cal)
        XCTAssertTrue(
            decTotal == "¥550.2 + $20" || decTotal == "$20 + ¥550.2",
            "Unexpected Dec total: \(decTotal ?? "nil")"
        )
        // Nov 2026: -36.78 - 249.1 - 140 + 375.2 = -50.68 CNY (no Dec entries leak into Nov)
        XCTAssertEqual(SubscriptionFmt.periodTotal(subs, in: novPeriod, calendar: cal), "-¥50.68")
        XCTAssertNil(SubscriptionFmt.periodTotal(subs, in: jan2027Period, calendar: cal))
    }

    @MainActor
    func testReportCSVFiltersDatedSubscriptionsPerMonth() {
        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 200),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-11-15",
                    totals: GraphJSON.Totals(tokens: 100, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 60,
                                output: 40,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-10",
                    totals: GraphJSON.Totals(tokens: 100, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 60,
                                output: 40,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: base)
        let subs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: -249.1, currency: .cny, cycle: .weekly, startDate: "2026-11-26"),
                AgentSubscription(amount: 480, currency: .cny, cycle: .monthly, startDate: "2026-12-02")
            ]
        ]
        let csv = String(decoding: ReportExporter.csvData(for: snapshot.months, subscriptions: subs), as: UTF8.self)
        let rows = csv.components(separatedBy: "\r\n")
        let novRow = rows.first { $0.hasPrefix("2026-11,Claude Code,") }
        let decRow = rows.first { $0.hasPrefix("2026-12,Claude Code,") }
        XCTAssertNotNil(novRow)
        XCTAssertNotNil(decRow)
        XCTAssertTrue(novRow?.contains("-¥249.1") == true)
        XCTAssertFalse(novRow?.contains("¥480") == true)
        XCTAssertTrue(decRow?.contains("¥480") == true)
        XCTAssertFalse(decRow?.contains("-¥249.1") == true)
    }

    @MainActor
    func testDashboardUnifiedPeriodAndBottomDockRender() throws {
        let now = Date()
        let today = localDayString(for: now)
        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 500_000),
            contributions: [
                GraphJSON.Contribution(
                    date: today,
                    totals: GraphJSON.Totals(tokens: 500_000, messages: 10),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "antigravity",
                            modelId: "gemini-4-neon",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 100_000,
                                output: 50000,
                                cacheRead: 350_000,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let store = Store()
        store.snapshot = SnapshotBuilder.build(from: json, now: now)
        store.lastRefresh = now
        store.subscriptions = [
            "antigravity": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: today)
            ],
            "claude": [
                AgentSubscription(amount: -80, currency: .cny, cycle: .daily, startDate: today)
            ]
        ]

        let live = try [
            LiveAgent(
                id: "antigravity",
                hour: LiveAgent.HourStat(tokens: 50000, messages: 2),
                lastActivity: now,
                today: XCTUnwrap(store.snapshot?.agentByID["antigravity"]?.today),
                models: ["gemini-4-neon"]
            )
        ]

        let views: [(String, DashboardView)] = [
            (
                "year-live",
                DashboardView(unclipped: true, isSnapshot: true, initialPeriod: .year, overrideLiveAgents: live)
            ),
            (
                "prev-month-idle",
                DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    initialPeriod: .month,
                    initialPeriodOffset: -1,
                    overrideLiveAgents: []
                )
            ),
            (
                "subs-edit",
                DashboardView(unclipped: true, isSnapshot: true, initialPeriod: .month, initialEditingSubs: true)
            )
        ]

        for (label, view) in views {
            for (scheme, appearanceName) in [(ColorScheme.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
                let hosting = NSHostingView(
                    rootView: view.environmentObject(store).environment(\.colorScheme, scheme)
                )
                hosting.appearance = NSAppearance(named: appearanceName)
                hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 900)
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                hosting.layoutSubtreeIfNeeded()
                let fit = hosting.fittingSize
                XCTAssertEqual(fit.width, ZMetrics.popoverWidth, accuracy: 0.5, "Width drifted for \(label)")
                XCTAssertGreaterThan(fit.height, 360, "Height unexpectedly small for \(label)")
            }
        }
    }

    @MainActor
    func testSubscriptionQuickAddComposerIconAndWidthConstraint() {
        let now = Date()
        let today = localDayString(for: now)
        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 100_000),
            contributions: [
                GraphJSON.Contribution(
                    date: today,
                    totals: GraphJSON.Totals(tokens: 100_000, messages: 2),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "antigravity-cli",
                            modelId: "gemini-4-neon",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 50000,
                                output: 50000,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let store = Store()
        let snapshot = SnapshotBuilder.build(from: json, now: now)
        store.snapshot = snapshot
        store.subscriptions = [
            "antigravity-cli": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: today)
            ]
        ]

        let card = SubscriptionSectionView(
            snapshot: snapshot,
            period: snapshot.period(.month),
            initialEditing: false,
            initialQuickAdd: true,
            initialDraftAgentID: "antigravity-cli"
        )
        .padding(ZMetrics.contentPadding)
        .frame(width: ZMetrics.popoverWidth)

        for (scheme, appearanceName) in [(ColorScheme.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
            let hosting = NSHostingView(
                rootView: card.environmentObject(store).environment(\.colorScheme, scheme)
            )
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 900)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            XCTAssertLessThanOrEqual(fit.width, ZMetrics.popoverWidth + 0.5)
            XCTAssertLessThan(fit.height, 420)
        }
    }

    func testSubscriptionHeatmapYearAlignmentAndRedGreenTotals() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        let subs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-01-01"),
                AgentSubscription(amount: -220, currency: .cny, cycle: .monthly, startDate: "2026-12-14"),
                AgentSubscription(amount: 50, currency: .cny, cycle: .daily) // undated
            ],
            "antigravity": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-10"),
                AgentSubscription(amount: -100, currency: .cny, cycle: .weekly, startDate: "2026-12-10")
            ],
            "codex": [
                AgentSubscription(amount: 30, currency: .cny, cycle: .daily, startDate: "2025-11-11")
            ]
        ]

        let model = SubscriptionLedgerBuilder.buildYear(2026, from: subs, calendar: cal)
        XCTAssertEqual(model.year, 2026)
        XCTAssertEqual(model.monthLabels.count, 12)

        // 2026-01-01 is Thursday -> Monday-first row index 3; rows 0..2 in column 0 must be nil.
        XCTAssertNil(model.weeks[0][0])
        XCTAssertNil(model.weeks[0][1])
        XCTAssertNil(model.weeks[0][2])
        XCTAssertEqual(model.weeks[0][3]?.dateKey, "2026-01-01")
        XCTAssertEqual(model.weeks[0][4]?.dateKey, "2026-01-02")

        // 2026-12-31 is Thursday -> last column row 3 is 2026-12-31, rows 4..6 nil.
        let lastCol = try XCTUnwrap(model.weeks.last)
        XCTAssertEqual(lastCol[3]?.dateKey, "2026-12-31")
        XCTAssertNil(lastCol[4])
        XCTAssertNil(lastCol[6])

        // Red (expense), Green (rental), Split (mixed), Empty checks.
        if case .expense = model.dayByKey["2026-01-01"]?.kind {} else {
            XCTFail("Expected expense kind on 2026-01-01")
        }
        if case .rental = model.dayByKey["2026-12-14"]?.kind {} else {
            XCTFail("Expected rental kind on 2026-12-14")
        }
        if case .mixed = model.dayByKey["2026-12-10"]?.kind {} else {
            XCTFail("Expected mixed kind on 2026-12-10")
        }
        XCTAssertEqual(model.dayByKey["2026-06-01"]?.kind, .empty)

        // Totals include 2026 dated entries plus undated evergreen entries (exclude 2025).
        XCTAssertEqual(model.expenseCount, 3)
        XCTAssertEqual(model.datedExpenseCount, 2)
        XCTAssertEqual(model.evergreenExpenseCount, 1)
        XCTAssertEqual(model.rentalCount, 2)
        XCTAssertEqual(model.datedRentalCount, 2)
        XCTAssertEqual(model.evergreenRentalCount, 0)
        XCTAssertEqual(model.undatedEntries.count, 1)
        XCTAssertTrue(model.expenseTotal?.contains("¥190") == true)
        XCTAssertTrue(model.expenseTotal?.contains("$20") == true)
        XCTAssertEqual(model.rentalTotal, "¥320")
        XCTAssertTrue(
            model.netTotal?.contains("-¥130") == true || model.netTotal?.contains("- ¥130") == true
        )
        XCTAssertTrue(model.netTotal?.contains("$20") == true)
        XCTAssertFalse(model.isNetIncome)
    }

    @MainActor
    func testSubscriptionLedgerCSVAndPNGExport() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        let subs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-12-01"),
                AgentSubscription(amount: -200, currency: .cny, cycle: .monthly, startDate: "2026-12-14")
            ],
            "custom,agent": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2025-10-05")
            ]
        ]

        let csv2026Data = SubscriptionLedgerExporter.csvData(year: 2026, subscriptions: subs, calendar: cal)
        XCTAssertTrue(csv2026Data.starts(with: [0xEF, 0xBB, 0xBF])) // UTF-8 BOM
        let csv2026 = String(decoding: csv2026Data, as: UTF8.self)
        XCTAssertTrue(csv2026.contains("\r\n"))
        XCTAssertTrue(csv2026.contains("2026,CNY,140,200,-60,1,1"))
        XCTAssertFalse(csv2026.contains("2025-10-05"))

        let csvAll = String(
            decoding: SubscriptionLedgerExporter.csvData(year: nil, subscriptions: subs, calendar: cal),
            as: UTF8.self
        )
        XCTAssertTrue(csvAll.contains("2025-10-05"))
        XCTAssertTrue(csvAll.contains("\"Custom,agent\""))

        let pngData = SubscriptionLedgerExporter.imageData(year: 2026, subscriptions: subs, calendar: cal)
        XCTAssertNotNil(pngData)
        if let pngData {
            XCTAssertGreaterThan(pngData.count, 1000)
            XCTAssertEqual(Array(pngData.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        }
    }

    func testSubscriptionHeatmapLeapYearAndColumnIndexMap() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        let subs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2024-01-01"),
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2024-02-29"),
                AgentSubscription(amount: -180, currency: .cny, cycle: .monthly, startDate: "2024-12-31")
            ]
        ]

        let model = SubscriptionLedgerBuilder.buildYear(2024, from: subs, calendar: cal)
        let modelCopy = SubscriptionLedgerBuilder.buildYear(2024, from: subs, calendar: cal)
        XCTAssertEqual(model, modelCopy)
        XCTAssertEqual(model.year, 2024)
        XCTAssertEqual(model.dayByKey.count, 366)
        XCTAssertEqual(model.columnIndexByDayKey.count, 366)
        XCTAssertEqual(model.monthLabels.count, 12)

        // 2024-02-29 must be present and preserve expense totals and kind.
        let leapDay = model.dayByKey["2024-02-29"]
        XCTAssertNotNil(leapDay)
        XCTAssertEqual(leapDay?.expenseCount, 1)
        XCTAssertEqual(leapDay?.rentalCount, 0)
        XCTAssertEqual(leapDay?.expenseTotal, "$20")
        XCTAssertNil(leapDay?.rentalTotal)
        if case .expense = leapDay?.kind {} else {
            XCTFail("Expected expense kind on leap day 2024-02-29")
        }

        // Empty days must skip totals and remain .empty.
        let emptyDay = model.dayByKey["2024-06-15"]
        XCTAssertNotNil(emptyDay)
        XCTAssertEqual(emptyDay?.kind, .empty)
        XCTAssertTrue(emptyDay?.entries.isEmpty == true)
        XCTAssertNil(emptyDay?.expenseTotal)
        XCTAssertNil(emptyDay?.rentalTotal)
        XCTAssertNil(emptyDay?.netTotal)

        // columnIndexByDayKey must match every day's column in model.weeks.
        for (colIndex, week) in model.weeks.enumerated() {
            for day in week.compactMap({ $0 }) {
                XCTAssertEqual(model.columnIndexByDayKey[day.dateKey], colIndex)
            }
        }
    }

    func testSubscriptionHeatmapBuildYearIncludeAgentSummariesEquivalence() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        let subs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-01-15"),
                AgentSubscription(amount: -220, currency: .cny, cycle: .monthly, startDate: "2026-08-20"),
                AgentSubscription(amount: 50, currency: .cny, cycle: .daily)
            ],
            "codex": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-08-20")
            ]
        ]

        let full = SubscriptionLedgerBuilder.buildYear(2026, from: subs, calendar: cal, includeAgentSummaries: true)
        let lite = SubscriptionLedgerBuilder.buildYear(2026, from: subs, calendar: cal, includeAgentSummaries: false)

        XCTAssertEqual(full.agentSummaries.count, 2)
        XCTAssertTrue(lite.agentSummaries.isEmpty)
        XCTAssertEqual(lite.year, full.year)
        XCTAssertEqual(lite.weeks, full.weeks)
        XCTAssertEqual(lite.monthLabels, full.monthLabels)
        XCTAssertEqual(lite.dayByKey, full.dayByKey)
        XCTAssertEqual(lite.columnIndexByDayKey, full.columnIndexByDayKey)
        XCTAssertEqual(lite.entries, full.entries)
        XCTAssertEqual(lite.undatedEntries, full.undatedEntries)
        XCTAssertEqual(lite.expenseTotal, full.expenseTotal)
        XCTAssertEqual(lite.rentalTotal, full.rentalTotal)
        XCTAssertEqual(lite.netTotal, full.netTotal)
        XCTAssertEqual(lite.isNetIncome, full.isNetIncome)
        XCTAssertEqual(lite.expenseCount, full.expenseCount)
        XCTAssertEqual(lite.rentalCount, full.rentalCount)
    }

    @MainActor
    func testSubscriptionHeatmapEditModeFirstFrameAndEquatableGrid() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        let subs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-03-10")
            ]
        ]
        let model = SubscriptionLedgerBuilder.buildYear(2026, from: subs, calendar: cal, includeAgentSummaries: false)
        let otherModel = SubscriptionLedgerBuilder.buildYear(
            2025,
            from: subs,
            calendar: cal,
            includeAgentSummaries: false
        )

        let gridA = SubscriptionHeatmapGridView(
            model: model,
            selectedDateKey: "2026-03-10",
            scrollable: true,
            cellSize: 9.5,
            cellSpacing: 2.5,
            initialScrollDateKey: "2026-03-10",
            onHoverDay: { _ in },
            onSelectDay: { _ in }
        )
        let gridB = SubscriptionHeatmapGridView(
            model: model,
            selectedDateKey: "2026-03-10",
            scrollable: true,
            cellSize: 9.5,
            cellSpacing: 2.5,
            initialScrollDateKey: "2026-03-10",
            onHoverDay: { _ in },
            onSelectDay: { _ in }
        )
        let gridDifferentSelection = SubscriptionHeatmapGridView(
            model: model,
            selectedDateKey: nil,
            scrollable: true,
            cellSize: 9.5,
            cellSpacing: 2.5,
            initialScrollDateKey: "2026-03-10",
            onHoverDay: { _ in },
            onSelectDay: { _ in }
        )
        let gridDifferentYear = SubscriptionHeatmapGridView(
            model: otherModel,
            selectedDateKey: "2026-03-10",
            scrollable: true,
            cellSize: 9.5,
            cellSpacing: 2.5,
            initialScrollDateKey: "2026-03-10",
            onHoverDay: { _ in },
            onSelectDay: { _ in }
        )
        XCTAssertEqual(gridA, gridB)
        XCTAssertNotEqual(gridA, gridDifferentSelection)
        XCTAssertNotEqual(gridA, gridDifferentYear)

        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 12)))
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: []),
            now: now,
            calendar: cal
        )
        let store = Store()
        store.snapshot = snapshot
        store.subscriptions = subs

        let card = SubscriptionSectionView(
            snapshot: snapshot,
            period: snapshot.period(.month),
            initialEditing: true
        )
        .padding(ZMetrics.contentPadding)
        .frame(width: ZMetrics.popoverWidth)

        for (scheme, appearanceName) in [(ColorScheme.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
            let hosting = NSHostingView(
                rootView: card.environmentObject(store).environment(\.colorScheme, scheme)
            )
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 900)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            XCTAssertLessThanOrEqual(fit.width, ZMetrics.popoverWidth + 0.5)
            XCTAssertGreaterThan(fit.height, 120)
        }
    }

    func testSubscriptionHeatmapBuildYearPerformance() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        let subs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-01-05"),
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-02-05"),
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-03-05"),
                AgentSubscription(amount: -220, currency: .cny, cycle: .monthly, startDate: "2026-06-15")
            ],
            "codex": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-01-10"),
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-04-10"),
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-07-10")
            ],
            "cursor": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-03-05"),
                AgentSubscription(amount: -100, currency: .cny, cycle: .weekly, startDate: "2026-09-20")
            ]
        ]

        measure {
            var lastCount = 0
            for _ in 0 ..< 25 {
                let model = SubscriptionLedgerBuilder.buildYear(
                    2026,
                    from: subs,
                    calendar: cal,
                    includeAgentSummaries: false
                )
                lastCount = model.dayByKey.count
            }
            XCTAssertEqual(lastCount, 365)
        }
    }

    @MainActor
    func testStoreSubscriptionCRUDHelpers() {
        let suiteKey = SubscriptionPersistence.defaultsKey
        let backup = UserDefaults.standard.data(forKey: suiteKey)
        defer {
            if let backup {
                UserDefaults.standard.set(backup, forKey: suiteKey)
            } else {
                UserDefaults.standard.removeObject(forKey: suiteKey)
            }
        }

        let store = Store()
        store.subscriptions = [:]
        let item1 = AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-12-01")
        store.addSubscription(item1, for: "claude")
        XCTAssertEqual(store.subscriptions["claude"]?.count, 1)

        let updated = AgentSubscription(
            id: item1.id,
            amount: -200,
            currency: .cny,
            cycle: .monthly,
            startDate: "2026-12-02"
        )
        store.updateSubscription(updated, fromAgentID: "claude", toAgentID: "codex")
        XCTAssertNil(store.subscriptions["claude"])
        XCTAssertEqual(store.subscriptions["codex"]?.first?.amount, -200)
        XCTAssertEqual(store.subscriptions["codex"]?.first?.startDate, "2026-12-02")

        store.removeSubscription(id: item1.id, for: "codex")
        XCTAssertNil(store.subscriptions["codex"])
    }

    @MainActor
    func testInlineRowDeleteConfirmationArmCancelAndConfirm() {
        let suiteKey = SubscriptionPersistence.defaultsKey
        let backup = UserDefaults.standard.data(forKey: suiteKey)
        defer {
            if let backup {
                UserDefaults.standard.set(backup, forKey: suiteKey)
            } else {
                UserDefaults.standard.removeObject(forKey: suiteKey)
            }
        }

        let store = Store()
        store.subscriptions = [:]
        let claudeA = AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")
        let claudeB = AgentSubscription(amount: 100, currency: .usd, cycle: .monthly, startDate: "2026-12-02")
        let codexItem = AgentSubscription(amount: -30, currency: .usd, cycle: .monthly, startDate: "2026-12-03")
        store.addSubscription(claudeA, for: "claude")
        store.addSubscription(claudeB, for: "claude")
        store.addSubscription(codexItem, for: "codex")

        let entryClaudeA = SubscriptionLedgerEntry(
            id: claudeA.id,
            agentID: "claude",
            subscription: claudeA,
            dateKey: claudeA.startDate
        )
        let entryCodex = SubscriptionLedgerEntry(
            id: codexItem.id,
            agentID: "codex",
            subscription: codexItem,
            dateKey: codexItem.startDate
        )

        var pendingID: UUID?

        // Arming a row does not mutate Store.subscriptions
        SubscriptionLedgerWindowView.armPendingDelete(entryClaudeA.id, pendingID: &pendingID)
        XCTAssertEqual(pendingID, claudeA.id)
        XCTAssertEqual(store.subscriptions["claude"]?.map(\.id), [claudeA.id, claudeB.id])
        XCTAssertEqual(store.subscriptions["codex"]?.map(\.id), [codexItem.id])

        // Arming a second row replaces the previous pending ID (only one armed at a time)
        SubscriptionLedgerWindowView.armPendingDelete(entryCodex.id, pendingID: &pendingID)
        XCTAssertEqual(pendingID, codexItem.id)

        // Confirming an unarmed entry is a no-op
        XCTAssertFalse(SubscriptionLedgerWindowView.confirmPendingDelete(
            entryClaudeA,
            pendingID: &pendingID,
            in: store
        ))
        XCTAssertEqual(pendingID, codexItem.id)
        XCTAssertEqual(store.subscriptions["claude"]?.map(\.id), [claudeA.id, claudeB.id])

        // Canceling clears the pending ID and leaves Store.subscriptions unchanged
        SubscriptionLedgerWindowView.cancelPendingDelete(pendingID: &pendingID)
        XCTAssertNil(pendingID)
        XCTAssertEqual(store.subscriptions["claude"]?.map(\.id), [claudeA.id, claudeB.id])
        XCTAssertEqual(store.subscriptions["codex"]?.map(\.id), [codexItem.id])

        // Arming and confirming removes only the targeted UUID entry
        SubscriptionLedgerWindowView.armPendingDelete(entryClaudeA.id, pendingID: &pendingID)
        XCTAssertTrue(SubscriptionLedgerWindowView.confirmPendingDelete(entryClaudeA, pendingID: &pendingID, in: store))
        XCTAssertNil(pendingID)
        XCTAssertEqual(store.subscriptions["claude"]?.map(\.id), [claudeB.id])
        XCTAssertEqual(store.subscriptions["codex"]?.map(\.id), [codexItem.id])

        // Localized confirmation copy
        XCTAssertEqual(L("Delete", chinese: true), "删除")
        XCTAssertEqual(L("Delete", chinese: false), "Delete")
        XCTAssertEqual(L("Cancel", chinese: true), "取消")
    }

    @MainActor
    func testPeriodRangeLabelDeltaPrefixAndCaches() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        let jan1 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 9)))
        let jan1Snap = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: []),
            now: jan1,
            calendar: cal
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                jan1Snap.period(.month, offset: 0),
                referenceDate: jan1,
                calendar: cal,
                chinese: true
            ),
            "1/1"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                jan1Snap.period(.year, offset: 0),
                referenceDate: jan1,
                calendar: cal,
                chinese: false
            ),
            "1/1"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                jan1Snap.period(.week, offset: 0),
                referenceDate: jan1,
                calendar: cal,
                chinese: false
            ),
            "2025/12/29 – 1/4"
        )
        let jan2027 = try XCTUnwrap(cal.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 9)))
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                jan1Snap.period(.week, offset: 0),
                referenceDate: jan2027,
                calendar: cal,
                chinese: false
            ),
            "2025/12/29 – 2026/1/4"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                jan1Snap.period(.week, offset: -1),
                referenceDate: jan1,
                calendar: cal,
                chinese: false
            ),
            "2025/12/22 – 12/28"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                jan1Snap.period(.day, offset: -1),
                referenceDate: jan1,
                calendar: cal,
                chinese: false
            ),
            "2025/12/31"
        )

        let dec14 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10)))
        let dec14Snap = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: []),
            now: dec14,
            calendar: cal
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                dec14Snap.period(.day, offset: 0),
                referenceDate: dec14,
                calendar: cal,
                chinese: true
            ),
            "12/14"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                dec14Snap.period(.week, offset: 0),
                referenceDate: dec14,
                calendar: cal,
                chinese: true
            ),
            "12/14 – 12/20"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                dec14Snap.period(.month, offset: 0),
                referenceDate: dec14,
                calendar: cal,
                chinese: true
            ),
            "12/1 – 12/14"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                dec14Snap.period(.month, offset: -1),
                referenceDate: dec14,
                calendar: cal,
                chinese: true
            ),
            "2026年11月"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                dec14Snap.period(.month, offset: -1),
                referenceDate: dec14,
                calendar: cal,
                chinese: false
            ),
            "Nov 2026"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                dec14Snap.period(.year, offset: 0),
                referenceDate: dec14,
                calendar: cal,
                chinese: true
            ),
            "1/1 – 12/14"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                dec14Snap.period(.year, offset: -1),
                referenceDate: dec14,
                calendar: cal,
                chinese: true
            ),
            "2025年"
        )
        XCTAssertEqual(
            DashboardView.formatPeriodRangeLabel(
                dec14Snap.period(.year, offset: -1),
                referenceDate: dec14,
                calendar: cal,
                chinese: false
            ),
            "2025"
        )

        // Delta prefixes differentiate current vs historical day in both locales
        XCTAssertEqual(DashboardView.periodDeltaPrefix(dec14Snap.period(.day, offset: 0), chinese: true), "较昨日")
        XCTAssertEqual(DashboardView.periodDeltaPrefix(dec14Snap.period(.day, offset: -1), chinese: true), "较前日")
        XCTAssertEqual(DashboardView.periodDeltaPrefix(dec14Snap.period(.day, offset: 0), chinese: false), "vs yest")
        XCTAssertEqual(
            DashboardView.periodDeltaPrefix(dec14Snap.period(.day, offset: -1), chinese: false),
            "vs prev day"
        )
        XCTAssertEqual(DashboardView.periodDeltaPrefix(dec14Snap.period(.month, offset: 0), chinese: true), "较上月")
        XCTAssertEqual(DashboardView.periodDeltaPrefix(dec14Snap.period(.month, offset: -1), chinese: true), "较前月")

        // Repeated historical period lookups return consistent cached snapshots
        let firstHist = dec14Snap.period(.month, offset: -1)
        let secondHist = dec14Snap.period(.month, offset: -1)
        XCTAssertEqual(firstHist.startKey, secondHist.startKey)
        XCTAssertEqual(firstHist.endKey, secondHist.endKey)
        XCTAssertEqual(firstHist.bucket.tokens, secondHist.bucket.tokens)

        // Fast calendar-based SubscriptionFmt.date & dateKey validation (including leap-year rules)
        let leap = SubscriptionFmt.date(from: "2024-02-29", calendar: cal)
        XCTAssertNotNil(leap)
        XCTAssertEqual(leap.map { SubscriptionFmt.dateKey(from: $0, calendar: cal) }, "2024-02-29")
        XCTAssertNil(SubscriptionFmt.date(from: "2026-02-29", calendar: cal))
        XCTAssertNil(SubscriptionFmt.date(from: "2026-02-30", calendar: cal))
        XCTAssertNil(SubscriptionFmt.date(from: "2026-13-01", calendar: cal))
    }

    @MainActor
    func testAgentIconFullBleedAndCutoutClassification() throws {
        let testFile = URL(filePath: #filePath)
        let repoRoot = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let iconsDir = repoRoot.appending(path: "Resources/icons", directoryHint: .isDirectory)

        let fullBleedAssets = [
            "pi.svg", "cursor.png", "droid.svg", "kiro.svg", "kilocode.svg",
            "t3.png", "openchamber.png", "dsh.png", "kimi.png", "codex.svg"
        ]
        for file in fullBleedAssets {
            let url = iconsDir.appending(component: file)
            let raw = try XCTUnwrap(NSImage(contentsOf: url), "Missing icon \(file)")
            let trimmed = try XCTUnwrap(AgentIcon.alphaTrimmed(raw), "Failed alphaTrimmed for \(file)")
            XCTAssertTrue(trimmed.isFullBleed, "Expected full-bleed classification for \(file)")
            XCTAssertEqual(trimmed.fit, 1.0, accuracy: 0.001, "Expected fit == 1.0 for full-bleed \(file)")
        }

        let cutoutAssets = [
            "antigravity.png", "omp.svg", "deveco.png", "hermes.png",
            "cline.png", "amp.svg", "openclaw.svg"
        ]
        for file in cutoutAssets {
            let url = iconsDir.appending(component: file)
            let raw = try XCTUnwrap(NSImage(contentsOf: url), "Missing icon \(file)")
            let trimmed = try XCTUnwrap(AgentIcon.alphaTrimmed(raw), "Failed alphaTrimmed for \(file)")
            XCTAssertFalse(trimmed.isFullBleed, "Expected cut-out classification for \(file)")
            XCTAssertGreaterThan(trimmed.fit, 0.5, "Unexpectedly tiny fit for \(file)")
            XCTAssertLessThanOrEqual(trimmed.fit, 1.0, "Fit exceeded 1.0 for \(file)")
        }
    }

    @MainActor
    func testBottomDockBarMultipleAgentCountsAndSelectionRender() {
        let now = Date()
        let today = localDayString(for: now)
        let agentIDs = [
            "antigravity", "antigravity-cli", "pi", "claude", "codex",
            "omp", "zcode", "hermes", "deveco"
        ]
        let rows = agentIDs.enumerated().map { idx, id in
            GraphJSON.ClientRow(
                client: id,
                modelId: "gemini-4-neon",
                tokens: GraphJSON.TokenBreakdown(
                    input: 10000 * (9 - idx),
                    output: 5000 * (9 - idx),
                    cacheRead: 30000 * (9 - idx),
                    cacheWrite: 0,
                    reasoning: 0
                )
            )
        }
        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 2_025_000),
            contributions: [
                GraphJSON.Contribution(
                    date: today,
                    totals: GraphJSON.Totals(tokens: 2_025_000, messages: 25),
                    clients: rows
                )
            ]
        )
        let store = Store()
        store.snapshot = SnapshotBuilder.build(from: json, now: now)
        store.lastRefresh = now

        func makeLive(_ count: Int) -> [LiveAgent] {
            agentIDs.prefix(count).enumerated().map { idx, id in
                LiveAgent(
                    id: id,
                    hour: idx == 0 ? LiveAgent.HourStat(tokens: 45000, messages: 2) : nil,
                    lastActivity: now.addingTimeInterval(Double(-idx * 60)),
                    today: store.snapshot?.agentByID[id]?.today ?? Bucket(),
                    models: ["gemini-4-neon"]
                )
            }
        }

        let scenarios: [(String, DashboardView)] = [
            (
                "live-1-selected",
                DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    initialSelectedAgent: "antigravity",
                    overrideLiveAgents: makeLive(1)
                )
            ),
            (
                "live-3-selected",
                DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    initialSelectedAgent: "pi",
                    overrideLiveAgents: makeLive(3)
                )
            ),
            (
                "live-9-overflow",
                DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    initialSelectedAgent: "deveco",
                    overrideLiveAgents: makeLive(9)
                )
            )
        ]

        for (label, view) in scenarios {
            for (scheme, appearanceName) in [(ColorScheme.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
                let hosting = NSHostingView(
                    rootView: view.environmentObject(store).environment(\.colorScheme, scheme)
                )
                hosting.appearance = NSAppearance(named: appearanceName)
                hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 900)
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.04))
                hosting.layoutSubtreeIfNeeded()
                let fit = hosting.fittingSize
                XCTAssertEqual(
                    fit.width,
                    ZMetrics.popoverWidth,
                    accuracy: 0.5,
                    "Width drifted for \(label) (\(scheme))"
                )
                XCTAssertGreaterThan(fit.height, 360, "Height unexpectedly small for \(label) (\(scheme))")
            }
        }
    }

    func testDockCostPeriodTagsAndSummaries() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        let refDate = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12)))
        let dayKey = SubscriptionFmt.dateKey(from: refDate, calendar: cal)

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 100_000),
            contributions: [
                GraphJSON.Contribution(
                    date: dayKey,
                    totals: GraphJSON.Totals(tokens: 100_000, messages: 4),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 60000,
                                output: 40000,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: json, now: refDate, calendar: cal)

        let dayCurrent = snapshot.period(.day, offset: 0)
        let weekCurrent = snapshot.period(.week, offset: 0)
        let monthCurrent = snapshot.period(.month, offset: 0)
        let yearCurrent = snapshot.period(.year, offset: 0)

        let dayPrev = snapshot.period(.day, offset: -1)
        let weekPrev = snapshot.period(.week, offset: -1)
        let monthPrev = snapshot.period(.month, offset: -1)
        let yearPrev = snapshot.period(.year, offset: -1)

        // Current period tags (ZH & EN)
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: dayCurrent, calendar: cal, chinese: true), "今日")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: weekCurrent, calendar: cal, chinese: true), "本周")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: monthCurrent, calendar: cal, chinese: true), "本月")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: yearCurrent, calendar: cal, chinese: true), "今年")

        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: dayCurrent, calendar: cal, chinese: false), "Today")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: weekCurrent, calendar: cal, chinese: false), "Wk")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: monthCurrent, calendar: cal, chinese: false), "Mo")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: yearCurrent, calendar: cal, chinese: false), "Yr")

        // Historical period tags (ZH & EN)
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: dayPrev, calendar: cal, chinese: true), "12/13")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: weekPrev, calendar: cal, chinese: true), "当周")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: monthPrev, calendar: cal, chinese: true), "11月")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: yearPrev, calendar: cal, chinese: true), "2025")

        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: dayPrev, calendar: cal, chinese: false), "12/13")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: weekPrev, calendar: cal, chinese: false), "Wk")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: monthPrev, calendar: cal, chinese: false), "Nov")
        XCTAssertEqual(DashboardView.dockCostPeriodTag(for: yearPrev, calendar: cal, chinese: false), "2025")

        // Summary matching SubscriptionFmt.periodTotal + net income detection + zero fallback
        let paidSubs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 310, currency: .cny, cycle: .monthly, startDate: "2026-12-01")]
        ]
        for period in [dayCurrent, weekCurrent, monthCurrent, yearCurrent, monthPrev] {
            let summary = DashboardView.dockPeriodCostSummary(paidSubs, in: period, calendar: cal, chinese: true)
            let expected = SubscriptionFmt.periodTotal(paidSubs, in: period, calendar: cal)
            if let expected {
                XCTAssertEqual(summary.amount, expected)
                XCTAssertFalse(summary.isZero)
                XCTAssertFalse(summary.isNetIncome)
            } else {
                XCTAssertTrue(summary.isZero)
                XCTAssertEqual(summary.amount, "¥0")
            }
        }

        // Single USD currency fallback when period has no active entries
        let usdOnlySubs: [String: [AgentSubscription]] = [
            "codex": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")]
        ]
        let usdPrevMonth = DashboardView.dockPeriodCostSummary(usdOnlySubs, in: monthPrev, calendar: cal, chinese: true)
        XCTAssertTrue(usdPrevMonth.isZero)
        XCTAssertEqual(usdPrevMonth.amount, "$0")

        // Mixed currencies fallback uses locale default
        let mixedSubs: [String: [AgentSubscription]] = [
            "codex": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "claude": [AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-12-01")]
        ]
        let mixedPrevMonth = DashboardView.dockPeriodCostSummary(mixedSubs, in: monthPrev, calendar: cal, chinese: true)
        XCTAssertTrue(mixedPrevMonth.isZero)
        XCTAssertEqual(
            mixedPrevMonth.amount,
            SubscriptionFmt.amount(0, currency: SubscriptionCurrency.defaultForLocale)
        )

        // Net income detection
        let rentalSubs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: -120, currency: .cny, cycle: .monthly, startDate: "2026-12-01")]
        ]
        let rentalMonth = DashboardView.dockPeriodCostSummary(
            rentalSubs,
            in: monthCurrent,
            calendar: cal,
            chinese: true
        )
        XCTAssertFalse(rentalMonth.isZero)
        XCTAssertTrue(rentalMonth.isNetIncome)
        XCTAssertEqual(rentalMonth.amount, "-¥120")
        XCTAssertNotNil(rentalMonth.dailyAvg)

        let daySummary = DashboardView.dockPeriodCostSummary(paidSubs, in: dayCurrent, calendar: cal, chinese: true)
        XCTAssertNil(daySummary.dailyAvg)
    }

    @MainActor
    func testBottomDockCostPillPreservesPopoverWidthAcrossLiveAgentsAndCurrencies() {
        let now = Date()
        let today = localDayString(for: now)
        let agentIDs = [
            "antigravity", "antigravity-cli", "pi", "claude", "codex",
            "omp", "zcode", "hermes", "deveco"
        ]
        let rows = agentIDs.enumerated().map { idx, id in
            GraphJSON.ClientRow(
                client: id,
                modelId: "gemini-4-neon",
                tokens: GraphJSON.TokenBreakdown(
                    input: 10000 * (9 - idx),
                    output: 5000 * (9 - idx),
                    cacheRead: 30000 * (9 - idx),
                    cacheWrite: 0,
                    reasoning: 0
                )
            )
        }
        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 2_025_000),
            contributions: [
                GraphJSON.Contribution(
                    date: today,
                    totals: GraphJSON.Totals(tokens: 2_025_000, messages: 25),
                    clients: rows
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: json, now: now)

        func makeLive(_ count: Int) -> [LiveAgent] {
            agentIDs.prefix(count).enumerated().map { idx, id in
                LiveAgent(
                    id: id,
                    hour: idx == 0 ? LiveAgent.HourStat(tokens: 45000, messages: 2) : nil,
                    lastActivity: now.addingTimeInterval(Double(-idx * 60)),
                    today: snapshot.agentByID[id]?.today ?? Bucket(),
                    models: ["gemini-4-neon"]
                )
            }
        }

        let subConfigs: [(String, [String: [AgentSubscription]])] = [
            ("empty", [:]),
            (
                "single-cny",
                ["claude": [AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: today)]]
            ),
            ("multi-currency", [
                "claude": [AgentSubscription(amount: 1480.5, currency: .cny, cycle: .monthly, startDate: today)],
                "codex": [AgentSubscription(amount: 200, currency: .usd, cycle: .monthly, startDate: today)]
            ]),
            (
                "net-income",
                ["claude": [AgentSubscription(amount: -320, currency: .cny, cycle: .monthly, startDate: today)]]
            )
        ]

        for (subLabel, subs) in subConfigs {
            let store = Store()
            store.snapshot = snapshot
            store.lastRefresh = now
            store.subscriptions = subs

            for liveCount in [0, 1, 5, 9] {
                let view = DashboardView(
                    unclipped: true,
                    isSnapshot: true,
                    initialPeriod: .month,
                    overrideLiveAgents: makeLive(liveCount)
                )
                for (scheme, appearanceName) in [(ColorScheme.dark, NSAppearance.Name.darkAqua), (.light, .aqua)] {
                    let hosting = NSHostingView(
                        rootView: view.environmentObject(store).environment(\.colorScheme, scheme)
                    )
                    hosting.appearance = NSAppearance(named: appearanceName)
                    hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 900)
                    hosting.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                    hosting.layoutSubtreeIfNeeded()
                    let fit = hosting.fittingSize
                    XCTAssertEqual(
                        fit.width,
                        ZMetrics.popoverWidth,
                        accuracy: 0.5,
                        "Width overflowed for \(subLabel) live=\(liveCount) (\(scheme))"
                    )
                }
            }
        }
    }

    func testQuotaRingsRainbowSegmentsAndProgressiveUsedSpecs() {
        let gap = 0.018
        let slot = 1.0 / 7.0

        // nil / invalid inputs for Scheme A always return 7 dimmed slots (activeFraction == 0)
        for invalid in [nil, Double.nan, Double.infinity, -Double.infinity] as [Double?] {
            let specs = QuotaRings.rainbowSegmentSpecs(weeklyPercent: invalid, gap: gap)
            XCTAssertEqual(specs.count, 7)
            XCTAssertEqual(specs.map(\.index), Array(0 ..< 7))
            XCTAssertEqual(specs.map(\.colorIndex), Array(0 ..< 7))
            XCTAssertTrue(specs.allSatisfy { $0.activeFraction == 0 })
            for i in 0 ..< 6 {
                XCTAssertEqual(specs[i + 1].start - specs[i].end, gap, accuracy: 1e-6)
            }
        }

        // Clamped negative & >100 inputs for Scheme A
        let negativeA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: -15, gap: gap)
        XCTAssertTrue(negativeA.allSatisfy { $0.activeFraction == 0 })
        let overA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 150, gap: gap)
        XCTAssertTrue(overA.allSatisfy { $0.activeFraction == 1.0 })

        // 0% remaining: all 7 segments dimmed
        let zeroA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 0, gap: gap)
        XCTAssertTrue(zeroA.allSatisfy { $0.activeFraction == 0 })

        // 1% remaining: keeps at least 0.18 red spark on segment 0
        let onePctA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 1, gap: gap)
        XCTAssertEqual(onePctA[0].activeFraction, 0.18, accuracy: 1e-6)
        XCTAssertTrue(onePctA.dropFirst().allSatisfy { $0.activeFraction == 0 })

        // Exact k/7 boundaries (IEEE 754 precision checks)
        let oneSeventhA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 100.0 / 7.0, gap: gap)
        XCTAssertEqual(oneSeventhA[0].activeFraction, 1.0, accuracy: 1e-6)
        XCTAssertTrue(oneSeventhA.dropFirst().allSatisfy { $0.activeFraction == 0 })

        let twoSeventhsA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 200.0 / 7.0, gap: gap)
        XCTAssertEqual(twoSeventhsA[0].activeFraction, 1.0, accuracy: 1e-6)
        XCTAssertEqual(twoSeventhsA[1].activeFraction, 1.0, accuracy: 1e-6)
        XCTAssertTrue(twoSeventhsA.dropFirst(2).allSatisfy { $0.activeFraction == 0 })

        // 50% = 3.5 days: segments 0,1,2 full (1.0), segment 3 half (0.5), segments 4,5,6 zero
        let halfA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 50, gap: gap)
        XCTAssertEqual(halfA[0].activeFraction, 1.0, accuracy: 1e-6)
        XCTAssertEqual(halfA[1].activeFraction, 1.0, accuracy: 1e-6)
        XCTAssertEqual(halfA[2].activeFraction, 1.0, accuracy: 1e-6)
        XCTAssertEqual(halfA[3].activeFraction, 0.5, accuracy: 1e-6)
        XCTAssertEqual(halfA[4].activeFraction, 0.0, accuracy: 1e-6)
        XCTAssertEqual(halfA[5].activeFraction, 0.0, accuracy: 1e-6)
        XCTAssertEqual(halfA[6].activeFraction, 0.0, accuracy: 1e-6)

        let fiveSeventhsA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 500.0 / 7.0, gap: gap)
        XCTAssertEqual(fiveSeventhsA.prefix(5).map(\.activeFraction), [1, 1, 1, 1, 1])
        XCTAssertEqual(fiveSeventhsA.suffix(2).map(\.activeFraction), [0, 0])

        let sixSeventhsA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 600.0 / 7.0, gap: gap)
        XCTAssertEqual(sixSeventhsA.prefix(6).map(\.activeFraction), [1, 1, 1, 1, 1, 1])
        XCTAssertEqual(sixSeventhsA[6].activeFraction, 0)

        let fullA = QuotaRings.rainbowSegmentSpecs(weeklyPercent: 100, gap: gap)
        XCTAssertTrue(fullA.allSatisfy { $0.activeFraction == 1.0 })

        // Scheme B (progressiveUsedSpecs — counter-clockwise from 12 o'clock):
        // nil / invalid inputs -> unusedEnd == 1.0, no segments
        for invalid in [nil, Double.nan, Double.infinity, -Double.infinity] as [Double?] {
            let state = QuotaRings.progressiveUsedSpecs(weeklyPercent: invalid)
            XCTAssertEqual(state.unusedEnd, 1.0)
            XCTAssertTrue(state.segments.isEmpty)
        }

        // 100% and >100% remaining -> 0% used, single base circle
        for fullPct in [100.0, 150.0] {
            let state = QuotaRings.progressiveUsedSpecs(weeklyPercent: fullPct)
            XCTAssertEqual(state.unusedEnd, 1.0, accuracy: 1e-6)
            XCTAssertTrue(state.segments.isEmpty)
        }

        // 600/7 % remaining (1/7 used) -> IEEE 754 stability: strictly 1 segment (Violet, colorIndex 6) at [6/7, 1.0]
        let usedOneSeventh = QuotaRings.progressiveUsedSpecs(weeklyPercent: 600.0 / 7.0)
        XCTAssertEqual(usedOneSeventh.unusedEnd, 6 * slot, accuracy: 1e-6)
        XCTAssertEqual(usedOneSeventh.segments.count, 1)
        XCTAssertEqual(usedOneSeventh.segments[0].index, 0)
        XCTAssertEqual(usedOneSeventh.segments[0].colorIndex, 6)
        XCTAssertEqual(usedOneSeventh.segments[0].start, 6 * slot, accuracy: 1e-6)
        XCTAssertEqual(usedOneSeventh.segments[0].end, 1.0, accuracy: 1e-6)
        XCTAssertEqual(usedOneSeventh.segments[0].activeFraction, 1.0, accuracy: 1e-6)

        // 500/7 % remaining (2/7 used) -> Violet [6/7, 1.0] + Blue [5/7, 6/7]
        let usedTwoSevenths = QuotaRings.progressiveUsedSpecs(weeklyPercent: 500.0 / 7.0)
        XCTAssertEqual(usedTwoSevenths.unusedEnd, 5 * slot, accuracy: 1e-6)
        XCTAssertEqual(usedTwoSevenths.segments.map(\.colorIndex), [6, 5])
        XCTAssertEqual(usedTwoSevenths.segments[1].start, 5 * slot, accuracy: 1e-6)
        XCTAssertEqual(usedTwoSevenths.segments[1].end, 6 * slot, accuracy: 1e-6)

        // 50% remaining -> 3.5/7 used -> Violet, Blue, Cyan full + half Green [0.5, 4/7]
        let usedHalf = QuotaRings.progressiveUsedSpecs(weeklyPercent: 50)
        XCTAssertEqual(usedHalf.unusedEnd, 0.5, accuracy: 1e-6)
        XCTAssertEqual(usedHalf.segments.count, 4)
        XCTAssertEqual(usedHalf.segments.map(\.colorIndex), [6, 5, 4, 3])
        XCTAssertEqual(usedHalf.segments[3].activeFraction, 0.5, accuracy: 1e-6)
        XCTAssertEqual(usedHalf.segments[3].start, 0.5, accuracy: 1e-6)
        XCTAssertEqual(usedHalf.segments[3].end, 4 * slot, accuracy: 1e-6)

        // 200/7 % remaining (5/7 used) -> 5 segments
        let usedFiveSevenths = QuotaRings.progressiveUsedSpecs(weeklyPercent: 200.0 / 7.0)
        XCTAssertEqual(usedFiveSevenths.segments.map(\.colorIndex), [6, 5, 4, 3, 2])
        XCTAssertTrue(usedFiveSevenths.segments.allSatisfy { abs($0.activeFraction - 1.0) < 1e-6 })

        // 100/7 % remaining (6/7 used) -> 6 segments
        let usedSixSevenths = QuotaRings.progressiveUsedSpecs(weeklyPercent: 100.0 / 7.0)
        XCTAssertEqual(usedSixSevenths.segments.map(\.colorIndex), [6, 5, 4, 3, 2, 1])
        XCTAssertTrue(usedSixSevenths.segments.allSatisfy { abs($0.activeFraction - 1.0) < 1e-6 })

        // 1% remaining (99% used) -> all 7 segments, last is 0.93 of Red ending at 1/7
        let usedNinetyNine = QuotaRings.progressiveUsedSpecs(weeklyPercent: 1)
        XCTAssertEqual(usedNinetyNine.segments.count, 7)
        XCTAssertEqual(usedNinetyNine.segments.map(\.colorIndex), [6, 5, 4, 3, 2, 1, 0])
        XCTAssertEqual(usedNinetyNine.segments[6].activeFraction, 0.93, accuracy: 1e-5)
        XCTAssertEqual(usedNinetyNine.segments[6].end, slot, accuracy: 1e-6)

        // 0% and negative -> all 7 segments full (Violet..Red), ending with Red at [0, 1/7]
        for exhausted in [0.0, -10.0] {
            let state = QuotaRings.progressiveUsedSpecs(weeklyPercent: exhausted)
            XCTAssertEqual(state.unusedEnd, 0.0, accuracy: 1e-6)
            XCTAssertEqual(state.segments.count, 7)
            XCTAssertEqual(state.segments.map(\.colorIndex), [6, 5, 4, 3, 2, 1, 0])
            XCTAssertTrue(state.segments.allSatisfy { abs($0.activeFraction - 1.0) < 1e-6 })
            XCTAssertEqual(state.segments.last?.start ?? -1, 0.0, accuracy: 1e-6)
            XCTAssertEqual(state.segments.last?.end ?? -1, slot, accuracy: 1e-6)
        }
    }

    private func ringOuterInnerEdge(for metrics: QuotaRings.RainbowRingMetrics, diameter: CGFloat) -> CGFloat {
        diameter / 2 - metrics.outerInset - metrics.outerLineWidth / 2
    }

    private func ringInnerOuterEdge(for metrics: QuotaRings.RainbowRingMetrics, diameter: CGFloat) -> CGFloat {
        diameter / 2 - metrics.innerInset + metrics.innerLineWidth / 2
    }

    private func ringHollowRadius(for metrics: QuotaRings.RainbowRingMetrics, diameter: CGFloat) -> CGFloat {
        diameter / 2 - metrics.innerInset - metrics.innerLineWidth / 2
    }

    private func ringGap(for metrics: QuotaRings.RainbowRingMetrics, diameter: CGFloat) -> CGFloat {
        ringOuterInnerEdge(for: metrics, diameter: diameter) - ringInnerOuterEdge(for: metrics, diameter: diameter)
    }

    func testQuotaRingsRainbowSegmentThicknessAndHollowGeometry() {
        let slot = 1.0 / Double(QuotaRings.dayCount)
        let cases: [(compact: Bool, diameter: CGFloat, expectedLineWidth: CGFloat, expectedHollowRadius: CGFloat)] = [
            (compact: false, diameter: 17.0, expectedLineWidth: 3.20, expectedHollowRadius: 3.00),
            (compact: true, diameter: 16.0, expectedLineWidth: 2.90, expectedHollowRadius: 2.85)
        ]

        for entry in cases {
            let metrics = QuotaRings.rainbowRingMetrics(compact: entry.compact)
            XCTAssertEqual(metrics.innerLineWidth, entry.expectedLineWidth, accuracy: 1e-6)

            let gap = ringGap(for: metrics, diameter: entry.diameter)
            XCTAssertEqual(gap, 1.0, accuracy: 1e-6)
            XCTAssertGreaterThanOrEqual(gap, 0.9)

            let hollowRadius = ringHollowRadius(for: metrics, diameter: entry.diameter)
            XCTAssertEqual(hollowRadius, entry.expectedHollowRadius, accuracy: 1e-6)
            XCTAssertGreaterThanOrEqual(hollowRadius, 2.5)
            XCTAssertGreaterThanOrEqual(hollowRadius * 2.0, 5.5)

            let innerEdgePhysicalGap = hollowRadius * 2.0 * .pi * CGFloat(metrics.segmentGap)
            XCTAssertGreaterThanOrEqual(innerEdgePhysicalGap, 0.4)

            let slotFillRatio = (slot - metrics.segmentGap) / slot
            XCTAssertGreaterThan(slotFillRatio, 0.8)
        }
    }

    @MainActor
    func testStatusBarRainbowRingsVisualAudit() throws {
        let auditDir = ProcessInfo.processInfo.environment["ZMETER_RING_AUDIT_DIR"]
        let quotas = [
            ProviderQuota(
                provider: "Z.ai", plan: "GLM Coding Max",
                sessionRemainingPercent: 85, sessionResetsAt: nil,
                weeklyRemainingPercent: 58, weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "Session", remainingPercent: 85, remainingLabel: nil, resetsAt: nil),
                    QuotaMetricItem(label: "Weekly", remainingPercent: 58, remainingLabel: nil, resetsAt: nil)
                ]
            ),
            ProviderQuota(
                provider: "Google One", plan: "AI Ultra",
                sessionRemainingPercent: 60, sessionResetsAt: nil,
                weeklyRemainingPercent: 25, weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "5h", remainingPercent: 60, remainingLabel: nil, resetsAt: nil),
                    QuotaMetricItem(label: "Weekly", remainingPercent: 25, remainingLabel: nil, resetsAt: nil)
                ]
            ),
            ProviderQuota(
                provider: "Claude", plan: "Max",
                sessionRemainingPercent: 45, sessionResetsAt: nil,
                weeklyRemainingPercent: 85, weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "5h", remainingPercent: 45, remainingLabel: nil, resetsAt: nil),
                    QuotaMetricItem(label: "7d", remainingPercent: 85, remainingLabel: nil, resetsAt: nil)
                ]
            )
        ]

        let milestones: [(label: String, pct: Double?)] = [
            ("100%", 100),
            ("6/7", 600.0 / 7.0),
            ("5/7", 500.0 / 7.0),
            ("4/7", 400.0 / 7.0),
            ("3/7", 300.0 / 7.0),
            ("2/7", 200.0 / 7.0),
            ("1/7", 100.0 / 7.0),
            ("0%", 0),
            ("nil", nil)
        ]

        let storeA = Store()
        storeA.snapshot = SnapshotBuilder.build(from: GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 1_234_567),
            contributions: []
        ))
        storeA.quotas = quotas
        storeA.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            statusBarProviderKeys: ["z.ai", "google-one"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )

        let storeB = Store()
        storeB.snapshot = storeA.snapshot
        storeB.quotas = quotas
        storeB.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .progressiveRainbow,
            statusBarProviderKeys: ["z.ai", "google-one"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )

        let storeMixed = Store()
        storeMixed.snapshot = storeA.snapshot
        storeMixed.quotas = quotas
        storeMixed.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: [
                "google-one": .bars,
                "claude": .progressiveRings
            ],
            statusBarProviderKeys: ["z.ai", "google-one", "claude"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )

        let auditSheet = VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Weekly 7-Day Progression (17pt & 34pt)")
                    .font(ZType.section)
                    .foregroundStyle(.secondary)
                ForEach([StatusBarRingStyle.rainbowSegments, .progressiveRainbow], id: \.self) { style in
                    HStack(alignment: .center, spacing: 10) {
                        Text(style == .rainbowSegments ? "Scheme A" : "Scheme B")
                            .font(ZType.rowTitleBold)
                            .frame(width: 68, alignment: .leading)
                        ForEach(Array(milestones.enumerated()), id: \.offset) { _, step in
                            VStack(spacing: 4) {
                                QuotaRings(session: 75, weekly: step.pct, ringStyle: style)
                                    .frame(width: 17, height: 17)
                                QuotaRings(session: 75, weekly: step.pct, ringStyle: style)
                                    .frame(width: 17, height: 17)
                                    .scaleEffect(2)
                                    .frame(width: 34, height: 34)
                                Text(step.label)
                                    .font(ZType.micro.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 36)
                        }
                    }
                }
                HStack(alignment: .center, spacing: 10) {
                    Text("Mixed Bar")
                        .font(ZType.rowTitleBold)
                        .frame(width: 68, alignment: .leading)
                    MetricWell(horizontalPadding: 8, verticalPadding: 4, cornerRadius: 6) {
                        StatusBarView(state: storeMixed.statusBarState)
                    }
                }
            }
            .cardSurface(.standard)

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Settings · Scheme A")
                        .font(ZType.microSemibold)
                        .foregroundStyle(.secondary)
                    QuotaSettingsView()
                        .environmentObject(storeA)
                        .frame(width: ZMetrics.popoverWidth - ZMetrics.contentPadding * 2)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Settings · Scheme B")
                        .font(ZType.microSemibold)
                        .foregroundStyle(.secondary)
                    QuotaSettingsView()
                        .environmentObject(storeB)
                        .frame(width: ZMetrics.popoverWidth - ZMetrics.contentPadding * 2)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Settings · Mixed Per-Provider")
                        .font(ZType.microSemibold)
                        .foregroundStyle(.secondary)
                    QuotaSettingsView()
                        .environmentObject(storeMixed)
                        .frame(width: ZMetrics.popoverWidth - ZMetrics.contentPadding * 2)
                }
            }
        }
        .padding(16)

        for (name, scheme, appearanceName) in [
            ("ring-audit-dark", ColorScheme.dark, NSAppearance.Name.darkAqua),
            ("ring-audit-light", ColorScheme.light, NSAppearance.Name.aqua)
        ] {
            let appearance = NSAppearance(named: appearanceName)
            let wrapped = auditSheet
                .environment(\.colorScheme, scheme)
                .background(Color(nsColor: .windowBackgroundColor))
            let hosting = NSHostingView(rootView: wrapped)
            hosting.appearance = appearance
            hosting.wantsLayer = true
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            let width = max(ceil(fit.width), 320)
            let height = max(ceil(fit.height), 200)
            let frame = NSRect(x: 0, y: 0, width: width, height: height)

            let window = NSWindow(
                contentRect: frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance
            window.isOpaque = true
            window.backgroundColor = NSColor.windowBackgroundColor
            window.contentView = hosting
            hosting.frame = frame
            window.displayIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            hosting.layoutSubtreeIfNeeded()

            let scale: CGFloat = 2.0
            let rep = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(width * scale),
                pixelsHigh: Int(height * scale),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = NSSize(width: width, height: height)
            hosting.cacheDisplay(in: hosting.bounds, to: rep)

            XCTAssertGreaterThan(rep.pixelsWide, 400)
            XCTAssertGreaterThan(rep.pixelsHigh, 400)

            if let auditDir, !auditDir.isEmpty,
               let png = rep.representation(using: .png, properties: [:])
            {
                let dir = URL(filePath: auditDir)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? png.write(to: dir.appending(component: "\(name).png"))
            }
            window.close()
        }
    }

    func testPerProviderDisplayStyleResolutionPersistenceAndLegacyCompat() throws {
        var settings = QuotaDisplaySettings.default
        XCTAssertEqual(settings.defaultProviderStyle, .rainbowRings)
        XCTAssertNil(settings.customStyle(forProvider: "z.ai"))
        XCTAssertEqual(settings.resolvedStyle(forProvider: "z.ai"), .rainbowRings)

        // Canonicalizes aliases and does not freeze `hasCustomized`
        settings.setProviderStyle(.bars, forProvider: "Zhipu GLM")
        XCTAssertFalse(settings.hasCustomized)
        XCTAssertEqual(settings.customStyle(forProvider: "z.ai"), .bars)
        XCTAssertEqual(settings.resolvedStyle(forProvider: "z.ai"), .bars)
        XCTAssertEqual(settings.resolvedStyle(forProvider: "google-one"), .rainbowRings)

        // Explicit pin matching the old default survives global default changes, while nil follows default
        settings.setProviderStyle(.rainbowRings, forProvider: "Google One")
        settings.statusBarStyle = .bars
        XCTAssertEqual(settings.defaultProviderStyle, .bars)
        XCTAssertEqual(settings.resolvedStyle(forProvider: "google-one"), .rainbowRings)
        XCTAssertEqual(settings.resolvedStyle(forProvider: "claude"), .bars)

        // Revert single provider
        settings.setProviderStyle(nil, forProvider: "google-one")
        XCTAssertNil(settings.customStyle(forProvider: "google-one"))
        XCTAssertEqual(settings.resolvedStyle(forProvider: "google-one"), .bars)

        settings.setProviderStyle(.progressiveRings, forProvider: "claude")
        let suiteName = "ZMeterPerProviderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        QuotaDisplayPersistence.save(settings, to: defaults)
        let loaded = QuotaDisplayPersistence.load(from: defaults)
        XCTAssertEqual(loaded, settings)
        XCTAssertEqual(loaded.resolvedStyle(forProvider: "z.ai"), .bars)
        XCTAssertEqual(loaded.resolvedStyle(forProvider: "claude"), .progressiveRings)
        XCTAssertNil(loaded.customStyle(forProvider: "google-one"))

        // Legacy v1 JSON without `providerStyles` decodes cleanly
        let legacyJSON = """
        {"statusBarStyle":"rings","ringStyle":"monochrome","statusBarProviderKeys":["z.ai","google-one"],"todayCardProviderKeys":[],"hasCustomized":true}
        """
        let legacyDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(legacyDecoded.providerStyles.isEmpty)
        XCTAssertEqual(legacyDecoded.defaultProviderStyle, .monochromeRings)
        XCTAssertEqual(legacyDecoded.resolvedStyle(forProvider: "z.ai"), .monochromeRings)
    }

    @MainActor
    func testStatusBarMixedProviderModesAndWidths() {
        let zai = ProviderQuota(
            provider: "Z.ai", plan: "GLM",
            sessionRemainingPercent: 85, sessionResetsAt: nil,
            weeklyRemainingPercent: 40, weeklyResetsAt: nil,
            metrics: []
        )
        let google = ProviderQuota(
            provider: "Google One", plan: "AI Ultra",
            sessionRemainingPercent: 60, sessionResetsAt: nil,
            weeklyRemainingPercent: 20, weeklyResetsAt: nil,
            metrics: []
        )
        let claude = ProviderQuota(
            provider: "Claude", plan: "Max",
            sessionRemainingPercent: 50, sessionResetsAt: nil,
            weeklyRemainingPercent: 75, weeklyResetsAt: nil,
            metrics: []
        )
        let detected = [zai, google, claude]

        var settings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: [
                "google-one": .bars,
                "claude": .progressiveRings
            ],
            statusBarProviderKeys: ["z.ai", "google-one", "claude"],
            hasCustomized: true
        )

        let mode = StatusBarQuotaMode.resolve(from: detected, settings: settings)
        XCTAssertTrue(mode.hasMixedStyles)
        XCTAssertNil(mode.uniformStyle)
        XCTAssertEqual(mode.items.map(\.quota.canonicalKey), ["z.ai", "google-one", "claude"])
        XCTAssertEqual(mode.items.map(\.style), [.rainbowRings, .bars, .progressiveRings])

        // Reordering moves each provider with its assigned style
        settings.moveStatusBarProvider("google-one", offset: -1, detected: detected)
        let reorderedMode = StatusBarQuotaMode.resolve(from: detected, settings: settings)
        XCTAssertEqual(reorderedMode.items.map(\.quota.canonicalKey), ["google-one", "z.ai", "claude"])
        XCTAssertEqual(reorderedMode.items.map(\.style), [.bars, .rainbowRings, .progressiveRings])

        XCTAssertEqual(
            StatusBarQuotaGauge.interItemSpacing(from: .rainbowRings, to: .progressiveRings),
            2.5,
            accuracy: 0.001
        )
        XCTAssertEqual(StatusBarQuotaGauge.interItemSpacing(from: .rainbowRings, to: .bars), 3.5, accuracy: 0.001)
        XCTAssertEqual(StatusBarQuotaGauge.interItemSpacing(from: .bars, to: .rainbowRings), 3.5, accuracy: 0.001)
        XCTAssertEqual(StatusBarQuotaGauge.interItemSpacing(from: .bars, to: .bars), 3.5, accuracy: 0.001)

        func measuredWidth(for config: QuotaDisplaySettings) -> CGFloat {
            let store = Store()
            store.snapshot = SnapshotBuilder.build(
                from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 123_456), contributions: [])
            )
            store.quotas = detected
            store.quotaSettings = config
            let hosting = NSHostingView(rootView: StatusBarView(state: store.statusBarState))
            hosting.layoutSubtreeIfNeeded()
            return hosting.fittingSize.width
        }

        let twoBarsWidth = measuredWidth(for: QuotaDisplaySettings(
            statusBarStyle: .bars,
            statusBarProviderKeys: ["z.ai", "google-one"],
            hasCustomized: true
        ))
        let twoMixedWidth = measuredWidth(for: QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: ["google-one": .bars],
            statusBarProviderKeys: ["z.ai", "google-one"],
            hasCustomized: true
        ))
        let twoRingsWidth = measuredWidth(for: QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            statusBarProviderKeys: ["z.ai", "google-one"],
            hasCustomized: true
        ))
        XCTAssertLessThan(twoBarsWidth, twoMixedWidth)
        XCTAssertLessThan(twoMixedWidth, twoRingsWidth)

        let threeBarsWidth = measuredWidth(for: QuotaDisplaySettings(
            statusBarStyle: .bars,
            statusBarProviderKeys: ["z.ai", "google-one", "claude"],
            hasCustomized: true
        ))
        let threeOneRingTwoBarsWidth = measuredWidth(for: QuotaDisplaySettings(
            statusBarStyle: .bars,
            providerStyles: ["z.ai": .rainbowRings],
            statusBarProviderKeys: ["z.ai", "google-one", "claude"],
            hasCustomized: true
        ))
        let threeTwoRingsOneBarWidth = measuredWidth(for: QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: ["claude": .bars],
            statusBarProviderKeys: ["z.ai", "google-one", "claude"],
            hasCustomized: true
        ))
        let threeRingsWidth = measuredWidth(for: QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            statusBarProviderKeys: ["z.ai", "google-one", "claude"],
            hasCustomized: true
        ))
        XCTAssertLessThan(threeBarsWidth, threeOneRingTwoBarsWidth)
        XCTAssertLessThan(threeOneRingTwoBarsWidth, threeTwoRingsOneBarWidth)
        XCTAssertLessThan(threeTwoRingsOneBarWidth, threeRingsWidth)
    }

    @MainActor
    func testStatusTooltipMixedPerProviderLegends() {
        let now = Date()
        let calendar = Calendar.current
        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 500_000), contributions: []),
            now: now,
            calendar: calendar
        )
        let inventory = InstalledAgentInventory(
            installedKnownIDs: [],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: now
        )
        let zai = ProviderQuota(
            provider: "Z.ai", plan: "",
            sessionRemainingPercent: 80, sessionResetsAt: nil,
            weeklyRemainingPercent: 40, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Session", remainingPercent: 80, remainingLabel: nil, resetsAt: nil)]
        )
        let google = ProviderQuota(
            provider: "Google One", plan: "",
            sessionRemainingPercent: 70, sessionResetsAt: nil,
            weeklyRemainingPercent: 30, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: 70, remainingLabel: nil, resetsAt: nil)]
        )
        let claude = ProviderQuota(
            provider: "Claude", plan: "",
            sessionRemainingPercent: 60, sessionResetsAt: nil,
            weeklyRemainingPercent: 50, weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "5h", remainingPercent: 60, remainingLabel: nil, resetsAt: nil)]
        )

        // Single provider overridden to bars prints bars legend cleanly
        let uniformOverrideTooltip = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: inventory,
            statusBarQuotas: [zai],
            activeQuotas: [zai],
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: ["z.ai": .bars],
            errorMessage: nil,
            chinese: false,
            calendar: calendar
        )
        XCTAssertTrue(uniformOverrideTooltip.contains(L("Bars legend", chinese: false)))
        XCTAssertFalse(uniformOverrideTooltip.contains("Z.ai: \(L("Bars legend", chinese: false))"))

        // 2-provider mixed legend (ZH & EN)
        let mixedZh = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: inventory,
            statusBarQuotas: [zai, google],
            activeQuotas: [zai, google],
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: ["google-one": .bars],
            errorMessage: nil,
            chinese: true,
            calendar: calendar
        )
        XCTAssertTrue(mixedZh.contains("Z.ai：\(L("Rings rainbow legend", chinese: true))"))
        XCTAssertTrue(mixedZh.contains("Google One：\(L("Bars legend", chinese: true))"))

        // 3-provider grouped mixed legend (EN)
        let groupedEn = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: inventory,
            statusBarQuotas: [zai, google, claude],
            activeQuotas: [zai, google, claude],
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            providerStyles: ["claude": .bars],
            errorMessage: nil,
            chinese: false,
            calendar: calendar
        )
        XCTAssertTrue(groupedEn.contains("Z.ai / Google One: \(L("Rings rainbow legend", chinese: false))"))
        XCTAssertTrue(groupedEn.contains("Claude: \(L("Bars legend", chinese: false))"))
    }

    func testTokscaleServiceRequiresLocalBinaryWithoutNpxFallback() throws {
        let suiteName = "ZMeterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let lock = NSLock()
        var shellWhichCalls: [String] = []
        var executedCommands: [(argv: [String], env: [String: String], label: String)] = []

        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { ["GLM_API_KEY": "test-secret-glm-key"] },
            shellWhichProvider: { command in
                lock.lock()
                shellWhichCalls.append(command)
                lock.unlock()
                // Even if node/npx exist in the environment, TokscaleService must never query or use them.
                if command == "node" || command == "npx" {
                    return "/usr/local/bin/\(command)"
                }
                return nil
            },
            commandRunner: { argv, extraEnv, _, toolLabel in
                lock.lock()
                executedCommands.append((argv, extraEnv, toolLabel))
                lock.unlock()
                return Data()
            }
        )

        XCTAssertThrowsError(try service.launchArguments(for: ["usage", "--json"])) { error in
            XCTAssertEqual(error as? TokscaleError, .binaryNotFound)
        }

        let quotaExpectation = expectation(description: "fetchQuota fails with binaryNotFound")
        service.fetchQuota { result in
            switch result {
            case .success:
                XCTFail("Expected fetchQuota to fail when no local tokscale binary exists")
            case let .failure(error):
                XCTAssertEqual(error as? TokscaleError, .binaryNotFound)
            }
            quotaExpectation.fulfill()
        }

        let graphExpectation = expectation(description: "fetchGraph fails with binaryNotFound")
        service.fetchGraph { result in
            switch result {
            case .success:
                XCTFail("Expected fetchGraph to fail when no local tokscale binary exists")
            case let .failure(error):
                XCTAssertEqual(error as? TokscaleError, .binaryNotFound)
            }
            graphExpectation.fulfill()
        }

        wait(for: [quotaExpectation, graphExpectation], timeout: 5)

        lock.lock()
        let recordedWhich = shellWhichCalls
        let recordedExecs = executedCommands
        lock.unlock()

        XCTAssertFalse(recordedWhich.contains("npx"), "TokscaleService must not look up npx")
        XCTAssertFalse(recordedWhich.contains("node"), "TokscaleService must not look up node for npx fallback")
        XCTAssertTrue(
            recordedExecs.isEmpty,
            "TokscaleService must not launch any fallback subprocess or pass GLM_API_KEY"
        )
    }

    func testTokscaleServiceUsesLocalExecutableBinaryWhenPresent() throws {
        let dir = try makeTempDir()
        let fakeBinary = dir.appending(component: "tokscale")
        try "#!/bin/sh\nexit 0\n".write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeBinary.path(percentEncoded: false)
        )

        let suiteName = "ZMeterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: [fakeBinary.path(percentEncoded: false)],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil }
        )

        let argv = try service.launchArguments(for: ["usage", "--json"])
        XCTAssertEqual(argv, [fakeBinary.path(percentEncoded: false), "usage", "--json"])
        XCTAssertEqual(defaults.string(forKey: "tokscalePath"), fakeBinary.path(percentEncoded: false))
    }

    func testReadOnlySQLiteSpacePathAndWALCopyFallback() throws {
        let root = try makeTempDir()
        let spacedDir = root.appending(component: "Application Support Space", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: spacedDir, withIntermediateDirectories: true)
        let dbURL = spacedDir.appending(component: "usage data.db")
        let dbPath = dbURL.path(percentEncoded: false)
        XCTAssertTrue(dbPath.contains("Application Support Space/usage data.db"))
        XCTAssertFalse(dbPath.contains("%20"))

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE items (id INTEGER, name TEXT);", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "INSERT INTO items VALUES (1, 'spaced-ok');", nil, nil, nil), SQLITE_OK)

        var directName: String?
        let directOK = try ReadOnlySQLite.withDatabase(at: dbPath, tempPrefix: "space-direct") { ro -> Bool in
            try ro.query("SELECT name FROM items WHERE id = 1") { stmt in
                directName = ReadOnlySQLite.text(stmt, 0)
            }
            return true
        }
        XCTAssertEqual(directOK, true)
        XCTAssertEqual(directName, "spaced-ok")

        var attempts = 0
        var fallbackName: String?
        let fallbackOK = try ReadOnlySQLite.withDatabase(at: dbPath, tempPrefix: "space-fallback") { ro -> Bool in
            attempts += 1
            if attempts == 1 {
                throw ReadOnlySQLite.SQLiteError.stepFailed(code: SQLITE_BUSY)
            }
            try ro.query("SELECT name FROM items WHERE id = 1") { stmt in
                fallbackName = ReadOnlySQLite.text(stmt, 0)
            }
            return true
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(fallbackOK, true)
        XCTAssertEqual(fallbackName, "spaced-ok")
    }

    func testInstalledAgentDetectorSpacedPathsMultiSegmentPlistAndTrailingSlashFreeMtimeKeys() throws {
        let root = try makeTempDir()
        let appsDir = root.appending(component: "My Apps Dir", directoryHint: .isDirectory)
        let binDir = root.appending(component: "My Bin Dir", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        let appURL = appsDir.appending(component: "Zed.app", directoryHint: .isDirectory)
        try fm.createDirectory(
            at: appURL.appending(component: "Contents", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        let plistURL = appURL.appending(path: "Contents/Info.plist")
        let plistPath = plistURL.path(percentEncoded: false)
        XCTAssertTrue(plistPath.hasSuffix("/My Apps Dir/Zed.app/Contents/Info.plist"))
        XCTAssertFalse(plistPath.contains("%20"))
        XCTAssertFalse(plistPath.contains("%2F"))

        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "dev.zed.Zed"],
            format: .xml,
            options: 0
        )
        try plistData.write(to: plistURL)

        let agyBin = binDir.appending(component: "agy")
        try Data("#!/bin/sh\n".utf8).write(to: agyBin)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agyBin.path(percentEncoded: false))

        let detector = InstalledAgentDetector(
            appDirs: [appsDir],
            extraPathDirs: [binDir.path(percentEncoded: false)],
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: false
        )

        let inventory = detector.scanSync()
        XCTAssertTrue(inventory.isInstalled("zed"))
        XCTAssertTrue(inventory.isInstalled("antigravity-cli"))
        XCTAssertFalse(detector.applicationsDirectoryChanged(since: inventory))

        XCTAssertEqual(inventory.applicationsDirectoryMtimes.count, 1)
        let mtimeKey = try XCTUnwrap(inventory.applicationsDirectoryMtimes.keys.first)
        XCTAssertFalse(mtimeKey.hasSuffix("/"))
        XCTAssertTrue(mtimeKey.hasSuffix("/My Apps Dir"))
        XCTAssertFalse(mtimeKey.contains("%20"))
    }

    func testTokscaleServiceConfigureProcessSpacePathAndTrailingSlashFreePATH() throws {
        let root = try makeTempDir()
        let binDir = root.appending(component: "Node Tools", directoryHint: .isDirectory)
        let binaryURL = binDir.appending(component: "tokscale")
        let binaryPath = binaryURL.path(percentEncoded: false)

        let service = TokscaleService()
        let process = Process()
        service.configureProcess(process, argv: [binaryPath, "graph"], extraEnvironment: [:])

        XCTAssertEqual(process.executableURL?.path(percentEncoded: false), binaryPath)
        XCTAssertEqual(process.arguments, ["graph"])

        let pathEntries = try XCTUnwrap(process.environment?["PATH"]).split(separator: ":").map(String.init)
        let firstEntry = try XCTUnwrap(pathEntries.first)
        XCTAssertFalse(firstEntry.hasSuffix("/"))
        XCTAssertTrue(firstEntry.hasSuffix("/Node Tools"))
        XCTAssertFalse(firstEntry.contains("%20"))

        let inheritedPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let inheritedEntries = inheritedPath.split(separator: ":").map(String.init)
        if let existingDir = inheritedEntries.first(where: { !$0.isEmpty && !$0.hasSuffix("/") && $0 != "/" }) {
            let dedupProcess = Process()
            service.configureProcess(dedupProcess, argv: [existingDir + "/tool"], extraEnvironment: [:])
            let updatedEntries = try XCTUnwrap(dedupProcess.environment?["PATH"]).split(separator: ":").map(String.init)
            XCTAssertEqual(updatedEntries, inheritedEntries)
            XCTAssertFalse(updatedEntries.contains(existingDir + "/"))
        }

        let npxCLIPath = URL(filePath: "/opt/My Node/bin/npx")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "lib/node_modules/npm/bin/npx-cli.js")
            .path(percentEncoded: false)
        XCTAssertEqual(npxCLIPath, "/opt/My Node/lib/node_modules/npm/bin/npx-cli.js")
        XCTAssertFalse(npxCLIPath.contains("%20"))
        XCTAssertFalse(npxCLIPath.contains("%2F"))
    }

    func testTokscaleServiceConfigureProcessIsolatesExtensionEnvironment() throws {
        let root = try makeTempDir()
        let extDir = root.appending(component: "custom-demo", directoryHint: .isDirectory)
        let scriptPath = extDir.appending(component: "probe.sh").path(percentEncoded: false)

        let service = TokscaleService(
            environmentProvider: {
                [
                    "PATH": "/usr/bin:/bin",
                    "HOME": "/Users/tester",
                    "TMPDIR": "/tmp",
                    "USER": "tester",
                    "LOGNAME": "tester",
                    "SHELL": "/bin/zsh",
                    "LANG": "en_US.UTF-8",
                    "LC_ALL": "en_US.UTF-8",
                    "ANTHROPIC_API_KEY": "sk-ant-parent-secret",
                    "OPENAI_API_KEY": "sk-openai-parent-secret",
                    "ZMETER_OTHER_SECRET": "undeclared-secret"
                ]
            }
        )

        let isolatedProcess = Process()
        service.configureProcess(
            isolatedProcess,
            argv: [scriptPath, "--json"],
            extraEnvironment: [
                "ZMETER_EXTENSION_ID": "custom-demo",
                "ZMETER_API_KEY": "declared-ext-secret"
            ],
            inheritParentEnvironment: false
        )

        let isolatedEnv = try XCTUnwrap(isolatedProcess.environment)
        XCTAssertNil(isolatedEnv["ANTHROPIC_API_KEY"])
        XCTAssertNil(isolatedEnv["OPENAI_API_KEY"])
        XCTAssertNil(isolatedEnv["ZMETER_OTHER_SECRET"])
        XCTAssertEqual(isolatedEnv["HOME"], "/Users/tester")
        XCTAssertEqual(isolatedEnv["TMPDIR"], "/tmp")
        XCTAssertEqual(isolatedEnv["USER"], "tester")
        XCTAssertEqual(isolatedEnv["LOGNAME"], "tester")
        XCTAssertEqual(isolatedEnv["SHELL"], "/bin/zsh")
        XCTAssertEqual(isolatedEnv["LANG"], "en_US.UTF-8")
        XCTAssertEqual(isolatedEnv["LC_ALL"], "en_US.UTF-8")
        XCTAssertEqual(isolatedEnv["ZMETER_EXTENSION_ID"], "custom-demo")
        XCTAssertEqual(isolatedEnv["ZMETER_API_KEY"], "declared-ext-secret")
        let isolatedPath = try XCTUnwrap(isolatedEnv["PATH"])
        let rawExtDir = extDir.path(percentEncoded: false)
        let expectedBinDir = rawExtDir.count > 1 && rawExtDir.hasSuffix("/") ? String(rawExtDir.dropLast()) : rawExtDir
        XCTAssertTrue(isolatedPath.hasPrefix(expectedBinDir + ":"))

        let inheritedProcess = Process()
        service.configureProcess(inheritedProcess, argv: [scriptPath], extraEnvironment: [:])
        XCTAssertEqual(inheritedProcess.environment?["ANTHROPIC_API_KEY"], "sk-ant-parent-secret")
    }

    func testCSVEncodingEscapesRFC4180SpecialCharactersAndAddsBOM() {
        let row = CSVEncoding.row(["plain", "a,b", "a\"b", "a\nb", "a\rb", "a\r\nb"])
        XCTAssertEqual(row, "plain,\"a,b\",\"a\"\"b\",\"a\nb\",\"a\rb\",\"a\r\nb\"")

        let data = CSVEncoding.encode(lines: ["h1,h2", "v1,v2"])
        XCTAssertTrue(data.starts(with: [0xEF, 0xBB, 0xBF]))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "\u{FEFF}h1,h2\r\nv1,v2")
    }

    @MainActor
    func testReportAndLedgerCSVEscapeCarriageReturns() throws {
        let todayKey = localDayString(for: Date())
        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 100),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 100, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "custom\ragent",
                            modelId: "model\rline",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 60, output: 40, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: base)

        let monthCSVData = ReportExporter.csvData(for: snapshot.months)
        XCTAssertTrue(monthCSVData.starts(with: [0xEF, 0xBB, 0xBF]))
        let monthCSV = String(decoding: monthCSVData, as: UTF8.self)
        XCTAssertTrue(monthCSV.contains("\"Custom\ragent\""))
        XCTAssertTrue(monthCSV.contains("\"model\rline\""))

        let yearCSVData = ReportExporter.yearCSVData(for: snapshot.years)
        XCTAssertTrue(yearCSVData.starts(with: [0xEF, 0xBB, 0xBF]))
        let yearCSV = String(decoding: yearCSVData, as: UTF8.self)
        XCTAssertTrue(yearCSV.contains("\"Custom\ragent\""))
        XCTAssertTrue(yearCSV.contains("\"model\rline\""))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let subs: [String: [AgentSubscription]] = [
            "custom\ragent": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-06-15")
            ]
        ]
        let ledgerCSVData = SubscriptionLedgerExporter.csvData(year: 2026, subscriptions: subs, calendar: cal)
        XCTAssertTrue(ledgerCSVData.starts(with: [0xEF, 0xBB, 0xBF]))
        let ledgerCSV = String(decoding: ledgerCSVData, as: UTF8.self)
        XCTAssertTrue(ledgerCSV.contains("\"Custom\ragent\""))
    }

    @MainActor
    func testExportPipelineRenderPNGProducesValidPNGData() throws {
        let todayKey = localDayString(for: Date())
        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 100),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 100, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 60, output: 40, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: base)
        let month = try XCTUnwrap(snapshot.months.first)

        let pngData = ExportPipeline.renderPNG(ReportCardView(data: month, generatedAt: Date()))
        let data = try XCTUnwrap(pngData)
        XCTAssertGreaterThan(data.count, 1000)
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    private func makeIsolatedUserDefaults() throws -> UserDefaults {
        let suiteName = "ZMeterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return defaults
    }

    private func makeExecutableScript(in dir: URL, name: String, contents: String) throws -> URL {
        let url = dir.appending(component: name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        return url
    }

    func testTokscaleServiceNegativeCachesMissingLookupsWithinTTL() throws {
        let defaults = try makeIsolatedUserDefaults()
        let lock = NSLock()
        var currentTime = Date(timeIntervalSince1970: 1_700_000_000)
        var counts: [String: Int] = [:]

        let service = TokscaleService(
            userDefaults: defaults,
            negativeCacheTTL: 900,
            now: {
                lock.lock()
                defer { lock.unlock() }
                return currentTime
            },
            shellWhichProvider: { command in
                lock.lock()
                counts[command, default: 0] += 1
                lock.unlock()
                return nil
            },
            isExecutableFile: { _ in false }
        )

        for cycle in 0 ..< 2 {
            let exp = expectation(description: "fetchQuota cycle \(cycle)")
            service.fetchQuota { result in
                switch result {
                case .success:
                    XCTFail("Expected binaryNotFound when all CLIs are missing")
                case let .failure(error):
                    XCTAssertEqual(error as? TokscaleError, .binaryNotFound)
                }
                exp.fulfill()
            }
            wait(for: [exp], timeout: 5)

            lock.lock()
            currentTime = currentTime.addingTimeInterval(300)
            lock.unlock()
        }

        lock.lock()
        let recorded = counts
        lock.unlock()

        XCTAssertEqual(recorded["tokscale"], 1)
        XCTAssertEqual(recorded["omp"], 1)
        XCTAssertEqual(recorded["agy"], 1)
        XCTAssertNil(recorded["node"])
        XCTAssertNil(recorded["npx"])
    }

    func testTokscaleServiceNegativeCacheExpiresAndStandardCandidatesStillProbe() throws {
        let defaults = try makeIsolatedUserDefaults()
        let lock = NSLock()
        var currentTime = Date(timeIntervalSince1970: 1_700_000_000)
        var counts: [String: Int] = [:]
        var diskCandidates: Set<String> = []
        var shellBinaries: [String: String] = [:]

        let service = TokscaleService(
            userDefaults: defaults,
            negativeCacheTTL: 900,
            now: {
                lock.lock()
                defer { lock.unlock() }
                return currentTime
            },
            shellWhichProvider: { command in
                lock.lock()
                counts[command, default: 0] += 1
                let found = shellBinaries[command]
                lock.unlock()
                return found
            },
            isExecutableFile: { path in
                lock.lock()
                defer { lock.unlock() }
                return diskCandidates.contains(path) || shellBinaries.values.contains(path)
            }
        )

        // Initial lookups miss and populate the negative cache.
        XCTAssertNil(service.resolveBinary(for: .tokscale))
        XCTAssertNil(service.resolveBinary(for: .omp))
        XCTAssertNil(service.resolveBinary(for: .agy))

        // During the active TTL window, installing into a standard candidate path is detected immediately.
        lock.lock()
        currentTime = currentTime.addingTimeInterval(300)
        diskCandidates.insert("/opt/homebrew/bin/omp")
        lock.unlock()

        XCTAssertEqual(service.resolveBinary(for: .omp), "/opt/homebrew/bin/omp")
        XCTAssertNil(service.resolveBinary(for: .tokscale))
        XCTAssertNil(service.resolveBinary(for: .agy))

        lock.lock()
        XCTAssertEqual(counts["omp"], 1)
        XCTAssertEqual(counts["tokscale"], 1)
        XCTAssertEqual(counts["agy"], 1)
        // Advance past the 900s TTL so missing tools re-probe shellWhichProvider.
        currentTime = currentTime.addingTimeInterval(600)
        shellBinaries["tokscale"] = "/custom/bin/tokscale"
        shellBinaries["agy"] = "/custom/bin/agy"
        lock.unlock()

        XCTAssertEqual(service.resolveBinary(for: .tokscale), "/custom/bin/tokscale")
        XCTAssertEqual(service.resolveBinary(for: .agy), "/custom/bin/agy")
        // Subsequent lookups hit the positive cache without calling shellWhichProvider again.
        XCTAssertEqual(service.resolveBinary(for: .tokscale), "/custom/bin/tokscale")
        XCTAssertEqual(service.resolveBinary(for: .agy), "/custom/bin/agy")

        lock.lock()
        let finalCounts = counts
        lock.unlock()

        XCTAssertEqual(finalCounts["omp"], 1)
        XCTAssertEqual(finalCounts["tokscale"], 2)
        XCTAssertEqual(finalCounts["agy"], 2)
    }

    func testTokscaleServiceFetchQuotaResolvesOmpAndAgyInParallel() throws {
        let defaults = try makeIsolatedUserDefaults()
        let ompEntered = DispatchSemaphore(value: 0)
        let agyEntered = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var ompSawAgyConcurrently = false
        var agySawOmpConcurrently = false

        let service = TokscaleService(
            userDefaults: defaults,
            negativeCacheTTL: 900,
            shellWhichProvider: { command in
                switch command {
                case "omp":
                    ompEntered.signal()
                    let matched = agyEntered.wait(timeout: .now() + 2) == .success
                    lock.lock()
                    ompSawAgyConcurrently = matched
                    lock.unlock()
                    return nil
                case "agy":
                    agyEntered.signal()
                    let matched = ompEntered.wait(timeout: .now() + 2) == .success
                    lock.lock()
                    agySawOmpConcurrently = matched
                    lock.unlock()
                    return nil
                default:
                    return nil
                }
            },
            isExecutableFile: { _ in false }
        )

        let exp = expectation(description: "parallel fetchQuota")
        service.fetchQuota { _ in
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5)

        lock.lock()
        let ompConcurrent = ompSawAgyConcurrently
        let agyConcurrent = agySawOmpConcurrently
        lock.unlock()

        XCTAssertTrue(
            ompConcurrent,
            "Expected resolveBinary(for: .omp) and resolveBinary(for: .agy) to run concurrently"
        )
        XCTAssertTrue(
            agyConcurrent,
            "Expected resolveBinary(for: .agy) and resolveBinary(for: .omp) to run concurrently"
        )
    }

    func testTokscaleServiceStaleBinaryRetryClearsNegativeCache() throws {
        let defaults = try makeIsolatedUserDefaults()
        let tempDir = try makeTempDir()
        let staleTokscale = try makeExecutableScript(
            in: tempDir,
            name: "bin/stale-tokscale",
            contents: "#!/nonexistent/zmeter-missing-interpreter\n"
        )
        let freshTokscale = try makeExecutableScript(
            in: tempDir,
            name: "bin/tokscale",
            contents: "#!/bin/sh\necho '[]'\n"
        )
        let failingOmp = try makeExecutableScript(
            in: tempDir,
            name: "bin/omp",
            contents: "#!/nonexistent/zmeter-missing-interpreter\n"
        )
        let failingAgy = try makeExecutableScript(
            in: tempDir,
            name: "bin/agy",
            contents: "#!/nonexistent/zmeter-missing-interpreter\n"
        )

        let lock = NSLock()
        var counts: [String: Int] = [:]

        let service = TokscaleService(
            userDefaults: defaults,
            negativeCacheTTL: 900,
            now: { Date(timeIntervalSince1970: 1_700_000_000) },
            shellWhichProvider: { command in
                lock.lock()
                counts[command, default: 0] += 1
                let count = counts[command, default: 0]
                lock.unlock()

                switch command {
                case "tokscale":
                    return count == 1 ? staleTokscale.path(percentEncoded: false) : freshTokscale
                        .path(percentEncoded: false)
                case "omp":
                    return count == 1 ? failingOmp.path(percentEncoded: false) : nil
                case "agy":
                    return count == 1 ? failingAgy.path(percentEncoded: false) : nil
                default:
                    return nil
                }
            },
            isExecutableFile: { path in
                path.hasPrefix(tempDir.path(percentEncoded: false)) && FileManager.default
                    .isExecutableFile(atPath: path)
            }
        )

        let firstExp = expectation(description: "first fetchQuota triggers retries")
        service.fetchQuota { result in
            switch result {
            case let .success(payload):
                XCTAssertTrue(payload.quotas.isEmpty)
            case let .failure(error):
                XCTFail("Expected retry to succeed with fresh tokscale, got error: \(error)")
            }
            firstExp.fulfill()
        }
        wait(for: [firstExp], timeout: 5)

        // Second refresh within TTL should not re-probe missing omp/agy after their retry recorded negative entries.
        let secondExp = expectation(description: "second fetchQuota uses caches")
        service.fetchQuota { result in
            if case let .failure(error) = result {
                XCTFail("Expected cached fresh tokscale to succeed, got error: \(error)")
            }
            secondExp.fulfill()
        }
        wait(for: [secondExp], timeout: 5)

        lock.lock()
        let recorded = counts
        lock.unlock()

        XCTAssertEqual(recorded["tokscale"], 2)
        XCTAssertEqual(recorded["omp"], 2)
        XCTAssertEqual(recorded["agy"], 2)
    }

    private final class LockedBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value

        init(_ value: Value) {
            self.value = value
        }

        func withLock<T>(_ body: (inout Value) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(&value)
        }
    }

    @MainActor
    private func drainAgentIconQueue() {
        let exp = expectation(description: "AgentIcon queue flushed")
        AgentIcon.flushQueueForTesting {
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)
    }

    @MainActor
    func testAgentIconNegativeCacheForMissingAsset() {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let assetCalls = LockedBox<[String]>([])
        let appCalls = LockedBox<[String]>([])
        AgentIcon.assetLoader = { id in
            assetCalls.withLock { $0.append(id) }
            return nil
        }
        AgentIcon.appIconLoader = { id in
            appCalls.withLock { $0.append(id) }
            return nil
        }

        AgentIcon.requestLoad(for: "gjc")
        // First flush completes asset miss (which schedules app fallback); second completes app miss.
        drainAgentIconQueue()
        drainAgentIconQueue()

        XCTAssertTrue(AgentIcon.assetMissing.contains("gjc"))
        XCTAssertTrue(AgentIcon.appMissing.contains("gjc"))
        XCTAssertEqual(assetCalls.withLock { $0 }, ["gjc"])
        XCTAssertEqual(appCalls.withLock { $0 }, ["gjc"])

        // Repeat requests and prewarmSync must hit negative caches with zero extra probes.
        AgentIcon.requestLoad(for: "gjc")
        AgentIcon.prewarmSync(clientIDs: ["gjc"])
        drainAgentIconQueue()

        XCTAssertEqual(assetCalls.withLock { $0 }, ["gjc"])
        XCTAssertEqual(appCalls.withLock { $0 }, ["gjc"])
    }

    @MainActor
    func testAgentIconInFlightDeduplicationAndAliasSharing() {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let enteredAsset = DispatchSemaphore(value: 0)
        let releaseAsset = DispatchSemaphore(value: 0)
        let assetCalls = LockedBox<[String]>([])
        let sharedImage = NSImage(size: NSSize(width: 16, height: 16))
        let sharedImageBox = LockedBox(sharedImage)
        AgentIcon.assetLoader = { id in
            assetCalls.withLock { $0.append(id) }
            enteredAsset.signal()
            _ = releaseAsset.wait(timeout: .now() + 2.0)
            return AgentIcon.TrimmedAsset(image: sharedImageBox.withLock { $0 }, fit: 0.88, isFullBleed: false)
        }

        AgentIcon.requestLoad(for: "antigravity")
        XCTAssertEqual(enteredAsset.wait(timeout: .now() + 2.0), .success)

        // Concurrent requests from ViewThatFits rows and alias ("antigravity-cli") must deduplicate.
        AgentIcon.requestLoad(for: "antigravity")
        AgentIcon.requestLoad(for: "antigravity-cli")
        AgentIcon.requestLoad(for: "antigravity-cli")
        XCTAssertEqual(AgentIcon.inFlightAssets, ["antigravity"])

        releaseAsset.signal()
        drainAgentIconQueue()

        XCTAssertEqual(assetCalls.withLock { $0 }, ["antigravity"])
        XCTAssertTrue(AgentIcon.inFlightAssets.isEmpty)
        XCTAssertTrue(AgentIcon.cachedAsset("antigravity")?.image === sharedImage)
        XCTAssertTrue(AgentIcon.cachedAsset("antigravity-cli")?.image === sharedImage)

        // Deduplicate concurrent app icon requests as well.
        let enteredApp = DispatchSemaphore(value: 0)
        let releaseApp = DispatchSemaphore(value: 0)
        let appCalls = LockedBox<[String]>([])
        let appImage = NSImage(size: NSSize(width: 16, height: 16))
        let appImageBox = LockedBox(appImage)
        AgentIcon.appIconLoader = { id in
            appCalls.withLock { $0.append(id) }
            enteredApp.signal()
            _ = releaseApp.wait(timeout: .now() + 2.0)
            return appImageBox.withLock { $0 }
        }

        AgentIcon.requestLoad(for: "zcode")
        XCTAssertEqual(enteredApp.wait(timeout: .now() + 2.0), .success)
        AgentIcon.requestLoad(for: "zcode")
        AgentIcon.requestLoad(for: "zcode")
        XCTAssertEqual(AgentIcon.inFlightApps, ["zcode"])

        releaseApp.signal()
        drainAgentIconQueue()

        XCTAssertEqual(appCalls.withLock { $0 }, ["zcode"])
        XCTAssertTrue(AgentIcon.inFlightApps.isEmpty)
        XCTAssertTrue(AgentIcon.cachedAppIcon(for: "zcode") === appImage)
    }

    @MainActor
    func testAgentIconStaleInvalidationGenerationDiscardsInFlightAppLoad() {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let enteredFirst = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let attempt = LockedBox<Int>(0)
        let staleImage = NSImage(size: NSSize(width: 16, height: 16))
        let freshImage = NSImage(size: NSSize(width: 32, height: 32))
        let staleImageBox = LockedBox(staleImage)
        let freshImageBox = LockedBox(freshImage)

        AgentIcon.appIconLoader = { _ in
            let current = attempt.withLock { value -> Int in
                value += 1
                return value
            }
            if current == 1 {
                enteredFirst.signal()
                _ = releaseFirst.wait(timeout: .now() + 2.0)
                return staleImageBox.withLock { $0 }
            }
            return freshImageBox.withLock { $0 }
        }

        let initialGen = AgentIcon.appCacheGeneration
        AgentIcon.requestLoad(for: "zcode")
        XCTAssertEqual(enteredFirst.wait(timeout: .now() + 2.0), .success)
        XCTAssertTrue(AgentIcon.inFlightApps.contains("zcode"))

        // Invalidate while the first lookup is still in flight.
        AgentIcon.invalidateInstalledAppsCache()
        XCTAssertEqual(AgentIcon.appCacheGeneration, initialGen &+ 1)
        XCTAssertTrue(AgentIcon.inFlightApps.isEmpty)

        // Let the stale lookup finish; its result must be discarded.
        releaseFirst.signal()
        drainAgentIconQueue()
        XCTAssertNil(AgentIcon.cachedAppIcon(for: "zcode"))

        // A new lookup under the fresh generation should populate the cache.
        AgentIcon.requestLoad(for: "zcode")
        drainAgentIconQueue()
        XCTAssertTrue(AgentIcon.cachedAppIcon(for: "zcode") === freshImage)
    }

    @MainActor
    func testAgentIconColdCacheNonBlockingLookupAcrossAllKnownAgents() {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let loaderCalls = LockedBox<Int>(0)
        AgentIcon.assetLoader = { _ in
            loaderCalls.withLock { $0 += 1 }
            return nil
        }
        AgentIcon.appIconLoader = { _ in
            loaderCalls.withLock { $0 += 1 }
            return nil
        }

        let allKnownIDs = Array(
            Set(AgentBrand.colors.keys)
                .union(AgentBrand.mono)
                .union(AgentBrand.full)
        ).sorted()
        XCTAssertFalse(allKnownIDs.isEmpty)

        let start = CFAbsoluteTimeGetCurrent()
        for id in allKnownIDs {
            XCTAssertNil(AgentIcon.cachedAsset(id))
            XCTAssertNil(AgentIcon.cachedAppIcon(for: id))
            _ = AgentIconView(clientID: id, size: 18).body
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        XCTAssertEqual(loaderCalls.withLock { $0 }, 0)
        XCTAssertLessThan(elapsed, 0.5)
    }

    @MainActor
    func testAgentIconPrewarmSyncPopulatesCachesForImageRenderer() {
        AgentIcon.resetForTesting()
        defer { AgentIcon.resetForTesting() }

        let assetCalls = LockedBox<[String]>([])
        let appCalls = LockedBox<[String]>([])
        let claudeImage = NSImage(size: NSSize(width: 16, height: 16))
        let antigravityImage = NSImage(size: NSSize(width: 16, height: 16))
        let zcodeImage = NSImage(size: NSSize(width: 16, height: 16))
        let claudeImageBox = LockedBox(claudeImage)
        let antigravityImageBox = LockedBox(antigravityImage)
        let zcodeImageBox = LockedBox(zcodeImage)

        AgentIcon.assetLoader = { id in
            assetCalls.withLock { $0.append(id) }
            switch id {
            case "claude":
                return AgentIcon.TrimmedAsset(image: claudeImageBox.withLock { $0 }, fit: 0.9, isFullBleed: false)
            case "antigravity":
                return AgentIcon.TrimmedAsset(image: antigravityImageBox.withLock { $0 }, fit: 0.85, isFullBleed: false)
            default:
                return nil
            }
        }
        AgentIcon.appIconLoader = { id in
            appCalls.withLock { $0.append(id) }
            return id == "zcode" ? zcodeImageBox.withLock { $0 } : nil
        }

        AgentIcon.prewarmSync(clientIDs: ["claude", "antigravity-cli", "antigravity", "zcode", "gjc"])

        XCTAssertTrue(AgentIcon.cachedAsset("claude")?.image === claudeImage)
        XCTAssertTrue(AgentIcon.cachedAsset("antigravity")?.image === antigravityImage)
        XCTAssertTrue(AgentIcon.cachedAsset("antigravity-cli")?.image === antigravityImage)
        XCTAssertTrue(AgentIcon.cachedAppIcon(for: "zcode") === zcodeImage)
        XCTAssertTrue(AgentIcon.assetMissing.contains("gjc"))
        XCTAssertEqual(assetCalls.withLock { $0 }.filter { $0 == "antigravity" }.count, 1)
        XCTAssertEqual(Set(appCalls.withLock { $0 }), Set(["zcode", "gjc"]))
    }

    func testTreemapItemEquatableAndLayoutCacheInvalidation() {
        let baseItem = TreemapItem(
            id: "claude-opus-4-6",
            label: "claude-opus-4-6",
            shortLabel: "Opus 4.6",
            tokens: 4_500_000,
            color: .orange,
            isTail: false,
            iconClientID: "claude",
            detail: "Claude",
            tooltip: "claude-opus-4-6 · 45%",
            breakdown: TreemapTokenBreakdown(input: 500_000, output: 200_000, cacheRead: 3_800_000)
        )
        let identicalItem = TreemapItem(
            id: "claude-opus-4-6",
            label: "claude-opus-4-6",
            shortLabel: "Opus 4.6",
            tokens: 4_500_000,
            color: .orange,
            isTail: false,
            iconClientID: "claude",
            detail: "Claude",
            tooltip: "claude-opus-4-6 · 45%",
            breakdown: TreemapTokenBreakdown(input: 500_000, output: 200_000, cacheRead: 3_800_000)
        )
        let changedTokensItem = TreemapItem(
            id: "claude-opus-4-6",
            label: "claude-opus-4-6",
            shortLabel: "Opus 4.6",
            tokens: 4_600_000,
            color: .orange,
            isTail: false,
            iconClientID: "claude",
            detail: "Claude",
            tooltip: "claude-opus-4-6 · 46%",
            breakdown: TreemapTokenBreakdown(input: 500_000, output: 200_000, cacheRead: 3_900_000)
        )
        XCTAssertEqual(baseItem, identicalItem)
        XCTAssertNotEqual(baseItem, changedTokensItem)

        let items: [TreemapItem] = [
            baseItem,
            TreemapItem(
                id: "gpt-5.4",
                label: "gpt-5.4",
                shortLabel: "GPT-5.4",
                tokens: 2_800_000,
                color: .cyan,
                iconClientID: "codex"
            ),
            TreemapItem(
                id: "gemini-3-pro",
                label: "gemini-3-pro",
                shortLabel: "Gemini 3",
                tokens: 1_500_000,
                color: .blue,
                iconClientID: "antigravity"
            ),
            TreemapItem(id: "glm-5", label: "glm-5", tokens: 700_000, color: .green),
            TreemapItem(id: "kimi-k2", label: "kimi-k2", tokens: 350_000, color: .purple),
            TreemapItem(id: "small-a", label: "small-a", tokens: 80000, color: .pink),
            TreemapItem(id: "small-b", label: "small-b", tokens: 70000, color: .yellow)
        ]

        let cache = TreemapLayoutCache()

        // Zero-size geometry returns empty without incrementing recomputationCount
        let zeroKey = TreemapCacheKey(
            items: items,
            size: .zero,
            colorScheme: .dark,
            contrast: .standard,
            maxNamedTiles: 10,
            minShare: 0.015,
            gap: 2.5
        )
        XCTAssertTrue(cache.resolvedTiles(for: zeroKey).isEmpty)
        XCTAssertEqual(cache.recomputationCount, 0)

        let baseKey = TreemapCacheKey(
            items: items,
            size: CGSize(width: 316, height: 140),
            colorScheme: .dark,
            contrast: .standard,
            maxNamedTiles: 10,
            minShare: 0.015,
            gap: 2.5
        )
        let first = cache.resolvedTiles(for: baseKey)
        XCTAssertEqual(cache.recomputationCount, 1)
        XCTAssertFalse(first.isEmpty)

        // Verify cached output matches direct static TreemapGrid and TreemapTileAppearance APIs
        let expectedTiles = TreemapGrid.layoutReadable(
            items,
            in: CGRect(origin: .zero, size: baseKey.size),
            maxNamed: baseKey.maxNamedTiles,
            minShare: baseKey.minShare,
            gap: baseKey.gap,
            otherColor: Color.primary.opacity(0.16)
        )
        XCTAssertEqual(first.map(\.tile), expectedTiles)
        for resolved in first {
            let expectedTier = TreemapGrid.effectiveLabelLayout(for: resolved.tile.item, size: resolved.tile.rect.size)
            let expectedLabel = TreemapGrid.resolvedLabel(
                for: resolved.tile.item,
                size: resolved.tile.rect.size,
                tier: expectedTier
            )
            let expectedAppearance = TreemapTileAppearance.resolve(
                color: resolved.tile.item.color,
                isTail: resolved.tile.item.isTail,
                colorScheme: .dark,
                isHovered: false,
                increasedContrast: false
            )
            XCTAssertEqual(resolved.layoutTier, expectedTier)
            XCTAssertEqual(resolved.displayLabel, expectedLabel)
            XCTAssertEqual(
                resolved.appearance.effectiveSurfaceLuminance,
                expectedAppearance.effectiveSurfaceLuminance,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                resolved.appearance.primaryTextLuminance,
                expectedAppearance.primaryTextLuminance,
                accuracy: 0.0001
            )
        }

        // Identical key (hover / unrelated store update) reuses cache with zero recomputations
        for _ in 0 ..< 25 {
            let repeated = cache.resolvedTiles(for: baseKey)
            XCTAssertEqual(repeated.count, first.count)
        }
        XCTAssertEqual(cache.recomputationCount, 1)

        // Each cache key dimension must invalidate and recompute
        var mutatedItems = items
        mutatedItems[0] = changedTokensItem
        let itemsChangedKey = TreemapCacheKey(
            items: mutatedItems,
            size: baseKey.size,
            colorScheme: baseKey.colorScheme,
            contrast: baseKey.contrast,
            maxNamedTiles: baseKey.maxNamedTiles,
            minShare: baseKey.minShare,
            gap: baseKey.gap
        )
        _ = cache.resolvedTiles(for: itemsChangedKey)
        XCTAssertEqual(cache.recomputationCount, 2)

        let sizeChangedKey = TreemapCacheKey(
            items: mutatedItems,
            size: CGSize(width: 316, height: 126),
            colorScheme: baseKey.colorScheme,
            contrast: baseKey.contrast,
            maxNamedTiles: baseKey.maxNamedTiles,
            minShare: baseKey.minShare,
            gap: baseKey.gap
        )
        _ = cache.resolvedTiles(for: sizeChangedKey)
        XCTAssertEqual(cache.recomputationCount, 3)

        let schemeChangedKey = TreemapCacheKey(
            items: mutatedItems,
            size: sizeChangedKey.size,
            colorScheme: .light,
            contrast: baseKey.contrast,
            maxNamedTiles: baseKey.maxNamedTiles,
            minShare: baseKey.minShare,
            gap: baseKey.gap
        )
        _ = cache.resolvedTiles(for: schemeChangedKey)
        XCTAssertEqual(cache.recomputationCount, 4)

        let contrastChangedKey = TreemapCacheKey(
            items: mutatedItems,
            size: sizeChangedKey.size,
            colorScheme: .light,
            contrast: .increased,
            maxNamedTiles: baseKey.maxNamedTiles,
            minShare: baseKey.minShare,
            gap: baseKey.gap
        )
        _ = cache.resolvedTiles(for: contrastChangedKey)
        XCTAssertEqual(cache.recomputationCount, 5)

        let maxNamedChangedKey = TreemapCacheKey(
            items: mutatedItems,
            size: sizeChangedKey.size,
            colorScheme: .light,
            contrast: .increased,
            maxNamedTiles: 3,
            minShare: baseKey.minShare,
            gap: baseKey.gap
        )
        _ = cache.resolvedTiles(for: maxNamedChangedKey)
        XCTAssertEqual(cache.recomputationCount, 6)

        let minShareChangedKey = TreemapCacheKey(
            items: mutatedItems,
            size: sizeChangedKey.size,
            colorScheme: .light,
            contrast: .increased,
            maxNamedTiles: 3,
            minShare: 0.05,
            gap: baseKey.gap
        )
        _ = cache.resolvedTiles(for: minShareChangedKey)
        XCTAssertEqual(cache.recomputationCount, 7)

        let gapChangedKey = TreemapCacheKey(
            items: mutatedItems,
            size: sizeChangedKey.size,
            colorScheme: .light,
            contrast: .increased,
            maxNamedTiles: 3,
            minShare: 0.05,
            gap: 4.0
        )
        _ = cache.resolvedTiles(for: gapChangedKey)
        XCTAssertEqual(cache.recomputationCount, 8)
    }

    @MainActor
    func testTreemapGridHoverTransitionsReuseCachedLayoutAndAppearance() {
        let items: [TreemapItem] = [
            TreemapItem(id: "m1", label: "claude-opus-4-6", shortLabel: "Opus 4.6", tokens: 5_000_000, color: .orange),
            TreemapItem(id: "m2", label: "gpt-5.4", shortLabel: "GPT-5.4", tokens: 2_600_000, color: .cyan),
            TreemapItem(id: "m3", label: "gemini-3-pro", shortLabel: "Gemini 3", tokens: 1_200_000, color: .blue),
            TreemapItem(id: "m4", label: "glm-5", tokens: 700_000, color: .green),
            TreemapItem(id: "m5", label: "kimi-k2", tokens: 500_000, color: .purple)
        ]

        let cache = TreemapLayoutCache()
        let frame = NSRect(x: 0, y: 0, width: 320, height: 140)
        let hosting = NSHostingView(
            rootView: AnyView(
                TreemapGrid(items: items, highlightedID: nil, cache: cache)
                    .frame(width: frame.width, height: frame.height)
                    .environment(\.colorScheme, .dark)
            )
        )
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = frame
        window.displayIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        hosting.layoutSubtreeIfNeeded()

        XCTAssertEqual(cache.recomputationCount, 1, "Initial render should compute treemap layout and appearance once")
        XCTAssertEqual(cache.cachedTiles.count, items.count)

        // Sweep hover highlight across every tile and back to nil
        let hoverSequence: [String?] = items.map(\.id) + [nil, items[0].id, items[2].id, nil]
        for highlighted in hoverSequence {
            hosting.rootView = AnyView(
                TreemapGrid(items: items, highlightedID: highlighted, cache: cache)
                    .frame(width: frame.width, height: frame.height)
                    .environment(\.colorScheme, .dark)
            )
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }

        XCTAssertEqual(
            cache.recomputationCount,
            1,
            "Hover transitions must trigger zero TreemapGrid layout or WCAG appearance recomputations"
        )

        // Changing dataset items must invalidate and recompute the cache
        var updatedItems = items
        updatedItems[0] = TreemapItem(
            id: "m1",
            label: "claude-opus-4-6",
            shortLabel: "Opus 4.6",
            tokens: 6_200_000,
            color: .orange
        )
        hosting.rootView = AnyView(
            TreemapGrid(items: updatedItems, highlightedID: "m1", cache: cache)
                .frame(width: frame.width, height: frame.height)
                .environment(\.colorScheme, .dark)
        )
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))

        XCTAssertEqual(cache.recomputationCount, 2, "Updating items should invalidate and recompute the cache once")
        window.close()
    }

    func testTreemapHoverPassLatencyBenchmark() {
        let items: [TreemapItem] = [
            TreemapItem(id: "a1", label: "Antigravity", shortLabel: "AG", tokens: 4_500_000, color: .cyan),
            TreemapItem(id: "a2", label: "Claude Code", shortLabel: "Claude", tokens: 2_000_000, color: .orange),
            TreemapItem(id: "a3", label: "ZCode", shortLabel: "ZCode", tokens: 1_400_000, color: .black),
            TreemapItem(id: "a4", label: "Oh My Pi", shortLabel: "OMP", tokens: 800_000, color: .purple),
            TreemapItem(id: "a5", label: "Antigravity CLI", shortLabel: "AG CLI", tokens: 500_000, color: .teal),
            TreemapItem(id: "a6", label: "CodeBuddy", shortLabel: "Buddy", tokens: 300_000, color: .indigo),
            TreemapItem(id: "a7", label: "Hermes", shortLabel: "Hermes", tokens: 210_000, color: .pink),
            TreemapItem(id: "a8", label: "AutoClaw", shortLabel: "AutoClaw", tokens: 160_000, color: .green),
            TreemapItem(id: "a9", label: "DevEco", shortLabel: "DevEco", tokens: 80000, color: .blue),
            TreemapItem(id: "a10", label: "Kimi", shortLabel: "Kimi", tokens: 50000, color: .yellow)
        ]
        let size = CGSize(width: 316, height: 140)
        let bounds = CGRect(origin: .zero, size: size)
        let passes = 200
        let tailColor = Color.primary.opacity(0.16)

        // Baseline (before): full layoutReadable + text measurement + WCAG appearance per hover pass
        let uncachedStart = CFAbsoluteTimeGetCurrent()
        var uncachedChecksum = 0
        for _ in 0 ..< passes {
            let tiles = TreemapGrid.layoutReadable(
                items,
                in: bounds,
                maxNamed: 10,
                minShare: 0.015,
                gap: 2.5,
                otherColor: tailColor
            )
            for tile in tiles {
                let tier = TreemapGrid.effectiveLabelLayout(for: tile.item, size: tile.rect.size)
                let label = TreemapGrid.resolvedLabel(for: tile.item, size: tile.rect.size, tier: tier)
                let appearance = TreemapTileAppearance.resolve(
                    color: tile.item.color,
                    isTail: tile.item.isTail,
                    colorScheme: .dark,
                    isHovered: false,
                    increasedContrast: false
                )
                uncachedChecksum &+= label.count &+ Int(appearance.effectiveSurfaceLuminance * 1000)
            }
        }
        let uncachedElapsed = CFAbsoluteTimeGetCurrent() - uncachedStart

        // Optimized (after): cached tile geometry, labels, and WCAG appearance across hover passes
        let cache = TreemapLayoutCache()
        let key = TreemapCacheKey(
            items: items,
            size: size,
            colorScheme: .dark,
            contrast: .standard,
            maxNamedTiles: 10,
            minShare: 0.015,
            gap: 2.5
        )
        _ = cache.resolvedTiles(for: key)
        XCTAssertEqual(cache.recomputationCount, 1)

        let cachedStart = CFAbsoluteTimeGetCurrent()
        var cachedChecksum = 0
        for _ in 0 ..< passes {
            let resolved = cache.resolvedTiles(for: key)
            for tile in resolved {
                cachedChecksum &+= tile.displayLabel.count &+ Int(tile.appearance.effectiveSurfaceLuminance * 1000)
            }
        }
        let cachedElapsed = CFAbsoluteTimeGetCurrent() - cachedStart

        XCTAssertEqual(cachedChecksum, uncachedChecksum)
        XCTAssertEqual(cache.recomputationCount, 1, "Cached hover passes must perform zero recomputations")
        XCTAssertLessThan(
            cachedElapsed,
            uncachedElapsed,
            String(
                format: "Cached hover passes (%.3fms) should be faster than uncached passes (%.3fms)",
                cachedElapsed * 1000,
                uncachedElapsed * 1000
            )
        )
        let speedup = uncachedElapsed / max(cachedElapsed, 1e-9)
        print(
            String(
                format: "[TreemapHoverBenchmark] passes=%d uncached=%.3fms cached=%.3fms speedup=%.1fx",
                passes,
                uncachedElapsed * 1000,
                cachedElapsed * 1000,
                speedup
            )
        )
    }

    func testSnapshotBuilderAndPeriodLookupPerformance() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        calendar.firstWeekday = 2
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = calendar.timeZone

        let rowTemplates: [(client: String, model: String, provider: String?, tokens: Int)] = [
            ("zcode", "glm-5.4-20260902", "zhipu", 1200),
            ("omp", "z-ai/glm-5.3-flash-0731", "zhipu-coding-plan", 950),
            ("hermes", "glm-5.3-flash", "custom, zai", 700),
            ("hermes", "deepseek-v4-flash-0731", "custom, zai", 600),
            ("antigravity", "antigravity/gemini-4-hydrogen-tiered-high", "anthropic", 1100),
            ("omp", "claude-opus-5-5-medium", "google-antigravity", 850),
            ("hermes", "gemini-4-neon-xhigh", "zhipu, google", 500),
            ("autoclaw", "zai_auto", " , ", 400),
            ("t3", "gemini-4-argon-trial", nil, 300),
            ("hermes", "z-ai/glm-5.3", "qiniu", 900),
            ("omp", "openrouter/auto", "openrouter", 450),
            ("zcode", "glm-5.4", "zhipu", 0)
        ]

        var contributions: [GraphJSON.Contribution] = []
        contributions.reserveCapacity(180)
        var grandTotal = 0

        for dayOffset in -179 ... 0 {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: dayOffset, to: now))
            let key = formatter.string(from: date)
            let scale = 1 + (abs(dayOffset) % 3)
            var dayTotal = 0
            var rows: [GraphJSON.ClientRow] = []
            rows.reserveCapacity(rowTemplates.count)

            for template in rowTemplates {
                let input = template.tokens * scale
                let output = template.tokens > 0 ? 100 * scale : 0
                let cacheRead = template.tokens > 0 ? 50 * scale : 0
                let breakdown = GraphJSON.TokenBreakdown(
                    input: input,
                    output: output,
                    cacheRead: cacheRead,
                    cacheWrite: 0,
                    reasoning: 0
                )
                dayTotal += breakdown.total
                rows.append(GraphJSON.ClientRow(
                    client: template.client,
                    modelId: template.model,
                    providerId: template.provider,
                    tokens: breakdown
                ))
            }

            grandTotal += dayTotal
            contributions.append(GraphJSON.Contribution(
                date: key,
                totals: GraphJSON.Totals(tokens: dayTotal, messages: rows.count),
                clients: rows
            ))
        }

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: grandTotal),
            contributions: contributions
        )

        let baseline = SnapshotBuilder.build(from: json, now: now, calendar: calendar)
        for day in baseline.dailyContributions {
            for row in day.rows where row.tokens.total == 0 {
                XCTAssertNil(row.subscriptionSource)
            }
        }

        let currentMonth = baseline.period(.month, offset: 0)
        let rebuiltMonth = SnapshotBuilder.buildPeriodSnapshot(
            period: .month,
            offset: 0,
            days: baseline.dailyContributions,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(currentMonth.bucket.tokens, rebuiltMonth.bucket.tokens)
        XCTAssertEqual(currentMonth.bucket.messages, rebuiltMonth.bucket.messages)
        XCTAssertEqual(currentMonth.bucket.input, rebuiltMonth.bucket.input)
        XCTAssertEqual(currentMonth.bucket.output, rebuiltMonth.bucket.output)
        XCTAssertEqual(currentMonth.bucket.cacheRead, rebuiltMonth.bucket.cacheRead)
        XCTAssertEqual(currentMonth.bucket.reasoning, rebuiltMonth.bucket.reasoning)
        XCTAssertEqual(currentMonth.activeDays, rebuiltMonth.activeDays)
        XCTAssertEqual(currentMonth.previousTokens, rebuiltMonth.previousTokens)
        XCTAssertEqual(currentMonth.modelTotals.map(\.model), rebuiltMonth.modelTotals.map(\.model))
        XCTAssertEqual(currentMonth.modelTotals.map(\.tokens), rebuiltMonth.modelTotals.map(\.tokens))
        XCTAssertEqual(currentMonth.agentTotals.map(\.model), rebuiltMonth.agentTotals.map(\.model))
        XCTAssertEqual(currentMonth.agentTotals.map(\.tokens), rebuiltMonth.agentTotals.map(\.tokens))
        XCTAssertEqual(Set(currentMonth.subscriptionUsage.keys), Set(rebuiltMonth.subscriptionUsage.keys))
        for source in currentMonth.subscriptionUsage.keys.sorted() {
            XCTAssertEqual(
                currentMonth.subscription(for: source).bucket.tokens,
                rebuiltMonth.subscription(for: source).bucket.tokens
            )
            XCTAssertEqual(
                currentMonth.subscription(for: source).agents.map(\.model),
                rebuiltMonth.subscription(for: source).agents.map(\.model)
            )
        }

        let expectedPrevMonth = baseline.period(.month, offset: -1)
        let expectedTwoMonthsAgo = baseline.period(.month, offset: -2)
        let expectedPrevWeek = baseline.period(.week, offset: -1)
        XCTAssertGreaterThan(expectedPrevMonth.bucket.tokens, 0)
        XCTAssertGreaterThan(expectedTwoMonthsAgo.bucket.tokens, 0)
        XCTAssertGreaterThan(expectedPrevWeek.bucket.tokens, 0)

        measure {
            let built = SnapshotBuilder.build(from: json, now: now, calendar: calendar)
            let prevMonth = built.period(.month, offset: -1)
            let twoMonthsAgo = built.period(.month, offset: -2)
            let prevWeek = built.period(.week, offset: -1)
            XCTAssertEqual(prevMonth.bucket.tokens, expectedPrevMonth.bucket.tokens)
            XCTAssertEqual(twoMonthsAgo.bucket.tokens, expectedTwoMonthsAgo.bucket.tokens)
            XCTAssertEqual(prevWeek.bucket.tokens, expectedPrevWeek.bucket.tokens)
        }
    }

    @MainActor
    func testStoreSnapshotRebuildRunsOffMainThreadAndCoalescesSingleFlight() {
        let todayKey = localDayString(for: Date())
        let lock = NSLock()
        var buildCount = 0
        var ranOnMainThread = false
        let firstBuildStarted = DispatchSemaphore(value: 0)
        let allowFirstBuildToFinish = DispatchSemaphore(value: 0)

        let store = Store(snapshotBuilder: { baseJSON, autoclaw, deveco, t3, antigravity in
            let isMain = Thread.isMainThread
            lock.lock()
            buildCount += 1
            let currentBuild = buildCount
            if isMain { ranOnMainThread = true }
            lock.unlock()

            if currentBuild == 1 {
                firstBuildStarted.signal()
                _ = allowFirstBuildToFinish.wait(timeout: .now() + 5)
            }
            return SnapshotBuilder.build(
                from: baseJSON,
                autoclaw: autoclaw,
                deveco: deveco,
                t3: t3,
                antigravity: antigravity
            )
        })

        let settled = expectation(description: "Coalesced background snapshot settled")
        var didFulfill = false
        store.onUpdate = { [weak store] in
            guard let store, !didFulfill else { return }
            if store.isDebugExportReady, store.snapshot?.today.tokens == 500 {
                didFulfill = true
                settled.fulfill()
            }
        }

        func makeBaseGraph(tokens: Int) -> GraphJSON {
            GraphJSON(
                summary: GraphJSON.Summary(totalTokens: tokens),
                contributions: [
                    GraphJSON.Contribution(
                        date: todayKey,
                        totals: GraphJSON.Totals(tokens: tokens, messages: 1),
                        clients: [
                            GraphJSON.ClientRow(
                                client: "claude",
                                modelId: "claude-opus-4-6",
                                tokens: GraphJSON.TokenBreakdown(
                                    input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                                )
                            )
                        ]
                    )
                ]
            )
        }

        // Cold start dispatches immediately off @MainActor.
        store.applyBaseJSON(makeBaseGraph(tokens: 100))
        XCTAssertEqual(firstBuildStarted.wait(timeout: .now() + 2), .success)
        XCTAssertFalse(store.isDebugExportReady)

        // Rapid sequential updates arrive while build #1 is in flight.
        store.applyBaseJSON(makeBaseGraph(tokens: 150))

        var ac = AutoClawSummary()
        ac.daily[todayKey] = [
            "zai_auto": DayModelUsage(messages: 1, input: 100, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        ]
        store.applyAutoClawSummary(ac)

        var dv = DevecoSummary()
        dv.daily[todayKey] = [
            "glm-5": DayModelUsage(messages: 1, input: 50, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        ]
        store.applyDevecoSummary(dv)

        var t3 = T3Summary()
        t3.daily[todayKey] = [
            "claude-sonnet": DayModelUsage(messages: 1, input: 75, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        ]
        store.applyT3Summary(t3)

        var ag = AntigravitySummary()
        ag.daily[todayKey] = [
            "gemini-4-neon-high": DayModelUsage(
                messages: 1,
                input: 125,
                output: 0,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            )
        ]
        store.applyAntigravitySummary(ag)
        store.applyOmpSummary(OmpSummary())
        store.applyInstalledAgentInventory(
            InstalledAgentInventory(
                installedKnownIDs: ["claude", "autoclaw", "deveco", "t3", "antigravity"],
                checkedDynamicIDs: [:],
                installedAppNames: [],
                applicationsDirectoryMtimes: [:],
                scannedAt: Date()
            )
        )

        // Debug export gate must remain closed while a build is active or pending.
        XCTAssertFalse(store.isDebugExportReady)

        allowFirstBuildToFinish.signal()
        wait(for: [settled], timeout: 5.0)

        lock.lock()
        let finalBuildCount = buildCount
        let finalRanOnMain = ranOnMainThread
        lock.unlock()

        XCTAssertFalse(finalRanOnMain, "SnapshotBuilder.build must never run on the main thread")
        XCTAssertEqual(
            finalBuildCount,
            2,
            "Overlapping reader updates during build #1 must coalesce into one follow-up build"
        )
        XCTAssertEqual(store.snapshot?.today.tokens, 500)
        XCTAssertEqual(store.snapshot?.all.tokens, 500)
        XCTAssertTrue(store.isDebugExportReady)
        let agentIDs = Set((store.snapshot?.agents ?? []).map(\.id))
        XCTAssertTrue(agentIDs.isSuperset(of: ["claude", "autoclaw", "deveco", "t3", "antigravity"]))
    }

    @MainActor
    func testStoreSteadyStateRefreshCoalescesWithoutImmediateBypass() {
        let todayKey = localDayString(for: Date())
        let lock = NSLock()
        var buildCount = 0
        var ranOnMainThread = false

        let store = Store(snapshotBuilder: { baseJSON, autoclaw, deveco, t3, antigravity in
            let isMain = Thread.isMainThread
            lock.lock()
            buildCount += 1
            if isMain { ranOnMainThread = true }
            lock.unlock()
            return SnapshotBuilder.build(
                from: baseJSON,
                autoclaw: autoclaw,
                deveco: deveco,
                t3: t3,
                antigravity: antigravity
            )
        })

        func makeBaseGraph(tokens: Int) -> GraphJSON {
            GraphJSON(
                summary: GraphJSON.Summary(totalTokens: tokens),
                contributions: [
                    GraphJSON.Contribution(
                        date: todayKey,
                        totals: GraphJSON.Totals(tokens: tokens, messages: 1),
                        clients: [
                            GraphJSON.ClientRow(
                                client: "claude",
                                modelId: "claude-opus-4-6",
                                tokens: GraphJSON.TokenBreakdown(
                                    input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                                )
                            )
                        ]
                    )
                ]
            )
        }

        let initialReady = expectation(description: "Cold start snapshot ready")
        var didInitialFulfill = false
        store.onUpdate = { [weak store] in
            guard let store, !didInitialFulfill else { return }
            if store.snapshot?.today.tokens == 100 {
                didInitialFulfill = true
                initialReady.fulfill()
            }
        }
        store.applyBaseJSON(makeBaseGraph(tokens: 100))
        wait(for: [initialReady], timeout: 5.0)

        let steadyReady = expectation(description: "Steady state coalesced snapshot ready")
        var didSteadyFulfill = false
        store.onUpdate = { [weak store] in
            guard let store, !didSteadyFulfill else { return }
            if store.snapshot?.today.tokens == 350 {
                didSteadyFulfill = true
                steadyReady.fulfill()
            }
        }

        store.applyBaseJSON(makeBaseGraph(tokens: 200))
        var ac = AutoClawSummary()
        ac.daily[todayKey] = [
            "zai_auto": DayModelUsage(messages: 1, input: 100, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        ]
        store.applyAutoClawSummary(ac)
        var ag = AntigravitySummary()
        ag.daily[todayKey] = [
            "gemini-4-neon-high": DayModelUsage(
                messages: 1,
                input: 50,
                output: 0,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            )
        ]
        store.applyAntigravitySummary(ag)

        // Steady-state baseJSON must NOT bypass the 60 ms coalesce window.
        lock.lock()
        let countBeforeCoalesce = buildCount
        lock.unlock()
        XCTAssertEqual(countBeforeCoalesce, 1)

        wait(for: [steadyReady], timeout: 5.0)

        lock.lock()
        let finalBuildCount = buildCount
        let finalRanOnMain = ranOnMainThread
        lock.unlock()
        XCTAssertFalse(finalRanOnMain)
        XCTAssertEqual(finalBuildCount, 2)
        XCTAssertEqual(store.snapshot?.today.tokens, 350)
    }

    @MainActor
    func testStoreDiscardsStaleSnapshotRevisions() {
        let todayKey = localDayString(for: Date())
        let store = Store()

        func makeSnapshot(tokens: Int) -> UsageSnapshot {
            let graph = GraphJSON(
                summary: GraphJSON.Summary(totalTokens: tokens),
                contributions: [
                    GraphJSON.Contribution(
                        date: todayKey,
                        totals: GraphJSON.Totals(tokens: tokens, messages: 1),
                        clients: [
                            GraphJSON.ClientRow(
                                client: "claude",
                                modelId: "claude-opus-4-6",
                                tokens: GraphJSON.TokenBreakdown(
                                    input: tokens, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                                )
                            )
                        ]
                    )
                ]
            )
            return SnapshotBuilder.build(from: graph)
        }

        let newer = makeSnapshot(tokens: 250)
        let stale = makeSnapshot(tokens: 100)

        XCTAssertTrue(store.applyBuiltSnapshot(newer, revision: 2))
        XCTAssertEqual(store.snapshot?.today.tokens, 250)

        XCTAssertFalse(store.applyBuiltSnapshot(stale, revision: 1))
        XCTAssertFalse(store.applyBuiltSnapshot(stale, revision: 2))
        XCTAssertEqual(store.snapshot?.today.tokens, 250)
    }

    @MainActor
    func testStoreFlushUpdatesMainThreadSubMillisecondBenchmark() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let clients = ["claude", "codex", "opencode"]
        let models = ["claude-opus-4-6", "gpt-5.4", "glm-5.3"]

        var contributions: [GraphJSON.Contribution] = []
        contributions.reserveCapacity(180)
        var ac = AutoClawSummary()
        var ag = AntigravitySummary()
        var grandTotal = 0

        for dayOffset in 0 ..< 180 {
            guard let date = calendar.date(byAdding: .day, value: -dayOffset, to: today) else { continue }
            let dayKey = localDayString(for: date)
            var rows: [GraphJSON.ClientRow] = []
            var dayTokens = 0
            for (idx, client) in clients.enumerated() {
                let tokens = 1000 + dayOffset * 10 + idx * 100
                dayTokens += tokens
                rows.append(
                    GraphJSON.ClientRow(
                        client: client,
                        modelId: models[idx % models.count],
                        tokens: GraphJSON.TokenBreakdown(
                            input: tokens / 2,
                            output: tokens / 4,
                            cacheRead: tokens - (tokens / 2) - (tokens / 4),
                            cacheWrite: 0,
                            reasoning: 0
                        )
                    )
                )
            }
            grandTotal += dayTokens
            contributions.append(
                GraphJSON.Contribution(
                    date: dayKey,
                    totals: GraphJSON.Totals(tokens: dayTokens, messages: clients.count),
                    clients: rows
                )
            )
            ac.daily[dayKey] = [
                "zai_auto": DayModelUsage(
                    messages: 2,
                    input: 400,
                    output: 200,
                    cacheRead: 400,
                    cacheWrite: 0,
                    reasoning: 0
                )
            ]
            ag.daily[dayKey] = [
                "gemini-4-neon-high": DayModelUsage(
                    messages: 2,
                    input: 300,
                    output: 150,
                    cacheRead: 350,
                    cacheWrite: 0,
                    reasoning: 0
                )
            ]
        }

        let largeGraph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: grandTotal),
            contributions: contributions
        )

        let lock = NSLock()
        var ranOnMainThread = false
        let store = Store(snapshotBuilder: { baseJSON, autoclaw, deveco, t3, antigravity in
            if Thread.isMainThread {
                lock.lock()
                ranOnMainThread = true
                lock.unlock()
            }
            return SnapshotBuilder.build(
                from: baseJSON,
                autoclaw: autoclaw,
                deveco: deveco,
                t3: t3,
                antigravity: antigravity
            )
        })

        // Warm up with initial snapshot so steady-state flush path is measured.
        let warmup = expectation(description: "Warm-up multi-month snapshot built")
        var didWarmup = false
        store.onUpdate = { [weak store] in
            guard let store, !didWarmup, store.snapshot != nil else { return }
            didWarmup = true
            warmup.fulfill()
        }
        store.applyAutoClawSummary(ac)
        store.applyAntigravitySummary(ag)
        store.applyBaseJSON(largeGraph)
        wait(for: [warmup], timeout: 10.0)

        var dispatchDurations: [TimeInterval] = []
        for iteration in 0 ..< 5 {
            let iterDone = expectation(description: "Benchmark rebuild \(iteration) finished")
            var fulfilled = false
            store.onUpdate = {
                guard !fulfilled else { return }
                fulfilled = true
                iterDone.fulfill()
            }
            let iterationGraph = GraphJSON(
                summary: GraphJSON.Summary(totalTokens: grandTotal + iteration + 1),
                contributions: contributions
            )
            store.applyBaseJSON(iterationGraph)
            let start = CFAbsoluteTimeGetCurrent()
            store.flushUpdates()
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            dispatchDurations.append(elapsed)
            wait(for: [iterDone], timeout: 10.0)
        }

        dispatchDurations.sort()
        let medianElapsed = dispatchDurations[dispatchDurations.count / 2]

        lock.lock()
        let finalRanOnMain = ranOnMainThread
        lock.unlock()

        XCTAssertFalse(finalRanOnMain)
        XCTAssertGreaterThanOrEqual(store.snapshot?.months.count ?? 0, 6)
        XCTAssertLessThan(
            medianElapsed,
            0.001,
            "Main-thread flushUpdates dispatch should stay below 1 ms (measured median: \(medianElapsed * 1000) ms)"
        )
    }

    func testQuotaParsersPopulateWindowDuration() throws {
        // 1. QuotaParser.buildAll assigns 5h and 7d defaults and leaves unknown labels nil.
        let tokscaleJSON = """
        [
          {
            "provider": "Z.ai",
            "plan": "GLM Max",
            "metrics": [
              {"label": "Session", "remaining_percent": 60.0, "remaining_label": null, "resets_at": "2026-12-16T15:00:00Z"},
              {"label": "Weekly", "remaining_percent": 40.0, "remaining_label": null, "resets_at": "2026-12-20T15:00:00Z"}
            ]
          },
          {
            "provider": "Copilot",
            "plan": "Pro",
            "metrics": [
              {"label": "Chat", "remaining_percent": 100.0, "remaining_label": "200/200 left", "resets_at": "2027-01-01"}
            ]
          }
        ]
        """
        let entries = try JSONDecoder().decode([UsageEntry].self, from: Data(tokscaleJSON.utf8))
        let parsedTokscale = QuotaParser.buildAll(from: entries)
        let zai = try XCTUnwrap(parsedTokscale.first { $0.canonicalKey == "z.ai" })
        XCTAssertEqual(zai.sessionWindowDuration, QuotaWindowDuration.session)
        XCTAssertEqual(zai.weeklyWindowDuration, QuotaWindowDuration.weekly)
        XCTAssertEqual(zai.metrics[0].windowDuration, QuotaWindowDuration.session)
        XCTAssertEqual(zai.metrics[1].windowDuration, QuotaWindowDuration.weekly)

        let copilot = try XCTUnwrap(parsedTokscale.first { $0.canonicalKey == "copilot" })
        XCTAssertNil(copilot.sessionWindowDuration)
        XCTAssertNil(copilot.weeklyWindowDuration)
        XCTAssertNil(copilot.metrics[0].windowDuration)

        // 2. OmpUsageParser retains decoded durationMs and falls back to 5h/7d defaults.
        let ompJSON = """
        {
          "reports": [
            {
              "provider": "zhipu-coding-plan",
              "plan": "GLM Max",
              "limits": [
                {
                  "id": "zhipu:5h",
                  "label": "5h",
                  "window": { "id": "5h", "label": "5h", "durationMs": 18000000, "resetsAt": 1794491569000 },
                  "amount": { "remainingFraction": 0.45, "unit": "percent" }
                },
                {
                  "id": "zhipu:weekly",
                  "label": "Weekly",
                  "window": { "id": "weekly", "label": "Weekly", "resetsAt": 1794624894000 },
                  "amount": { "remainingFraction": 0.70, "unit": "percent" }
                },
                {
                  "id": "zhipu:daily",
                  "label": "Daily",
                  "window": { "id": "daily", "label": "24h", "durationMs": 86400000, "resetsAt": 1794500000000 },
                  "amount": { "remainingFraction": 0.80, "unit": "percent" }
                }
              ]
            }
          ]
        }
        """
        let parsedOmp = try OmpUsageParser.parse(data: Data(ompJSON.utf8))
        let ompZai = try XCTUnwrap(parsedOmp.quotas.first)
        XCTAssertEqual(ompZai.sessionWindowDuration, 18000)
        XCTAssertEqual(ompZai.weeklyWindowDuration, 604_800)
        XCTAssertEqual(ompZai.metrics.count, 3)
        XCTAssertEqual(ompZai.metrics[2].windowDuration, 86400)

        // 3. AgyUsageParser assigns 5h and 7d defaults.
        let agyJSON = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.50,
                      "reset_time": "2026-12-16T15:00:00Z"
                    },
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.80,
                      "reset_time": "2026-12-20T15:00:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """
        let parsedAgy = try XCTUnwrap(try AgyUsageParser.parse(data: Data(agyJSON.utf8)))
        XCTAssertEqual(parsedAgy.sessionWindowDuration, QuotaWindowDuration.session)
        XCTAssertEqual(parsedAgy.weeklyWindowDuration, QuotaWindowDuration.weekly)
        XCTAssertEqual(parsedAgy.metrics[0].windowDuration, QuotaWindowDuration.session)
        XCTAssertEqual(parsedAgy.metrics[1].windowDuration, QuotaWindowDuration.weekly)
    }

    func testQuotaPaceCalculatorMathAndEdgeCases() throws {
        let now = Date(timeIntervalSince1970: 1_797_400_000)
        let fiveHours = QuotaWindowDuration.session
        let oneWeek = QuotaWindowDuration.weekly

        // 5h window at 50% elapsed (2.5h until reset) and 25% remaining -> runningHot, depletes in 50m (1h 40m before
        // reset)
        let resetsHalfway5h = now.addingTimeInterval(fiveHours * 0.5)
        let hot = try XCTUnwrap(QuotaPaceCalculator.evaluate(
            remainingPercent: 25,
            resetsAt: resetsHalfway5h,
            windowDuration: fiveHours,
            now: now
        ))
        XCTAssertEqual(hot.elapsedFraction, 0.50, accuracy: 0.0001)
        XCTAssertEqual(hot.usedFraction, 0.75, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(hot.paceRatio), 1.50, accuracy: 0.0001)
        XCTAssertEqual(hot.tier, .runningHot)
        XCTAssertFalse(hot.lastsUntilReset)
        XCTAssertTrue(hot.hasElapsedMarker)
        XCTAssertTrue(hot.hasProjection)
        XCTAssertEqual(try XCTUnwrap(hot.projectedDepletionInterval), 3000, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(hot.shortfallBeforeReset), 6000, accuracy: 0.5)
        XCTAssertTrue(try XCTUnwrap(hot.projectedDepletionDate) < resetsHalfway5h)

        // 7d window at 50% elapsed and 50% remaining -> onTrack, lasts until reset
        let resetsHalfwayWeek = now.addingTimeInterval(oneWeek * 0.5)
        let onTrack = try XCTUnwrap(QuotaPaceCalculator.evaluate(
            remainingPercent: 50,
            resetsAt: resetsHalfwayWeek,
            windowDuration: oneWeek,
            now: now
        ))
        XCTAssertEqual(try XCTUnwrap(onTrack.paceRatio), 1.0, accuracy: 0.0001)
        XCTAssertEqual(onTrack.tier, .onTrack)
        XCTAssertTrue(onTrack.lastsUntilReset)
        XCTAssertNil(onTrack.shortfallBeforeReset)

        // 5h window at 50% elapsed and 80% remaining -> roomToSpare, lasts until reset
        let spare = try XCTUnwrap(QuotaPaceCalculator.evaluate(
            remainingPercent: 80,
            resetsAt: resetsHalfway5h,
            windowDuration: fiveHours,
            now: now
        ))
        XCTAssertEqual(try XCTUnwrap(spare.paceRatio), 0.40, accuracy: 0.0001)
        XCTAssertEqual(spare.tier, .roomToSpare)
        XCTAssertTrue(spare.lastsUntilReset)

        // Exhausted window (0% remaining at 50% elapsed) -> runningHot & exhausted
        let exhausted = try XCTUnwrap(QuotaPaceCalculator.evaluate(
            remainingPercent: 0,
            resetsAt: resetsHalfway5h,
            windowDuration: fiveHours,
            now: now
        ))
        XCTAssertTrue(exhausted.isExhausted)
        XCTAssertEqual(exhausted.tier, .runningHot)
        XCTAssertEqual(try XCTUnwrap(exhausted.projectedDepletionInterval), 0, accuracy: 0.01)
        XCTAssertFalse(exhausted.lastsUntilReset)

        // Fresh window (< 3% elapsed) -> suppresses volatile projection and elapsed marker
        let freshReset = now.addingTimeInterval(fiveHours * 0.98) // 2% elapsed
        let fresh = try XCTUnwrap(QuotaPaceCalculator.evaluate(
            remainingPercent: 50,
            resetsAt: freshReset,
            windowDuration: fiveHours,
            now: now
        ))
        XCTAssertNil(fresh.paceRatio)
        XCTAssertNil(fresh.tier)
        XCTAssertNil(fresh.projectedDepletionInterval)
        XCTAssertNil(fresh.projectedDepletionDate)
        XCTAssertFalse(fresh.hasProjection)
        XCTAssertFalse(fresh.hasElapsedMarker)

        // 0% used (100% remaining at 50% elapsed) -> no division by zero, no projection, marker still valid
        let unused = try XCTUnwrap(QuotaPaceCalculator.evaluate(
            remainingPercent: 100,
            resetsAt: resetsHalfway5h,
            windowDuration: fiveHours,
            now: now
        ))
        XCTAssertNil(unused.paceRatio)
        XCTAssertNil(unused.tier)
        XCTAssertNil(unused.projectedDepletionInterval)
        XCTAssertFalse(unused.hasProjection)
        XCTAssertTrue(unused.hasElapsedMarker)

        // Missing duration, missing resetsAt, or expired window -> nil
        XCTAssertNil(QuotaPaceCalculator.evaluate(
            remainingPercent: 50,
            resetsAt: resetsHalfway5h,
            windowDuration: nil,
            now: now
        ))
        XCTAssertNil(QuotaPaceCalculator.evaluate(
            remainingPercent: 50,
            resetsAt: nil,
            windowDuration: fiveHours,
            now: now
        ))
        XCTAssertNil(QuotaPaceCalculator.evaluate(
            remainingPercent: 50,
            resetsAt: now.addingTimeInterval(-60),
            windowDuration: fiveHours,
            now: now
        ))
    }

    @MainActor
    func testQuotaPaceFormattingTooltipsAndAccessibility() {
        XCTAssertEqual(QuotaPaceFormatter.compactDuration(20), "<1m")
        XCTAssertEqual(QuotaPaceFormatter.compactDuration(38 * 60), "38m")
        XCTAssertEqual(QuotaPaceFormatter.compactDuration(90 * 60), "1h 30m")
        XCTAssertEqual(QuotaPaceFormatter.compactDuration(26 * 3600), "1d 2h")

        let now = Date(timeIntervalSince1970: 1_797_400_000)
        let fiveHours = QuotaWindowDuration.session
        let oneWeek = QuotaWindowDuration.weekly
        let sessionReset = now.addingTimeInterval(fiveHours * 0.5)
        let weeklyReset = now.addingTimeInterval(oneWeek * 0.5)
        let freshReset = now.addingTimeInterval(fiveHours * 0.99)

        let quota = ProviderQuota(
            provider: "Z.ai",
            plan: "GLM Max",
            sessionRemainingPercent: 25,
            sessionResetsAt: sessionReset,
            sessionWindowDuration: fiveHours,
            weeklyRemainingPercent: 50,
            weeklyResetsAt: weeklyReset,
            weeklyWindowDuration: oneWeek,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: 25,
                    remainingLabel: nil,
                    resetsAt: sessionReset,
                    windowDuration: fiveHours
                ),
                QuotaMetricItem(
                    label: "Weekly",
                    remainingPercent: 50,
                    remainingLabel: nil,
                    resetsAt: weeklyReset,
                    windowDuration: oneWeek
                )
            ]
        )

        let calendar = Calendar(identifier: .gregorian)
        let otherEN = DashboardView.otherQuotaTooltip(quota, now: now, chinese: false, calendar: calendar)
        XCTAssertTrue(otherEN.contains("Running hot"))
        XCTAssertTrue(otherEN.contains("Runs out in 50m (1h 40m before reset)"))
        XCTAssertTrue(otherEN.contains("On track"))
        XCTAssertTrue(otherEN.contains("Lasts until reset"))

        let otherZH = DashboardView.otherQuotaTooltip(quota, now: now, chinese: true, calendar: calendar)
        XCTAssertTrue(otherZH.contains("消耗过快"))
        XCTAssertTrue(otherZH.contains("预计 50m 后耗尽（早于重置 1h 40m）"))
        XCTAssertTrue(otherZH.contains("节奏平稳"))
        XCTAssertTrue(otherZH.contains("可持续至重置"))

        let snapshot = SnapshotBuilder.build(
            from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: []),
            now: now,
            calendar: calendar
        )
        let statusEN = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [quota],
            activeQuotas: [quota],
            statusBarStyle: .bars,
            errorMessage: nil,
            chinese: false,
            calendar: calendar,
            now: now
        )
        XCTAssertTrue(statusEN.contains("Running hot · Runs out in 50m (1h 40m before reset)"))
        XCTAssertTrue(statusEN.contains("On track · Lasts until reset"))

        let statusZH = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [quota],
            activeQuotas: [quota],
            statusBarStyle: .bars,
            errorMessage: nil,
            chinese: true,
            calendar: calendar,
            now: now
        )
        XCTAssertTrue(statusZH.contains("消耗过快 · 预计 50m 后耗尽（早于重置 1h 40m）"))
        XCTAssertTrue(statusZH.contains("节奏平稳 · 可持续至重置"))

        let a11yEN = StatusBarView.accessibilityText(tokens: "265.9K", quotas: [quota], now: now, chinese: false)
        XCTAssertTrue(a11yEN.contains("5h 25% remaining (Running hot · Runs out in 50m (1h 40m before reset))"))
        XCTAssertTrue(a11yEN.contains("weekly 50% remaining (On track · Lasts until reset)"))

        let a11yZH = StatusBarView.accessibilityText(tokens: "265.9K", quotas: [quota], now: now, chinese: true)
        XCTAssertTrue(a11yZH.contains("5小时剩余 25%（消耗过快 · 预计 50m 后耗尽（早于重置 1h 40m））"))
        XCTAssertTrue(a11yZH.contains("本周剩余 50%（节奏平稳 · 可持续至重置）"))

        // Fresh window (<3% elapsed) falls back cleanly with no pace text
        let freshQuota = ProviderQuota(
            provider: "Z.ai",
            plan: "",
            sessionRemainingPercent: 95,
            sessionResetsAt: freshReset,
            sessionWindowDuration: fiveHours,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            weeklyWindowDuration: nil,
            metrics: [
                QuotaMetricItem(
                    label: "5h",
                    remainingPercent: 95,
                    remainingLabel: nil,
                    resetsAt: freshReset,
                    windowDuration: fiveHours
                )
            ]
        )
        let freshA11y = StatusBarView.accessibilityText(tokens: "10K", quotas: [freshQuota], now: now, chinese: false)
        XCTAssertEqual(freshA11y, "ZMeter today 10K tokens, Z.ai 5h 95% remaining")
    }

    func testQuotaBarsElapsedTickOffset() throws {
        XCTAssertNil(QuotaBars.elapsedTickOffset(elapsedFraction: nil, totalHeight: 15))
        XCTAssertNil(QuotaBars.elapsedTickOffset(elapsedFraction: 0.0, totalHeight: 15))
        XCTAssertNil(QuotaBars.elapsedTickOffset(elapsedFraction: 0.029, totalHeight: 15))
        XCTAssertNil(QuotaBars.elapsedTickOffset(elapsedFraction: 1.0, totalHeight: 15))
        XCTAssertNil(QuotaBars.elapsedTickOffset(elapsedFraction: .nan, totalHeight: 15))

        XCTAssertEqual(
            try XCTUnwrap(QuotaBars.elapsedTickOffset(elapsedFraction: 0.03, totalHeight: 15)),
            1.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            try XCTUnwrap(QuotaBars.elapsedTickOffset(elapsedFraction: 0.50, totalHeight: 15)),
            7.5,
            accuracy: 0.001
        )
        XCTAssertEqual(
            try XCTUnwrap(QuotaBars.elapsedTickOffset(elapsedFraction: 0.99, totalHeight: 15)),
            14.0,
            accuracy: 0.001
        )
    }

    private final class InMemoryAPIKeyStore: APIKeyStoring {
        private var storage: [String: String] = [:]

        func readKey(account: String) -> String? {
            guard let raw = storage[account]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else
            {
                return nil
            }
            return raw
        }

        @discardableResult
        func saveKey(_ value: String, account: String) -> Bool {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            storage[account] = trimmed
            return true
        }

        @discardableResult
        func deleteKey(account: String) -> Bool {
            storage.removeValue(forKey: account)
            return true
        }
    }

    func testAPIKeyResolutionPrecedence() throws {
        let dir = try makeTempDir()
        let configURL = dir.appending(component: "config.json")
        let configJSON = """
        {
          "model": {
            "main": {
              "apiKey": "local-config-key"
            }
          }
        }
        """
        try configJSON.write(to: configURL, atomically: true, encoding: .utf8)

        let keychain = InMemoryAPIKeyStore()
        var env: [String: String] = [:]
        let suiteName = "ZMeterTests.APIKey.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: configURL,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { env },
            shellWhichProvider: { _ in nil }
        )

        // 1. Falls back to ~/.zcode/cli/config.json when Keychain and env are empty
        let fromConfig = service.resolveAPIKeyWithSource()
        XCTAssertEqual(fromConfig.key, "local-config-key")
        XCTAssertEqual(fromConfig.source, .localConfig)

        // 2. ZAI_API_KEY overrides local config
        env["ZAI_API_KEY"] = "env-zai-key"
        let fromZaiEnv = service.resolveAPIKeyWithSource()
        XCTAssertEqual(fromZaiEnv.key, "env-zai-key")
        XCTAssertEqual(fromZaiEnv.source, .environment)

        // 3. GLM_API_KEY takes precedence over ZAI_API_KEY
        env["GLM_API_KEY"] = "env-glm-key"
        let fromGlmEnv = service.resolveAPIKeyWithSource()
        XCTAssertEqual(fromGlmEnv.key, "env-glm-key")
        XCTAssertEqual(fromGlmEnv.source, .environment)

        // 4. Keychain takes highest precedence over env and local config
        XCTAssertTrue(service.saveAPIKeyToKeychain("  keychain-secret-key \n"))
        XCTAssertTrue(service.hasKeychainAPIKey())
        let fromKeychain = service.resolveAPIKeyWithSource()
        XCTAssertEqual(fromKeychain.key, "keychain-secret-key")
        XCTAssertEqual(fromKeychain.source, .keychain)

        // 5. Deleting Keychain key falls back cleanly to environment
        XCTAssertTrue(service.deleteAPIKeyFromKeychain())
        XCTAssertFalse(service.hasKeychainAPIKey())
        let afterDelete = service.resolveAPIKeyWithSource()
        XCTAssertEqual(afterDelete.key, "env-glm-key")
        XCTAssertEqual(afterDelete.source, .environment)

        // 6. Missing everywhere returns .none
        env.removeAll()
        try FileManager.default.removeItem(at: configURL)
        let missing = service.resolveAPIKeyWithSource()
        XCTAssertNil(missing.key)
        XCTAssertEqual(missing.source, .none)
    }

    func testPrerequisiteStatusAndCustomTokscaleBinary() throws {
        let dir = try makeTempDir()
        let fakeBinary = dir.appending(component: "tokscale")
        try "#!/bin/sh\necho ok\n".write(to: fakeBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: fakeBinary.path(percentEncoded: false)
        )

        let nonExecFile = dir.appending(component: "readme.txt")
        try "not executable".write(to: nonExecFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: nonExecFile.path(percentEncoded: false)
        )

        let keychain = InMemoryAPIKeyStore()
        let suiteName = "ZMeterTests.Prereq.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: dir.appending(component: "missing.json"),
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )

        let initial = service.checkPrerequisites(forceRefresh: true)
        XCTAssertNil(initial.tokscalePath)
        XCTAssertFalse(initial.hasTokscale)
        XCTAssertFalse(initial.hasNpx)
        XCTAssertNil(initial.ompPath)
        XCTAssertEqual(initial.apiKeySource, .none)
        XCTAssertTrue(initial.needsTokscaleSetup)

        XCTAssertFalse(service.setCustomTokscalePath(nonExecFile.path(percentEncoded: false)))
        XCTAssertTrue(service.setCustomTokscalePath(fakeBinary.path(percentEncoded: false)))
        XCTAssertEqual(defaults.string(forKey: TokscaleService.defaultsKey), fakeBinary.path(percentEncoded: false))

        let afterCustom = service.checkPrerequisites(forceRefresh: false)
        XCTAssertEqual(afterCustom.tokscalePath, fakeBinary.path(percentEncoded: false))
        XCTAssertTrue(afterCustom.hasTokscale)
        XCTAssertFalse(afterCustom.needsTokscaleSetup)
    }

    @MainActor
    func testConciseQuotaErrorMessagesAndSetupLocalization() {
        let authEn = Store.conciseQuotaErrorMessage(
            from: TokscaleError.executionFailed(exitCode: 1, message: "HTTP 401 Unauthorized: invalid api key"),
            apiKeySource: .keychain,
            chinese: false
        )
        XCTAssertEqual(authEn, "Quota authentication failed — check your API key")

        let authZh = Store.conciseQuotaErrorMessage(
            from: TokscaleError.executionFailed(exitCode: 1, message: "403 Forbidden"),
            apiKeySource: .keychain,
            chinese: true
        )
        XCTAssertEqual(authZh, "配额鉴权失败 — 请检查 API Key")

        let timeoutEn = Store.conciseQuotaErrorMessage(
            from: TokscaleError.executionFailed(exitCode: -1, message: "tokscale timed out after 15s"),
            apiKeySource: .environment,
            chinese: false
        )
        XCTAssertEqual(timeoutEn, "Quota request timed out")

        let missingEn = Store.conciseQuotaErrorMessage(
            from: TokscaleError.binaryNotFound,
            apiKeySource: .none,
            chinese: false
        )
        XCTAssertEqual(missingEn, "tokscale CLI not found — install it first")

        let keys = [
            "SETUP REQUIRED",
            "Not found",
            "Copy",
            "Copied",
            "Install in Terminal",
            "Choose Binary…",
            "Re-check",
            "Provider API Keys",
            "Optional for quota",
            "PROVIDERS & KEYS",
            "Z.ai / Zhipu GLM",
            "Keychain",
            "Environment",
            "Local Config",
            "Not configured",
            "Save & Test",
            "Clear"
        ]
        for key in keys {
            let en = L(key, chinese: false)
            let zh = L(key, chinese: true)
            XCTAssertFalse(en.isEmpty, "Empty EN for \(key)")
            XCTAssertFalse(zh.isEmpty, "Empty ZH for \(key)")
            XCTAssertNotEqual(en, zh, "Missing ZH translation for \(key)")
        }
    }

    func testZMeterLoggerRedactionRotationAndDiagnosticsExport() throws {
        let dir = try makeTempDir()
        let logURL = dir.appending(component: "zmeter.log")
        let fakeHome = "/Users/alice"

        let raw = """
        GLM_API_KEY=glm-secret-1234567890 ZAI_API_KEY="zai-secret-9876543210" \
        Authorization: Bearer my-oauth-token-abcdef \
        {"apiKey":"sk-proj-1234567890abcdef1234"} \
        path=/Users/alice/.zcode/cli/config.json other=/Users/bob/db.sqlite
        """
        let redacted = ZMeterLogger.redact(raw, homePath: fakeHome, extraSecrets: ["custom-live-secret-999"])
        XCTAssertFalse(redacted.contains("glm-secret-1234567890"))
        XCTAssertFalse(redacted.contains("zai-secret-9876543210"))
        XCTAssertFalse(redacted.contains("my-oauth-token-abcdef"))
        XCTAssertFalse(redacted.contains("sk-proj-1234567890abcdef1234"))
        XCTAssertFalse(redacted.contains("/Users/alice"))
        XCTAssertFalse(redacted.contains("/Users/bob"))
        XCTAssertTrue(redacted.contains("[REDACTED]"))
        XCTAssertTrue(redacted.contains("~/.zcode/cli/config.json"))
        XCTAssertTrue(redacted.contains("/Users/<redacted>/db.sqlite"))

        let logger = ZMeterLogger(
            logURL: logURL,
            maxFileSizeBytes: 1024,
            maxRotatedFiles: 3,
            homePath: fakeHome
        )
        let padding = String(repeating: "x", count: 220)
        for idx in 0 ..< 25 {
            logger.error(
                "entry-\(idx) GLM_API_KEY=secretvalue\(idx) /Users/alice/file \(padding)",
                category: "quota",
                stage: "tokscale",
                code: 403
            )
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.rotatedURL(index: 1).path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.rotatedURL(index: 2).path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.rotatedURL(index: 3).path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: logger.rotatedURL(index: 4).path(percentEncoded: false)))

        let activeContent = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertFalse(activeContent.contains("secretvalue"))
        XCTAssertFalse(activeContent.contains("/Users/alice"))

        let health = QuotaHealthState(
            sources: [
                .failed(
                    source: .tokscale,
                    error: TokscaleError.executionFailed(
                        exitCode: 403,
                        message: "Authorization: Bearer supersecrettoken12345"
                    ),
                    at: Date()
                )
            ],
            isStale: true,
            isDismissed: false
        )
        let bundle = logger.exportDiagnosticBundle(
            quotaHealth: health,
            lastSuccessfulQuotaFetch: Date().addingTimeInterval(-840),
            errorMessage: "Failed at /Users/alice/.config",
            maxLogLines: 5
        )
        let lines = bundle.split(whereSeparator: \.isNewline)
        XCTAssertGreaterThanOrEqual(lines.count, 2)
        XCTAssertTrue(bundle.contains("\"type\":\"diagnostics_header\""))
        XCTAssertFalse(bundle.contains("supersecrettoken12345"))
        XCTAssertFalse(bundle.contains("/Users/alice"))
    }

    func testReadOnlySQLiteLogsErrorCodeAndStage() throws {
        let dir = try makeTempDir()
        let logURL = dir.appending(component: "sqlite.log")
        let logger = ZMeterLogger(logURL: logURL, homePath: dir.path(percentEncoded: false))

        let dbURL = dir.appending(component: "sample.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE ok (id INTEGER);", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let result: Bool? = try? ReadOnlySQLite
            .withDatabase(at: dbURL.path(percentEncoded: false), tempPrefix: "test-err", logger: logger) { ro in
                try ro.query("SELECT * FROM missing_table") { _ in }
                return true
            }
        XCTAssertNil(result)

        let logLines = logger.recentLines(maxLines: 20)
        XCTAssertFalse(logLines.isEmpty)
        let decoded = logLines.compactMap { try? JSONDecoder().decode(ZMeterLogger.LogEntry.self, from: Data($0.utf8)) }
        let prepareEntry = decoded
            .first { $0.category == "sqlite" && $0.stage == ReadOnlySQLite.Stage.prepare.rawValue }
        XCTAssertNotNil(prepareEntry)
        XCTAssertEqual(prepareEntry?.code, SQLITE_ERROR)
        XCTAssertFalse(prepareEntry?.metadata?["path"]?.contains(dir.path(percentEncoded: false)) == true)
    }

    func testQuotaFetchResultPreservesPartialSourceHealth() throws {
        let dir = try makeTempDir()
        let logger = ZMeterLogger(logURL: dir.appending(component: "quota.log"))
        let now = Date()

        let ompQuota = ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 72,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 64,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 72, remainingLabel: nil, resetsAt: nil)
            ]
        )

        let partial = TokscaleService.assembleQuotaResult(
            tokscaleResult: .failure(TokscaleError.executionFailed(
                exitCode: 403,
                message: "403 Forbidden: expired credentials"
            )),
            ompResult: .success(OmpUsageParser.ParsedResult(quotas: [ompQuota], unavailableProviders: [])),
            agyResult: nil,
            at: now,
            logger: logger
        )

        guard case let .success(payload) = partial else {
            return XCTFail("Expected partial success when omp succeeds")
        }
        XCTAssertEqual(payload.quotas.map(\.provider), ["Claude"])
        let tokHealth = try XCTUnwrap(payload.sourceHealth.first { $0.source == .tokscale })
        XCTAssertEqual(tokHealth.status, .failed)
        XCTAssertEqual(tokHealth.errorCategory, .authExpired)
        XCTAssertEqual(tokHealth.exitCode, 403)
        let ompHealth = try XCTUnwrap(payload.sourceHealth.first { $0.source == .omp })
        XCTAssertEqual(ompHealth.status, .healthy)
        let agyHealth = try XCTUnwrap(payload.sourceHealth.first { $0.source == .agy })
        XCTAssertEqual(agyHealth.status, .notInstalled)

        let totalFailure = TokscaleService.assembleQuotaResult(
            tokscaleResult: .failure(TokscaleError.executionFailed(exitCode: 1, message: "command failed")),
            ompResult: .failure(.invalidOutput),
            agyResult: nil,
            at: now,
            logger: logger
        )
        guard case let .failure(err) = totalFailure,
              let quotaFailure = err as? QuotaFetchFailure else
        {
            return XCTFail("Expected QuotaFetchFailure when all sources fail")
        }
        XCTAssertEqual(quotaFailure.sourceHealth.filter { $0.status == .failed }.count, 2)
    }

    func testAssembleQuotaResultFiltersUnavailableProvidersInHealthyAndDegradedPaths() throws {
        let dir = try makeTempDir()
        let logger = ZMeterLogger(logURL: dir.appending(component: "quota-filter.log"))
        let now = Date()
        let claudeQuota = makeTestWindowQuota("Claude")
        let googleQuota = makeTestWindowQuota("Google One")

        let healthy = TokscaleService.assembleQuotaResult(
            tokscaleResult: .success([claudeQuota]),
            ompResult: .success(OmpUsageParser.ParsedResult(
                quotas: [],
                unavailableProviders: ["anthropic", "kimi"]
            )),
            agyResult: nil,
            at: now,
            logger: logger
        )
        guard case let .success(healthyPayload) = healthy else {
            return XCTFail("Expected healthy assembly to succeed")
        }
        XCTAssertEqual(healthyPayload.quotas.map(\.canonicalKey), ["claude"])
        XCTAssertEqual(healthyPayload.unavailableProviders, ["kimi"])
        XCTAssertEqual(healthyPayload.sourceHealth.map(\.source), [.tokscale, .omp, .agy])

        let degraded = TokscaleService.assembleQuotaResult(
            tokscaleResult: .failure(TokscaleError.executionFailed(exitCode: 1, message: "tokscale failed")),
            ompResult: .success(OmpUsageParser.ParsedResult(
                quotas: [claudeQuota],
                unavailableProviders: ["anthropic", "google-antigravity", "kimi"]
            )),
            agyResult: .success(googleQuota),
            at: now,
            logger: logger
        )
        guard case let .success(degradedPayload) = degraded else {
            return XCTFail("Expected degraded assembly to succeed with omp and agy fallback")
        }
        XCTAssertEqual(Set(degradedPayload.quotas.map(\.canonicalKey)), ["claude", "google-one"])
        XCTAssertEqual(degradedPayload.unavailableProviders, ["kimi"])
        XCTAssertEqual(degradedPayload.sourceHealth.map(\.source), [.tokscale, .omp, .agy])
        XCTAssertEqual(degradedPayload.sourceHealth.map(\.status), [.failed, .healthy, .healthy])
    }

    func testFetchCLIQuotaMapsRetryParseFailureToInvalidOutput() throws {
        let defaults = try makeIsolatedUserDefaults()
        let tempDir = try makeTempDir()
        let stalePath = try makeExecutableScript(in: tempDir, name: "bin/stale-omp", contents: "#!/bin/sh\nexit 1\n")
            .path(percentEncoded: false)
        let freshPath = try makeExecutableScript(in: tempDir, name: "bin/fresh-omp", contents: "#!/bin/sh\nexit 0\n")
            .path(percentEncoded: false)

        let whichCount = LockedBox(0)
        let invokedBinaries = LockedBox<[String]>([])
        let service = TokscaleService(
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { command in
                guard command == "omp" else { return nil }
                let call = whichCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                return call == 1 ? stalePath : freshPath
            },
            isExecutableFile: { $0 == stalePath || $0 == freshPath },
            commandRunner: { argv, _, _, _ in
                let attempt = invokedBinaries.withLock { list -> Int in
                    list.append(argv.first ?? "")
                    return list.count
                }
                if attempt == 1 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT)) }
                return Data("warning: noise {not-valid-json".utf8)
            }
        )

        let done = expectation(description: "fetchQuota retry parse failure finishes")
        var fetchedResult: Result<QuotaFetchResult, Error>?
        service.fetchQuota { result in
            fetchedResult = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        XCTAssertEqual(whichCount.withLock { $0 }, 2)
        XCTAssertEqual(invokedBinaries.withLock { $0 }, [stalePath, freshPath])
        guard case let .some(.failure(error)) = fetchedResult, let quotaFailure = error as? QuotaFetchFailure else {
            return XCTFail("Expected QuotaFetchFailure when tokscale is missing and omp retry fails parsing")
        }
        let ompHealth = try XCTUnwrap(quotaFailure.sourceHealth.first { $0.source == .omp })
        XCTAssertEqual(ompHealth.status, .failed)
        XCTAssertEqual(ompHealth.errorCategory, .invalidOutput)
        XCTAssertEqual(ompHealth.message, TokscaleError.invalidOutput.localizedDescription)
    }

    @MainActor
    func testStoreStaleQuotaTrackingAndAutomaticRecovery() {
        let store = Store()
        let t0 = Date(timeIntervalSince1970: 1_762_128_000)
        let t1 = t0.addingTimeInterval(840) // +14m
        let t2 = t1.addingTimeInterval(300) // +5m

        let zaiQuota = ProviderQuota(
            provider: "Z.ai",
            plan: "Pro",
            sessionRemainingPercent: 76,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 54,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 76, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let ompQuota = ProviderQuota(
            provider: "Claude",
            plan: "Max",
            sessionRemainingPercent: 82,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 60,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 82, remainingLabel: nil, resetsAt: nil)
            ]
        )

        // 1. Initial healthy fetch
        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(
                quotas: [zaiQuota],
                unavailableProviders: [],
                sourceHealth: [.healthy(source: .tokscale, at: t0)]
            )),
            at: t0
        )
        XCTAssertEqual(store.quotas.map(\.provider), ["Z.ai"])
        XCTAssertFalse(store.quotaHealth.isDegraded)
        XCTAssertEqual(store.lastSuccessfulQuotaFetch, t0)

        // 2. Subsequent failure retains cached Z.ai quota and marks stale
        let failureHealth = SourceHealth.failed(
            source: .tokscale,
            error: TokscaleError.executionFailed(exitCode: 403, message: "expired credentials"),
            at: t1
        )
        store.applyQuotaFetchResult(
            .failure(QuotaFetchFailure(
                underlying: TokscaleError.executionFailed(exitCode: 403, message: "expired credentials"),
                sourceHealth: [failureHealth]
            )),
            at: t1
        )
        XCTAssertEqual(store.quotas.map(\.provider), ["Z.ai"])
        XCTAssertTrue(store.quotaHealth.isDegraded)
        XCTAssertTrue(store.quotaHealth.isStale)
        XCTAssertEqual(store.lastSuccessfulQuotaFetch, t0)

        // 3. Dismissing banner hides banner without clearing menu bar staleness
        store.dismissQuotaWarning()
        XCTAssertTrue(store.quotaHealth.isDismissed)
        XCTAssertTrue(store.quotaHealth.isDegraded)

        // 4. Partial failure (tokscale fails, omp succeeds) keeps live omp and cached Z.ai
        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(
                quotas: [ompQuota],
                unavailableProviders: [],
                sourceHealth: [failureHealth, .healthy(source: .omp, at: t1)]
            )),
            at: t1
        )
        XCTAssertTrue(store.quotas.contains { $0.provider == "Claude" })
        XCTAssertTrue(store.quotas.contains { $0.provider == "Z.ai" })
        XCTAssertTrue(store.quotaHealth.isDegraded)
        XCTAssertFalse(store.quotaHealth.isDismissed)

        // 5. Next healthy fetch clears stale state automatically
        store.applyQuotaFetchResult(
            .success(QuotaFetchResult(
                quotas: [zaiQuota, ompQuota],
                unavailableProviders: [],
                sourceHealth: [.healthy(source: .tokscale, at: t2), .healthy(source: .omp, at: t2)]
            )),
            at: t2
        )
        XCTAssertFalse(store.quotaHealth.isDegraded)
        XCTAssertFalse(store.quotaHealth.isStale)
        XCTAssertEqual(store.lastSuccessfulQuotaFetch, t2)
    }

    @MainActor
    func testStatusBarAccessibilityAndTooltipIncludeStaleWarnings() {
        let now = Date(timeIntervalSince1970: 1_762_128_840)
        let lastSuccess = now.addingTimeInterval(-840) // 14m ago
        let quota = ProviderQuota(
            provider: "Z.ai",
            plan: "Pro",
            sessionRemainingPercent: 76,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 54,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 76, remainingLabel: nil, resetsAt: nil)
            ]
        )
        let degraded = QuotaHealthState(
            sources: [
                .failed(
                    source: .tokscale,
                    error: TokscaleError.executionFailed(exitCode: 403, message: "expired credentials"),
                    at: now
                )
            ],
            isStale: true,
            isDismissed: false
        )

        let a11yEN = StatusBarView.accessibilityText(
            tokens: "265.9K",
            mode: .rings([quota], style: .rainbowSegments),
            quotaHealth: degraded,
            lastSuccessfulQuotaFetch: lastSuccess,
            now: now,
            chinese: false
        )
        XCTAssertTrue(a11yEN.contains("Quota stale"))
        XCTAssertTrue(a11yEN.contains("14m ago"))
        XCTAssertTrue(a11yEN.contains("Quota CLI failed"))
        XCTAssertFalse(a11yEN.lowercased().contains("tokscale"))

        let a11yZH = StatusBarView.accessibilityText(
            tokens: "265.9K",
            mode: .rings([quota], style: .rainbowSegments),
            quotaHealth: degraded,
            lastSuccessfulQuotaFetch: lastSuccess,
            now: now,
            chinese: true
        )
        XCTAssertTrue(a11yZH.contains("配额已过期"))
        XCTAssertTrue(a11yZH.contains("14 分钟前"))
        XCTAssertTrue(a11yZH.contains("配额 CLI 获取失败"))
        XCTAssertFalse(a11yZH.lowercased().contains("tokscale"))

        let todayKey = localDayString(for: now)
        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 265_900),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: 265_900, messages: 7),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "zcode",
                            modelId: "glm-5.3-flash",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 21800, output: 6700, cacheRead: 237_400, cacheWrite: 0, reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: base)
        let tooltipEN = AppDelegate.statusTooltip(
            snapshot: snapshot,
            installedInventory: nil,
            statusBarQuotas: [quota],
            activeQuotas: [quota],
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            errorMessage: "tokscale graph timed out",
            quotaHealth: degraded,
            lastSuccessfulQuotaFetch: lastSuccess,
            chinese: false,
            now: now
        )
        XCTAssertTrue(tooltipEN.contains("Usage refresh failed"))
        XCTAssertTrue(tooltipEN.contains("Quota stale · 14m ago"))
        XCTAssertTrue(tooltipEN.contains("Quota CLI failed (exit 403 · expired credentials)"))
    }

    func testTokscaleCostDecodingAndLegacyCompatibility() throws {
        let pricedJSON = """
        {
          "summary": { "totalTokens": 22800000, "totalCost": 96.40 },
          "contributions": [
            {
              "date": "2026-12-15",
              "totals": { "tokens": 22800000, "messages": 120, "cost": 96.40 },
              "clients": [
                {
                  "client": "claude",
                  "modelId": "claude-sonnet-4",
                  "tokens": { "input": 4200000, "output": 1000000, "cacheRead": 9000000, "cacheWrite": 0, "reasoning": 0 },
                  "cost": 64.20
                },
                {
                  "client": "codex",
                  "modelId": "gpt-5-codex",
                  "tokens": { "input": 2600000, "output": 1000000, "cacheRead": 5000000, "cacheWrite": 0, "reasoning": 0 },
                  "cost": 32.20
                }
              ]
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(GraphJSON.self, from: Data(pricedJSON.utf8))
        XCTAssertEqual(decoded.summary.totalCost ?? 0, 96.40, accuracy: 0.001)
        XCTAssertEqual(decoded.contributions.first?.totals.cost ?? 0, 96.40, accuracy: 0.001)
        XCTAssertEqual(decoded.contributions.first?.clients[0].cost ?? 0, 64.20, accuracy: 0.001)
        XCTAssertEqual(decoded.contributions.first?.clients[1].cost ?? 0, 32.20, accuracy: 0.001)

        let legacyJSON = """
        {
          "summary": { "totalTokens": 1000 },
          "contributions": [
            {
              "date": "2026-12-15",
              "totals": { "tokens": 1000, "messages": 2 },
              "clients": [
                {
                  "client": "claude",
                  "modelId": "claude-sonnet-4",
                  "tokens": { "input": 600, "output": 400, "cacheRead": 0, "cacheWrite": 0, "reasoning": 0 }
                }
              ]
            }
          ]
        }
        """
        let legacy = try JSONDecoder().decode(GraphJSON.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.summary.totalCost)
        XCTAssertNil(legacy.contributions.first?.totals.cost)
        XCTAssertNil(legacy.contributions.first?.clients.first?.cost)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        let legacySnap = SnapshotBuilder.build(from: legacy, now: now, calendar: cal)
        XCTAssertEqual(legacySnap.period(.month).estimatedCostUSD, 0, accuracy: 0.0001)
        XCTAssertFalse(legacySnap.period(.month).hasEstimatedCost)
        XCTAssertFalse(legacySnap.period(.month).hasPartialCostCoverage)
    }

    func testTokscaleCostPeriodAggregationAndPartialCoverage() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 25_800_000, totalCost: 111.40),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-11-20",
                    totals: GraphJSON.Totals(tokens: 3_000_000, messages: 20, cost: 15.00),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 1_000_000, output: 500_000, cacheRead: 1_500_000, cacheWrite: 0, reasoning: 0
                            ),
                            cost: 15.00
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-15",
                    totals: GraphJSON.Totals(tokens: 22_800_000, messages: 120, cost: 96.40),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 4_200_000, output: 1_000_000, cacheRead: 9_000_000, cacheWrite: 0, reasoning: 0
                            ),
                            cost: 64.20
                        ),
                        GraphJSON.ClientRow(
                            client: "codex",
                            modelId: "gpt-5-codex",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 2_600_000, output: 1_000_000, cacheRead: 5_000_000, cacheWrite: 0, reasoning: 0
                            ),
                            cost: 32.20
                        )
                    ]
                )
            ]
        )

        var autoclaw = AutoClawSummary()
        autoclaw.daily["2026-12-15"] = [
            "zai_auto": DayModelUsage(
                messages: 5,
                input: 400_000,
                output: 100_000,
                cacheRead: 500_000,
                cacheWrite: 0,
                reasoning: 0
            )
        ]

        let snapshot = SnapshotBuilder.build(from: json, autoclaw: autoclaw, now: now, calendar: cal)

        let day = snapshot.period(.day)
        let week = snapshot.period(.week)
        let month = snapshot.period(.month)
        let year = snapshot.period(.year)
        let prevMonth = snapshot.period(.month, offset: -1)

        XCTAssertEqual(day.estimatedCostUSD, 96.40, accuracy: 0.001)
        XCTAssertEqual(week.estimatedCostUSD, 96.40, accuracy: 0.001)
        XCTAssertEqual(month.estimatedCostUSD, 96.40, accuracy: 0.001)
        XCTAssertEqual(year.estimatedCostUSD, 111.40, accuracy: 0.001)
        XCTAssertEqual(prevMonth.estimatedCostUSD, 15.00, accuracy: 0.001)

        XCTAssertEqual(month.estimatedCostUSD(forAgent: "claude"), 64.20, accuracy: 0.001)
        XCTAssertEqual(month.estimatedCostUSD(forAgent: "codex"), 32.20, accuracy: 0.001)
        XCTAssertEqual(month.estimatedCostUSD(forAgent: "autoclaw"), 0, accuracy: 0.001)

        XCTAssertTrue(month.hasPartialCostCoverage)
        XCTAssertEqual(month.pricedTokens, 22_800_000)
        XCTAssertEqual(month.unpricedTokens, 1_000_000)
        XCTAssertEqual(month.unpricedAgentCount, 1)
        XCTAssertEqual(
            SubscriptionSectionView.partialCoverageText(for: month, chinese: false),
            "Partial (1 local agent unpriced)"
        )
        XCTAssertEqual(
            SubscriptionSectionView.partialCoverageText(for: month, chinese: true),
            "部分估算（1 个本地 Agent 无定价）"
        )

        XCTAssertFalse(prevMonth.hasPartialCostCoverage)
        XCTAssertEqual(prevMonth.unpricedAgentCount, 0)
        XCTAssertNil(SubscriptionSectionView.partialCoverageText(for: prevMonth, chinese: false))
    }

    func testSubscriptionROICalculationUSDAndCNYSideBySide() {
        XCTAssertEqual(Fmt.usd(96.4), "$96.40")
        XCTAssertEqual(Fmt.usd(0), "$0.00")
        XCTAssertEqual(Fmt.usd(1250.4), "$1250")
        XCTAssertEqual(Fmt.usdSigned(56.4), "+$56.40")
        XCTAssertEqual(Fmt.usdSigned(-22.0), "-$22.00")
        XCTAssertEqual(Fmt.usdCompact(96.4), "$96")
        XCTAssertEqual(Fmt.usdCompact(2.67), "$2.67")
        XCTAssertEqual(Fmt.usdCompact(1450), "$1.5K")
        XCTAssertEqual(Fmt.roiMultiple(2.41), "2.4x")
        XCTAssertEqual(Fmt.roiMultiple(12.3), "12x")

        // Pure USD positive ROI
        let usdItems = [
            AllocatedSubscription(
                subscription: AgentSubscription(amount: 20, currency: .usd, cycle: .monthly),
                allocatedAmount: 20
            ),
            AllocatedSubscription(
                subscription: AgentSubscription(amount: 20, currency: .usd, cycle: .monthly),
                allocatedAmount: 20
            )
        ]
        let positiveROI = SubscriptionROI.evaluate(items: usdItems, estimatedAPIUSD: 96.40)
        XCTAssertTrue(positiveROI.isPureUSDComparison)
        XCTAssertEqual(positiveROI.netSavingsUSD ?? 0, 56.40, accuracy: 0.001)
        XCTAssertEqual(positiveROI.valueMultiple ?? 0, 2.41, accuracy: 0.001)
        XCTAssertEqual(positiveROI.headerSubtitle(chinese: false)?.text, "+$56.40 saved (2.4x)")
        XCTAssertEqual(positiveROI.headerSubtitle(chinese: false)?.isPositive, true)
        XCTAssertEqual(positiveROI.headerSubtitle(chinese: true)?.text, "省 $56.40 (2.4x)")
        XCTAssertEqual(positiveROI.rowDeltaLabel(chinese: false)?.text, "+$56.40 value")

        // Pure USD negative ROI (API value below paid subscription)
        let negativeROI = SubscriptionROI.evaluate(items: usdItems, estimatedAPIUSD: 18.00)
        XCTAssertTrue(negativeROI.isPureUSDComparison)
        XCTAssertEqual(negativeROI.netSavingsUSD ?? 0, -22.00, accuracy: 0.001)
        XCTAssertEqual(negativeROI.headerSubtitle(chinese: false)?.text, "-$22.00 (0.5x)")
        XCTAssertEqual(negativeROI.headerSubtitle(chinese: false)?.isPositive, false)
        XCTAssertEqual(negativeROI.rowDeltaLabel(chinese: false)?.text, "-$22.00")

        // CNY subscription: side-by-side display without fabricated FX conversion
        let cnyItems = [
            AllocatedSubscription(
                subscription: AgentSubscription(amount: 140, currency: .cny, cycle: .monthly),
                allocatedAmount: 140
            )
        ]
        let cnyROI = SubscriptionROI.evaluate(items: cnyItems, estimatedAPIUSD: 96.40)
        XCTAssertFalse(cnyROI.isPureUSDComparison)
        XCTAssertNil(cnyROI.netSavingsUSD)
        XCTAssertNil(cnyROI.valueMultiple)
        XCTAssertEqual(cnyROI.headerSubtitle(chinese: false)?.text, "USD API est.")
        XCTAssertEqual(cnyROI.headerSubtitle(chinese: true)?.text, "美元 API 估算")
        XCTAssertNil(cnyROI.rowDeltaLabel(chinese: false))

        // Mixed CNY + USD: no fabricated FX conversion
        let mixedROI = SubscriptionROI.evaluate(items: usdItems + cnyItems, estimatedAPIUSD: 96.40)
        XCTAssertFalse(mixedROI.isPureUSDComparison)
        XCTAssertNil(mixedROI.netSavingsUSD)
        XCTAssertEqual(mixedROI.headerSubtitle(chinese: false)?.text, "USD API est.")

        // Net rental income: no misleading ROI multiple
        let incomeItems = [
            AllocatedSubscription(
                subscription: AgentSubscription(amount: -30, currency: .usd, cycle: .monthly),
                allocatedAmount: -30
            )
        ]
        let incomeROI = SubscriptionROI.evaluate(items: incomeItems, estimatedAPIUSD: 50.00)
        XCTAssertFalse(incomeROI.isPureUSDComparison)
        XCTAssertNil(incomeROI.netSavingsUSD)
    }

    func testFmtCurrencyAndROIBoundaryPromotion() {
        XCTAssertEqual(Fmt.usd(999.994), "$999.99")
        XCTAssertEqual(Fmt.usd(999.995), "$1000")
        XCTAssertEqual(Fmt.usd(-999.994), "-$999.99")
        XCTAssertEqual(Fmt.usd(-999.995), "-$1000")
        XCTAssertEqual(Fmt.usd(0.0049), "$0.00")
        XCTAssertEqual(Fmt.usd(-0.0049), "$0.00")
        XCTAssertEqual(Fmt.usd(0.005), "$0.01")
        XCTAssertEqual(Fmt.usd(.nan), "$0.00")
        XCTAssertEqual(Fmt.usd(.infinity), "$0.00")
        XCTAssertEqual(Fmt.usd(-.infinity), "$0.00")

        XCTAssertEqual(Fmt.usdSigned(999.994), "+$999.99")
        XCTAssertEqual(Fmt.usdSigned(999.995), "+$1000")
        XCTAssertEqual(Fmt.usdSigned(-999.994), "-$999.99")
        XCTAssertEqual(Fmt.usdSigned(-999.995), "-$1000")
        XCTAssertEqual(Fmt.usdSigned(0.0049), "$0.00")
        XCTAssertEqual(Fmt.usdSigned(.nan), "$0.00")
        XCTAssertEqual(Fmt.usdSigned(.infinity), "$0.00")

        XCTAssertEqual(Fmt.usdCompact(0.0049), "$0")
        XCTAssertEqual(Fmt.usdCompact(-0.0049), "$0")
        XCTAssertEqual(Fmt.usdCompact(0.005), "$0.01")
        XCTAssertEqual(Fmt.usdCompact(9.994), "$9.99")
        XCTAssertEqual(Fmt.usdCompact(9.996), "$10")
        XCTAssertEqual(Fmt.usdCompact(-9.996), "-$10")
        XCTAssertEqual(Fmt.usdCompact(999.4), "$999")
        XCTAssertEqual(Fmt.usdCompact(999.5), "$1.0K")
        XCTAssertEqual(Fmt.usdCompact(-999.5), "-$1.0K")
        XCTAssertEqual(Fmt.usdCompact(999_949), "$999.9K")
        XCTAssertEqual(Fmt.usdCompact(999_950), "$1.0M")
        XCTAssertEqual(Fmt.usdCompact(-999_950), "-$1.0M")
        XCTAssertEqual(Fmt.usdCompact(1_250_000), "$1.3M")
        XCTAssertEqual(Fmt.usdCompact(.nan), "$0")
        XCTAssertEqual(Fmt.usdCompact(.infinity), "$0")
        XCTAssertEqual(Fmt.usdCompact(-.infinity), "$0")

        XCTAssertEqual(Fmt.roiMultiple(0), "0x")
        XCTAssertEqual(Fmt.roiMultiple(-1), "0x")
        XCTAssertEqual(Fmt.roiMultiple(9.94), "9.9x")
        XCTAssertEqual(Fmt.roiMultiple(9.95), "10x")
        XCTAssertEqual(Fmt.roiMultiple(9.96), "10x")
        XCTAssertEqual(Fmt.roiMultiple(.nan), "0x")
        XCTAssertEqual(Fmt.roiMultiple(.infinity), "0x")
        XCTAssertEqual(Fmt.roiMultiple(-.infinity), "0x")
    }

    func testDockPeriodCostSummaryAPIFallbackAndTooltip() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))

        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 22_800_000, totalCost: 96.40),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-15",
                    totals: GraphJSON.Totals(tokens: 22_800_000, messages: 120, cost: 96.40),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 4_200_000, output: 1_000_000, cacheRead: 9_000_000, cacheWrite: 0, reasoning: 0
                            ),
                            cost: 64.20
                        ),
                        GraphJSON.ClientRow(
                            client: "codex",
                            modelId: "gpt-5-codex",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 2_600_000, output: 1_000_000, cacheRead: 5_000_000, cacheWrite: 0, reasoning: 0
                            ),
                            cost: 32.20
                        )
                    ]
                )
            ]
        )
        var autoclaw = AutoClawSummary()
        autoclaw.daily["2026-12-15"] = [
            "zai_auto": DayModelUsage(
                messages: 2,
                input: 100_000,
                output: 50000,
                cacheRead: 0,
                cacheWrite: 0,
                reasoning: 0
            )
        ]

        let snapshot = SnapshotBuilder.build(from: json, autoclaw: autoclaw, now: now, calendar: cal)
        let month = snapshot.period(.month)
        let prevMonth = snapshot.period(.month, offset: -1)

        // Non-subscriber sees estimated API spend in USD instead of $0
        let apiFallback = DashboardView.dockPeriodCostSummary([:], in: month, calendar: cal, chinese: false)
        XCTAssertTrue(apiFallback.isEstimatedAPI)
        XCTAssertFalse(apiFallback.isZero)
        XCTAssertEqual(apiFallback.amount, "$96.40")
        XCTAssertTrue(apiFallback.hasPartialCostCoverage)
        let fallbackTooltip = DashboardView.formatDockCostTooltip(
            apiFallback,
            activePeriod: month,
            rangeLabel: "Dec 1 – Dec 15",
            chinese: false
        )
        XCTAssertTrue(fallbackTooltip.contains("Est. API Value $96.40"))
        XCTAssertTrue(fallbackTooltip.contains("Partial (1 local agent unpriced)"))

        // Unpriced empty historical month still falls back to zero
        let emptyPrev = DashboardView.dockPeriodCostSummary([:], in: prevMonth, calendar: cal, chinese: false)
        XCTAssertTrue(emptyPrev.isZero)
        XCTAssertFalse(emptyPrev.isEstimatedAPI)

        // Active USD subscriptions keep paid total as primary amount and include API value + savings in tooltip
        let usdSubs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")],
            "codex": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-12-01")]
        ]
        let usdSummary = DashboardView.dockPeriodCostSummary(usdSubs, in: month, calendar: cal, chinese: false)
        XCTAssertFalse(usdSummary.isEstimatedAPI)
        XCTAssertFalse(usdSummary.isZero)
        XCTAssertEqual(usdSummary.amount, "$40")
        XCTAssertEqual(usdSummary.estimatedCostUSD, 96.40, accuracy: 0.001)
        let usdTooltip = DashboardView.formatDockCostTooltip(
            usdSummary,
            activePeriod: month,
            rangeLabel: "Dec 1 – Dec 15",
            chinese: false
        )
        XCTAssertTrue(usdTooltip.contains("Total cost $40"))
        XCTAssertTrue(usdTooltip.contains("Est. API Value $96.40"))
        XCTAssertTrue(usdTooltip.contains("+$56.40 saved (2.4x)"))

        // Active CNY subscriptions show CNY total and USD API estimate side-by-side without FX conversion
        let cnySubs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-12-01")]
        ]
        let cnySummary = DashboardView.dockPeriodCostSummary(cnySubs, in: month, calendar: cal, chinese: false)
        XCTAssertEqual(cnySummary.amount, "¥140")
        let cnyTooltip = DashboardView.formatDockCostTooltip(
            cnySummary,
            activePeriod: month,
            rangeLabel: "Dec 1 – Dec 15",
            chinese: false
        )
        XCTAssertTrue(cnyTooltip.contains("Total cost ¥140"))
        XCTAssertTrue(cnyTooltip.contains("Est. API Value $96.40"))
        XCTAssertFalse(cnyTooltip.contains("saved"))
    }

    func testQuotaDisplaySettingsAlertFieldsAndLegacyDecoding() throws {
        // Legacy v1 payload lacking all alert fields decodes safely with defaults
        let legacyJSON = """
        {
          "statusBarStyle": "bars",
          "ringStyle": "monochrome",
          "statusBarProviderKeys": ["z.ai", "google-one"],
          "todayCardProviderKeys": ["copilot"],
          "hasCustomized": true
        }
        """
        let legacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.statusBarStyle, .bars)
        XCTAssertEqual(legacy.ringStyle, .monochrome)
        XCTAssertEqual(legacy.statusBarProviderKeys, ["z.ai", "google-one"])
        XCTAssertEqual(legacy.todayCardProviderKeys, ["copilot"])
        XCTAssertTrue(legacy.hasCustomized)
        XCTAssertFalse(legacy.alertsEnabled)
        XCTAssertEqual(legacy.lowThresholdPercent, 15)
        XCTAssertTrue(legacy.notifyOnReset)

        // Out-of-range threshold in persisted JSON sanitizes back to 15%
        let invalidThresholdJSON = """
        {
          "alertsEnabled": true,
          "lowThresholdPercent": 105,
          "notifyOnReset": false
        }
        """
        let sanitizedDecoded = try JSONDecoder().decode(
            QuotaDisplaySettings.self,
            from: Data(invalidThresholdJSON.utf8)
        )
        XCTAssertTrue(sanitizedDecoded.alertsEnabled)
        XCTAssertEqual(sanitizedDecoded.lowThresholdPercent, 15)
        XCTAssertFalse(sanitizedDecoded.notifyOnReset)

        // Alert setters preserve hasCustomized == false and round-trip via persistence
        var settings = QuotaDisplaySettings.default
        settings.setAlertsEnabled(true)
        settings.setLowThresholdPercent(10)
        settings.setNotifyOnReset(false)
        XCTAssertFalse(settings.hasCustomized)
        XCTAssertTrue(settings.alertsEnabled)
        XCTAssertEqual(settings.lowThresholdPercent, 10)
        XCTAssertFalse(settings.notifyOnReset)

        let suiteName = "ZMeterAlertSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        QuotaDisplayPersistence.save(settings, to: defaults)
        let reloaded = QuotaDisplayPersistence.load(from: defaults)
        XCTAssertEqual(reloaded, settings)
        XCTAssertTrue(reloaded.alertsEnabled)
        XCTAssertEqual(reloaded.lowThresholdPercent, 10)
        XCTAssertFalse(reloaded.notifyOnReset)
    }

    private func makeAlertTestQuota(
        session: Double?,
        weekly: Double?,
        sReset: Date?,
        wReset: Date?
    ) -> ProviderQuota {
        ProviderQuota(
            provider: "Z.ai",
            plan: "GLM",
            sessionRemainingPercent: session,
            sessionResetsAt: sReset,
            weeklyRemainingPercent: weekly,
            weeklyResetsAt: wReset,
            metrics: []
        )
    }

    func testQuotaAlertEvaluatorThresholdCrossingAndDeduplication() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let sessionReset = baseDate.addingTimeInterval(3600)
        let weeklyReset = baseDate.addingTimeInterval(86400 * 3)
        let enabledSettings = QuotaDisplaySettings(alertsEnabled: true, lowThresholdPercent: 15, notifyOnReset: true)

        func quota(_ session: Double?, _ weekly: Double?, sReset: Date? = sessionReset) -> ProviderQuota {
            makeAlertTestQuota(session: session, weekly: weekly, sReset: sReset, wReset: weeklyReset)
        }

        // 1. Cold-start baseline emits no alerts even if weekly starts already low
        let baseline = evaluator.evaluate(quotas: [quota(30, 10)], settings: enabledSettings, now: baseDate)
        XCTAssertTrue(baseline.isEmpty)

        // 2. Session crosses 30% -> 15% => one .low event; weekly stays low (deduplicated)
        let crossing = evaluator.evaluate(
            quotas: [quota(15, 9)],
            settings: enabledSettings,
            now: baseDate.addingTimeInterval(300)
        )
        XCTAssertEqual(crossing, [
            QuotaAlertEvent(
                providerKey: "z.ai",
                providerName: "Z.ai",
                window: .session,
                kind: .low(remainingPercent: 15, thresholdPercent: 15, resetsAt: sessionReset)
            )
        ])

        // 3. Sustained low quota does not fire duplicate alerts
        let sustained = evaluator.evaluate(
            quotas: [quota(12, 8)],
            settings: enabledSettings,
            now: baseDate.addingTimeInterval(600)
        )
        XCTAssertTrue(sustained.isEmpty)

        // 4. Alerts disabled suppresses events while updating baseline silently
        var disabledSettings = enabledSettings
        disabledSettings.alertsEnabled = false
        let muted = evaluator.evaluate(
            quotas: [quota(100, 100, sReset: sessionReset.addingTimeInterval(18000))],
            settings: disabledSettings,
            now: baseDate.addingTimeInterval(900)
        )
        XCTAssertTrue(muted.isEmpty)
    }

    func testQuotaAlertEvaluatorHysteresisRearm() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let sessionReset = baseDate.addingTimeInterval(3600)
        let weeklyReset = baseDate.addingTimeInterval(86400 * 3)
        let settings = QuotaDisplaySettings(alertsEnabled: true, lowThresholdPercent: 15, notifyOnReset: true)

        func quota(_ session: Double?, _ weekly: Double?) -> ProviderQuota {
            makeAlertTestQuota(session: session, weekly: weekly, sReset: sessionReset, wReset: weeklyReset)
        }

        _ = evaluator.evaluate(quotas: [quota(30, 80)], settings: settings, now: baseDate)
        let firstLow = evaluator.evaluate(
            quotas: [quota(12, 80)],
            settings: settings,
            now: baseDate.addingTimeInterval(300)
        )
        XCTAssertEqual(firstLow.count, 1)

        // Jitter inside hysteresis band (12% -> 18% -> 13%, rearm = 20%) does not re-arm
        let jitterUp = evaluator.evaluate(
            quotas: [quota(18, 80)],
            settings: settings,
            now: baseDate.addingTimeInterval(600)
        )
        XCTAssertTrue(jitterUp.isEmpty)
        let jitterDown = evaluator.evaluate(
            quotas: [quota(13, 80)],
            settings: settings,
            now: baseDate.addingTimeInterval(900)
        )
        XCTAssertTrue(jitterDown.isEmpty)

        // Clean recovery above hysteresis (13% -> 22%, jump < 25%) re-arms without firing reset
        let cleanRecover = evaluator.evaluate(
            quotas: [quota(22, 80)],
            settings: settings,
            now: baseDate.addingTimeInterval(1200)
        )
        XCTAssertTrue(cleanRecover.isEmpty)

        // Dropping back below threshold after clean re-arm fires one new .low alert
        let retriggered = evaluator.evaluate(
            quotas: [quota(14, 80)],
            settings: settings,
            now: baseDate.addingTimeInterval(1500)
        )
        XCTAssertEqual(retriggered, [
            QuotaAlertEvent(
                providerKey: "z.ai",
                providerName: "Z.ai",
                window: .session,
                kind: .low(remainingPercent: 14, thresholdPercent: 15, resetsAt: sessionReset)
            )
        ])
    }

    func testQuotaAlertEvaluatorResetDetectionAndRearm() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let cycle1Reset = baseDate.addingTimeInterval(1800)
        let cycle2Reset = baseDate.addingTimeInterval(19800)
        let wReset1 = baseDate.addingTimeInterval(86400 * 5)
        let wReset2 = baseDate.addingTimeInterval(86400 * 12)
        let settings = QuotaDisplaySettings(alertsEnabled: true, lowThresholdPercent: 15, notifyOnReset: true)

        let zaiHigh = makeAlertTestQuota(session: 40, weekly: 80, sReset: cycle1Reset, wReset: wReset1)
        XCTAssertTrue(evaluator.evaluate(quotas: [zaiHigh], settings: settings, now: baseDate).isEmpty)

        // Drop session to 10% -> fires low alert; weekly stays high at 75%
        let zaiLow = makeAlertTestQuota(session: 10, weekly: 75, sReset: cycle1Reset, wReset: wReset1)
        XCTAssertEqual(
            evaluator.evaluate(quotas: [zaiLow], settings: settings, now: baseDate.addingTimeInterval(300)).count,
            1
        )

        // Cycle2 resetsAt advances and session returns to 100%; weekly was never low -> no reset alert
        let zaiReset = makeAlertTestQuota(session: 100, weekly: 100, sReset: cycle2Reset, wReset: wReset2)
        let resetEvents = evaluator.evaluate(
            quotas: [zaiReset],
            settings: settings,
            now: baseDate.addingTimeInterval(2000)
        )
        XCTAssertEqual(resetEvents, [
            QuotaAlertEvent(
                providerKey: "z.ai",
                providerName: "Z.ai",
                window: .session,
                kind: .reset(remainingPercent: 100, resetsAt: cycle2Reset)
            )
        ])

        // Subsequent poll at 100% does not duplicate reset alert
        let dupEvents = evaluator.evaluate(
            quotas: [zaiReset],
            settings: settings,
            now: baseDate.addingTimeInterval(2300)
        )
        XCTAssertTrue(dupEvents.isEmpty)

        // Dropping below threshold in the new cycle fires .low again
        let zaiCycle2Low = makeAlertTestQuota(session: 12, weekly: 95, sReset: cycle2Reset, wReset: wReset2)
        let cycle2Low = evaluator.evaluate(
            quotas: [zaiCycle2Low],
            settings: settings,
            now: baseDate.addingTimeInterval(2600)
        )
        XCTAssertEqual(cycle2Low, [
            QuotaAlertEvent(
                providerKey: "z.ai",
                providerName: "Z.ai",
                window: .session,
                kind: .low(remainingPercent: 12, thresholdPercent: 15, resetsAt: cycle2Reset)
            )
        ])
    }

    func testQuotaAlertEvaluatorSilentResetRearm() {
        var evaluator = QuotaAlertEvaluator()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)
        let cycleReset = baseDate.addingTimeInterval(1800)
        let wReset = baseDate.addingTimeInterval(86400 * 5)
        let settings = QuotaDisplaySettings(alertsEnabled: true, lowThresholdPercent: 15, notifyOnReset: false)

        let high = makeAlertTestQuota(session: 40, weekly: 80, sReset: cycleReset, wReset: wReset)
        let low = makeAlertTestQuota(session: 10, weekly: 80, sReset: cycleReset, wReset: wReset)
        XCTAssertTrue(evaluator.evaluate(quotas: [high], settings: settings, now: baseDate).isEmpty)
        XCTAssertEqual(
            evaluator.evaluate(quotas: [low], settings: settings, now: baseDate.addingTimeInterval(300)).count,
            1
        )

        // Reset with notifyOnReset == false emits no reset notification, but still re-arms
        let silentReset = makeAlertTestQuota(session: 98, weekly: 95, sReset: nil, wReset: wReset)
        let silentEvents = evaluator.evaluate(
            quotas: [silentReset],
            settings: settings,
            now: baseDate.addingTimeInterval(20000)
        )
        XCTAssertTrue(silentEvents.isEmpty)

        let rearmedLow = makeAlertTestQuota(session: 14, weekly: 95, sReset: nil, wReset: wReset)
        let rearmedEvents = evaluator.evaluate(
            quotas: [rearmedLow],
            settings: settings,
            now: baseDate.addingTimeInterval(20300)
        )
        XCTAssertEqual(rearmedEvents.count, 1)
    }

    func testQuotaNotificationContentBuilderLocalization() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let todayReset = calendar.date(bySettingHour: 0, minute: 49, second: 0, of: Date()) ?? Date()

        let lowEvent = QuotaAlertEvent(
            providerKey: "z.ai",
            providerName: "z.ai",
            window: .session,
            kind: .low(remainingPercent: 14, thresholdPercent: 15, resetsAt: todayReset)
        )
        let localeEN = Locale(identifier: "en_GB")
        let localeZH = Locale(identifier: "zh_Hans_CN")
        let stampEN = SharedDateFormatter.shortResetStamp(
            for: todayReset, now: todayReset, calendar: calendar, locale: localeEN, chinese: false
        )
        let lowEN = QuotaNotificationContentBuilder.content(
            for: lowEvent, chinese: false, calendar: calendar, locale: localeEN, now: todayReset
        )
        XCTAssertEqual(lowEN.title, "z.ai 5h quota low (14% left)")
        XCTAssertEqual(lowEN.body, "Resets at \(stampEN) · Click to open ZMeter")

        let stampZH = SharedDateFormatter.shortResetStamp(
            for: todayReset, now: todayReset, calendar: calendar, locale: localeZH, chinese: true
        )
        let lowZH = QuotaNotificationContentBuilder.content(
            for: lowEvent, chinese: true, calendar: calendar, locale: localeZH, now: todayReset
        )
        XCTAssertEqual(lowZH.title, "z.ai 5h配额偏低（剩 14%）")
        XCTAssertEqual(lowZH.body, "\(stampZH) 重置 · 点击打开 ZMeter")

        let resetEvent = QuotaAlertEvent(
            providerKey: "z.ai",
            providerName: "z.ai",
            window: .weekly,
            kind: .reset(remainingPercent: 100, resetsAt: nil)
        )
        let resetEN = QuotaNotificationContentBuilder.content(for: resetEvent, chinese: false, calendar: calendar)
        XCTAssertEqual(resetEN.title, "z.ai weekly quota reset (100% left)")
        XCTAssertEqual(resetEN.body, "Quota is available again · Click to open ZMeter")

        let resetZH = QuotaNotificationContentBuilder.content(for: resetEvent, chinese: true, calendar: calendar)
        XCTAssertEqual(resetZH.title, "z.ai 周配额已重置（剩 100%）")
        XCTAssertEqual(resetZH.body, "配额已恢复可用 · 点击打开 ZMeter")

        let testEN = QuotaNotificationContentBuilder.testContent(thresholdPercent: 15, chinese: false)
        XCTAssertEqual(testEN.title, "ZMeter quota alerts active")
        XCTAssertEqual(testEN.body, "Low-quota warning at 15% · Click to open ZMeter")

        let testZH = QuotaNotificationContentBuilder.testContent(thresholdPercent: 15, chinese: true)
        XCTAssertEqual(testZH.title, "ZMeter 配额提醒已就绪")
        XCTAssertEqual(testZH.body, "剩余配额 ≤ 15% 时提醒 · 点击打开 ZMeter")
    }

    func testTreemapTileAccessibilityCoversAllLabelTiersAndLanguages() {
        // Tiny tile that renders as .percentOnly or .none visually must still expose full name, tokens, share, and
        // hint.
        let tinyTile = TreemapTile(
            item: TreemapItem(
                id: "antigravity-cli",
                label: "Antigravity CLI",
                shortLabel: "AG CLI",
                tokens: 1_250_000,
                color: .teal
            ),
            rect: CGRect(x: 0, y: 0, width: 12, height: 12),
            share: 0.004
        )
        XCTAssertEqual(TreemapGrid.effectiveLabelLayout(for: tinyTile.item, size: tinyTile.rect.size), .none)

        let tinyEn = TreemapGrid.accessibilityInfo(
            for: tinyTile,
            isPinned: false,
            tappable: true,
            tapHint: L("Filter by agent", chinese: false),
            chinese: false
        )
        XCTAssertEqual(tinyEn.label, "Antigravity CLI")
        XCTAssertEqual(tinyEn.value, "\(Fmt.tokens(1_250_000)) tok, <1%")
        XCTAssertEqual(tinyEn.hint, "Select to filter by agent")
        XCTAssertFalse(tinyEn.isSelected)

        // .percentOnly tile pinned state in English and Chinese
        let pctOnlyTile = TreemapTile(
            item: TreemapItem(
                id: "claude-sonnet-4",
                label: "claude-sonnet-4",
                tokens: 30_400_000,
                color: .blue
            ),
            rect: CGRect(x: 0, y: 0, width: 24, height: 20),
            share: 0.48
        )
        XCTAssertEqual(
            TreemapGrid.effectiveLabelLayout(for: pctOnlyTile.item, size: pctOnlyTile.rect.size),
            .percentOnly
        )

        let pinnedEn = TreemapGrid.accessibilityInfo(
            for: pctOnlyTile,
            isPinned: true,
            tappable: true,
            tapHint: L("Pin token breakdown", chinese: false),
            pinnedHint: L("Unpin token breakdown", chinese: false),
            chinese: false
        )
        XCTAssertEqual(pinnedEn.label, "claude-sonnet-4")
        XCTAssertEqual(pinnedEn.value, "\(Fmt.tokens(30_400_000)) tok, 48%, Pinned")
        XCTAssertEqual(pinnedEn.hint, "Select to unpin token breakdown")
        XCTAssertTrue(pinnedEn.isSelected)

        let pinnedZh = TreemapGrid.accessibilityInfo(
            for: pctOnlyTile,
            isPinned: true,
            tappable: true,
            tapHint: L("Pin token breakdown", chinese: true),
            pinnedHint: L("Unpin token breakdown", chinese: true),
            chinese: true
        )
        XCTAssertEqual(pinnedZh.label, "claude-sonnet-4")
        XCTAssertEqual(pinnedZh.value, "\(Fmt.tokens(30_400_000)) token, 48%, 已固定")
        XCTAssertEqual(pinnedZh.hint, "选择以取消固定 Token 构成")
        XCTAssertTrue(pinnedZh.isSelected)

        // Non-tappable tail tile omits action hint while preserving full label and metrics
        let tailTile = TreemapTile(
            item: TreemapItem(
                id: TreemapGrid.tailID,
                label: "Other",
                tokens: 5_100_000,
                color: .gray,
                isTail: true
            ),
            rect: CGRect(x: 0, y: 0, width: 14, height: 14),
            share: 0.08
        )
        let tailA11y = TreemapGrid.accessibilityInfo(
            for: tailTile,
            isPinned: false,
            tappable: false,
            tapHint: L("Filter by agent", chinese: false),
            chinese: false
        )
        XCTAssertEqual(tailA11y.label, "Other")
        XCTAssertEqual(tailA11y.value, "\(Fmt.tokens(5_100_000)) tok, 8%")
        XCTAssertEqual(tailA11y.hint, "")
        XCTAssertFalse(tailA11y.isSelected)
    }

    func testTreemapSelectionStateTransitions() {
        let tileA = TreemapTile(
            item: TreemapItem(id: "claude-sonnet-4", label: "claude-sonnet-4", tokens: 30_400_000, color: .blue),
            rect: CGRect(x: 0, y: 0, width: 120, height: 80),
            share: 0.48
        )
        let tileB = TreemapTile(
            item: TreemapItem(id: "gpt-5", label: "gpt-5", tokens: 17_800_000, color: .teal),
            rect: CGRect(x: 122, y: 0, width: 100, height: 40),
            share: 0.28
        )

        var state = TreemapSelectionState<TreemapTile>()
        XCTAssertNil(state.active)
        XCTAssertFalse(state.isShowingPinned(state.active))

        // Hover preview without pin
        state.hover(tileA)
        XCTAssertEqual(state.active?.id, "claude-sonnet-4")
        XCTAssertFalse(state.isShowingPinned(state.active))
        state.hover(nil)
        XCTAssertNil(state.active)

        // Pin tileA; remains active after pointer exits
        state.togglePin(tileA)
        XCTAssertEqual(state.active?.id, "claude-sonnet-4")
        XCTAssertTrue(state.isPinned("claude-sonnet-4"))
        XCTAssertTrue(state.isShowingPinned(state.active))

        // Hovering tileB previews tileB temporarily, then exits back to pinned tileA
        state.hover(tileB)
        XCTAssertEqual(state.active?.id, "gpt-5")
        XCTAssertFalse(state.isShowingPinned(state.active))
        state.hover(nil)
        XCTAssertEqual(state.active?.id, "claude-sonnet-4")
        XCTAssertTrue(state.isShowingPinned(state.active))

        // Clicking a different tile moves the pin to tileB
        state.togglePin(tileB)
        XCTAssertEqual(state.pinned?.id, "gpt-5")
        XCTAssertFalse(state.isPinned("claude-sonnet-4"))
        XCTAssertTrue(state.isPinned("gpt-5"))

        // Re-clicking pinned tileB unpins it
        state.togglePin(tileB)
        XCTAssertNil(state.pinned)
        XCTAssertNil(state.active)

        // Explicit unpin and clear
        state.togglePin(tileA)
        state.hover(tileB)
        state.unpin()
        XCTAssertNil(state.pinned)
        XCTAssertEqual(state.active?.id, "gpt-5")
        state.togglePin(tileA)
        state.clear()
        XCTAssertNil(state.hovered)
        XCTAssertNil(state.pinned)
        XCTAssertNil(state.active)
    }

    func testTimeIdleFooterPromptInvitesHoverAndSelection() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        let json = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 10000),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-15",
                    totals: GraphJSON.Totals(tokens: 10000, messages: 2),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 2000,
                                output: 1000,
                                cacheRead: 7000,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        let snap = SnapshotBuilder.build(from: json, now: now, calendar: cal)
        let en = DashboardView.timeIdleFooterMetrics(
            period: snap.period(.week),
            snapshot: snap,
            shortDay: { $0 },
            chinese: false
        )
        let zh = DashboardView.timeIdleFooterMetrics(
            period: snap.period(.week),
            snapshot: snap,
            shortDay: { $0 },
            chinese: true
        )
        XCTAssertEqual(en.secondaryHint, "Hover or select model for cache / in / out")
        XCTAssertEqual(zh.secondaryHint, "悬停或选择模型查看缓存 / 输入 / 输出")
    }

    func testTokscaleErrorAndScanErrorLocalizationAndFullStderr() {
        let longStderr = (1 ... 12)
            .map {
                "line \($0): failed to parse ~/.claude/projects/session-\($0).jsonl: unexpected EOF while reading token record"
            }
            .joined(separator: "\n")
        XCTAssertGreaterThan(longStderr.count, 400)

        let binaryEN = ScanError.from(.binaryNotFound, chinese: false)
        XCTAssertEqual(binaryEN.kind, .binaryNotFound)
        XCTAssertEqual(binaryEN.title, "tokscale CLI not found")
        XCTAssertEqual(binaryEN.summary, "Install tokscale so ZMeter can scan your local agent sessions.")
        XCTAssertEqual(binaryEN.remediationCommand, "npm install -g tokscale")
        XCTAssertNil(binaryEN.technicalDetails)

        let binaryZH = ScanError.from(.binaryNotFound, chinese: true)
        XCTAssertEqual(binaryZH.title, "未找到 tokscale CLI")
        XCTAssertEqual(binaryZH.summary, "请先安装 tokscale，以便 ZMeter 扫描本地 Agent 会话。")
        XCTAssertEqual(binaryZH.remediationCommand, "npm install -g tokscale")

        let timeoutError = TokscaleError.timedOut(tool: "tokscale", seconds: 30, stderr: longStderr)
        XCTAssertNotEqual(
            timeoutError,
            TokscaleError.executionFailed(exitCode: -1, message: "tokscale timed out after 30s")
        )
        XCTAssertEqual(timeoutError.localizedDescription(chinese: false), "tokscale timed out after 30s")
        XCTAssertEqual(timeoutError.localizedDescription(chinese: true), "tokscale 扫描超时（30 秒）")

        let timeoutEN = ScanError.from(timeoutError, chinese: false)
        XCTAssertEqual(timeoutEN.kind, .timedOut(tool: "tokscale", seconds: 30))
        XCTAssertEqual(timeoutEN.title, "Usage scan timed out")
        XCTAssertEqual(timeoutEN.summary, "tokscale did not finish within 30 seconds.")
        XCTAssertNil(timeoutEN.remediationCommand)
        XCTAssertTrue(timeoutEN.technicalDetails?.contains(longStderr) == true)

        let timeoutZH = ScanError.from(timeoutError, chinese: true)
        XCTAssertEqual(timeoutZH.title, "用量扫描超时")
        XCTAssertEqual(timeoutZH.summary, "tokscale 在 30 秒内未完成扫描。")
        XCTAssertTrue(timeoutZH.technicalDetails?.contains(longStderr) == true)

        let execError = TokscaleError.executionFailed(exitCode: 1, message: longStderr)
        XCTAssertTrue(execError.localizedDescription(chinese: false).contains(longStderr))
        XCTAssertTrue(execError.localizedDescription(chinese: true).contains(longStderr))

        let execEN = ScanError.from(execError, chinese: false)
        XCTAssertEqual(execEN.kind, .executionFailed(exitCode: 1))
        XCTAssertEqual(execEN.title, "Usage scan failed")
        XCTAssertEqual(execEN.summary, "ZMeter could not read local agent sessions from tokscale.")
        XCTAssertTrue(execEN.technicalDetails?.hasPrefix("tokscale exited with code 1\n") == true)
        XCTAssertTrue(execEN.technicalDetails?.contains(longStderr) == true)

        let execZH = ScanError.from(execError, chinese: true)
        XCTAssertEqual(execZH.title, "用量扫描失败")
        XCTAssertEqual(execZH.summary, "ZMeter 无法从 tokscale 读取本地 Agent 会话。")

        let invalidEN = ScanError.from(.invalidOutput, chinese: false)
        XCTAssertEqual(invalidEN.kind, .invalidOutput)
        XCTAssertEqual(invalidEN.title, "Unexpected scan output")
        XCTAssertEqual(invalidEN.summary, "tokscale returned data that ZMeter could not parse.")

        let invalidZH = ScanError.from(.invalidOutput, chinese: true)
        XCTAssertEqual(invalidZH.title, "扫描返回格式异常")
        XCTAssertEqual(invalidZH.summary, "tokscale 返回了 ZMeter 无法解析的数据。")
    }

    @MainActor
    func testStoreErrorSynchronizationAndStatusTooltipSummary() {
        let store = Store()
        XCTAssertNil(store.lastError)
        XCTAssertNil(store.errorMessage)

        let binaryError = ScanError.from(.binaryNotFound, chinese: false)
        store.lastError = binaryError
        XCTAssertEqual(store.errorMessage, binaryError.summary)

        store.dismissError()
        XCTAssertNil(store.lastError)
        XCTAssertNil(store.errorMessage)

        store.errorMessage = "Custom failure summary"
        XCTAssertEqual(store.lastError?.summary, "Custom failure summary")
        XCTAssertEqual(store.lastError?.kind, .general)

        store.errorMessage = nil
        XCTAssertNil(store.lastError)

        let tooltipEN = AppDelegate.statusTooltip(
            snapshot: nil,
            installedInventory: nil,
            statusBarQuotas: [],
            activeQuotas: [],
            statusBarStyle: .rings,
            lastError: ScanError.from(.timedOut(tool: "tokscale", seconds: 30), chinese: false),
            errorMessage: nil,
            chinese: false
        )
        XCTAssertEqual(tooltipEN, "tokscale did not finish within 30 seconds.")

        let tooltipZH = AppDelegate.statusTooltip(
            snapshot: nil,
            installedInventory: nil,
            statusBarQuotas: [],
            activeQuotas: [],
            statusBarStyle: .rings,
            lastError: ScanError.from(.binaryNotFound, chinese: true),
            errorMessage: nil,
            chinese: true
        )
        XCTAssertEqual(tooltipZH, "请先安装 tokscale，以便 ZMeter 扫描本地 Agent 会话。")

        let tooltipFallback = AppDelegate.statusTooltip(
            snapshot: nil,
            installedInventory: nil,
            statusBarQuotas: [],
            activeQuotas: [],
            statusBarStyle: .rings,
            lastError: nil,
            errorMessage: nil,
            chinese: false
        )
        XCTAssertEqual(tooltipFallback, "Waiting for first refresh…")
    }

    @MainActor
    func testDashboardRecoveryCardIdleStateAndCachedBannerRenderCleanly() {
        let states: [(name: String, configure: (Store) -> Void)] = [
            ("binary-not-found", { store in
                store.snapshot = nil
                store.loading = false
                store.lastError = ScanError.from(.binaryNotFound, chinese: false)
            }),
            ("execution-failed-retrying", { store in
                store.snapshot = nil
                store.loading = true
                store.lastError = ScanError.from(
                    .executionFailed(exitCode: 1, message: "Error: failed to parse session log: unexpected EOF"),
                    chinese: false
                )
            }),
            ("idle-empty", { store in
                store.snapshot = nil
                store.loading = false
                store.lastError = nil
            }),
            ("cached-banner-error", { store in
                store.snapshot = SnapshotBuilder.build(
                    from: GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])
                )
                store.loading = false
                store.lastError = ScanError.from(
                    .timedOut(tool: "tokscale", seconds: 30, stderr: "partial stderr"),
                    chinese: false
                )
            })
        ]

        for (_, configure) in states {
            let store = Store()
            configure(store)
            for (scheme, appearanceName) in [
                (ColorScheme.dark, NSAppearance.Name.darkAqua),
                (ColorScheme.light, NSAppearance.Name.aqua)
            ] {
                let root = DashboardView(unclipped: true, isSnapshot: true)
                    .environmentObject(store)
                    .environment(\.colorScheme, scheme)
                let hosting = NSHostingView(rootView: root)
                hosting.appearance = NSAppearance(named: appearanceName)
                hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 600)
                hosting.layoutSubtreeIfNeeded()
                let fit = hosting.fittingSize
                XCTAssertEqual(ceil(fit.width), ZMetrics.popoverWidth, accuracy: 2.0)
                XCTAssertGreaterThan(fit.height, 100)
            }
        }
    }

    func testLiveTooltipExplainsNonClickableAndClickableStates() {
        let now = Date()
        let activeAgent = LiveAgent(
            id: "claude",
            hour: LiveAgent.HourStat(tokens: 12000, messages: 3),
            lastActivity: now,
            today: Bucket(tokens: 265_900),
            models: ["claude-sonnet-4"]
        )
        let idleAgent = LiveAgent(
            id: "zcode",
            hour: nil,
            lastActivity: now,
            today: Bucket(),
            models: []
        )

        let clickableEn = DashboardView.liveTooltip(
            activeAgent,
            todayTotal: 500_000,
            clickable: true,
            chinese: false,
            now: now
        )
        XCTAssertTrue(clickableEn.contains("Click to inspect in By Agent"))
        XCTAssertFalse(clickableEn.contains("No recorded usage in available periods"))

        let nonClickableEn = DashboardView.liveTooltip(
            idleAgent,
            todayTotal: 500_000,
            clickable: false,
            chinese: false,
            now: now
        )
        XCTAssertTrue(nonClickableEn.contains("No recorded usage in available periods"))
        XCTAssertFalse(nonClickableEn.contains("Click to inspect in By Agent"))

        let clickableZh = DashboardView.liveTooltip(
            activeAgent,
            todayTotal: 500_000,
            clickable: true,
            chinese: true,
            now: now
        )
        XCTAssertTrue(clickableZh.contains("点击在按 Agent 中查看"))

        let nonClickableZh = DashboardView.liveTooltip(
            idleAgent,
            todayTotal: 500_000,
            clickable: false,
            chinese: true,
            now: now
        )
        XCTAssertTrue(nonClickableZh.contains("可用周期内暂无用量记录"))
    }

    @MainActor
    func testSubscriptionLedgerWindowFitsFullYearWithoutHorizontalScrolling() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        let subs: [String: [AgentSubscription]] = [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-04-12"),
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2028-04-12")
            ]
        ]

        // 2026 has 53 weeks; 2028 (leap year starting Saturday) has 54 weeks.
        for year in [2026, 2028] {
            let model = SubscriptionLedgerBuilder.buildYear(year, from: subs, calendar: cal)
            XCTAssertGreaterThanOrEqual(model.weeks.count, 53)

            let grid = SubscriptionHeatmapGridView(
                model: model,
                scrollable: false,
                cellSize: SubscriptionLedgerWindowView.heatmapCellSize,
                cellSpacing: SubscriptionLedgerWindowView.heatmapCellSpacing
            )
            let hosting = NSHostingView(rootView: grid)
            hosting.layoutSubtreeIfNeeded()
            let fit = hosting.fittingSize
            // Must fit comfortably inside 720pt ledger window minus outer (32pt) and card (24pt) padding.
            XCTAssertLessThanOrEqual(fit.width, ZMetrics.ledgerWindowMinWidth - 56)
        }
    }

    @MainActor
    func testSubscriptionLedgerWindowControllerReusesWindowSafely() {
        let store = Store()
        let controller = SubscriptionLedgerWindowController(store: store)
        controller.show(year: 2026)

        guard let firstWindow = controller.window else {
            XCTFail("Expected ledger window to be created")
            return
        }
        XCTAssertFalse(firstWindow.isReleasedWhenClosed)
        XCTAssertGreaterThanOrEqual(firstWindow.minSize.width, ZMetrics.ledgerWindowMinWidth)

        controller.close()
        // Mutating Store after closing the window must not crash or leak.
        store.subscriptions = [
            "claude": [
                AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-04-12")
            ]
        ]

        controller.show(year: 2025)
        XCTAssertTrue(controller.window === firstWindow, "Ledger window should be reused across close/reopen")
        controller.close()
    }

    func testNewLedgerAndDockLocalizationKeys() {
        let keys = [
            "Open Ledger",
            "ZMeter · Subscription Ledger",
            "Export PNG",
            "Export CSV",
            "No recorded usage in available periods",
            "Open annual subscription ledger window"
        ]
        for key in keys {
            XCTAssertEqual(L(key, chinese: false), key)
            XCTAssertNotEqual(L(key, chinese: true), key, "Missing Chinese translation for \(key)")
        }
    }

    func testReportProjectionYearlyRunningRegularAndLeapYear() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        // Day 59 of regular 365-day year (Feb 28, 2025)
        let feb28Regular = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 2, day: 28, hour: 12)))
        let regular = try XCTUnwrap(ReportProjection.calculate(
            tokens: 590_000,
            key: "2025",
            at: feb28Regular,
            calendar: calendar
        ))
        XCTAssertFalse(regular.isMonth)
        XCTAssertEqual(regular.span, ReportPeriodSpan(elapsed: 59, total: 365))
        XCTAssertEqual(regular.projectedTotal, 3_650_000)
        XCTAssertEqual(regular.paceTokens, Int((590_000.0 / (59.0 / (365.0 / 12.0))).rounded()))
        XCTAssertTrue(regular.formattedLine(chinese: false).contains("/mo"))
        XCTAssertTrue(regular.formattedLine(chinese: false).contains("≈3.65M for the year")
            || regular.formattedLine(chinese: false).contains("≈\(Fmt.tokens(3_650_000)) for the year"))
        XCTAssertTrue(regular.formattedLine(chinese: true).contains("月均"))
        XCTAssertTrue(regular.formattedLine(chinese: true).contains("按当前节奏全年约 \(Fmt.tokens(3_650_000))"))

        // Day 59 of leap 366-day year (Feb 28, 2024)
        let feb28Leap = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 28, hour: 12)))
        let leap = try XCTUnwrap(ReportProjection.calculate(
            tokens: 590_000,
            key: "2024",
            at: feb28Leap,
            calendar: calendar
        ))
        XCTAssertEqual(leap.span, ReportPeriodSpan(elapsed: 59, total: 366))
        XCTAssertEqual(leap.projectedTotal, 3_660_000)
        XCTAssertEqual(leap.paceTokens, Int((590_000.0 / (59.0 / (366.0 / 12.0))).rounded()))
    }

    func testReportProjectionFinishedPeriodsOmitRunningSuffix() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12)))

        let finishedMonth = try XCTUnwrap(ReportProjection.calculate(
            tokens: 300_000,
            key: "2026-04",
            at: now,
            calendar: calendar
        ))
        XCTAssertTrue(finishedMonth.isMonth)
        XCTAssertEqual(finishedMonth.span, ReportPeriodSpan(elapsed: 30, total: 30))
        XCTAssertEqual(finishedMonth.paceTokens, 10000)
        XCTAssertNil(finishedMonth.projectedTotal)
        XCTAssertEqual(finishedMonth.formattedLine(chinese: false), "\(Fmt.tokens(10000))/day")
        XCTAssertEqual(finishedMonth.formattedLine(chinese: true), "日均 \(Fmt.tokens(10000))")

        let finishedYear = try XCTUnwrap(ReportProjection.calculate(
            tokens: 1_200_000,
            key: "2025",
            at: now,
            calendar: calendar
        ))
        XCTAssertFalse(finishedYear.isMonth)
        XCTAssertEqual(finishedYear.span, ReportPeriodSpan(elapsed: 365, total: 365))
        XCTAssertEqual(finishedYear.paceTokens, 100_000)
        XCTAssertNil(finishedYear.projectedTotal)
        XCTAssertEqual(finishedYear.formattedLine(chinese: false), "\(Fmt.tokens(100_000))/mo")
        XCTAssertEqual(finishedYear.formattedLine(chinese: true), "月均 \(Fmt.tokens(100_000))")

        XCTAssertNil(ReportProjection.calculate(tokens: 0, key: "2025", at: now, calendar: calendar))
    }

    @MainActor
    func testReportCSVSummaryAndPerAgentIncludeCacheWriteAndReasoningInBothLocales() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12)))

        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 500),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-05",
                    totals: GraphJSON.Totals(tokens: 500, messages: 4),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 50, output: 60, cacheRead: 70, cacheWrite: 25, reasoning: 45
                            )
                        ),
                        GraphJSON.ClientRow(
                            client: "codex",
                            modelId: "gpt-5",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 80, output: 40, cacheRead: 50, cacheWrite: 15, reasoning: 65
                            )
                        )
                    ]
                )
            ]
        )

        let snapshot = SnapshotBuilder.build(from: base, now: now, calendar: calendar)
        let month = try XCTUnwrap(snapshot.months.first)
        let year = try XCTUnwrap(snapshot.years.first)
        XCTAssertEqual(month.cacheWrite, 40)
        XCTAssertEqual(month.reasoning, 110)
        XCTAssertEqual(year.cacheWrite, 40)
        XCTAssertEqual(year.reasoning, 110)

        let enMonthCSV = String(
            decoding: ReportExporter.csvData(
                for: snapshot.months,
                generatedAt: now,
                calendar: calendar,
                chinese: false
            ),
            as: UTF8.self
        )
        XCTAssertTrue(enMonthCSV.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(enMonthCSV.contains("\r\n"))
        XCTAssertTrue(enMonthCSV
            .contains("Month,Total tokens,Input,Output,Cache read,Cache write,Reasoning,Messages,Active days"))
        XCTAssertTrue(enMonthCSV.contains("2026-12,500,130,100,120,40,110,4,1"))
        XCTAssertTrue(enMonthCSV
            .contains("Month,Agent,Total tokens,Input,Output,Cache read,Cache write,Reasoning,Messages,Active days"))
        XCTAssertTrue(enMonthCSV.contains("2026-12,Claude Code,250,50,60,70,25,45,,1"))
        XCTAssertTrue(enMonthCSV.contains("2026-12,Codex,250,80,40,50,15,65,,1"))

        let zhMonthCSV = String(
            decoding: ReportExporter.csvData(for: snapshot.months, generatedAt: now, calendar: calendar, chinese: true),
            as: UTF8.self
        )
        XCTAssertTrue(zhMonthCSV.contains("月份,总Token,输入,输出,缓存读,缓存写,推理,调用次数,活跃天数"))
        XCTAssertTrue(zhMonthCSV.contains("月份,Agent,总Token,输入,输出,缓存读,缓存写,推理,调用次数,活跃天数"))

        let enYearCSV = String(
            decoding: ReportExporter.yearCSVData(
                for: snapshot.years,
                generatedAt: now,
                calendar: calendar,
                chinese: false
            ),
            as: UTF8.self
        )
        XCTAssertTrue(enYearCSV
            .contains(
                "YEARLY TOTALS\r\nYear,Total tokens,Input,Output,Cache read,Cache write,Reasoning,Messages,Active days"
            ))
        XCTAssertTrue(enYearCSV.contains("2026,500,130,100,120,40,110,4,1"))

        let zhYearCSV = String(
            decoding: ReportExporter.yearCSVData(
                for: snapshot.years,
                generatedAt: now,
                calendar: calendar,
                chinese: true
            ),
            as: UTF8.self
        )
        XCTAssertTrue(zhYearCSV.contains("年度汇总\r\n年份,总Token,输入,输出,缓存读,缓存写,推理,调用次数,活跃天数"))
    }

    @MainActor
    func testReportCSVAndCardShareZeroUsageSubscribedAgentsAndHistoricalFilter() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12)))

        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 200),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-10-15",
                    totals: GraphJSON.Totals(tokens: 100, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 60, output: 40, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        )
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-05",
                    totals: GraphJSON.Totals(tokens: 100, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 60, output: 40, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )

        let snapshot = SnapshotBuilder.build(from: base, now: now, calendar: calendar)
        let decReport = try XCTUnwrap(snapshot.months.first { $0.key == "2026-12" })
        let octReport = try XCTUnwrap(snapshot.months.first { $0.key == "2026-10" })

        let subs: [String: [AgentSubscription]] = [
            "claude": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly)],
            "cursor": [AgentSubscription(amount: 140, currency: .cny, cycle: .monthly)],
            "codex": [AgentSubscription(amount: 30, currency: .usd, cycle: .monthly, startDate: "2026-10-01")]
        ]

        // Running month (2026-12): undated zero-usage "cursor" appears in card rows and CSV;
        // "codex" (dated Oct 2026 monthly) does not fall in Dec 2026.
        let decFiltered = ReportSubscriptionScope.filteredSubscriptions(
            for: decReport,
            from: subs,
            at: now,
            calendar: calendar
        )
        let decRows = ReportSubscriptionScope.agentRows(for: decReport, filteredSubscriptions: decFiltered)
        XCTAssertEqual(decRows.active.map(\.id), ["claude"])
        XCTAssertEqual(decRows.extraSubscribed.map(\.id), ["cursor"])
        XCTAssertNil(decFiltered["codex"])

        // Finished historical month (2026-10): undated zero-usage "cursor" stays excluded,
        // while dated "codex" (startDate 2026-10-01) is included.
        let octFiltered = ReportSubscriptionScope.filteredSubscriptions(
            for: octReport,
            from: subs,
            at: now,
            calendar: calendar
        )
        let octRows = ReportSubscriptionScope.agentRows(for: octReport, filteredSubscriptions: octFiltered)
        XCTAssertNil(octFiltered["cursor"])
        XCTAssertEqual(octRows.extraSubscribed.map(\.id), ["codex"])

        let csv = String(
            decoding: ReportExporter.csvData(
                for: snapshot.months,
                subscriptions: subs,
                generatedAt: now,
                calendar: calendar,
                chinese: false
            ),
            as: UTF8.self
        )
        let lines = csv.components(separatedBy: "\r\n")
        let cursorSummary = SubscriptionFmt.combinedSummary(subs["cursor"] ?? [])
        let codexSummary = SubscriptionFmt.combinedSummary(subs["codex"] ?? [])

        XCTAssertTrue(lines
            .contains("2026-12,\(AgentStyle.displayName(for: "cursor")),0,0,0,0,0,0,,0,\(cursorSummary)"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("2026-12,\(AgentStyle.displayName(for: "codex")),") })
        XCTAssertTrue(lines.contains("2026-10,\(AgentStyle.displayName(for: "codex")),0,0,0,0,0,0,,0,\(codexSummary)"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("2026-10,\(AgentStyle.displayName(for: "cursor")),") })
    }

    func testReportExporterCSVRowEscapesCarriageReturn() {
        let row = CSVEncoding.row(["plain", "a\rb", "c\r\nd", "e,f", "g\"h"])
        XCTAssertEqual(row, "plain,\"a\rb\",\"c\r\nd\",\"e,f\",\"g\"\"h\"")
    }

    @MainActor
    func testSaveImageReportsLocalizedErrorOnRenderAndEncodingFailure() {
        let dummyURL = URL(filePath: "/tmp/zmeter-test-output.png")

        var capturedRenderError: Error?
        let renderResult = ExportPipeline.saveImage(
            chooseURL: { dummyURL },
            renderPNG: { .failure(.imageRenderFailed) },
            onError: { capturedRenderError = $0 }
        )
        XCTAssertNil(renderResult)
        XCTAssertEqual(capturedRenderError as? ReportExportError, .imageRenderFailed)
        XCTAssertFalse(ReportExportError.imageRenderFailed.localizedDescription(chinese: false).isEmpty)
        XCTAssertFalse(ReportExportError.imageRenderFailed.localizedDescription(chinese: true).isEmpty)
        XCTAssertFalse((capturedRenderError?.localizedDescription ?? "").isEmpty)

        var capturedEncodeError: Error?
        let encodeResult = ExportPipeline.saveImage(
            chooseURL: { dummyURL },
            renderPNG: { .failure(.pngEncodingFailed) },
            onError: { capturedEncodeError = $0 }
        )
        XCTAssertNil(encodeResult)
        XCTAssertEqual(capturedEncodeError as? ReportExportError, .pngEncodingFailed)
        XCTAssertFalse(ReportExportError.pngEncodingFailed.localizedDescription(chinese: false).isEmpty)
        XCTAssertFalse(ReportExportError.pngEncodingFailed.localizedDescription(chinese: true).isEmpty)

        XCTAssertEqual(L("Tokens", chinese: false), "Tokens")
        XCTAssertEqual(L("Tokens", chinese: true), "Token")
    }

    func testJSONLStreamThrowsOnMissingAndUnreadableFiles() throws {
        let dir = try makeTempDir()
        let missing = dir.appending(component: "does-not-exist.jsonl")

        XCTAssertThrowsError(try JSONLStream.forEachLine(in: missing) { _ in true })
        XCTAssertThrowsError(try JSONLStream.forEachLineReversed(in: missing) { _ in false })

        // Passing a directory URL triggers a read/seek failure on both forward and reverse streams
        XCTAssertThrowsError(try JSONLStream.forEachLine(in: dir) { _ in true })
        XCTAssertThrowsError(try JSONLStream.forEachLineReversed(in: dir) { _ in false })

        let unreadable = dir.appending(component: "unreadable.jsonl")
        try "{\"ok\":true}\n".write(to: unreadable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: unreadable.path(percentEncoded: false)
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644],
                ofItemAtPath: unreadable.path(percentEncoded: false)
            )
        }
        XCTAssertThrowsError(try JSONLStream.forEachLine(in: unreadable) { _ in true })
        XCTAssertThrowsError(try JSONLStream.forEachLineReversed(in: unreadable) { _ in false })
    }

    func testAutoClawReaderSkipsCacheOnReadErrorAndSelfHealsShortOffset() throws {
        let root = try makeTempDir()
        let runDir = root.appending(path: "acc1/runtime/traces/run1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        let transcript = runDir.appending(component: "transcript-1.jsonl")
        let transcriptPath = transcript.path(percentEncoded: false)

        let now = Date()
        let dayKey = localDayString(for: now)
        let line1 = """
        {"entryType":"assistant","committedAt":"\(utcISOString(for: now))","payload":{"data":{"model":{"model":"zai_auto"},"usage":{"input":10,"output":20,"cacheRead":30,"cacheWrite":40}}}}
        """
        try (line1 + "\n").write(to: transcript, atomically: true, encoding: .utf8)

        // Unreadable file must not poison cache under current mtime/size
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: transcriptPath)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: transcriptPath) }
        let reader = AutoClawReader(traceRoots: [root], cacheName: nil)
        let failed = reader.summarySync()
        XCTAssertTrue(failed.daily.isEmpty)

        // Restoring readability without changing mtime/size must retry and parse cleanly
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: transcriptPath)
        let recovered = reader.summarySync()
        XCTAssertEqual(recovered.daily[dayKey]?["zai_auto"]?.tokens, 100)
        XCTAssertEqual(recovered.daily[dayKey]?["zai_auto"]?.messages, 1)

        // Previously poisoned disk cache with matching mtime/size but offset < size must self-heal
        let cacheName = "test-autoclaw-heal-\(UUID().uuidString).json"
        let cacheURL = ReaderDiskCache.cacheDir.appending(component: cacheName)
        addTeardownBlock { ReaderDiskCache.removePartitioned(name: cacheName) }

        let values = try transcript.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtimeSec = (values.contentModificationDate ?? .distantPast).timeIntervalSince1970
        let size = values.fileSize ?? 0
        let poisoned: [String: Any] = [
            transcriptPath: [
                "mtime": mtimeSec,
                "size": size,
                "offset": 0,
                "daily": [String: Any](),
                "hourTokens": 0,
                "hourMessages": 0,
                "hourStamp": ""
            ]
        ]
        try FileManager.default.createDirectory(at: ReaderDiskCache.cacheDir, withIntermediateDirectories: true)
        let poisonedData = try JSONSerialization.data(withJSONObject: poisoned)
        try poisonedData.write(to: cacheURL, options: .atomic)

        let healingReader = AutoClawReader(traceRoots: [root], cacheName: cacheName)
        let healed = healingReader.summarySync()
        XCTAssertEqual(healed.daily[dayKey]?["zai_auto"]?.tokens, 100)
        XCTAssertEqual(healed.daily[dayKey]?["zai_auto"]?.messages, 1)
    }

    func testAntigravityReaderSkipsCacheOnReadErrorAndSelfHealsShortOffset() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        let sessDir = brain.appending(path: "sess-a/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessDir, withIntermediateDirectories: true)
        let transcript = sessDir.appending(component: "transcript.jsonl")

        let now = Date()
        let dayKey = localDayString(for: now)
        let line1 = """
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(utcISOString(for: now))","model":"gemini-4-hydrogen-xhigh","input_tokens":100,"cache_read_tokens":200,"output_tokens":50}
        """
        try (line1 + "\n").write(to: transcript, atomically: true, encoding: .utf8)

        // Unreadable transcript must not poison cache under current mtime/size
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: transcript.path(percentEncoded: false)
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644],
                ofItemAtPath: transcript.path(percentEncoded: false)
            )
        }
        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: root.appending(component: "missing-manifest.json"),
            summariesDBURL: root.appending(component: "missing.db"),
            cacheName: nil
        )
        let failed = reader.summarySync()
        XCTAssertNil(failed.daily[dayKey])

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: transcript.path(percentEncoded: false)
        )
        let recovered = reader.summarySync()
        XCTAssertEqual(recovered.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 350)
        XCTAssertEqual(recovered.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.messages, 1)

        // Previously poisoned disk cache with matching mtime/size but offset < size must self-heal
        let cacheName = "test-antigravity-heal-\(UUID().uuidString).json"
        let cacheURL = ReaderDiskCache.cacheDir.appending(component: cacheName)
        addTeardownBlock { ReaderDiskCache.removePartitioned(name: cacheName) }

        let values = try transcript.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let mtimeSec = (values.contentModificationDate ?? .distantPast).timeIntervalSince1970
        let size = values.fileSize ?? 0
        let poisoned: [String: Any] = [
            "sess-a": [
                "mtime": mtimeSec,
                "size": size,
                "offset": 0,
                "daily": [String: Any](),
                "hourTokens": 0,
                "hourMessages": 0,
                "hourStamp": ""
            ]
        ]
        try FileManager.default.createDirectory(at: ReaderDiskCache.cacheDir, withIntermediateDirectories: true)
        let poisonedData = try JSONSerialization.data(withJSONObject: poisoned)
        try poisonedData.write(to: cacheURL, options: .atomic)

        let healingReader = AntigravityReader(
            brainRoot: brain,
            manifestURL: root.appending(component: "missing-manifest.json"),
            summariesDBURL: root.appending(component: "missing.db"),
            cacheName: cacheName
        )
        let healed = healingReader.summarySync()
        XCTAssertEqual(healed.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 350)
        XCTAssertEqual(healed.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.messages, 1)
    }

    func testOmpReaderDoesNotPoisonCacheOnReverseReadError() throws {
        let root = try makeTempDir()
        let sessionFile = root.appending(component: "session-1.jsonl")
        let now = Date()
        let line1 = """
        {"timestamp":"\(utcISOString(for: now.addingTimeInterval(-60)))","message":{"model":"claude-opus-5","usage":{"input":10,"output":20}}}
        """
        try (line1 + "\n").write(to: sessionFile, atomically: true, encoding: .utf8)

        // Unreadable file must not store nil under (mtime, size)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: sessionFile.path(percentEncoded: false)
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644],
                ofItemAtPath: sessionFile.path(percentEncoded: false)
            )
        }
        let reader = OmpReader(sessionRoot: root)
        XCTAssertTrue(reader.summarySync().liveModels.isEmpty)

        // Restoring readability without changing mtime/size must retry and resolve the model
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: sessionFile.path(percentEncoded: false)
        )
        XCTAssertEqual(reader.summarySync().liveModels, ["claude-opus-5"])

        // Transient read failure after file grows must preserve previous cached model
        let line2 = """
        {"timestamp":"\(utcISOString(for: now))","message":{"model":"gemini-4-neon","usage":{"input":5,"output":15}}}
        """
        let fh = try FileHandle(forUpdating: sessionFile)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data((line2 + "\n").utf8))
        try fh.close()

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: sessionFile.path(percentEncoded: false)
        )
        XCTAssertEqual(reader.summarySync().liveModels, ["claude-opus-5"])

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: sessionFile.path(percentEncoded: false)
        )
        XCTAssertEqual(reader.summarySync().liveModels, ["gemini-4-neon"])
    }

    func testReadOnlySQLiteIdleQueriesCreateZeroCopies() throws {
        let dir = try makeTempDir()
        var copyPrefixes: [String] = []
        ReadOnlySQLite.onCopyAttempt = { copyPrefixes.append($0) }
        defer { ReadOnlySQLite.onCopyAttempt = nil }

        // 1. Idle Antigravity conversation_summaries.db (no running rows)
        let agyDBURL = dir.appending(component: "conversation_summaries.db")
        var agyDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(agyDBURL.path(percentEncoded: false), &agyDB), SQLITE_OK)
        defer { sqlite3_close(agyDB) }
        XCTAssertEqual(
            sqlite3_exec(
                agyDB,
                """
                CREATE TABLE conversation_summaries (status TEXT, not_fully_idle INTEGER, last_modified_time TEXT);
                INSERT INTO conversation_summaries VALUES ('CASCADE_RUN_STATUS_IDLE', 0, datetime('now'));
                """,
                nil, nil, nil
            ),
            SQLITE_OK
        )

        let emptyBrain = dir.appending(component: "brain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: emptyBrain, withIntermediateDirectories: true)
        let agySummary = AntigravityReader(
            brainRoot: emptyBrain,
            manifestURL: dir.appending(component: "missing-manifest.json"),
            summariesDBURL: agyDBURL,
            cacheName: nil
        ).summarySync()
        XCTAssertNil(agySummary.lastWrite)
        XCTAssertTrue(copyPrefixes.isEmpty)

        // 2. Empty OpenChamber session_v2 table
        let ocDBURL = dir.appending(component: "opencode.db")
        var ocDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(ocDBURL.path(percentEncoded: false), &ocDB), SQLITE_OK)
        defer { sqlite3_close(ocDB) }
        XCTAssertEqual(
            sqlite3_exec(ocDB, "CREATE TABLE session_v2 (model TEXT, time_updated INTEGER);", nil, nil, nil),
            SQLITE_OK
        )

        let ocSummary = OpenChamberReader(dbURL: ocDBURL).summarySync()
        XCTAssertTrue(ocSummary.hosted.isEmpty)
        XCTAssertTrue(copyPrefixes.isEmpty)

        // 3. Direct exists() returns false on zero rows and throws on query error
        var directAttempts = 0
        let idleExists = try ReadOnlySQLite
            .withDatabase(at: agyDBURL.path(percentEncoded: false), tempPrefix: "test-idle-exists") { db -> Bool in
                directAttempts += 1
                return try db.exists("SELECT 1 FROM conversation_summaries WHERE not_fully_idle = 1 LIMIT 1")
            }
        XCTAssertFalse(idleExists)
        XCTAssertEqual(directAttempts, 1)
        XCTAssertTrue(copyPrefixes.isEmpty)

        var errorAttempts = 0
        XCTAssertThrowsError(
            try ReadOnlySQLite
                .withDatabase(at: agyDBURL.path(percentEncoded: false), tempPrefix: "test-bad-sql") { db in
                    errorAttempts += 1
                    return try db.exists("SELECT 1 FROM missing_table LIMIT 1")
                }
        )
        XCTAssertEqual(errorAttempts, 1)
        XCTAssertTrue(copyPrefixes.isEmpty)
    }

    func testAntigravityReaderPreservesCacheOnTransientBrainRootAndManifestErrors() throws {
        let root = try makeTempDir()
        let brain = root.appending(component: "brain", directoryHint: .isDirectory)
        let manifestURL = root.appending(component: "manifest.json")
        let cacheName = "test-antigravity-transient-\(UUID().uuidString).json"
        let hotCacheURL = ReaderDiskCache.hotURL(for: cacheName)
        addTeardownBlock { ReaderDiskCache.removePartitioned(name: cacheName) }

        let now = Date()
        let t1 = now.addingTimeInterval(-120)
        let dayKey = localDayString(for: t1)

        // Session A: uncached in manifest -> should be counted
        let sessADir = brain.appending(path: "sess-a/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessADir, withIntermediateDirectories: true)
        let sessAFile = sessADir.appending(component: "transcript.jsonl")
        let lineA = """
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(utcISOString(for: t1))","model":"gemini-4-hydrogen-xhigh","input_tokens":100,"cache_read_tokens":50,"output_tokens":50}
        """
        try (lineA + "\n").write(to: sessAFile, atomically: true, encoding: .utf8)

        // Session B: fully covered by manifest watermark -> must NOT be counted
        let sessBDir = brain.appending(path: "sess-b/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sessBDir, withIntermediateDirectories: true)
        let sessBFile = sessBDir.appending(component: "transcript.jsonl")
        let lineB = """
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"\(utcISOString(for: t1))","model":"gemini-4-neon-high","input_tokens":900,"cache_read_tokens":0,"output_tokens":100}
        """
        try (lineB + "\n").write(to: sessBFile, atomically: true, encoding: .utf8)

        let futureMs = Int64(now.addingTimeInterval(600).timeIntervalSince1970 * 1000)
        try #"{"version":1,"sessions":[{"sessionId":"sess-b","lastModifiedMs":\#(futureMs)}]}"#
            .write(to: manifestURL, atomically: true, encoding: .utf8)

        let reader = AntigravityReader(
            brainRoot: brain,
            manifestURL: manifestURL,
            summariesDBURL: root.appending(component: "missing.db"),
            cacheName: cacheName
        )

        let initial = reader.summarySync()
        XCTAssertEqual(initial.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 200)
        XCTAssertNil(initial.daily[dayKey]?["gemini-4-neon-high"])

        // Corrupt manifest.json: reader with prior manifestCache must reuse cached watermarks
        try "{malformed-json".write(to: manifestURL, atomically: true, encoding: .utf8)
        let afterBadManifest = reader.summarySync()
        XCTAssertEqual(afterBadManifest.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 200)
        XCTAssertNil(afterBadManifest.daily[dayKey]?["gemini-4-neon-high"])

        // Cold reader with no prior manifestCache while manifest.json exists and is malformed
        // must preserve its disk cache instead of counting unwatermarked Session B history
        let coldReader = AntigravityReader(
            brainRoot: brain,
            manifestURL: manifestURL,
            summariesDBURL: root.appending(component: "missing.db"),
            cacheName: cacheName
        )
        let coldSummary = coldReader.summarySync()
        XCTAssertEqual(coldSummary.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 200)
        XCTAssertNil(coldSummary.daily[dayKey]?["gemini-4-neon-high"])

        // Transient brainRoot listing error must preserve memory & disk cache
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: brain.path(percentEncoded: false)
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: brain.path(percentEncoded: false)
            )
        }
        let duringDirError = reader.summarySync()
        XCTAssertEqual(duringDirError.daily[dayKey]?["gemini-4-hydrogen-xhigh"]?.tokens, 200)

        let savedDiskData = try Data(contentsOf: hotCacheURL)
        XCTAssertTrue(String(decoding: savedDiskData, as: UTF8.self).contains("sess-a"))

        // Removing brainRoot completely must clear memory and disk cache
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: brain.path(percentEncoded: false)
        )
        try FileManager.default.removeItem(at: brain)
        let afterDelete = reader.summarySync()
        XCTAssertTrue(afterDelete.daily.isEmpty)
    }

    func testT3ReaderPreservesDailyCacheWhenWithDatabaseFails() throws {
        let dir = try makeTempDir()
        let dbURL = dir.appending(component: "statev2.sqlite")
        let cacheName = "test-t3-fallback-\(UUID().uuidString).json"
        addTeardownBlock { ReaderDiskCache.removePartitioned(name: cacheName) }

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path(percentEncoded: false), &db), SQLITE_OK)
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
        let recentStamp = utcISOString(for: now.addingTimeInterval(-30))
        let dayKey = localDayString(for: now)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func exec(_ sql: String, _ params: [String]) {
            var stmt: OpaquePointer?
            XCTAssertEqual(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), SQLITE_OK)
            defer { sqlite3_finalize(stmt) }
            for (i, val) in params.enumerated() {
                sqlite3_bind_text(stmt, Int32(i + 1), val, -1, transient)
            }
            XCTAssertEqual(sqlite3_step(stmt), SQLITE_DONE)
        }

        exec(
            "INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?, ?, ?, ?)",
            ["ps-agy", "antigravity", recentStamp, #"{"model":"gemini-4-neon-high"}"#]
        )
        exec(
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)",
            ["pt-agy", "ps-agy", "antigravity"]
        )
        exec(
            "INSERT INTO orchestration_v2_projection_provider_turns VALUES (?, ?, ?, ?)",
            [
                "pt-agy",
                recentStamp,
                recentStamp,
                #"{"turnTokenUsage":{"inputTokens":500,"outputTokens":100,"cachedInputTokens":200,"cacheCreationTokens":0,"reasoningTokens":0}}"#
            ]
        )
        sqlite3_close(db)

        let reader = T3Reader(dbURL: dbURL, cacheName: cacheName)
        let first = reader.summarySync()
        XCTAssertEqual(first.daily[dayKey]?["gemini-4-neon-high"]?.tokens, 600)

        // Corrupt the existing database file so ReadOnlySQLite.withDatabase fails on both direct and copy attempts
        try Data("not a valid sqlite database".utf8).write(to: dbURL, options: .atomic)

        let fallback = reader.summarySync()
        XCTAssertTrue(fallback.hosted.isEmpty)
        XCTAssertEqual(fallback.daily[dayKey]?["gemini-4-neon-high"]?.tokens, 600)
    }

    #if DEBUG
        private func makeMinimalDebugExportSnapshot() -> UsageSnapshot {
            let base = GraphJSON(
                summary: GraphJSON.Summary(totalTokens: 150),
                contributions: [
                    GraphJSON.Contribution(
                        date: "2026-12-01",
                        totals: GraphJSON.Totals(tokens: 150, messages: 1),
                        clients: [
                            GraphJSON.ClientRow(
                                client: "claude",
                                modelId: "claude-opus-4-6",
                                tokens: GraphJSON.TokenBreakdown(
                                    input: 100, output: 50, cacheRead: 0, cacheWrite: 0, reasoning: 0
                                )
                            )
                        ]
                    )
                ]
            )
            return SnapshotBuilder.build(from: base)
        }

        @MainActor
        func testDebugExportWritesToPrivateUniqueTempDirectory() throws {
            let snapshot = makeMinimalDebugExportSnapshot()
            let firstDir = try XCTUnwrap(
                ReportExporter.writeDebugExport(
                    snapshot: snapshot,
                    renderMonthPNG: { _ in Data("month-png".utf8) },
                    renderYearPNG: { _ in Data("year-png".utf8) }
                )
            )
            let secondDir = try XCTUnwrap(
                ReportExporter.writeDebugExport(
                    snapshot: snapshot,
                    renderMonthPNG: { _ in Data("month-png".utf8) },
                    renderYearPNG: { _ in Data("year-png".utf8) }
                )
            )
            addTeardownBlock {
                try? FileManager.default.removeItem(at: firstDir)
                try? FileManager.default.removeItem(at: secondDir)
            }

            XCTAssertNotEqual(firstDir, secondDir)
            let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path(percentEncoded: false)
            XCTAssertTrue(firstDir.standardizedFileURL.path(percentEncoded: false).hasPrefix(tempRoot))
            XCTAssertTrue(firstDir.lastPathComponent.hasPrefix("zmeter-export-"))

            let attrs = try FileManager.default.attributesOfItem(atPath: firstDir.path(percentEncoded: false))
            let perms = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber)
            XCTAssertEqual(perms.intValue & 0o777, 0o700)

            XCTAssertEqual(
                try Data(contentsOf: firstDir.appending(component: "ZMeter-2026-12.png")),
                Data("month-png".utf8)
            )
            XCTAssertEqual(
                try Data(contentsOf: firstDir.appending(component: "ZMeter-2026.png")),
                Data("year-png".utf8)
            )
            XCTAssertFalse(try Data(contentsOf: firstDir.appending(component: "ZMeter-monthly.csv")).isEmpty)
            XCTAssertFalse(try Data(contentsOf: firstDir.appending(component: "ZMeter-yearly.csv")).isEmpty)
        }

        @MainActor
        func testDebugExportReplacesSymlinkAtomicallyWithoutModifyingTarget() throws {
            let root = try makeTempDir()
            let exportDir = root.appending(component: "export", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: exportDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let sentinel = Data("do-not-overwrite".utf8)
            let victimURL = root.appending(component: "victim.txt")
            try sentinel.write(to: victimURL)

            let csvLink = exportDir.appending(component: "ZMeter-monthly.csv")
            let pngLink = exportDir.appending(component: "ZMeter-2026-12.png")
            try FileManager.default.createSymbolicLink(at: csvLink, withDestinationURL: victimURL)
            try FileManager.default.createSymbolicLink(at: pngLink, withDestinationURL: victimURL)

            let snapshot = makeMinimalDebugExportSnapshot()
            let resultDir = ReportExporter.writeDebugExport(
                snapshot: snapshot,
                directory: exportDir,
                renderMonthPNG: { _ in Data("fresh-png".utf8) },
                renderYearPNG: { _ in Data("year-png".utf8) }
            )
            XCTAssertEqual(resultDir, exportDir)
            XCTAssertEqual(try Data(contentsOf: victimURL), sentinel)

            let csvAttrs = try FileManager.default.attributesOfItem(atPath: csvLink.path(percentEncoded: false))
            let pngAttrs = try FileManager.default.attributesOfItem(atPath: pngLink.path(percentEncoded: false))
            XCTAssertEqual(csvAttrs[.type] as? FileAttributeType, .typeRegular)
            XCTAssertEqual(pngAttrs[.type] as? FileAttributeType, .typeRegular)
            XCTAssertEqual(try Data(contentsOf: pngLink), Data("fresh-png".utf8))

            // Passing a regular file as directory fails cleanly without crashing
            let failedDir = ReportExporter.writeDebugExport(
                snapshot: snapshot,
                directory: victimURL,
                renderMonthPNG: { _ in Data("fresh-png".utf8) },
                renderYearPNG: { _ in Data("year-png".utf8) }
            )
            XCTAssertNil(failedDir)
        }
    #endif

    func testCSVEncodingNeutralizesFormulaTriggersAndPreservesStrictNumbers() {
        let triggers = CSVEncoding.row([
            "=1+1",
            "+1+1",
            "-1+1",
            "@SUM(1,1)",
            "\t=1+1",
            "\r=1+1",
            "\r",
            "  =1+1",
            "\n+1",
            " \tfoo",
            "a\rb"
        ])
        XCTAssertEqual(
            triggers,
            "'=1+1,'+1+1,'-1+1,\"'@SUM(1,1)\",'\t=1+1,\"'\r=1+1\",\"'\r\",'  =1+1,\"'\n+1\",' \tfoo,\"a\rb\""
        )

        let typedRow = CSVEncoding.row([
            .text("=1+1"),
            .numeric("0"),
            .numeric("140"),
            .numeric("-60"),
            .numeric("-249.1"),
            .numeric("-1+1"),
            .numeric("+10"),
            .numeric("=1"),
            .numeric(""),
            .numeric("12.")
        ])
        XCTAssertEqual(typedRow, "'=1+1,0,140,-60,-249.1,'-1+1,'+10,'=1,,12.")

        XCTAssertEqual(
            CSVEncoding.row(["=1+1", "\rfoo"]),
            "'=1+1,\"'\rfoo\""
        )
        XCTAssertEqual(
            CSVEncoding.row([.text("@SUM(1,1)"), .numeric("-60")]),
            "\"'@SUM(1,1)\",-60"
        )
    }

    @MainActor
    func testReportExporterCSVNeutralizesFormulaPayloadsAndQuotesCR() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12)))
        let tokens = GraphJSON.TokenBreakdown(input: 60, output: 40, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        let pairs: [(String, String)] = [
            ("=1+1", "vendor/=1+1"), ("+1+1", "+1+1"), ("-1+1", "-1+1"),
            ("@SUM(1,1)", "@SUM(1,1)"), ("\t=1+1", "\t=1+1"), ("\r=1+1", "bare\rmodel")
        ]
        let base = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 600),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-15",
                    totals: GraphJSON.Totals(tokens: 600, messages: 6),
                    clients: pairs.map { GraphJSON.ClientRow(client: $0.0, modelId: $0.1, tokens: tokens) }
                )
            ]
        )
        let snapshot = SnapshotBuilder.build(from: base, now: now, calendar: calendar)
        let subs: [String: [AgentSubscription]] = [
            "=1+1": [AgentSubscription(amount: -150, currency: .cny, cycle: .monthly)]
        ]

        let monthData = ReportExporter.csvData(
            for: snapshot.months, subscriptions: subs, generatedAt: now, calendar: calendar, chinese: false
        )
        XCTAssertTrue(monthData.starts(with: [0xEF, 0xBB, 0xBF]))
        let monthCSV = try XCTUnwrap(String(bytes: monthData, encoding: .utf8))
        for expected in [
            "2026-12,'=1+1,'=1+1,60,40,0,0,0,100",
            "2026-12,'+1+1,'+1+1,60,40,0,0,0,100",
            "2026-12,'-1+1,'-1+1,60,40,0,0,0,100",
            "2026-12,\"'@SUM(1,1)\",\"'@sum(1,1)\",60,40,0,0,0,100",
            "2026-12,'\t=1+1,'=1+1,60,40,0,0,0,100",
            "2026-12,\"'\r=1+1\",\"bare\rmodel\",60,40,0,0,0,100",
            ",'-¥150\(BillingCycle.monthly.shortUnit)"
        ] {
            XCTAssertTrue(monthCSV.contains(expected), "Missing \(expected)")
        }
        XCTAssertFalse(monthCSV.contains("2026-12,=1+1,"))
        XCTAssertFalse(monthCSV.contains("2026-12,+1+1,"))
        XCTAssertFalse(monthCSV.contains("2026-12,-1+1,"))

        let yearData = ReportExporter.yearCSVData(
            for: snapshot.years, subscriptions: subs, generatedAt: now, calendar: calendar, chinese: false
        )
        XCTAssertTrue(yearData.starts(with: [0xEF, 0xBB, 0xBF]))
        let yearCSV = try XCTUnwrap(String(bytes: yearData, encoding: .utf8))
        XCTAssertTrue(yearCSV.contains("2026,'=1+1,'=1+1,60,40,0,0,0,100"))
        XCTAssertTrue(yearCSV.contains("2026,\"'@SUM(1,1)\",\"'@sum(1,1)\",60,40,0,0,0,100"))
        XCTAssertTrue(yearCSV.contains("2026,\"'\r=1+1\",\"bare\rmodel\",60,40,0,0,0,100"))
    }

    @MainActor
    func testSubscriptionLedgerExporterCSVNeutralizesFormulasAndKeepsSignedNumbers() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        cal.firstWeekday = 2

        let subs: [String: [AgentSubscription]] = [
            "=1+1": [
                AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-12-01"),
                AgentSubscription(amount: -200, currency: .cny, cycle: .monthly, startDate: "2026-12-14")
            ],
            "+1+1": [AgentSubscription(amount: 10, currency: .usd, cycle: .monthly, startDate: "2026-11-01")],
            "-1+1": [AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-11-02")],
            "@SUM(1,1)": [AgentSubscription(amount: 30, currency: .usd, cycle: .monthly, startDate: "2026-11-03")],
            "\t=1+1": [AgentSubscription(amount: 40, currency: .usd, cycle: .monthly, startDate: "2026-11-04")],
            "\r=1+1": [AgentSubscription(amount: 50, currency: .usd, cycle: .monthly, startDate: "2026-11-05")],
            "agent\rname": [AgentSubscription(amount: 60, currency: .usd, cycle: .monthly, startDate: "2026-11-06")]
        ]

        let csvData = SubscriptionLedgerExporter.csvData(year: 2026, subscriptions: subs, calendar: cal)
        XCTAssertTrue(csvData.starts(with: [0xEF, 0xBB, 0xBF]))
        let csv = try XCTUnwrap(String(bytes: csvData, encoding: .utf8))
        XCTAssertTrue(csv.contains("\r\n"))

        // Signed numeric columns remain unprefixed valid numbers
        XCTAssertTrue(csv.contains("2026,CNY,140,200,-60,1,1"))
        XCTAssertTrue(csv.contains("'=1+1,CNY,140,200,-60,2"))
        XCTAssertTrue(csv.contains(",-200,CNY,"))
        XCTAssertTrue(csv.contains(",'-¥200\(BillingCycle.monthly.shortUnit)"))

        // Formula-prefixed and bare-CR agent names are safely neutralized/quoted
        XCTAssertTrue(csv.contains("'+1+1,USD,10,0,10,1"))
        XCTAssertTrue(csv.contains("'-1+1,USD,20,0,20,1"))
        XCTAssertTrue(csv.contains("\"'@SUM(1,1)\",USD,30,0,30,1"))
        XCTAssertTrue(csv.contains("'\t=1+1,USD,40,0,40,1"))
        XCTAssertTrue(csv.contains("\"'\r=1+1\",USD,50,0,50,1"))
        XCTAssertTrue(csv.contains("\"Agent\rname\",USD,60,0,60,1"))
        XCTAssertFalse(csv.contains("\r\n=1+1,"))
        XCTAssertFalse(csv.contains("\r\n+1+1,"))
        XCTAssertFalse(csv.contains("\r\n-1+1,"))
    }

    private func fixedMiddayDate() -> Date {
        var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        components.hour = 12
        components.minute = 15
        components.second = 0
        return Calendar.current.date(from: components) ?? Date()
    }

    private func localHourKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:00"
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    private func makeHourlyJSON(
        hour: String,
        clients: [String],
        models: [String],
        tokens: Int,
        messages: Int
    ) -> Data {
        let clientsJSON = clients.map { "\"\($0)\"" }.joined(separator: ",")
        let modelsJSON = models.map { "\"\($0)\"" }.joined(separator: ",")
        let json = """
        {
          "entries": [
            {
              "hour": "\(hour)",
              "clients": [\(clientsJSON)],
              "models": [\(modelsJSON)],
              "input": \(tokens),
              "output": 0,
              "cacheRead": 0,
              "cacheWrite": 0,
              "messageCount": \(messages)
            }
          ]
        }
        """
        return Data(json.utf8)
    }

    private func makeHourlyTestSnapshot(for date: Date) -> UsageSnapshot {
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 11000),
            contributions: [
                GraphJSON.Contribution(
                    date: localDayString(for: date),
                    totals: GraphJSON.Totals(tokens: 11000, messages: 10),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-sonnet-4-5",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 5000, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        ),
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-opus-4-6",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 1200, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        ),
                        GraphJSON.ClientRow(
                            client: "codex",
                            modelId: "gpt-5.2",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 4000, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        ),
                        GraphJSON.ClientRow(
                            client: "codex",
                            modelId: "gpt-5.4",
                            tokens: GraphJSON.TokenBreakdown(
                                input: 800, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        return SnapshotBuilder.build(from: graph, autoclaw: nil, deveco: nil, t3: nil, antigravity: nil)
    }

    private final class HourlyMockClock {
        private let lock = NSLock()
        private var current: Date
        private var recorded: [[String]] = []
        private var claudeTokens = 1200

        init(_ initial: Date) {
            current = initial
        }

        func now() -> Date {
            lock.lock()
            defer { lock.unlock() }
            return current
        }

        func setTime(_ date: Date) {
            lock.lock()
            current = date
            lock.unlock()
        }

        func setClaudeTokens(_ tokens: Int) {
            lock.lock()
            claudeTokens = tokens
            lock.unlock()
        }

        func currentClaudeTokens() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return claudeTokens
        }

        func record(_ argv: [String]) {
            lock.lock()
            recorded.append(argv)
            lock.unlock()
        }

        func calls() -> [[String]] {
            lock.lock()
            defer { lock.unlock() }
            return recorded
        }
    }

    @MainActor
    private func makeHourlyStore(
        clock: HourlyMockClock,
        handler: @escaping ([String], String) -> Data
    ) throws -> Store {
        let suiteName = "ZMeterTests.Hourly.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            userDefaults: defaults,
            now: { clock.now() },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                clock.record(argv)
                let hourKey = self.localHourKey(for: clock.now())
                return handler(argv, hourKey)
            }
        )
        let store = Store(service: service, now: { clock.now() })
        store.applyBuiltSnapshot(makeHourlyTestSnapshot(for: clock.now()), revision: 1)
        return store
    }

    private func multiClientHourlyResponse(argv: [String], hourKey: String, claudeTokens: Int) -> Data {
        if let clientIdx = argv.firstIndex(of: "-c"), clientIdx + 1 < argv.count {
            let client = argv[clientIdx + 1]
            if client == "claude" {
                return makeHourlyJSON(
                    hour: hourKey, clients: ["claude"], models: ["claude-opus-4-6"],
                    tokens: claudeTokens, messages: 4
                )
            }
            return makeHourlyJSON(
                hour: hourKey, clients: ["codex"], models: ["gpt-5.4"],
                tokens: 800, messages: 2
            )
        }
        return makeHourlyJSON(
            hour: hourKey, clients: ["claude", "codex"], models: ["claude-opus-4-6", "gpt-5.4"],
            tokens: claudeTokens + 800, messages: 6
        )
    }

    @MainActor
    private func waitForStoreUpdate(
        _ store: Store,
        description: String,
        matching predicate: @escaping (Store) -> Bool
    ) {
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            if !store.hourlyInflight, !store.hasPendingFlush, predicate(store) {
                return
            }
        }
        XCTFail("Timed out waiting for \(description)")
    }

    @MainActor
    func testStoreClosedPopoverDefersPerClientHourlyBreakdown() throws {
        let baseTime = fixedMiddayDate()
        let clock = HourlyMockClock(baseTime)
        let store = try makeHourlyStore(clock: clock) { argv, hourKey in
            self.multiClientHourlyResponse(argv: argv, hourKey: hourKey, claudeTokens: clock.currentClaudeTokens())
        }

        clock.setTime(baseTime.addingTimeInterval(10))
        store.fetchHourlyActivityIfNeeded()
        waitForStoreUpdate(store, description: "Closed popover unfiltered hourly settled") { target in
            Set(target.liveAgents.map(\.id)).isSuperset(of: ["claude", "codex"])
        }

        let closedCalls = clock.calls()
        XCTAssertEqual(closedCalls.count, 1, "Closed popover must spawn only 1 unfiltered tokscale hourly subprocess")
        XCTAssertFalse(closedCalls[0].contains("-c"), "Closed popover must never run per-client -c fan-out")
        XCTAssertEqual(store.lastActiveSeen, baseTime.addingTimeInterval(10))
        let closedByID = Dictionary(uniqueKeysWithValues: store.liveAgents.map { ($0.id, $0) })
        XCTAssertNil(closedByID["claude"]?.hour, "Unsplit shared hour must not double-count tokens")
        XCTAssertNil(closedByID["codex"]?.hour, "Unsplit shared hour must not double-count tokens")

        // Opening popover reuses fresh unfiltered clients and spawns only N=2 per-client queries.
        clock.setTime(baseTime.addingTimeInterval(20))
        store.isPopoverOpen = true
        waitForStoreUpdate(store, description: "Open popover breakdown settled") { target in
            let byID = Dictionary(uniqueKeysWithValues: target.liveAgents.map { ($0.id, $0) })
            return byID["claude"]?.hour != nil && byID["codex"]?.hour != nil
        }

        let afterOpenCalls = clock.calls()
        XCTAssertEqual(afterOpenCalls.count, 3, "Opening popover should spawn only N=2 per-client queries")
        XCTAssertEqual(afterOpenCalls.filter { $0.contains("-c") }.count, 2)
        let openByID = Dictionary(uniqueKeysWithValues: store.liveAgents.map { ($0.id, $0) })
        XCTAssertEqual(openByID["claude"]?.hour, LiveAgent.HourStat(tokens: 1200, messages: 4))
        XCTAssertEqual(openByID["claude"]?.models, ["claude-opus-4-6"])
        XCTAssertEqual(openByID["codex"]?.hour, LiveAgent.HourStat(tokens: 800, messages: 2))
        XCTAssertEqual(openByID["codex"]?.models, ["gpt-5.4"])
    }

    @MainActor
    func testStoreOpenPopoverBreakdownRespectsTTLAndRefreshesAfterExpiry() throws {
        let baseTime = fixedMiddayDate()
        let clock = HourlyMockClock(baseTime)
        let store = try makeHourlyStore(clock: clock) { argv, hourKey in
            self.multiClientHourlyResponse(argv: argv, hourKey: hourKey, claudeTokens: clock.currentClaudeTokens())
        }

        store.fetchHourlyActivityIfNeeded()
        waitForStoreUpdate(store, description: "Initial unfiltered settled") { target in
            Set(target.liveAgents.map(\.id)).isSuperset(of: ["claude", "codex"])
        }

        clock.setTime(baseTime.addingTimeInterval(20))
        store.isPopoverOpen = true
        waitForStoreUpdate(store, description: "Initial breakdown settled") { target in
            target.liveAgents.first { $0.id == "claude" }?.hour?.tokens == 1200
        }
        XCTAssertEqual(clock.calls().count, 3)

        // Closing and reopening within the 120s TTL must not spawn extra subprocesses.
        clock.setTime(baseTime.addingTimeInterval(40))
        store.isPopoverOpen = false
        store.isPopoverOpen = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(clock.calls().count, 3, "Reopening within 120s TTL must reuse cached breakdown")

        // Regular 120s refresh while popover remains open runs 1 unfiltered + N per-client.
        clock.setTime(baseTime.addingTimeInterval(145))
        clock.setClaudeTokens(1800)
        store.fetchHourlyActivityIfNeeded()
        waitForStoreUpdate(store, description: "Open popover 120s refresh settled") { target in
            target.liveAgents.first { $0.id == "claude" }?.hour?.tokens == 1800
        }
        XCTAssertEqual(clock.calls().count, 6, "Open popover 120s refresh should run 1 unfiltered + N per-client")
    }

    @MainActor
    func testStoreHourlyZeroActiveClientsNeverFansOut() throws {
        let baseTime = fixedMiddayDate()
        let clock = HourlyMockClock(baseTime)
        let store = try makeHourlyStore(clock: clock) { _, _ in
            Data(#"{"entries":[]}"#.utf8)
        }

        store.fetchHourlyActivityIfNeeded()
        waitForStoreUpdate(store, description: "Zero-client hourly settled") { _ in true }

        store.isPopoverOpen = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let calls = clock.calls()
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(calls.allSatisfy { !$0.contains("-c") })
    }

    @MainActor
    func testStoreHourlySingleActiveClientReusesUnfilteredEntry() throws {
        let baseTime = fixedMiddayDate()
        let clock = HourlyMockClock(baseTime)
        let store = try makeHourlyStore(clock: clock) { _, hourKey in
            self.makeHourlyJSON(
                hour: hourKey, clients: ["claude"], models: ["claude-opus-4-6"],
                tokens: 900, messages: 3
            )
        }

        // Closed popover: 1 subprocess populates LiveAgent.hour and models directly.
        store.fetchHourlyActivityIfNeeded()
        waitForStoreUpdate(store, description: "Single-client closed hourly settled") { target in
            target.liveAgents.contains { $0.id == "claude" && $0.hour?.tokens == 900 }
        }
        let claude = store.liveAgents.first { $0.id == "claude" }
        XCTAssertEqual(claude?.hour, LiveAgent.HourStat(tokens: 900, messages: 3))
        XCTAssertEqual(claude?.models, ["claude-opus-4-6"])

        // Opening popover spawns 0 extra subprocesses.
        store.isPopoverOpen = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(clock.calls().count, 1)

        // Open-popover 120s refresh still spawns only 1 subprocess.
        clock.setTime(baseTime.addingTimeInterval(125))
        store.fetchHourlyActivityIfNeeded()
        waitForStoreUpdate(store, description: "Single-client open refresh settled") { _ in true }

        let finalCalls = clock.calls()
        XCTAssertEqual(finalCalls.count, 2)
        XCTAssertTrue(finalCalls.allSatisfy { !$0.contains("-c") })
    }

    @MainActor
    func testStorePopoverOpenDuringInflightHourlyFetchQueuesBreakdown() throws {
        let baseTime = fixedMiddayDate()
        let clock = HourlyMockClock(baseTime)
        let unfilteredStarted = DispatchSemaphore(value: 0)
        let allowUnfilteredFinish = DispatchSemaphore(value: 0)

        let store = try makeHourlyStore(clock: clock) { argv, hourKey in
            if !argv.contains("-c") {
                unfilteredStarted.signal()
                _ = allowUnfilteredFinish.wait(timeout: .now() + 5)
            }
            return self.multiClientHourlyResponse(argv: argv, hourKey: hourKey, claudeTokens: 1200)
        }

        store.fetchHourlyActivityIfNeeded()
        XCTAssertEqual(unfilteredStarted.wait(timeout: .now() + 2), .success)

        // Open popover while unfiltered request is in flight: must queue without overlapping.
        store.isPopoverOpen = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(clock.calls().count, 1, "Must not overlap a second hourly wave while unfiltered is in flight")

        // Release unfiltered query; queued per-client breakdown must run immediately after.
        allowUnfilteredFinish.signal()
        waitForStoreUpdate(store, description: "Queued per-client breakdown settled") { target in
            let byID = Dictionary(uniqueKeysWithValues: target.liveAgents.map { ($0.id, $0) })
            return byID["claude"]?.hour?.tokens == 1200 && byID["codex"]?.hour?.tokens == 800
        }

        let finalCalls = clock.calls()
        XCTAssertEqual(finalCalls.count, 3, "Expected 1 unfiltered query followed by 2 queued per-client queries")
        XCTAssertEqual(finalCalls.filter { $0.contains("-c") }.count, 2)
        let byID = Dictionary(uniqueKeysWithValues: store.liveAgents.map { ($0.id, $0) })
        XCTAssertEqual(byID["claude"]?.hour, LiveAgent.HourStat(tokens: 1200, messages: 4))
        XCTAssertEqual(byID["codex"]?.hour, LiveAgent.HourStat(tokens: 800, messages: 2))
    }

    private func makeMenuBarTestSnapshot(todayTokens: Int, totalTokens: Int? = nil) -> UsageSnapshot {
        let todayKey = localDayString(for: Date())
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: totalTokens ?? todayTokens),
            contributions: [
                GraphJSON.Contribution(
                    date: todayKey,
                    totals: GraphJSON.Totals(tokens: todayTokens, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-opus-4-6",
                            tokens: GraphJSON.TokenBreakdown(
                                input: todayTokens,
                                output: 0,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
        return SnapshotBuilder.build(from: graph)
    }

    private func makeMenuBarTestQuotas() -> [ProviderQuota] {
        [
            ProviderQuota(
                provider: "Z.ai",
                plan: "GLM",
                sessionRemainingPercent: 85,
                sessionResetsAt: nil,
                weeklyRemainingPercent: 40,
                weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "Session", remainingPercent: 85, remainingLabel: nil, resetsAt: nil),
                    QuotaMetricItem(label: "Weekly", remainingPercent: 40, remainingLabel: nil, resetsAt: nil)
                ]
            ),
            ProviderQuota(
                provider: "Google One",
                plan: "AI Ultra",
                sessionRemainingPercent: 60,
                sessionResetsAt: nil,
                weeklyRemainingPercent: 50,
                weeklyResetsAt: nil,
                metrics: [
                    QuotaMetricItem(label: "Session", remainingPercent: 60, remainingLabel: nil, resetsAt: nil),
                    QuotaMetricItem(label: "Weekly", remainingPercent: 50, remainingLabel: nil, resetsAt: nil)
                ]
            )
        ]
    }

    @MainActor
    func testStatusBarStateIsolatesUnrelatedStoreMutations() {
        let savedQuotaSettings = QuotaDisplayPersistence.load()
        defer { QuotaDisplayPersistence.save(savedQuotaSettings) }

        let store = Store()
        store.snapshot = makeMenuBarTestSnapshot(todayTokens: 12345)
        store.quotas = makeMenuBarTestQuotas()
        store.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            statusBarProviderKeys: ["z.ai"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )

        var stateEmissions = 0
        let cancellable = store.statusBarState.objectWillChange.sink { stateEmissions += 1 }
        defer { cancellable.cancel() }

        // Unrelated Store mutations must never emit StatusBarState.objectWillChange
        store.isPopoverOpen = true
        store.isPopoverOpen = false
        store.loading = true
        store.loading = false
        store.lastRefresh = Date()
        store.liveAgents = [
            LiveAgent(id: "claude", hour: nil, lastActivity: Date(), today: Bucket(), models: ["claude-opus-4-6"])
        ]
        store.errorMessage = "temporary failure"
        store.errorMessage = nil
        store.unavailableQuotaProviders = ["Codex"]
        store.lastSuccessfulQuotaFetch = Date()
        store.notifyExported(url: URL(filePath: "/tmp/zmeter-test-export.csv"))
        store.dismissExportNotice()
        store.toggleTodayCardProvider("google-one")
        store.snapshot = makeMenuBarTestSnapshot(todayTokens: 12345, totalTokens: 99999)
        XCTAssertEqual(stateEmissions, 0)

        // Changing today's formatted tokens, style, or degraded quota health emits once each
        store.snapshot = makeMenuBarTestSnapshot(todayTokens: 25000)
        XCTAssertEqual(stateEmissions, 1)
        XCTAssertEqual(store.statusBarState.content.formattedTodayTokens, Fmt.tokens(25000))

        store.setStatusBarProviderStyle(.bars, forProvider: "z.ai")
        XCTAssertEqual(stateEmissions, 2)
        XCTAssertEqual(store.statusBarState.content.mode.uniformStyle, .bars)

        let failure = SourceHealth(
            source: .tokscale, status: .failed, timestamp: Date(),
            errorCategory: .timeout, exitCode: -1, message: "timed out"
        )
        store.quotaHealth = QuotaHealthState(sources: [failure], isStale: true, isDismissed: false)
        XCTAssertEqual(stateEmissions, 3)
        store.dismissQuotaWarning()
        XCTAssertEqual(stateEmissions, 3)
    }

    @MainActor
    func testStorePrunesRedundantOnUpdateCallbacks() {
        let savedQuotaSettings = QuotaDisplayPersistence.load()
        let savedSubscriptions = SubscriptionPersistence.load()
        defer {
            QuotaDisplayPersistence.save(savedQuotaSettings)
            SubscriptionPersistence.save(savedSubscriptions)
        }

        let store = Store()
        store.quotas = makeMenuBarTestQuotas()
        store.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            statusBarProviderKeys: ["z.ai"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )

        var onUpdateCount = 0
        store.onUpdate = { onUpdateCount += 1 }

        // Subscription CRUD must not fire onUpdate
        let sub = AgentSubscription(amount: 20, currency: .usd, cycle: .monthly)
        store.addSubscription(sub, for: "claude")
        var updatedSub = sub
        updatedSub.amount = 30
        store.updateSubscription(updatedSub, fromAgentID: "claude", toAgentID: "claude")
        store.removeSubscription(id: sub.id, for: "claude")
        XCTAssertEqual(onUpdateCount, 0)

        // OmpReader-only flush must not fire onUpdate
        store.applyOmpSummary(OmpSummary())
        store.flushUpdates()
        XCTAssertEqual(onUpdateCount, 0)

        // Installed inventory change fires onUpdate once; unchanged forced scan fires 0 times
        let inventory = InstalledAgentInventory(
            installedKnownIDs: ["claude"],
            checkedDynamicIDs: [:],
            installedAppNames: [],
            applicationsDirectoryMtimes: [:],
            scannedAt: Date()
        )
        store.applyInstalledAgentInventory(inventory)
        store.flushUpdates()
        XCTAssertEqual(onUpdateCount, 1)
        store.applyInstalledAgentInventory(inventory, force: true)
        store.flushUpdates()
        XCTAssertEqual(onUpdateCount, 1)

        // Quota settings mutations fire onUpdate exactly once (no duplicate async callback)
        onUpdateCount = 0
        store.toggleTodayCardProvider("google-one")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(onUpdateCount, 1)

        onUpdateCount = 0
        store.setStatusBarProviderStyle(.bars, forProvider: "z.ai")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(onUpdateCount, 1)
    }

    @MainActor
    func testAppDelegateCoalescesFitStatusItemAndRefreshesTooltip() throws {
        let savedQuotaSettings = QuotaDisplayPersistence.load()
        defer { QuotaDisplayPersistence.save(savedQuotaSettings) }

        let delegate = AppDelegate()
        delegate.store.snapshot = makeMenuBarTestSnapshot(todayTokens: 123_456)
        delegate.store.quotas = makeMenuBarTestQuotas()
        delegate.store.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            statusBarProviderKeys: ["z.ai"],
            todayCardProviderKeys: [],
            hasCustomized: true
        )
        delegate.store.onUpdate = { [weak delegate] in delegate?.updateTitle() }
        delegate.setupStatusItem()
        defer {
            if let item = delegate.statusItem {
                NSStatusBar.system.removeStatusItem(item)
                delegate.statusItem = nil
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        let button = try XCTUnwrap(delegate.statusItem?.button)
        XCTAssertEqual(delegate.fitStatusItemCount, 1)

        // Initial updateTitle refreshes tooltip without scheduling an extra fitStatusItem pass
        delegate.updateTitle()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(delegate.fitStatusItemCount, 1)
        XCTAssertFalse((button.toolTip ?? "").contains("Google One"))

        // toggleTodayCardProvider updates tooltip while skipping fitStatusItem entirely
        delegate.store.toggleTodayCardProvider("google-one")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertEqual(delegate.fitStatusItemCount, 1)
        XCTAssertTrue((button.toolTip ?? "").contains("Google One"))

        // Single style switch runs exactly one deferred fitStatusItem pass
        delegate.store.setStatusBarProviderStyle(.bars, forProvider: "z.ai")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(delegate.fitStatusItemCount, 2)

        // Multiple style changes in the same run-loop turn coalesce into one fitStatusItem pass
        delegate.store.setStatusBarProviderStyle(.monochromeRings, forProvider: "z.ai")
        delegate.store.setStatusBarReadoutMode(.percent)
        delegate.store.setStatusBarProviderStyle(.progressiveRings, forProvider: "z.ai")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertEqual(delegate.fitStatusItemCount, 3)
    }

    private func makeFakeAppBundle(in dir: URL, name: String, bundleID: String) throws -> URL {
        let appURL = dir.appending(component: "\(name).app", directoryHint: .isDirectory)
        let contents = appURL.appending(component: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": bundleID],
            format: .xml,
            options: 0
        )
        try data.write(to: contents.appending(component: "Info.plist"))
        return appURL
    }

    private func writeExecutableBinary(at url: URL) throws {
        try Data("#!/bin/sh\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
    }

    func testInstalledAgentInventorySemanticEqualityExcludesScannedAt() {
        let mtimes = ["/Applications": Date(timeIntervalSince1970: 1_700_000_000)]
        let first = InstalledAgentInventory(
            installedKnownIDs: ["claude", "codex"],
            checkedDynamicIDs: ["customtool": true],
            installedAppNames: ["claude", "codex"],
            applicationsDirectoryMtimes: mtimes,
            scannedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let laterScan = InstalledAgentInventory(
            installedKnownIDs: ["claude", "codex"],
            checkedDynamicIDs: ["customtool": true],
            installedAppNames: ["claude", "codex"],
            applicationsDirectoryMtimes: mtimes,
            scannedAt: Date(timeIntervalSince1970: 1_700_000_400)
        )
        XCTAssertEqual(first, laterScan)

        let differentKnown = InstalledAgentInventory(
            installedKnownIDs: ["claude"],
            checkedDynamicIDs: ["customtool": true],
            installedAppNames: ["claude", "codex"],
            applicationsDirectoryMtimes: mtimes,
            scannedAt: first.scannedAt
        )
        let differentDynamic = InstalledAgentInventory(
            installedKnownIDs: ["claude", "codex"],
            checkedDynamicIDs: ["customtool": false],
            installedAppNames: ["claude", "codex"],
            applicationsDirectoryMtimes: mtimes,
            scannedAt: first.scannedAt
        )
        let differentAppNames = InstalledAgentInventory(
            installedKnownIDs: ["claude", "codex"],
            checkedDynamicIDs: ["customtool": true],
            installedAppNames: ["claude"],
            applicationsDirectoryMtimes: mtimes,
            scannedAt: first.scannedAt
        )
        let differentMtimes = InstalledAgentInventory(
            installedKnownIDs: ["claude", "codex"],
            checkedDynamicIDs: ["customtool": true],
            installedAppNames: ["claude", "codex"],
            applicationsDirectoryMtimes: ["/Applications": Date(timeIntervalSince1970: 1_700_000_050)],
            scannedAt: first.scannedAt
        )

        XCTAssertNotEqual(first, differentKnown)
        XCTAssertNotEqual(first, differentDynamic)
        XCTAssertNotEqual(first, differentAppNames)
        XCTAssertNotEqual(first, differentMtimes)
    }

    @MainActor
    func testStoreRefreshInstalledAgentsSkipsInvalidationWhenUnchanged() throws {
        let root = try makeTempDir()
        let appsDir = root.appending(component: "Applications", directoryHint: .isDirectory)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: appsDir, withIntermediateDirectories: true)
        _ = try makeFakeAppBundle(in: appsDir, name: "Zed", bundleID: "dev.zed.Zed")

        let detector = InstalledAgentDetector(
            appDirs: [appsDir],
            extraPathDirs: [],
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: false
        )
        let store = Store(installedAgentDetector: detector)

        var publishedCount = 0
        var cancellables = Set<AnyCancellable>()
        store.$installedAgentInventory.dropFirst().sink { _ in publishedCount += 1 }.store(in: &cancellables)

        var flushCount = 0
        let firstFlush = expectation(description: "first inventory flush")
        let changedFlush = expectation(description: "changed inventory flush")
        store.onUpdate = {
            flushCount += 1
            if flushCount == 1 { firstFlush.fulfill() } else if flushCount == 2 { changedFlush.fulfill() }
        }

        let baseGen = AgentIconStore.shared.invalidationGeneration
        let firstInventory = detector.scanSync(now: Date(timeIntervalSince1970: 1_700_000_000))
        store.applyInstalledAgentInventory(firstInventory)
        wait(for: [firstFlush], timeout: 2.0)

        XCTAssertEqual(AgentIconStore.shared.invalidationGeneration, baseGen + 1)
        XCTAssertEqual(publishedCount, 1)
        XCTAssertEqual(flushCount, 1)

        // Unchanged scan with a newer scannedAt and force: true must skip invalidation, mutation, and flush.
        let unchanged = detector.scanSync(now: Date(timeIntervalSince1970: 1_700_000_300))
        XCTAssertEqual(firstInventory, unchanged)
        store.applyInstalledAgentInventory(unchanged)
        store.refreshInstalledAgentsIfNeeded(force: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        XCTAssertEqual(AgentIconStore.shared.invalidationGeneration, baseGen + 1)
        XCTAssertEqual(publishedCount, 1)
        XCTAssertEqual(flushCount, 1)
        XCTAssertEqual(store.installedAgentInventory?.scannedAt, firstInventory.scannedAt)

        // Adding an app and updating directory mtime must invalidate, republish, and flush once.
        _ = try makeFakeAppBundle(in: appsDir, name: "Hermes", bundleID: "com.nousresearch.hermes")
        try fileManager.setAttributes(
            [.modificationDate: Date().addingTimeInterval(2)],
            ofItemAtPath: appsDir.path(percentEncoded: false)
        )

        store.refreshInstalledAgentsIfNeeded(force: false)
        wait(for: [changedFlush], timeout: 2.0)

        XCTAssertEqual(AgentIconStore.shared.invalidationGeneration, baseGen + 2)
        XCTAssertEqual(publishedCount, 2)
        XCTAssertEqual(flushCount, 2)
        XCTAssertTrue(store.isAgentInstalled("hermes"))
    }

    func testInstalledAgentDetectorAppCacheGatedByDirectoryMtimes() throws {
        let root = try makeTempDir()
        let appsDir = root.appending(component: "Applications", directoryHint: .isDirectory)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: appsDir, withIntermediateDirectories: true)

        _ = try makeFakeAppBundle(in: appsDir, name: "Zed", bundleID: "dev.zed.Zed")
        _ = try makeFakeAppBundle(in: appsDir, name: "Cursor", bundleID: "com.todesktop.230313mzl4w4u92")
        let warpApp = try makeFakeAppBundle(in: appsDir, name: "Warp", bundleID: "dev.warp.Warp-Stable")

        let countLock = NSLock()
        var plistReadCount = 0
        let detector = InstalledAgentDetector(
            appDirs: [appsDir],
            extraPathDirs: [],
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: false,
            onPlistRead: { _ in
                countLock.lock()
                plistReadCount += 1
                countLock.unlock()
            }
        )

        let first = detector.scanSync(now: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(plistReadCount, 3)
        XCTAssertTrue(first.isInstalled("zed"))
        XCTAssertTrue(first.isInstalled("cursor"))
        XCTAssertTrue(first.isInstalled("warp"))

        // Steady-state and concurrent rescans with unchanged mtime perform zero Info.plist reads.
        let second = detector.scanSync(now: Date(timeIntervalSince1970: 1_700_000_300))
        XCTAssertEqual(first, second)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            XCTAssertEqual(detector.scanSync(), first)
        }
        XCTAssertEqual(plistReadCount, 3)

        // Adding an app + mtime update invalidates cache and re-reads all 4 plists.
        _ = try makeFakeAppBundle(in: appsDir, name: "Hermes", bundleID: "com.nousresearch.hermes")
        let addMtime = Date().addingTimeInterval(2)
        try fileManager.setAttributes([.modificationDate: addMtime], ofItemAtPath: appsDir.path(percentEncoded: false))
        let afterAdd = detector.scanSync()
        XCTAssertEqual(plistReadCount, 7)
        XCTAssertTrue(afterAdd.isInstalled("hermes"))
        XCTAssertNotEqual(first, afterAdd)

        // Removing an app + mtime update invalidates cache and re-reads remaining 3 plists.
        try fileManager.removeItem(at: warpApp)
        try fileManager.setAttributes(
            [.modificationDate: addMtime.addingTimeInterval(2)],
            ofItemAtPath: appsDir.path(percentEncoded: false)
        )
        let afterRemove = detector.scanSync()
        XCTAssertEqual(plistReadCount, 10)
        XCTAssertFalse(afterRemove.isInstalled("warp"))
        XCTAssertTrue(afterRemove.isInstalled("hermes"))
    }

    func testInstalledAgentDetectorDirectoryIndexedCLILookupEdgeCases() throws {
        let root = try makeTempDir()
        let binDir1 = root.appending(component: "bin1", directoryHint: .isDirectory)
        let binDir2 = root.appending(component: "bin2", directoryHint: .isDirectory)
        let targetDir = root.appending(component: "targets", directoryHint: .isDirectory)
        let execOnlyDir = root.appending(component: "exec-only", directoryHint: .isDirectory)
        let missingDir = root.appending(component: "does-not-exist", directoryHint: .isDirectory)
        let fileManager = FileManager.default

        for dir in [binDir1, binDir2, targetDir, execOnlyDir] {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Regular executable, symlink to executable, and broken symlink.
        try writeExecutableBinary(at: binDir1.appending(component: "agy"))
        let realGemini = targetDir.appending(component: "gemini-real")
        try writeExecutableBinary(at: realGemini)
        try fileManager.createSymbolicLink(at: binDir1.appending(component: "gemini"), withDestinationURL: realGemini)
        try fileManager.createSymbolicLink(
            at: binDir1.appending(component: "crush"),
            withDestinationURL: targetDir.appending(component: "missing-target")
        )

        // Non-executable file, directory shadowing a later PATH binary, and symlink to directory.
        let nonExec = binDir1.appending(component: "codex")
        try Data("not executable".utf8).write(to: nonExec)
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExec.path(percentEncoded: false))
        let piDirInBin1 = binDir1.appending(component: "pi", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: piDirInBin1, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: piDirInBin1.path(percentEncoded: false))
        try writeExecutableBinary(at: binDir2.appending(component: "pi"))
        let realDir = targetDir.appending(component: "dir-target", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: realDir, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: binDir1.appending(component: "qwen"), withDestinationURL: realDir)

        // Dynamic client ID binary and execute-only (0o111) directory fallback.
        try writeExecutableBinary(at: binDir2.appending(component: "mycustomcli"))
        try writeExecutableBinary(at: execOnlyDir.appending(component: "grok"))
        let execOnlyPath = execOnlyDir.path(percentEncoded: false)
        try fileManager.setAttributes([.posixPermissions: 0o111], ofItemAtPath: execOnlyPath)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execOnlyPath) }

        let detector = InstalledAgentDetector(
            appDirs: [],
            extraPathDirs: [missingDir, binDir1, binDir2, execOnlyDir].map { $0.path(percentEncoded: false) },
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: false
        )
        let inventory = detector.scanSync(additionalClientIDs: ["mycustomcli", "absentcli"])
        XCTAssertTrue(inventory.isInstalled("antigravity-cli"))
        XCTAssertTrue(inventory.isInstalled("gemini"))
        XCTAssertTrue(inventory.isInstalled("pi"))
        XCTAssertTrue(inventory.isInstalled("mycustomcli"))
        XCTAssertTrue(inventory.isInstalled("grok"))
        XCTAssertFalse(inventory.isInstalled("crush"))
        XCTAssertFalse(inventory.isInstalled("codex"))
        XCTAssertFalse(inventory.isInstalled("qwen"))
        XCTAssertFalse(inventory.isInstalled("absentcli"))
    }

    func testInstalledAgentDetectorSteadyStateScanBenchmark() throws {
        let root = try makeTempDir()
        let appsDir = root.appending(component: "Applications", directoryHint: .isDirectory)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: appsDir, withIntermediateDirectories: true)

        for index in 0 ..< 40 {
            _ = try makeFakeAppBundle(in: appsDir, name: "SampleApp\(index)", bundleID: "com.example.sample\(index)")
        }
        var pathDirs: [String] = []
        for index in 0 ..< 20 {
            let dir = root.appending(component: "path-\(index)", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            pathDirs.append(dir.path(percentEncoded: false))
        }
        try writeExecutableBinary(at: URL(filePath: pathDirs[19]).appending(component: "claude"))

        var plistReads = 0
        let cachedDetector = InstalledAgentDetector(
            appDirs: [appsDir],
            extraPathDirs: pathDirs,
            extensionDirs: [],
            useLoginShellPATH: false,
            useLaunchServices: false,
            onPlistRead: { _ in plistReads += 1 }
        )

        let iterations = 10
        let coldStart = CFAbsoluteTimeGetCurrent()
        for _ in 0 ..< iterations {
            let fresh = InstalledAgentDetector(
                appDirs: [appsDir],
                extraPathDirs: pathDirs,
                extensionDirs: [],
                useLoginShellPATH: false,
                useLaunchServices: false
            )
            XCTAssertTrue(fresh.scanSync().isInstalled("claude"))
        }
        let uncachedElapsed = CFAbsoluteTimeGetCurrent() - coldStart

        let primed = cachedDetector.scanSync()
        XCTAssertEqual(plistReads, 40)

        let cachedStart = CFAbsoluteTimeGetCurrent()
        for _ in 0 ..< iterations {
            XCTAssertEqual(cachedDetector.scanSync(), primed)
        }
        let cachedElapsed = CFAbsoluteTimeGetCurrent() - cachedStart

        XCTAssertEqual(plistReads, 40, "Steady-state rescans must perform zero additional Info.plist reads")
        XCTAssertLessThan(
            cachedElapsed,
            uncachedElapsed,
            "Cached steady-state scans (\(cachedElapsed)s) should be faster than uncached scans (\(uncachedElapsed)s)"
        )
    }

    private final class MockLaunchAtLoginManager: LaunchAtLoginManaging {
        var status: SMAppService.Status
        var registerHandler: (() throws -> Void)?
        var unregisterHandler: (() throws -> Void)?
        var registerCallCount = 0
        var unregisterCallCount = 0
        var openSettingsCallCount = 0

        init(status: SMAppService.Status = .notRegistered) {
            self.status = status
        }

        func register() throws {
            registerCallCount += 1
            try registerHandler?()
        }

        func unregister() throws {
            unregisterCallCount += 1
            try unregisterHandler?()
        }

        func openSystemSettingsLoginItems() {
            openSettingsCallCount += 1
        }
    }

    private struct StubLaunchAtLoginError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    func testLaunchAtLoginStateMappingAndMenuTitles() {
        XCTAssertEqual(LaunchAtLoginState(serviceStatus: .enabled), .enabled)
        XCTAssertEqual(LaunchAtLoginState(serviceStatus: .requiresApproval), .requiresApproval)
        XCTAssertEqual(LaunchAtLoginState(serviceStatus: .notRegistered), .disabled)
        XCTAssertEqual(LaunchAtLoginState(serviceStatus: .notFound), .disabled)

        XCTAssertFalse(LaunchAtLoginState.enabled.needsUserAttention)
        XCTAssertFalse(LaunchAtLoginState.disabled.needsUserAttention)
        XCTAssertTrue(LaunchAtLoginState.requiresApproval.needsUserAttention)
        XCTAssertTrue(LaunchAtLoginState.failed("denied").needsUserAttention)

        XCTAssertEqual(
            AppDelegate.launchAtLoginMenuTitle(for: .enabled, chinese: false),
            "Disable Launch at Login"
        )
        XCTAssertEqual(
            AppDelegate.launchAtLoginMenuTitle(for: .disabled, chinese: false),
            "Enable Launch at Login"
        )
        XCTAssertEqual(
            AppDelegate.launchAtLoginMenuTitle(for: .requiresApproval, chinese: false),
            "Launch at Login (Approval Required)"
        )
        XCTAssertEqual(
            AppDelegate.launchAtLoginMenuTitle(for: .failed("err"), chinese: false),
            "Enable Launch at Login"
        )

        XCTAssertEqual(
            AppDelegate.launchAtLoginMenuTitle(for: .enabled, chinese: true),
            "停用登录启动"
        )
        XCTAssertEqual(
            AppDelegate.launchAtLoginMenuTitle(for: .disabled, chinese: true),
            "启用登录启动"
        )
        XCTAssertEqual(
            AppDelegate.launchAtLoginMenuTitle(for: .requiresApproval, chinese: true),
            "登录时启动（需要批准）"
        )
        XCTAssertEqual(
            AppDelegate.launchAtLoginMenuTitle(for: .failed("err"), chinese: true),
            "启用登录启动"
        )

        XCTAssertEqual(
            L("Approval required in System Settings › Login Items", chinese: false),
            "Approval required in System Settings › Login Items"
        )
        XCTAssertEqual(
            L("Approval required in System Settings › Login Items", chinese: true),
            "需要在“系统设置 › 登录项”中批准"
        )
        XCTAssertEqual(L("Open Login Items", chinese: false), "Open Login Items")
        XCTAssertEqual(L("Open Login Items", chinese: true), "打开登录项")
    }

    @MainActor
    func testCLIMenuTitleAndFallbackPathSetup() {
        XCTAssertEqual(AppDelegate.cliMenuTitle(installPath: nil, chinese: false), "Install CLI")
        XCTAssertEqual(
            AppDelegate.cliMenuTitle(installPath: "/usr/local/bin/zmeter", chinese: false),
            "Reinstall CLI"
        )
        XCTAssertEqual(AppDelegate.cliMenuTitle(installPath: nil, chinese: true), "安装 CLI")
        XCTAssertEqual(
            AppDelegate.cliMenuTitle(installPath: "/usr/local/bin/zmeter", chinese: true),
            "重新安装 CLI"
        )
        XCTAssertEqual(L("Add to PATH", chinese: true), "添加到 PATH")
        XCTAssertEqual(L("Copy PATH Command", chinese: true), "复制 PATH 命令")
        XCTAssertEqual(L("Not on PATH", chinese: true), "未在 PATH 中")
        XCTAssertEqual(L("Quick start", chinese: true), "快速开始")

        let fallbackDir = URL(filePath: "/Users/alice/.local/bin", directoryHint: .isDirectory)
        XCTAssertFalse(
            Store.computeCLINeedsPathSetup(
                installPath: nil,
                fallbackDir: fallbackDir,
                pathEnvironment: "/usr/bin"
            )
        )
        XCTAssertFalse(
            Store.computeCLINeedsPathSetup(
                installPath: "/usr/local/bin/zmeter",
                fallbackDir: fallbackDir,
                pathEnvironment: "/usr/bin"
            )
        )
        XCTAssertTrue(
            Store.computeCLINeedsPathSetup(
                installPath: "/Users/alice/.local/bin/zmeter",
                fallbackDir: fallbackDir,
                pathEnvironment: "/usr/local/bin:/usr/bin"
            )
        )
        XCTAssertFalse(
            Store.computeCLINeedsPathSetup(
                installPath: "/Users/alice/.local/bin/zmeter",
                fallbackDir: fallbackDir,
                pathEnvironment: "/usr/local/bin:/Users/alice/.local/bin:/usr/bin"
            )
        )
    }

    @MainActor
    func testLaunchAtLoginTransitionsAndErrorMessageIsolation() {
        let manager = MockLaunchAtLoginManager(status: .notRegistered)
        let store = Store(launchAtLoginManager: manager)

        XCTAssertEqual(store.launchAtLoginState, .disabled)
        XCTAssertFalse(store.launchAtLogin)

        // Seed an existing usage scan error to verify isolation.
        store.errorMessage = "Usage scan timed out"
        let originalError = store.lastError

        // 1. Enable -> requiresApproval leaves errorMessage/lastError untouched.
        manager.registerHandler = {
            manager.status = .requiresApproval
        }
        store.toggleLaunchAtLogin()
        XCTAssertEqual(manager.registerCallCount, 1)
        XCTAssertEqual(store.launchAtLoginState, .requiresApproval)
        XCTAssertFalse(store.launchAtLogin)
        XCTAssertEqual(store.errorMessage, "Usage scan timed out")
        XCTAssertEqual(store.lastError, originalError)

        // 2. Register throws -> .failed(message) without overwriting errorMessage/lastError.
        manager.status = .notRegistered
        manager.registerHandler = {
            throw StubLaunchAtLoginError(message: "Operation not permitted")
        }
        store.toggleLaunchAtLogin()
        XCTAssertEqual(store.launchAtLoginState, .failed("Operation not permitted"))
        XCTAssertFalse(store.launchAtLogin)
        XCTAssertEqual(store.errorMessage, "Usage scan timed out")
        XCTAssertEqual(store.lastError, originalError)

        // 3. Clearing usage scan error does not clear Launch at Login failure.
        store.dismissError()
        XCTAssertNil(store.errorMessage)
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.launchAtLoginState, .failed("Operation not permitted"))

        // 4. Retry succeeds -> .enabled.
        manager.registerHandler = {
            manager.status = .enabled
        }
        store.toggleLaunchAtLogin()
        XCTAssertEqual(store.launchAtLoginState, .enabled)
        XCTAssertTrue(store.launchAtLogin)
        XCTAssertNil(store.errorMessage)

        // 5. Unregister throws -> .failed while preserving live launchAtLogin == true.
        manager.unregisterHandler = {
            throw StubLaunchAtLoginError(message: "Unable to unregister")
        }
        store.toggleLaunchAtLogin()
        XCTAssertEqual(manager.unregisterCallCount, 1)
        XCTAssertEqual(store.launchAtLoginState, .failed("Unable to unregister"))
        XCTAssertTrue(store.launchAtLogin)
        XCTAssertNil(store.errorMessage)

        // 6. Unregister succeeds -> .disabled.
        manager.unregisterHandler = {
            manager.status = .notRegistered
        }
        store.toggleLaunchAtLogin()
        XCTAssertEqual(store.launchAtLoginState, .disabled)
        XCTAssertFalse(store.launchAtLogin)
    }

    @MainActor
    func testLaunchAtLoginRefreshDismissAndOpenLoginItems() {
        let manager = MockLaunchAtLoginManager(status: .notRegistered)
        let store = Store(launchAtLoginManager: manager)

        // Failure is preserved across popover reopens while live status is unchanged.
        manager.registerHandler = {
            throw StubLaunchAtLoginError(message: "Registration blocked")
        }
        store.toggleLaunchAtLogin()
        XCTAssertEqual(store.launchAtLoginState, .failed("Registration blocked"))

        store.refreshLaunchAtLoginStatus()
        XCTAssertEqual(store.launchAtLoginState, .failed("Registration blocked"))

        // Dismiss resets .failed back to live status.
        store.dismissLaunchAtLoginError()
        XCTAssertEqual(store.launchAtLoginState, .disabled)

        // Failure auto-resolves if the user approves/enables externally in System Settings.
        store.toggleLaunchAtLogin()
        XCTAssertEqual(store.launchAtLoginState, .failed("Registration blocked"))
        manager.status = .enabled
        store.refreshLaunchAtLoginStatus()
        XCTAssertEqual(store.launchAtLoginState, .enabled)
        XCTAssertTrue(store.launchAtLogin)

        // Approval state transitions to .enabled when approved in System Settings.
        manager.status = .requiresApproval
        store.refreshLaunchAtLoginStatus()
        XCTAssertEqual(store.launchAtLoginState, .requiresApproval)
        XCTAssertFalse(store.launchAtLogin)

        store.openLoginItemsSettings()
        XCTAssertEqual(manager.openSettingsCallCount, 1)

        manager.status = .enabled
        store.refreshLaunchAtLoginStatus()
        XCTAssertEqual(store.launchAtLoginState, .enabled)
        XCTAssertTrue(store.launchAtLogin)
    }

    func testSwitchStyleAccessibilityValueLocalization() {
        XCTAssertEqual(ZSwitchStyle.accessibilityValueText(isOn: true, chinese: false), "On")
        XCTAssertEqual(ZSwitchStyle.accessibilityValueText(isOn: false, chinese: false), "Off")
        XCTAssertEqual(ZSwitchStyle.accessibilityValueText(isOn: true, chinese: true), "开")
        XCTAssertEqual(ZSwitchStyle.accessibilityValueText(isOn: false, chinese: true), "关")

        XCTAssertEqual(L("Previous year", chinese: false), "Previous year")
        XCTAssertEqual(L("Previous year", chinese: true), "上一年")
        XCTAssertEqual(L("Next year", chinese: false), "Next year")
        XCTAssertEqual(L("Next year", chinese: true), "下一年")
        XCTAssertEqual(L("Opens popup menu", chinese: false), "Opens popup menu")
        XCTAssertEqual(L("Opens popup menu", chinese: true), "打开弹出菜单")
        XCTAssertEqual(L("Select to record entry", chinese: false), "Select to record entry")
        XCTAssertEqual(L("Select to record entry", chinese: true), "选择以记一笔")
        XCTAssertEqual(L("Select to view or record entries", chinese: false), "Select to view or record entries")
        XCTAssertEqual(L("Select to view or record entries", chinese: true), "选择以查看或记录明细")
    }

    func testQuotaSettingsMenuBarAccessibility() {
        let normalEn = QuotaSettingsView.menuBarRowAccessibility(
            providerName: "Claude",
            subtitle: "5h 82% · weekly 64%",
            isSelected: true,
            cannotDeselect: false,
            atCapacity: false,
            chinese: false
        )
        XCTAssertEqual(normalEn.label, "Claude")
        XCTAssertEqual(normalEn.value, "5h 82% · weekly 64%")
        XCTAssertEqual(normalEn.hint, "")
        XCTAssertTrue(normalEn.isSelected)

        let minEn = QuotaSettingsView.menuBarRowAccessibility(
            providerName: "Claude",
            subtitle: "5h 82% · weekly 64%",
            isSelected: true,
            cannotDeselect: true,
            atCapacity: false,
            chinese: false
        )
        XCTAssertEqual(minEn.hint, "Keep 1–3 providers in menu bar")

        let minZh = QuotaSettingsView.menuBarRowAccessibility(
            providerName: "Claude",
            subtitle: "5h 82% · 周 64%",
            isSelected: true,
            cannotDeselect: true,
            atCapacity: false,
            chinese: true
        )
        XCTAssertEqual(minZh.hint, "状态栏至少保留 1 家、最多 3 家")

        let fullEn = QuotaSettingsView.menuBarRowAccessibility(
            providerName: "Gemini",
            subtitle: "5h 90% · weekly 70%",
            isSelected: false,
            cannotDeselect: false,
            atCapacity: true,
            chinese: false
        )
        XCTAssertEqual(fullEn.hint, "Max 3")
        XCTAssertFalse(fullEn.isSelected)

        let fullZh = QuotaSettingsView.menuBarRowAccessibility(
            providerName: "Gemini",
            subtitle: "5h 90% · 周 70%",
            isSelected: false,
            cannotDeselect: false,
            atCapacity: true,
            chinese: true
        )
        XCTAssertEqual(fullZh.hint, "最多 3 家")
    }

    func testQuotaSettingsReorderLabels() {
        XCTAssertEqual(
            QuotaSettingsView.reorderActionLabel(providerName: "Claude", direction: .moveUp, chinese: false),
            "Move up Claude"
        )
        XCTAssertEqual(
            QuotaSettingsView.reorderActionLabel(providerName: "Claude", direction: .moveDown, chinese: false),
            "Move down Claude"
        )
        XCTAssertEqual(
            QuotaSettingsView.reorderActionLabel(providerName: "Claude", direction: .moveUp, chinese: true),
            "上移 Claude"
        )
        XCTAssertEqual(
            QuotaSettingsView.reorderActionLabel(providerName: "Claude", direction: .moveDown, chinese: true),
            "下移 Claude"
        )
    }

    func testSubscriptionHeatmapEmptyDayAccessibilityInfo() {
        let sampleDate = Date(timeIntervalSince1970: 1_776_000_000)
        let emptyDay = SubscriptionHeatmapDay(
            dateKey: "2026-04-12",
            date: sampleDate,
            entries: [],
            expenseCount: 0,
            rentalCount: 0,
            expenseTotal: nil,
            rentalTotal: nil,
            netTotal: nil,
            kind: .empty
        )

        let emptyEn = SubscriptionHeatmapGridView.accessibilityInfo(for: emptyDay, isSelected: false, chinese: false)
        XCTAssertEqual(emptyEn.label, "2026-04-12")
        XCTAssertEqual(emptyEn.value, "No entries")
        XCTAssertEqual(emptyEn.hint, "Select to record entry")
        XCTAssertFalse(emptyEn.isSelected)

        let emptyZh = SubscriptionHeatmapGridView.accessibilityInfo(for: emptyDay, isSelected: false, chinese: true)
        XCTAssertEqual(emptyZh.label, "2026-04-12")
        XCTAssertEqual(emptyZh.value, "暂无记录")
        XCTAssertEqual(emptyZh.hint, "选择以记一笔")
    }

    func testSubscriptionHeatmapMixedDayAccessibilityInfo() {
        let sampleDate = Date(timeIntervalSince1970: 1_776_000_000)
        let entry = SubscriptionLedgerEntry(
            id: UUID(),
            agentID: "claude",
            subscription: AgentSubscription(amount: 140, currency: .cny, cycle: .monthly, startDate: "2026-04-12"),
            dateKey: "2026-04-12"
        )
        let mixedDay = SubscriptionHeatmapDay(
            dateKey: "2026-04-12",
            date: sampleDate,
            entries: [entry],
            expenseCount: 1,
            rentalCount: 1,
            expenseTotal: "¥140",
            rentalTotal: "¥50",
            netTotal: "¥90",
            kind: .mixed(expenseLevel: 2, rentalLevel: 1)
        )

        let mixedEn = SubscriptionHeatmapGridView.accessibilityInfo(for: mixedDay, isSelected: true, chinese: false)
        XCTAssertEqual(mixedEn.label, "2026-04-12")
        XCTAssertEqual(mixedEn.value, "Subscription ¥140, Rental income ¥50")
        XCTAssertEqual(mixedEn.hint, "Select to view or record entries")
        XCTAssertTrue(mixedEn.isSelected)

        let mixedZh = SubscriptionHeatmapGridView.accessibilityInfo(for: mixedDay, isSelected: true, chinese: true)
        XCTAssertEqual(mixedZh.label, "2026-04-12")
        XCTAssertEqual(mixedZh.value, "订阅 ¥140，出租收益 ¥50")
        XCTAssertEqual(mixedZh.hint, "选择以查看或记录明细")
        XCTAssertTrue(mixedZh.isSelected)

        let staticCell = SubscriptionHeatmapGridView.accessibilityInfo(
            for: mixedDay,
            isSelected: false,
            interactive: false,
            chinese: false
        )
        XCTAssertEqual(staticCell.hint, "")
    }

    private func makeHourlyService(
        clock: HourlyMockClock,
        handler: @escaping ([String], String) -> Data
    ) throws -> TokscaleService {
        let suiteName = "ZMeterTests.TokscaleHourly.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        return TokscaleService(
            userDefaults: defaults,
            now: { clock.now() },
            tokscaleCandidatePaths: ["/mock/tokscale"],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            shellWhichProvider: { _ in nil },
            isExecutableFile: { $0 == "/mock/tokscale" },
            commandRunner: { argv, _, _, _ in
                clock.record(argv)
                let hourKey = self.localHourKey(for: clock.now())
                return handler(argv, hourKey)
            }
        )
    }

    private func clientFilterArgument(in argv: [String]) -> String? {
        guard let flagIndex = argv.firstIndex(of: "-c"), flagIndex + 1 < argv.count else {
            return nil
        }
        return argv[flagIndex + 1]
    }

    func testIsValidClientFilterAllowlist() {
        XCTAssertTrue(TokscaleService.isValidClientFilter("claude"))
        XCTAssertTrue(TokscaleService.isValidClientFilter("codex"))
        XCTAssertTrue(TokscaleService.isValidClientFilter("antigravity-cli"))
        XCTAssertTrue(TokscaleService.isValidClientFilter("z.ai"))
        XCTAssertTrue(TokscaleService.isValidClientFilter("open_code"))
        XCTAssertTrue(TokscaleService.isValidClientFilter("a"))
        XCTAssertTrue(TokscaleService.isValidClientFilter(String(repeating: "a", count: 64)))

        XCTAssertFalse(TokscaleService.isValidClientFilter(""))
        XCTAssertFalse(TokscaleService.isValidClientFilter("-"))
        XCTAssertFalse(TokscaleService.isValidClientFilter("-h"))
        XCTAssertFalse(TokscaleService.isValidClientFilter("--version"))
        XCTAssertFalse(TokscaleService.isValidClientFilter(".claude"))
        XCTAssertFalse(TokscaleService.isValidClientFilter("_claude"))
        XCTAssertFalse(TokscaleService.isValidClientFilter("claude codex"))
        XCTAssertFalse(TokscaleService.isValidClientFilter("claude\n"))
        XCTAssertFalse(TokscaleService.isValidClientFilter("claude\0"))
        XCTAssertFalse(TokscaleService.isValidClientFilter("claudé"))
        XCTAssertFalse(TokscaleService.isValidClientFilter(String(repeating: "a", count: 65)))
    }

    func testFetchCurrentHourRejectsInvalidClientFiltersAndDeduplicates() throws {
        let clock = HourlyMockClock(fixedMiddayDate())
        let service = try makeHourlyService(clock: clock) { argv, hourKey in
            if let client = self.clientFilterArgument(in: argv) {
                return self.makeHourlyJSON(
                    hour: hourKey,
                    clients: [client],
                    models: ["model-\(client)"],
                    tokens: 500,
                    messages: 2
                )
            }
            return self.makeHourlyJSON(
                hour: hourKey,
                clients: [
                    "--version",
                    "-h",
                    "claude",
                    "claude",
                    "bad client",
                    "codex",
                    "antigravity-cli",
                    "codex",
                    ".hidden"
                ],
                models: ["claude-opus-4-6"],
                tokens: 1500,
                messages: 6
            )
        }

        let done = expectation(description: "fetchCurrentHour sanitizes and deduplicates")
        var entries: [HourlyJSON.Entry] = []
        service.fetchCurrentHour(includePerClientBreakdown: true) { result in
            entries = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        let filteredArgs = clock.calls().compactMap { clientFilterArgument(in: $0) }
        XCTAssertEqual(Set(filteredArgs), ["claude", "codex", "antigravity-cli"])
        XCTAssertEqual(filteredArgs.count, 3, "Duplicate and invalid clients must not invoke extra subprocesses")
        XCTAssertTrue(filteredArgs.allSatisfy { !$0.hasPrefix("-") })
        XCTAssertEqual(entries.flatMap(\.clients), ["claude", "codex", "antigravity-cli"])
    }

    func testFetchCurrentHourFallsBackWhenFilteredToZeroOrOneClient() throws {
        let clockAllInvalid = HourlyMockClock(fixedMiddayDate())
        let allInvalidService = try makeHourlyService(clock: clockAllInvalid) { _, hourKey in
            self.makeHourlyJSON(
                hour: hourKey,
                clients: ["--version", "-h", "bad client"],
                models: ["claude-opus-4-6"],
                tokens: 600,
                messages: 2
            )
        }

        let invalidDone = expectation(description: "all invalid clients fall back without -c")
        var invalidEntries: [HourlyJSON.Entry] = []
        allInvalidService.fetchCurrentHour(includePerClientBreakdown: true) { result in
            invalidEntries = result
            invalidDone.fulfill()
        }
        wait(for: [invalidDone], timeout: 5)

        XCTAssertEqual(clockAllInvalid.calls().count, 1)
        XCTAssertTrue(clockAllInvalid.calls().allSatisfy { !$0.contains("-c") })
        XCTAssertEqual(invalidEntries.count, 1)

        let clockSingleValid = HourlyMockClock(fixedMiddayDate())
        let singleValidService = try makeHourlyService(clock: clockSingleValid) { _, hourKey in
            self.makeHourlyJSON(
                hour: hourKey,
                clients: ["claude", "claude", "--version"],
                models: ["claude-opus-4-6"],
                tokens: 700,
                messages: 3
            )
        }

        let singleDone = expectation(description: "single valid unique client skips -c fan-out")
        var singleEntries: [HourlyJSON.Entry] = []
        singleValidService.fetchCurrentHour(includePerClientBreakdown: true) { result in
            singleEntries = result
            singleDone.fulfill()
        }
        wait(for: [singleDone], timeout: 5)

        XCTAssertEqual(clockSingleValid.calls().count, 1)
        XCTAssertTrue(clockSingleValid.calls().allSatisfy { !$0.contains("-c") })
        XCTAssertEqual(singleEntries.count, 1)
    }

    func testFetchCurrentHourCapsOversizedClientList() throws {
        let clock = HourlyMockClock(fixedMiddayDate())
        let oversizedClients = (1 ... 25).map { String(format: "client-%02d", $0) }
        let service = try makeHourlyService(clock: clock) { argv, hourKey in
            if let client = self.clientFilterArgument(in: argv) {
                return self.makeHourlyJSON(
                    hour: hourKey,
                    clients: [client],
                    models: ["m1"],
                    tokens: 100,
                    messages: 1
                )
            }
            return self.makeHourlyJSON(
                hour: hourKey,
                clients: oversizedClients,
                models: ["m1"],
                tokens: 2500,
                messages: 25
            )
        }

        let done = expectation(description: "fetchCurrentHour caps oversized client list")
        var entries: [HourlyJSON.Entry] = []
        service.fetchCurrentHour(includePerClientBreakdown: true) { result in
            entries = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        let expectedCapped = Array(oversizedClients.prefix(TokscaleService.maxPerClientHourlyQueries))
        let filteredArgs = clock.calls().compactMap { clientFilterArgument(in: $0) }
        XCTAssertEqual(filteredArgs.count, TokscaleService.maxPerClientHourlyQueries)
        XCTAssertEqual(Set(filteredArgs), Set(expectedCapped))
        XCTAssertEqual(entries.flatMap(\.clients), expectedCapped)
    }

    func testFetchCurrentHourBreakdownSanitizesDeduplicatesAndCapsClients() throws {
        let clock = HourlyMockClock(fixedMiddayDate())
        let service = try makeHourlyService(clock: clock) { argv, hourKey in
            let client = self.clientFilterArgument(in: argv) ?? "unknown"
            return self.makeHourlyJSON(
                hour: hourKey,
                clients: [client],
                models: ["m1"],
                tokens: 100,
                messages: 1
            )
        }

        let rawClients = ["--version", "-h", "client-01", "client-01", "bad\0id"]
            + (1 ... 20).map { String(format: "client-%02d", $0) }

        let done = expectation(description: "fetchCurrentHourBreakdown sanitizes and caps")
        var entries: [HourlyJSON.Entry] = []
        service.fetchCurrentHourBreakdown(for: rawClients) { result in
            entries = result
            done.fulfill()
        }
        wait(for: [done], timeout: 5)

        let expectedCapped = (1 ... TokscaleService.maxPerClientHourlyQueries)
            .map { String(format: "client-%02d", $0) }
        let filteredArgs = clock.calls().compactMap { clientFilterArgument(in: $0) }
        XCTAssertEqual(filteredArgs.count, TokscaleService.maxPerClientHourlyQueries)
        XCTAssertEqual(Set(filteredArgs), Set(expectedCapped))
        XCTAssertEqual(entries.flatMap(\.clients), expectedCapped)
    }

    func testRegisteredKeychainAndLocalConfigAPIKeysAreRedactedAutomatically() throws {
        defer { ZMeterLogger.registerSensitiveValue(nil, forKey: KeychainStore.glmAccount) }

        let dir = try makeTempDir()
        let configURL = dir.appending(component: "config.json")
        let localKey = "fedcba0987654321.LocalSecret4321"
        try #"{"model":{"main":{"apiKey":"\#(localKey)"}}}"#.write(to: configURL, atomically: true, encoding: .utf8)

        let keychain = InMemoryAPIKeyStore()
        let suiteName = "ZMeterTests.RedactKey.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = TokscaleService(
            keychain: keychain,
            localConfigURL: configURL,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { [:] },
            shellWhichProvider: { _ in nil }
        )

        let keychainKey = "1234567890abcdef.InertSecret9876"
        XCTAssertTrue(service.saveAPIKeyToKeychain(keychainKey))

        let redactedBare = ZMeterLogger.redact("tokscale failed for \(keychainKey) on retry")
        XCTAssertFalse(redactedBare.contains(keychainKey))
        XCTAssertTrue(redactedBare.contains("[REDACTED]"))

        let logger = ZMeterLogger(logURL: dir.appending(component: "redact.log"), homePath: "/Users/alice")
        logger.error("raw failure \(keychainKey)", category: "quota", stage: "tokscale")
        let recent = logger.recentLines(maxLines: 5).joined(separator: "\n")
        XCTAssertFalse(recent.contains(keychainKey))
        XCTAssertTrue(recent.contains("[REDACTED]"))

        let bundle = logger.exportDiagnosticBundle(
            quotaHealth: QuotaHealthState(sources: [], isStale: false, isDismissed: false),
            lastSuccessfulQuotaFetch: nil,
            errorMessage: "failed with \(keychainKey)"
        )
        XCTAssertFalse(bundle.contains(keychainKey))

        XCTAssertTrue(service.deleteAPIKeyFromKeychain())
        let redactedLocal = ZMeterLogger.redact("config token \(localKey) leaked")
        XCTAssertFalse(redactedLocal.contains(localKey))
        XCTAssertTrue(redactedLocal.contains("[REDACTED]"))
    }

    func testScanErrorRedactsSecretsAndUsernames() {
        let execError = ScanError.from(
            .executionFailed(exitCode: 1, message: "GLM_API_KEY=InertMarker1234 /Users/alice/.config"),
            chinese: false
        )
        XCTAssertFalse(execError.technicalDetails?.contains("InertMarker1234") == true)
        XCTAssertFalse(execError.technicalDetails?.contains("/Users/alice") == true)
        XCTAssertTrue(execError.technicalDetails?.contains("[REDACTED]") == true)

        let timeoutError = ScanError.from(
            .timedOut(tool: "tokscale", seconds: 15, stderr: "Bearer InertToken99 /Users/alice"),
            chinese: false
        )
        XCTAssertFalse(timeoutError.technicalDetails?.contains("InertToken99") == true)
        XCTAssertFalse(timeoutError.technicalDetails?.contains("/Users/alice") == true)
        XCTAssertTrue(timeoutError.technicalDetails?.contains("[REDACTED]") == true)

        let genericNSError = NSError(
            domain: "ZMeterTests",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "Failed reading /Users/alice with Bearer GenericSecret88"]
        )
        let genericScan = ScanError.from(genericNSError, chinese: false)
        XCTAssertFalse(genericScan.summary.contains("GenericSecret88"))
        XCTAssertFalse(genericScan.summary.contains("/Users/alice"))
        XCTAssertFalse(genericScan.technicalDetails?.contains("GenericSecret88") == true)
        XCTAssertFalse(genericScan.technicalDetails?.contains("/Users/alice") == true)
    }

    private func makeTestWindowQuota(_ name: String) -> ProviderQuota {
        ProviderQuota(
            provider: name,
            plan: "Pro",
            sessionRemainingPercent: 80,
            sessionResetsAt: nil,
            weeklyRemainingPercent: 60,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "5h", remainingPercent: 80, remainingLabel: nil, resetsAt: nil),
                QuotaMetricItem(label: "Weekly", remainingPercent: 60, remainingLabel: nil, resetsAt: nil)
            ]
        )
    }

    private func makeTestNonWindowQuota(_ name: String) -> ProviderQuota {
        ProviderQuota(
            provider: name,
            plan: "Individual",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [QuotaMetricItem(label: "Chat", remainingPercent: 100, remainingLabel: nil, resetsAt: nil)]
        )
    }

    func testHiddenProviderSettingsUncustomizedFiltering() {
        let detected = [
            makeTestWindowQuota("Z.ai"),
            makeTestWindowQuota("Google One"),
            makeTestWindowQuota("Claude"),
            makeTestNonWindowQuota("Copilot")
        ]
        let subContext = QuotaDefaultContext(subscribedProviderKeys: ["z.ai", "google-one"])

        var settings = QuotaDisplaySettings.default
        settings.hideProvider("github-copilot")
        XCTAssertEqual(settings.hiddenProviderKeys, ["copilot"])
        XCTAssertTrue(settings.isProviderHidden("copilot"))
        XCTAssertTrue(settings.isProviderHidden("github-copilot"))
        XCTAssertFalse(settings.hasCustomized)

        settings.toggleTodayCardProvider("copilot", detected: detected, context: subContext)
        XCTAssertFalse(settings.hasCustomized)
        XCTAssertTrue(settings.todayCardProviderKeys.isEmpty)

        settings.hideProvider("z.ai")
        XCTAssertEqual(settings.hiddenProviderKeys, ["copilot", "z.ai"])
        XCTAssertFalse(settings.hasCustomized)
        XCTAssertEqual(
            settings.resolvedStatusBarQuotas(from: detected, context: subContext).map(\.canonicalKey),
            ["google-one"]
        )
        settings.toggleStatusBarProvider("z.ai", detected: detected, context: subContext)
        XCTAssertFalse(settings.hasCustomized)
    }

    func testHiddenProviderSettingsCustomizedAndUnhide() {
        let detected = [
            makeTestWindowQuota("Z.ai"),
            makeTestWindowQuota("Google One"),
            makeTestWindowQuota("Claude"),
            makeTestNonWindowQuota("Copilot")
        ]
        var customized = QuotaDisplaySettings(
            statusBarProviderKeys: ["z.ai", "google-one"],
            todayCardProviderKeys: ["copilot", "claude"],
            hiddenProviderKeys: ["github-copilot"],
            hasCustomized: true
        )
        XCTAssertEqual(customized.hiddenProviderKeys, ["copilot"])
        XCTAssertEqual(customized.todayCardProviderKeys, ["claude"])
        XCTAssertEqual(customized.resolvedTodayCardQuotas(from: detected).map(\.canonicalKey), ["claude"])
        XCTAssertEqual(
            customized.activeTrackedQuotas(from: detected).map(\.canonicalKey),
            ["z.ai", "google-one", "claude"]
        )

        customized.hideProvider("z.ai")
        XCTAssertEqual(customized.statusBarProviderKeys, ["google-one"])
        XCTAssertEqual(customized.resolvedStatusBarQuotas(from: detected).map(\.canonicalKey), ["google-one"])
        XCTAssertEqual(customized.activeTrackedQuotas(from: detected).map(\.canonicalKey), ["google-one", "claude"])

        customized.unhideProvider("copilot")
        XCTAssertEqual(customized.hiddenProviderKeys, ["z.ai"])
        XCTAssertFalse(customized.todayCardProviderKeys.contains("copilot"))
        XCTAssertEqual(customized.resolvedTodayCardQuotas(from: detected).map(\.canonicalKey), ["claude"])

        customized.unhideAllProviders()
        XCTAssertTrue(customized.hiddenProviderKeys.isEmpty)
        XCTAssertEqual(customized.statusBarProviderKeys, ["google-one"])
        XCTAssertEqual(customized.todayCardProviderKeys, ["claude"])
    }

    func testHiddenProviderPersistenceAndLegacyDecode() throws {
        var customized = QuotaDisplaySettings(
            statusBarProviderKeys: ["google-one"],
            todayCardProviderKeys: ["claude"],
            hasCustomized: true
        )
        customized.hideProvider("copilot")
        let suiteName = "ZMeterHiddenQuotaTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        QuotaDisplayPersistence.save(customized, to: defaults)
        let loaded = QuotaDisplayPersistence.load(from: defaults)
        XCTAssertEqual(loaded, customized)
        XCTAssertEqual(loaded.hiddenProviderKeys, ["copilot"])

        let conflictingJSON = """
        {
          "statusBarStyle": "rings",
          "statusBarProviderKeys": ["z.ai", "google-one"],
          "todayCardProviderKeys": ["copilot", "claude"],
          "hiddenProviderKeys": ["z.ai", "github-copilot"],
          "hasCustomized": true
        }
        """
        let sanitizedDecoded = try JSONDecoder().decode(
            QuotaDisplaySettings.self,
            from: Data(conflictingJSON.utf8)
        )
        XCTAssertEqual(sanitizedDecoded.hiddenProviderKeys, ["z.ai", "copilot"])
        XCTAssertEqual(sanitizedDecoded.statusBarProviderKeys, ["google-one"])
        XCTAssertEqual(sanitizedDecoded.todayCardProviderKeys, ["claude"])

        let legacyJSON = """
        {"statusBarStyle":"rings","statusBarProviderKeys":["z.ai"],"todayCardProviderKeys":[],"hasCustomized":true}
        """
        let legacyDecoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacyDecoded.hiddenProviderKeys, [])
    }

    @MainActor
    func testStoreHideAndUnhideQuotaProviders() {
        let savedQuotaSettings = QuotaDisplayPersistence.load()
        defer { QuotaDisplayPersistence.save(savedQuotaSettings) }

        let store = Store()
        let copilot = ProviderQuota(
            provider: "Copilot",
            plan: "Individual",
            sessionRemainingPercent: nil,
            sessionResetsAt: nil,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: [
                QuotaMetricItem(label: "Chat", remainingPercent: 100, remainingLabel: nil, resetsAt: nil)
            ]
        )
        store.quotas = makeMenuBarTestQuotas() + [copilot]
        store.quotaSettings = QuotaDisplaySettings(
            statusBarStyle: .rings,
            ringStyle: .rainbowSegments,
            statusBarProviderKeys: ["z.ai", "google-one"],
            todayCardProviderKeys: ["copilot"],
            hasCustomized: true
        )

        var stateEmissions = 0
        let cancellable = store.statusBarState.objectWillChange.sink { stateEmissions += 1 }
        defer { cancellable.cancel() }

        // Hiding non-window Copilot removes it from Today/active quotas without emitting StatusBarState changes
        store.hideQuotaProvider("copilot")
        XCTAssertEqual(store.quotaSettings.hiddenProviderKeys, ["copilot"])
        XCTAssertTrue(store.todayCardQuotas.isEmpty)
        XCTAssertEqual(store.activeQuotas.map(\.canonicalKey), ["z.ai", "google-one"])
        XCTAssertEqual(stateEmissions, 0)

        // Hiding an active menu bar provider updates statusBarQuotas and emits StatusBarState once
        store.hideQuotaProvider("z.ai")
        XCTAssertEqual(store.statusBarQuotas.map(\.canonicalKey), ["google-one"])
        XCTAssertEqual(stateEmissions, 1)

        store.unhideQuotaProvider("copilot")
        XCTAssertEqual(store.quotaSettings.hiddenProviderKeys, ["z.ai"])
        XCTAssertTrue(store.todayCardQuotas.isEmpty)

        store.unhideAllQuotaProviders()
        XCTAssertTrue(store.quotaSettings.hiddenProviderKeys.isEmpty)
        XCTAssertEqual(store.statusBarQuotas.map(\.canonicalKey), ["google-one"])
    }

    func testQuotaSettingsViewActionAndOverflowLabels() {
        XCTAssertEqual(QuotaSettingsView.hideActionLabel(providerName: "Copilot", chinese: false), "Hide Copilot")
        XCTAssertEqual(QuotaSettingsView.hideActionLabel(providerName: "Copilot", chinese: true), "隐藏 Copilot")
        XCTAssertEqual(
            QuotaSettingsView.unhideActionLabel(providerName: "Copilot", chinese: false), "Restore Copilot"
        )
        XCTAssertEqual(
            QuotaSettingsView.unhideActionLabel(providerName: "Copilot", chinese: true), "恢复 Copilot"
        )
        XCTAssertEqual(
            QuotaSettingsView.moreMenuBarCandidatesLabel(count: 3, atCapacity: false, chinese: false),
            "Show 3 more"
        )
        XCTAssertEqual(
            QuotaSettingsView.moreMenuBarCandidatesLabel(count: 3, atCapacity: true, chinese: false),
            "3 more available"
        )
        XCTAssertEqual(
            QuotaSettingsView.moreMenuBarCandidatesLabel(count: 3, atCapacity: false, chinese: true),
            "展开其余 3 项"
        )
        XCTAssertEqual(
            QuotaSettingsView.moreMenuBarCandidatesLabel(count: 3, atCapacity: true, chinese: true),
            "其余 3 项可用"
        )
        XCTAssertEqual(QuotaSettingsView.hiddenProvidersLabel(count: 2, chinese: false), "2 hidden")
        XCTAssertEqual(QuotaSettingsView.hiddenProvidersLabel(count: 2, chinese: true), "已隐藏 2 项")
    }

    func testQuotaSettingsViewTopBarSummaryLabels() {
        struct LabelCase {
            let enabled: Int
            let available: Int
            let hasMenuBar: Bool
            let chinese: Bool
            let expected: String
        }
        let cases = [
            LabelCase(enabled: 1, available: 2, hasMenuBar: true, chinese: false, expected: "+2 more"),
            LabelCase(enabled: 1, available: 2, hasMenuBar: true, chinese: true, expected: "可选 +2"),
            LabelCase(enabled: 1, available: 0, hasMenuBar: true, chinese: false, expected: "1 active"),
            LabelCase(enabled: 1, available: 0, hasMenuBar: true, chinese: true, expected: "已开启 1"),
            LabelCase(enabled: 0, available: 3, hasMenuBar: true, chinese: false, expected: "3 available"),
            LabelCase(enabled: 0, available: 3, hasMenuBar: true, chinese: true, expected: "3 项可选"),
            LabelCase(enabled: 0, available: 0, hasMenuBar: true, chinese: false, expected: "All in menu bar"),
            LabelCase(enabled: 0, available: 0, hasMenuBar: true, chinese: true, expected: "均已在状态栏"),
            LabelCase(enabled: 0, available: 0, hasMenuBar: false, chinese: false, expected: "None available"),
            LabelCase(enabled: 0, available: 0, hasMenuBar: false, chinese: true, expected: "暂无可补充项")
        ]
        for item in cases {
            XCTAssertEqual(
                QuotaSettingsView.topBarSummaryLabel(
                    enabledCount: item.enabled,
                    availableCount: item.available,
                    hasMenuBarQuotas: item.hasMenuBar,
                    chinese: item.chinese
                ),
                item.expected
            )
        }
    }

    @MainActor
    func testQuotaSettingsViewCompactionHeights() {
        func measureHeight(store: Store) -> CGFloat {
            let hosting = NSHostingView(
                rootView: QuotaSettingsView()
                    .environmentObject(store)
                    .frame(width: ZMetrics.popoverWidth - ZMetrics.contentPadding * 2)
            )
            hosting.layoutSubtreeIfNeeded()
            return hosting.fittingSize.height
        }

        let store = Store()
        store.quotas = [
            makeTestWindowQuota("Z.ai"), makeTestWindowQuota("Google One"), makeTestWindowQuota("Claude"),
            makeTestWindowQuota("Codex"), makeTestWindowQuota("Kimi"),
            makeTestNonWindowQuota("Copilot"), makeTestNonWindowQuota("Cursor"), makeTestNonWindowQuota("MiniMax")
        ]

        store.quotaSettings = QuotaDisplaySettings(
            statusBarProviderKeys: ["z.ai", "google-one"], todayCardProviderKeys: [], hasCustomized: true
        )
        let collapsedHeight = measureHeight(store: store)

        store.quotaSettings = QuotaDisplaySettings(
            statusBarProviderKeys: ["z.ai", "google-one"],
            todayCardProviderKeys: ["copilot", "cursor", "minimax"],
            hasCustomized: true
        )
        XCTAssertLessThan(collapsedHeight, measureHeight(store: store))

        let smallStore = Store()
        smallStore.quotas = [
            makeTestWindowQuota("Z.ai"), makeTestWindowQuota("Google One"), makeTestNonWindowQuota("Copilot")
        ]
        smallStore.quotaSettings = QuotaDisplaySettings(
            statusBarProviderKeys: ["z.ai", "google-one"], todayCardProviderKeys: ["copilot"], hasCustomized: true
        )
        let copilotEnabledHeight = measureHeight(store: smallStore)
        smallStore.quotaSettings = QuotaDisplaySettings(
            statusBarProviderKeys: ["z.ai", "google-one"],
            todayCardProviderKeys: [],
            hiddenProviderKeys: ["copilot"],
            hasCustomized: true
        )
        XCTAssertLessThan(measureHeight(store: smallStore), copilotEnabledHeight)
    }

    // MARK: - Equatable input diffing & gated cache/widget sinks

    private final class DiffingTestHarness {
        let store: Store
        let clock: HourlyMockClock
        let snapshotCache: SnapshotCache
        let widgetStore: WidgetSnapshotStore
        private let buildsReader: () -> Int
        private let reloadsReader: () -> Int

        var recordedBuildCount: Int { buildsReader() }
        var recordedWidgetReloadCount: Int { reloadsReader() }

        @MainActor
        init(
            initialTime: Date,
            defaults: UserDefaults,
            rootDir: URL
        ) {
            let clock = HourlyMockClock(initialTime)
            self.clock = clock
            let cacheURL = rootDir.appending(component: "snapshot.json", directoryHint: .notDirectory)
            let widgetURL = rootDir.appending(component: "widget-snapshot.json", directoryHint: .notDirectory)
            let cache = SnapshotCache(cacheURL: cacheURL)
            let widgetStore = WidgetSnapshotStore(fileURL: widgetURL)
            snapshotCache = cache
            self.widgetStore = widgetStore

            let counterLock = NSLock()
            var localBuilds = 0
            var localReloads = 0
            buildsReader = { counterLock.withLock { localBuilds } }
            reloadsReader = { counterLock.withLock { localReloads } }
            let reloader = DebouncedWidgetReloader(
                debounceInterval: 0,
                minimumReloadInterval: 0,
                now: { clock.now() },
                reloadHandler: { counterLock.withLock { localReloads += 1 } }
            )
            store = Store(
                defaults: defaults,
                now: { clock.now() },
                snapshotCache: cache,
                snapshotBuilder: { baseJSON, autoclaw, deveco, t3Summary, antigravity in
                    counterLock.withLock { localBuilds += 1 }
                    return SnapshotBuilder.build(
                        from: baseJSON,
                        autoclaw: autoclaw,
                        deveco: deveco,
                        t3: t3Summary,
                        antigravity: antigravity,
                        now: clock.now()
                    )
                },
                widgetSnapshotStore: widgetStore,
                widgetReloader: reloader
            )
        }
    }

    @MainActor
    private func makeDiffingHarness(initialTime: Date) throws -> DiffingTestHarness {
        let rootDir = try makeTempDir()
        let suiteName = "ZMeterTests.Diffing.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return DiffingTestHarness(initialTime: initialTime, defaults: defaults, rootDir: rootDir)
    }

    private func makeDiffingGraph(dayKey: String, tokens: Int) -> GraphJSON {
        GraphJSON(
            summary: GraphJSON.Summary(totalTokens: tokens),
            contributions: [
                GraphJSON.Contribution(
                    date: dayKey,
                    totals: GraphJSON.Totals(tokens: tokens, messages: 1),
                    clients: [
                        GraphJSON.ClientRow(
                            client: "claude",
                            modelId: "claude-opus-4-6",
                            tokens: GraphJSON.TokenBreakdown(
                                input: tokens,
                                output: 0,
                                cacheRead: 0,
                                cacheWrite: 0,
                                reasoning: 0
                            )
                        )
                    ]
                )
            ]
        )
    }

    private struct DiffingReaderPayloads {
        let autoclaw: AutoClawSummary
        let deveco: DevecoSummary
        let t3Summary: T3Summary
        let antigravity: AntigravitySummary
        let omp: OmpSummary
        let openChamber: OpenChamberSummary

        @MainActor
        func apply(to store: Store) {
            store.applyAutoClawSummary(autoclaw)
            store.applyDevecoSummary(deveco)
            store.applyT3Summary(t3Summary)
            store.applyAntigravitySummary(antigravity)
            store.applyOmpSummary(omp)
            store.applyOpenChamberSummary(openChamber)
        }
    }

    private func makeDiffingReaderPayloads(dayKey: String) -> DiffingReaderPayloads {
        var autoclaw = AutoClawSummary()
        autoclaw.daily[dayKey] = [
            "zai_auto": DayModelUsage(messages: 1, input: 100, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        ]
        var deveco = DevecoSummary()
        deveco.daily[dayKey] = [
            "glm-5": DayModelUsage(messages: 1, input: 50, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        ]
        var t3Summary = T3Summary()
        t3Summary.daily[dayKey] = [
            "claude-sonnet": DayModelUsage(messages: 1, input: 75, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        ]
        var antigravity = AntigravitySummary()
        antigravity.daily[dayKey] = [
            "gemini-4-neon-high": DayModelUsage(
                messages: 1, input: 125, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
            )
        ]
        return DiffingReaderPayloads(
            autoclaw: autoclaw,
            deveco: deveco,
            t3Summary: t3Summary,
            antigravity: antigravity,
            omp: OmpSummary(liveModels: ["claude-opus-4-6"]),
            openChamber: OpenChamberSummary()
        )
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 5.0,
        description: String,
        condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTFail("Timed out waiting for \(description)")
    }

    @MainActor
    func testStoreIdleRefreshSkipsRedundantBuildsAndSinkWrites() throws {
        let initialTime = Date(timeIntervalSince1970: 1_775_800_000)
        let harness = try makeDiffingHarness(initialTime: initialTime)
        let dayKey = localDayString(for: initialTime)
        let graph = makeDiffingGraph(dayKey: dayKey, tokens: 500)
        let readers = makeDiffingReaderPayloads(dayKey: dayKey)

        harness.store.applyBaseJSON(graph)
        readers.apply(to: harness.store)
        waitUntil(description: "initial snapshot and cache write") {
            harness.store.snapshot?.today.tokens == 850
                && !harness.store.hasPendingFlush
                && harness.snapshotCache.read()?.today.tokens == 850
                && harness.widgetStore.load()?.tokenTotals?.todayTokens == 850
                && harness.recordedWidgetReloadCount >= 1
        }
        harness.widgetStore.waitForPendingWrites()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let initialBuildCount = harness.recordedBuildCount
        let initialWidgetReloads = harness.recordedWidgetReloadCount
        let initialCacheDate = try XCTUnwrap(harness.snapshotCache.read()?.generatedAt)
        let initialWidgetDate = try XCTUnwrap(harness.widgetStore.load()?.generatedAt)

        // Second cycle with identical inputs 60s later must skip builds and sink writes.
        let secondTime = initialTime.addingTimeInterval(60)
        harness.clock.setTime(secondTime)
        harness.store.applyBaseJSON(graph)
        readers.apply(to: harness.store)
        harness.widgetStore.waitForPendingWrites()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        XCTAssertEqual(harness.recordedBuildCount, initialBuildCount)
        XCTAssertEqual(harness.recordedWidgetReloadCount, initialWidgetReloads)
        XCTAssertEqual(harness.snapshotCache.read()?.generatedAt, initialCacheDate)
        XCTAssertEqual(harness.widgetStore.load()?.generatedAt, initialWidgetDate)
        XCTAssertEqual(harness.store.lastRefresh, secondTime)

        // Clearing an error on an unchanged graph must still notify onUpdate without rebuilding.
        var updateCalls = 0
        harness.store.onUpdate = { updateCalls += 1 }
        harness.store.errorMessage = "transient failure"
        harness.store.applyBaseJSON(graph)
        XCTAssertNil(harness.store.errorMessage)
        XCTAssertEqual(updateCalls, 1)
        XCTAssertEqual(harness.recordedBuildCount, initialBuildCount)
    }

    @MainActor
    func testStoreAntigravityHeartbeatSkipsSnapshotRebuildAndWidgetWrite() throws {
        let initialTime = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let harness = try makeDiffingHarness(initialTime: initialTime)
        let dayKey = localDayString(for: initialTime)
        let graph = makeDiffingGraph(dayKey: dayKey, tokens: 400)

        let firstWrite = Date().addingTimeInterval(-120)
        var antigravitySummary = AntigravitySummary()
        antigravitySummary.daily[dayKey] = [
            "gemini-4-neon-high": DayModelUsage(
                messages: 1, input: 200, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0
            )
        ]
        antigravitySummary.lastWrite = firstWrite

        harness.store.applyBaseJSON(graph)
        harness.store.applyAntigravitySummary(antigravitySummary)
        waitUntil(description: "initial antigravity snapshot settled") {
            harness.store.snapshot?.today.tokens == 600
                && !harness.store.hasPendingFlush
                && harness.widgetStore.load()?.tokenTotals?.todayTokens == 600
                && harness.recordedWidgetReloadCount >= 1
        }
        harness.widgetStore.waitForPendingWrites()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let initialBuilds = harness.recordedBuildCount
        let initialReloads = harness.recordedWidgetReloadCount
        let initialWidgetDate = try XCTUnwrap(harness.widgetStore.load()?.generatedAt)

        // Advance only lastWrite while daily stays identical.
        let secondWrite = Date().addingTimeInterval(-10)
        harness.clock.setTime(initialTime.addingTimeInterval(60))
        antigravitySummary.lastWrite = secondWrite
        harness.store.applyAntigravitySummary(antigravitySummary)
        waitUntil(description: "working-only flush updated liveAgents") {
            !harness.store.hasPendingFlush
                && harness.store.liveAgents.first(where: { $0.id == AntigravityReader.clientID })?.lastActivity
                == secondWrite
        }

        XCTAssertEqual(harness.recordedBuildCount, initialBuilds)
        XCTAssertEqual(harness.recordedWidgetReloadCount, initialReloads)
        XCTAssertEqual(harness.widgetStore.load()?.generatedAt, initialWidgetDate)
    }

    @MainActor
    func testStoreCalendarDayRolloverRebuildsSnapshotAndUpdatesSinks() throws {
        let calendar = Calendar.current
        let beforeMidnight = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 4, day: 10, hour: 23, minute: 55, second: 0
        )))
        let afterMidnight = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 4, day: 11, hour: 0, minute: 5, second: 0
        )))
        let harness = try makeDiffingHarness(initialTime: beforeMidnight)
        let graph = makeDiffingGraph(dayKey: "2026-04-10", tokens: 500)

        harness.store.applyBaseJSON(graph)
        waitUntil(description: "pre-midnight snapshot built and persisted") {
            harness.store.snapshot?.today.tokens == 500
                && harness.snapshotCache.read()?.today.tokens == 500
                && harness.widgetStore.load()?.tokenTotals?.todayTokens == 500
                && harness.recordedWidgetReloadCount == 1
        }
        XCTAssertEqual(harness.recordedBuildCount, 1)
        XCTAssertEqual(harness.recordedWidgetReloadCount, 1)

        // Cross midnight with identical GraphJSON: Store must rebuild and update both sinks.
        harness.clock.setTime(afterMidnight)
        harness.store.applyBaseJSON(graph)
        waitUntil(description: "post-midnight snapshot rebuilt and persisted") {
            harness.store.snapshot?.today.tokens == 0
                && harness.snapshotCache.read()?.today.tokens == 0
                && harness.widgetStore.load()?.tokenTotals?.todayTokens == 0
                && harness.recordedWidgetReloadCount == 2
        }

        XCTAssertEqual(harness.recordedBuildCount, 2)
        XCTAssertEqual(harness.recordedWidgetReloadCount, 2)
        XCTAssertEqual(harness.snapshotCache.read()?.generatedAt, afterMidnight)
        XCTAssertEqual(harness.widgetStore.load()?.generatedAt, afterMidnight)
    }

    @MainActor
    func testStorePersistSnapshotCacheRefreshesAfterHeartbeatThreshold() throws {
        let initialTime = Date(timeIntervalSince1970: 1_775_800_000)
        let harness = try makeDiffingHarness(initialTime: initialTime)
        let graph = makeDiffingGraph(dayKey: localDayString(for: initialTime), tokens: 300)

        harness.store.applyBaseJSON(graph)
        waitUntil(description: "initial cache file written") {
            harness.snapshotCache.read()?.generatedAt == initialTime
        }

        // Within heartbeat threshold (120s < 240s), unchanged refresh skips disk write.
        harness.clock.setTime(initialTime.addingTimeInterval(120))
        harness.store.applyBaseJSON(graph)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(harness.snapshotCache.read()?.generatedAt, initialTime)

        // Past heartbeat threshold (250s >= 240s, < 300s defaultQueryMaxAge), cache refreshes generatedAt.
        let heartbeatTime = initialTime.addingTimeInterval(Store.snapshotCacheHeartbeatInterval + 10)
        harness.clock.setTime(heartbeatTime)
        harness.store.applyBaseJSON(graph)
        waitUntil(description: "cache heartbeat refreshed generatedAt") {
            harness.snapshotCache.read()?.generatedAt == heartbeatTime
        }

        let refreshed = try XCTUnwrap(harness.snapshotCache.read())
        XCTAssertFalse(refreshed.isStale(maxAge: ZMeterCLIOptions.defaultQueryMaxAge, now: heartbeatTime))
        XCTAssertEqual(harness.recordedBuildCount, 1)
    }

    @MainActor
    func testStoreDebugExportReadyWithEmptyColdStartSummaries() throws {
        let initialTime = Date(timeIntervalSince1970: 1_775_800_000)
        let harness = try makeDiffingHarness(initialTime: initialTime)
        let graph = makeDiffingGraph(dayKey: localDayString(for: initialTime), tokens: 250)

        harness.store.applyBaseJSON(graph)
        waitUntil(description: "initial snapshot built") {
            harness.store.snapshot?.today.tokens == 250 && !harness.store.hasPendingFlush
        }

        harness.store.applyAutoClawSummary(AutoClawSummary())
        harness.store.applyOmpSummary(OmpSummary())
        harness.store.applyDevecoSummary(DevecoSummary())
        harness.store.applyT3Summary(T3Summary())
        harness.store.applyAntigravitySummary(AntigravitySummary())
        harness.store.applyInstalledAgentInventory(
            InstalledAgentInventory(
                installedKnownIDs: ["claude"],
                checkedDynamicIDs: [:],
                installedAppNames: [],
                applicationsDirectoryMtimes: [:],
                scannedAt: initialTime
            )
        )
        waitUntil(description: "debug export becomes ready") {
            harness.store.isDebugExportReady && !harness.store.hasPendingFlush
        }

        XCTAssertTrue(harness.store.isDebugExportReady)
        XCTAssertEqual(harness.recordedBuildCount, 1)
    }

    @MainActor
    func testStoreRepeatedIdleRefreshCyclesAvoidRedundantBuildsAndWrites() throws {
        let initialTime = Date(timeIntervalSince1970: 1_775_800_000)
        let harness = try makeDiffingHarness(initialTime: initialTime)
        let graph = makeDiffingGraph(dayKey: localDayString(for: initialTime), tokens: 750)

        harness.store.applyBaseJSON(graph)
        waitUntil(description: "initial build and sinks completed") {
            harness.store.snapshot?.today.tokens == 750
                && harness.snapshotCache.read()?.generatedAt == initialTime
                && harness.widgetStore.load()?.generatedAt == initialTime
                && harness.recordedWidgetReloadCount == 1
        }

        for cycle in 1 ... 10 {
            harness.clock.setTime(initialTime.addingTimeInterval(TimeInterval(cycle * 15)))
            harness.store.applyBaseJSON(graph)
            harness.store.applyAutoClawSummary(AutoClawSummary())
            harness.store.applyOmpSummary(OmpSummary())
            harness.store.applyDevecoSummary(DevecoSummary())
            harness.store.applyT3Summary(T3Summary())
            harness.store.applyAntigravitySummary(AntigravitySummary())
            harness.store.applyOpenChamberSummary(OpenChamberSummary())
        }
        harness.widgetStore.waitForPendingWrites()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        XCTAssertEqual(harness.recordedBuildCount, 1)
        XCTAssertEqual(harness.recordedWidgetReloadCount, 1)
        XCTAssertEqual(harness.snapshotCache.read()?.generatedAt, initialTime)
        XCTAssertEqual(harness.widgetStore.load()?.generatedAt, initialTime)
    }

    func testHideLastCustomizedProviderBackfillsByPriority() {
        let zai = makeTestWindowQuota("Z.ai")
        let codex = makeTestWindowQuota("Codex")
        let claude = makeTestWindowQuota("Claude")
        let copilot = makeTestNonWindowQuota("Copilot")
        let detected = [zai, codex, claude, copilot]

        // Subscription priority wins over usage and alphabetical
        var bySub = QuotaDisplaySettings(statusBarProviderKeys: ["claude"], hasCustomized: true)
        let subContext = QuotaDefaultContext(
            subscribedProviderKeys: ["z.ai"],
            providerTokenUsage: ["codex": 90000]
        )
        bySub.hideProvider("claude", detected: detected, context: subContext)
        XCTAssertEqual(bySub.statusBarProviderKeys, ["z.ai"])
        XCTAssertEqual(bySub.resolvedStatusBarQuotas(from: detected, context: subContext).map(\.canonicalKey), ["z.ai"])

        // Token usage priority wins when no remaining window provider is subscribed
        var byUsage = QuotaDisplaySettings(statusBarProviderKeys: ["claude"], hasCustomized: true)
        let usageContext = QuotaDefaultContext(providerTokenUsage: ["z.ai": 50000, "codex": 10000])
        byUsage.hideProvider("claude", detected: detected, context: usageContext)
        XCTAssertEqual(byUsage.statusBarProviderKeys, ["z.ai"])

        // Alphabetical fallback when neither subscription nor usage applies, including 1-arg hideProvider
        var byAlpha = QuotaDisplaySettings(statusBarProviderKeys: ["claude"], hasCustomized: true)
        byAlpha.hideProvider("claude")
        XCTAssertEqual(byAlpha.statusBarProviderKeys, [])
        XCTAssertEqual(byAlpha.resolvedStatusBarQuotas(from: detected).map(\.canonicalKey), ["codex"])
        let widgetSnapshot = WidgetSnapshot(tokenTotals: nil, quotas: detected, displaySettings: byAlpha)
        XCTAssertEqual(widgetSnapshot.statusBarQuotaMode.displayedQuotas.map(\.canonicalKey), ["codex"])

        // Hiding the final visible window provider leaves status bar empty without sample preview fallback
        var allHidden = QuotaDisplaySettings(statusBarProviderKeys: ["claude"], hasCustomized: true)
        allHidden.hideProvider("claude", detected: [claude, copilot])
        XCTAssertTrue(allHidden.statusBarProviderKeys.isEmpty)
        XCTAssertTrue(allHidden.resolvedStatusBarQuotas(from: [claude, copilot]).isEmpty)
        let preview = QuotaSettingsView.previewQuotaMode(
            shownStatusBar: [],
            hasAnyDetectedWindowQuota: true,
            hasVisibleWindowQuota: false,
            settings: allHidden,
            now: Date(timeIntervalSince1970: 1_760_000_000)
        )
        XCTAssertTrue(preview.mode.items.isEmpty)
        XCTAssertFalse(preview.isSample)
    }

    func testHideProviderWithOfflinePinnedProviderDoesNotBackfillExtra() {
        let codex = makeTestWindowQuota("Codex")
        let zai = makeTestWindowQuota("Z.ai")
        let detected = [codex, zai]

        // "claude" is pinned but temporarily offline (not in detected).
        // Hiding "codex" must keep ["claude"] rather than appending an unselected "z.ai".
        var settings = QuotaDisplaySettings(
            statusBarProviderKeys: ["claude", "codex"],
            hasCustomized: true
        )
        settings.hideProvider("codex", detected: detected)
        XCTAssertEqual(settings.statusBarProviderKeys, ["claude"])
        XCTAssertEqual(settings.hiddenProviderKeys, ["codex"])
        XCTAssertTrue(settings.resolvedStatusBarQuotas(from: detected).isEmpty)

        // When "claude" comes back online, only the user's pinned provider is shown.
        let claude = makeTestWindowQuota("Claude")
        XCTAssertEqual(
            settings.resolvedStatusBarQuotas(from: [claude, codex, zai]).map(\.canonicalKey),
            ["claude"]
        )
    }

    @MainActor
    func testStoreHideLastCustomizedProviderBackfillsAndEmptyState() throws {
        let suiteName = "com.zmeter.tests.storehidebackfill.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = Store(defaults: defaults)
        let claude = makeTestWindowQuota("Claude")
        let codex = makeTestWindowQuota("Codex")
        let copilot = makeTestNonWindowQuota("Copilot")
        store.quotas = [claude, codex, copilot]
        store.quotaSettings = QuotaDisplaySettings(statusBarProviderKeys: ["claude"], hasCustomized: true)

        store.hideQuotaProvider("claude")
        XCTAssertEqual(store.quotaSettings.statusBarProviderKeys, ["codex"])
        XCTAssertEqual(store.statusBarQuotas.map(\.canonicalKey), ["codex"])
        XCTAssertEqual(
            store.makeWidgetSnapshot().statusBarQuotaMode.displayedQuotas.map(\.canonicalKey),
            ["codex"]
        )

        store.hideQuotaProvider("codex")
        XCTAssertTrue(store.quotaSettings.statusBarProviderKeys.isEmpty)
        XCTAssertTrue(store.statusBarQuotas.isEmpty)
        XCTAssertTrue(store.makeWidgetSnapshot().statusBarQuotaMode.items.isEmpty)
    }

    func testQuotaSettingsViewRestoreSectionExpansion() {
        let detectedByKey: [String: ProviderQuota] = [
            "codex": makeTestWindowQuota("Codex"),
            "google-one": makeTestWindowQuota("Google One"),
            "copilot": makeTestNonWindowQuota("Copilot")
        ]

        // Restoring a hidden window provider not in menu bar expands Menu Bar only
        let windowOnly = QuotaSettingsView.restoreSectionExpansion(
            restoredKeys: ["google-one"],
            detectedByKey: detectedByKey,
            shownStatusBarKeys: ["codex"]
        )
        XCTAssertTrue(windowOnly.expandMenuBarCandidates)
        XCTAssertFalse(windowOnly.expandAvailableTopBarProviders)

        // Restoring a window provider that is already promoted into menu bar expands neither section
        let alreadyInMenuBar = QuotaSettingsView.restoreSectionExpansion(
            restoredKeys: ["codex"],
            detectedByKey: detectedByKey,
            shownStatusBarKeys: ["codex"]
        )
        XCTAssertFalse(alreadyInMenuBar.expandMenuBarCandidates)
        XCTAssertFalse(alreadyInMenuBar.expandAvailableTopBarProviders)

        // Restoring a non-window supplementary provider expands Top Bar only
        let topBarOnly = QuotaSettingsView.restoreSectionExpansion(
            restoredKeys: ["copilot"],
            detectedByKey: detectedByKey,
            shownStatusBarKeys: ["codex"]
        )
        XCTAssertFalse(topBarOnly.expandMenuBarCandidates)
        XCTAssertTrue(topBarOnly.expandAvailableTopBarProviders)

        // Restore all with both window and supplementary providers expands both sections
        let both = QuotaSettingsView.restoreSectionExpansion(
            restoredKeys: ["google-one", "copilot"],
            detectedByKey: detectedByKey,
            shownStatusBarKeys: ["codex"]
        )
        XCTAssertTrue(both.expandMenuBarCandidates)
        XCTAssertTrue(both.expandAvailableTopBarProviders)
    }

    func testQuotaParsersFiveHourWindowParity() throws {
        let ompJSON = """
        {
          "reports": [{
            "provider": "zhipu-coding-plan", "plan": "GLM Max",
            "limits": [{
              "id": "zhipu:window", "label": "Custom",
              "window": { "id": "custom", "label": "Five Hour" },
              "amount": { "remainingFraction": 0.80, "unit": "percent" }
            }]
          }]
        }
        """
        let ompQuota = try XCTUnwrap(try OmpUsageParser.parse(data: Data(ompJSON.utf8)).quotas.first)
        XCTAssertNil(ompQuota.sessionRemainingPercent)
        XCTAssertEqual(ompQuota.metrics.count, 1)
        XCTAssertNil(ompQuota.metrics[0].windowDuration)

        let agyJSON = """
        {
          "status": "SUCCESS",
          "command": { "name": "usage", "data": { "groups": [{
            "name": "Gemini Models",
            "buckets": [{ "id": "gemini-custom", "name": "Limit", "window": "Five Hour", "remaining_fraction": 0.80 }]
          }] } }
        }
        """
        let agyQuota = try XCTUnwrap(try AgyUsageParser.parse(data: Data(agyJSON.utf8)))
        XCTAssertEqual(try XCTUnwrap(agyQuota.sessionRemainingPercent), 80.0, accuracy: 0.01)
        XCTAssertEqual(agyQuota.sessionWindowDuration, QuotaWindowDuration.session)
    }

    func testQuotaParsersSevenDayWindowParity() throws {
        let ompJSON = """
        {
          "reports": [{
            "provider": "zhipu-coding-plan", "plan": "GLM Max",
            "limits": [{
              "id": "zhipu:custom", "label": "Custom",
              "window": { "id": "custom", "label": "7 Day" },
              "amount": { "remainingFraction": 0.65, "unit": "percent" }
            }]
          }]
        }
        """
        let ompQuota = try XCTUnwrap(try OmpUsageParser.parse(data: Data(ompJSON.utf8)).quotas.first)
        XCTAssertEqual(try XCTUnwrap(ompQuota.weeklyRemainingPercent), 65.0, accuracy: 0.01)
        XCTAssertEqual(ompQuota.weeklyWindowDuration, QuotaWindowDuration.weekly)

        let agyJSON = """
        {
          "status": "SUCCESS",
          "command": { "name": "usage", "data": { "groups": [{
            "name": "Gemini Models",
            "buckets": [{ "id": "gemini-custom", "name": "Limit", "window": "7 Day", "remaining_fraction": 0.65 }]
          }] } }
        }
        """
        let agyQuota = try XCTUnwrap(try AgyUsageParser.parse(data: Data(agyJSON.utf8)))
        XCTAssertNil(agyQuota.weeklyRemainingPercent)
        XCTAssertEqual(agyQuota.metrics.count, 1)
        XCTAssertNil(agyQuota.metrics[0].windowDuration)
    }

    func testQuotaParsersSecondaryPenaltyStackingVsSingle() throws {
        let input = QuotaScoringInput(id: "provider:claude-shared-3p-5h", labelOrGroup: "Claude Shared")
        XCTAssertEqual(QuotaCandidateEngine.primaryScore(input: input, kind: .session, policy: .omp), -40)
        XCTAssertEqual(QuotaCandidateEngine.primaryScore(input: input, kind: .session, policy: .agy), 60)

        let ompJSON = """
        {
          "reports": [{
            "provider": "google-antigravity", "plan": "AI Ultra",
            "limits": [
              {
                "id": "provider:claude-shared-3p-5h", "label": "Claude Shared",
                "window": { "id": "5h", "label": "5h" },
                "amount": { "remainingFraction": 0.20, "unit": "percent" }
              },
              {
                "id": "provider:argon-5h", "label": "Argon",
                "window": { "id": "5h", "label": "5h" },
                "amount": { "remainingFraction": 0.85, "unit": "percent" }
              }
            ]
          }]
        }
        """
        let ompQuota = try XCTUnwrap(try OmpUsageParser.parse(data: Data(ompJSON.utf8)).quotas.first)
        XCTAssertEqual(try XCTUnwrap(ompQuota.sessionRemainingPercent), 85.0, accuracy: 0.01)

        let agyJSON = """
        {
          "status": "SUCCESS",
          "command": { "name": "usage", "data": { "groups": [
            {
              "name": "Claude & GPT Shared",
              "buckets": [{ "id": "3p-claude-gpt-shared-5h", "name": "5h", "window": "5h", "remaining_fraction": 0.20 }]
            },
            {
              "name": "Argon",
              "buckets": [{ "id": "argon-5h", "name": "5h", "window": "5h", "remaining_fraction": 0.85 }]
            }
          ] } }
        }
        """
        let agyQuota = try XCTUnwrap(try AgyUsageParser.parse(data: Data(agyJSON.utf8)))
        XCTAssertEqual(try XCTUnwrap(agyQuota.sessionRemainingPercent), 20.0, accuracy: 0.01)
    }

    func testOmpUsageParserDefaultIDBonus() throws {
        let defaultInput = QuotaScoringInput(id: "provider:default:5h", labelOrGroup: "Default")
        XCTAssertEqual(QuotaCandidateEngine.primaryScore(input: defaultInput, kind: .session, policy: .omp), 125)
        XCTAssertEqual(QuotaCandidateEngine.primaryScore(input: defaultInput, kind: .session, policy: .agy), 110)

        let ompJSON = """
        {
          "reports": [{
            "provider": "zhipu-coding-plan", "plan": "GLM Max",
            "limits": [
              {
                "id": "provider:alt:5h", "label": "Standard",
                "window": { "id": "5h", "label": "5h" },
                "amount": { "remainingFraction": 0.30, "unit": "percent" }
              },
              {
                "id": "provider:default:5h", "label": "Default",
                "window": { "id": "5h", "label": "5h" },
                "amount": { "remainingFraction": 0.90, "unit": "percent" }
              }
            ]
          }]
        }
        """
        let ompQuota = try XCTUnwrap(try OmpUsageParser.parse(data: Data(ompJSON.utf8)).quotas.first)
        XCTAssertEqual(try XCTUnwrap(ompQuota.sessionRemainingPercent), 90.0, accuracy: 0.01)
    }

    func testOmpUsageParserDeduplicationPreservesInputOrder() throws {
        let ompJSON = """
        {
          "reports": [{
            "provider": "google-antigravity", "plan": "AI Ultra",
            "limits": [
              {
                "id": "prov:argon-weekly", "label": "Argon",
                "window": { "id": "weekly", "label": "Weekly" },
                "amount": { "remainingFraction": 0.10, "unit": "percent" }
              },
              {
                "id": "prov:argon-weekly-dup", "label": "Argon",
                "window": { "id": "weekly", "label": "Weekly" },
                "amount": { "remainingFraction": 0.50, "unit": "percent" }
              },
              {
                "id": "prov:argon-5h", "label": "Argon",
                "window": { "id": "5h", "label": "5h" },
                "amount": { "remainingFraction": 0.40, "unit": "percent" }
              },
              {
                "id": "prov:default:gemini-5h", "label": "Gemini",
                "window": { "id": "5h", "label": "5h" },
                "amount": { "remainingFraction": 0.90, "unit": "percent" }
              }
            ]
          }]
        }
        """
        let ompQuota = try XCTUnwrap(try OmpUsageParser.parse(data: Data(ompJSON.utf8)).quotas.first)
        XCTAssertEqual(ompQuota.metrics.map(\.label), ["Argon", "Argon", "5h"])
        XCTAssertEqual(try XCTUnwrap(ompQuota.metrics[0].remainingPercent), 10.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(ompQuota.sessionRemainingPercent), 90.0, accuracy: 0.01)
    }

    func testAgyUsageParserDeduplicationSortsByScoreAndKind() throws {
        let agyJSON = """
        {
          "status": "SUCCESS",
          "command": { "name": "usage", "data": { "groups": [
            {
              "name": "",
              "buckets": [{ "id": "custom-weekly", "name": "Weekly", "window": "weekly", "remaining_fraction": 0.15 }]
            },
            {
              "name": "Claude and GPT models",
              "buckets": [{ "id": "3p-weekly", "name": "Weekly", "window": "weekly", "remaining_fraction": 0.30 }]
            },
            {
              "name": "Gemini Models",
              "buckets": [
                { "id": "gemini-weekly", "name": "Weekly", "window": "weekly", "remaining_fraction": 0.70 },
                { "id": "gemini-5h", "name": "Five Hour", "window": "5h", "remaining_fraction": 0.80 }
              ]
            }
          ] } }
        }
        """
        let agyQuota = try XCTUnwrap(try AgyUsageParser.parse(data: Data(agyJSON.utf8)))
        XCTAssertEqual(agyQuota.metrics.map(\.label), ["5h", "Weekly", "Claude & GPT · Weekly"])
        XCTAssertEqual(try XCTUnwrap(agyQuota.metrics[1].remainingPercent), 70.0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(agyQuota.weeklyRemainingPercent), 70.0, accuracy: 0.01)
    }

    private func makeTreemapCacheTestDate() throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        return try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))
    }

    private func makeTreemapCacheTestSnapshot(now: Date) throws -> UsageSnapshot {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let opusTokens = GraphJSON.TokenBreakdown(
            input: 500_000, output: 300_000, cacheRead: 1_200_000, cacheWrite: 0, reasoning: 0
        )
        let sonnetTokens = GraphJSON.TokenBreakdown(
            input: 200_000, output: 300_000, cacheRead: 0, cacheWrite: 0, reasoning: 0
        )
        let gptTokens = GraphJSON.TokenBreakdown(
            input: 400_000, output: 200_000, cacheRead: 600_000, cacheWrite: 0, reasoning: 0
        )
        let geminiTokens = GraphJSON.TokenBreakdown(
            input: 600_000, output: 400_000, cacheRead: 500_000, cacheWrite: 0, reasoning: 0
        )
        let graph = GraphJSON(
            summary: GraphJSON.Summary(totalTokens: 5_200_000),
            contributions: [
                GraphJSON.Contribution(
                    date: "2026-12-09",
                    totals: GraphJSON.Totals(tokens: 3_700_000, messages: 42),
                    clients: [
                        GraphJSON.ClientRow(client: "claude", modelId: "claude-opus-4-6", tokens: opusTokens),
                        GraphJSON.ClientRow(client: "claude", modelId: "claude-sonnet-4", tokens: sonnetTokens),
                        GraphJSON.ClientRow(client: "codex", modelId: "gpt-5.4", tokens: gptTokens)
                    ]
                ),
                GraphJSON.Contribution(
                    date: "2026-12-08",
                    totals: GraphJSON.Totals(tokens: 1_500_000, messages: 18),
                    clients: [
                        GraphJSON.ClientRow(client: "antigravity", modelId: "gemini-3-pro", tokens: geminiTokens)
                    ]
                )
            ]
        )
        return SnapshotBuilder.build(from: graph, now: now, calendar: calendar)
    }

    func testTreemapItemCacheModelItemsParityAndCacheHits() throws {
        let now = try makeTreemapCacheTestDate()
        let snapshot = try makeTreemapCacheTestSnapshot(now: now)
        let dayPeriod = snapshot.period(.day, offset: 0)

        var colorAssignCalls = 0
        let cache = TreemapItemCache { models in
            colorAssignCalls += 1
            return ModelColor.assign(models)
        }

        let first = cache.modelItems(snapshotGeneratedAt: snapshot.generatedAt, period: dayPeriod, chinese: false)
        XCTAssertEqual(cache.recomputationCount, 1)
        XCTAssertEqual(colorAssignCalls, 1)
        XCTAssertEqual(first.totalTokens, dayPeriod.bucket.tokens)

        let expectedColors = ModelColor.assign(dayPeriod.modelTotals.map(\.model))
        let expectedItems = dayPeriod.modelTotals.map { seg in
            let clients = dayPeriod.modelClients[seg.model] ?? []
            return TreemapItem(
                id: seg.model,
                label: seg.model,
                tokens: seg.tokens,
                color: expectedColors[seg.model] ?? ModelColor.color(for: seg.model),
                iconClientID: ModelColor.iconClientID(for: seg.model),
                detail: DashboardView.modelClientDetail(clients: clients, chinese: false),
                tooltip: DashboardView.modelTileTooltip(
                    seg, clients: clients, totalTokens: dayPeriod.bucket.tokens, chinese: false
                ),
                breakdown: TreemapTokenBreakdown(segment: seg)
            )
        }
        XCTAssertEqual(first.items, expectedItems)

        for _ in 0 ..< 15 {
            let repeated = cache.modelItems(
                snapshotGeneratedAt: snapshot.generatedAt, period: dayPeriod, chinese: false
            )
            XCTAssertEqual(repeated.revision, first.revision)
            XCTAssertEqual(repeated.items, first.items)
        }
        XCTAssertEqual(cache.recomputationCount, 1)
        XCTAssertEqual(colorAssignCalls, 1)
    }

    func testTreemapItemCacheModelItemsInvalidatesOnKeyChange() throws {
        let now = try makeTreemapCacheTestDate()
        let snapshot = try makeTreemapCacheTestSnapshot(now: now)
        let dayPeriod = snapshot.period(.day, offset: 0)
        var colorAssignCalls = 0
        let cache = TreemapItemCache { models in
            colorAssignCalls += 1
            return ModelColor.assign(models)
        }

        let initial = cache.modelItems(snapshotGeneratedAt: snapshot.generatedAt, period: dayPeriod, chinese: false)
        let weekResult = cache.modelItems(
            snapshotGeneratedAt: snapshot.generatedAt, period: snapshot.period(.week, offset: 0), chinese: false
        )
        XCTAssertNotEqual(weekResult.revision, initial.revision)
        XCTAssertEqual(cache.recomputationCount, 2)

        let prevDay = snapshot.period(.day, offset: -1)
        _ = cache.modelItems(snapshotGeneratedAt: snapshot.generatedAt, period: prevDay, chinese: false)
        XCTAssertEqual(cache.recomputationCount, 3)

        _ = cache.modelItems(snapshotGeneratedAt: snapshot.generatedAt, period: prevDay, chinese: true)
        XCTAssertEqual(cache.recomputationCount, 4)

        _ = cache.modelItems(
            snapshotGeneratedAt: snapshot.generatedAt.addingTimeInterval(60), period: prevDay, chinese: true
        )
        XCTAssertEqual(cache.recomputationCount, 5)
        XCTAssertEqual(colorAssignCalls, 5)
    }

    func testTreemapItemCacheAgentItemsUnfilteredParityAndHits() throws {
        let now = try makeTreemapCacheTestDate()
        let snapshot = try makeTreemapCacheTestSnapshot(now: now)
        let dayPeriod = snapshot.period(.day, offset: 0)

        var colorAssignCalls = 0
        let cache = TreemapItemCache { models in
            colorAssignCalls += 1
            return ModelColor.assign(models)
        }

        let unfiltered = cache.agentItems(
            snapshotGeneratedAt: snapshot.generatedAt, period: dayPeriod,
            agentTotals: dayPeriod.agentTotals, activeAgent: nil, chinese: false
        )
        XCTAssertEqual(cache.recomputationCount, 1)
        XCTAssertEqual(colorAssignCalls, 0)
        let totalTokens = dayPeriod.agentTotals.reduce(0) { $0 + $1.tokens }
        XCTAssertEqual(unfiltered.totalTokens, totalTokens)
        XCTAssertEqual(unfiltered.items.map(\.id), dayPeriod.agentTotals.map(\.model))
        for (item, seg) in zip(unfiltered.items, dayPeriod.agentTotals) {
            XCTAssertEqual(item.label, AgentStyle.displayName(for: seg.model))
            XCTAssertEqual(item.shortLabel, AgentStyle.shortName(for: seg.model))
            XCTAssertEqual(item.iconClientID, seg.model)
            XCTAssertEqual(
                item.tooltip,
                DashboardView.agentTileTooltip(
                    seg, topModels: dayPeriod.modelsByAgent[seg.model] ?? [], totalTokens: totalTokens, chinese: false
                )
            )
        }

        for _ in 0 ..< 10 {
            let repeated = cache.agentItems(
                snapshotGeneratedAt: snapshot.generatedAt, period: dayPeriod,
                agentTotals: dayPeriod.agentTotals, activeAgent: nil, chinese: false
            )
            XCTAssertEqual(repeated.revision, unfiltered.revision)
        }
        XCTAssertEqual(cache.recomputationCount, 1)
        XCTAssertEqual(colorAssignCalls, 0)
    }

    func testTreemapItemCacheAgentItemsFilteredHitsAndInvalidation() throws {
        let now = try makeTreemapCacheTestDate()
        let snapshot = try makeTreemapCacheTestSnapshot(now: now)
        let dayPeriod = snapshot.period(.day, offset: 0)
        let claudeModels = try XCTUnwrap(dayPeriod.modelsByAgent["claude"])

        var colorAssignCalls = 0
        let cache = TreemapItemCache { models in
            colorAssignCalls += 1
            return ModelColor.assign(models)
        }

        let filtered = cache.agentItems(
            snapshotGeneratedAt: snapshot.generatedAt, period: dayPeriod,
            agentTotals: dayPeriod.agentTotals, activeAgent: "claude", chinese: false
        )
        XCTAssertEqual(cache.recomputationCount, 1)
        XCTAssertEqual(colorAssignCalls, 1)
        XCTAssertEqual(filtered.items.map(\.id), claudeModels.map(\.model))

        for _ in 0 ..< 10 {
            let repeated = cache.agentItems(
                snapshotGeneratedAt: snapshot.generatedAt, period: dayPeriod,
                agentTotals: dayPeriod.agentTotals, activeAgent: "claude", chinese: false
            )
            XCTAssertEqual(repeated.revision, filtered.revision)
        }
        XCTAssertEqual(cache.recomputationCount, 1)
        XCTAssertEqual(colorAssignCalls, 1)

        let subsetAgents = Array(dayPeriod.agentTotals.prefix(1))
        _ = cache.agentItems(
            snapshotGeneratedAt: snapshot.generatedAt, period: dayPeriod,
            agentTotals: subsetAgents, activeAgent: "claude", chinese: false
        )
        XCTAssertEqual(cache.recomputationCount, 2)

        _ = cache.agentItems(
            snapshotGeneratedAt: snapshot.generatedAt, period: dayPeriod,
            agentTotals: subsetAgents, activeAgent: "claude", chinese: true
        )
        XCTAssertEqual(cache.recomputationCount, 3)
    }

    func testTreemapLayoutCacheRevisionShortCircuitsAndInvalidates() {
        let itemsA = [
            TreemapItem(id: "m1", label: "claude-opus-4-6", tokens: 2_000_000, color: .orange),
            TreemapItem(id: "m2", label: "gpt-5.4", tokens: 1_000_000, color: .cyan)
        ]
        let itemsB = [TreemapItem(id: "m1", label: "claude-opus-4-6", tokens: 3_500_000, color: .orange)]
        let cacheID = UUID()
        let rev1 = TreemapItemsRevision(cacheID: cacheID, generation: 1)
        let rev2 = TreemapItemsRevision(cacheID: cacheID, generation: 2)
        let size = CGSize(width: 316, height: 140)
        let cache = TreemapLayoutCache()

        let key1 = TreemapCacheKey(
            items: itemsA, itemsRevision: rev1, size: size,
            colorScheme: .dark, contrast: .standard, maxNamedTiles: 10, minShare: 0.015, gap: 2.5
        )
        let sameRevKey = TreemapCacheKey(
            items: itemsB, itemsRevision: rev1, size: size,
            colorScheme: .dark, contrast: .standard, maxNamedTiles: 10, minShare: 0.015, gap: 2.5
        )
        XCTAssertEqual(key1, sameRevKey)
        _ = cache.resolvedTiles(for: key1)
        _ = cache.resolvedTiles(for: sameRevKey)
        XCTAssertEqual(cache.recomputationCount, 1)

        let revChangedKey = TreemapCacheKey(
            items: itemsB, itemsRevision: rev2, size: size,
            colorScheme: .dark, contrast: .standard, maxNamedTiles: 10, minShare: 0.015, gap: 2.5
        )
        XCTAssertNotEqual(key1, revChangedKey)
        _ = cache.resolvedTiles(for: revChangedKey)
        XCTAssertEqual(cache.recomputationCount, 2)

        let nilRevKey = TreemapCacheKey(
            items: itemsB, itemsRevision: nil, size: size,
            colorScheme: .dark, contrast: .standard, maxNamedTiles: 10, minShare: 0.015, gap: 2.5
        )
        XCTAssertNotEqual(revChangedKey, nilRevKey)
    }

    @MainActor
    func testModelTreemapSectionHoverReusesItemsAndColors() throws {
        let snapshot = try makeTreemapCacheTestSnapshot(now: makeTreemapCacheTestDate())
        let dayPeriod = snapshot.period(.day, offset: 0)
        var colorAssignCalls = 0
        let itemCache = TreemapItemCache { models in
            colorAssignCalls += 1
            return ModelColor.assign(models)
        }
        let layoutCache = TreemapLayoutCache()
        let frame = NSRect(x: 0, y: 0, width: 320, height: 220)
        let hosting = NSHostingView(rootView: AnyView(EmptyView()))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = frame

        let hoverSequence: [String?] = [nil] + dayPeriod.modelTotals.map { Optional($0.model) } + [nil]
        for modelID in hoverSequence {
            hosting.rootView = AnyView(
                ModelTreemapSectionView(
                    snapshot: snapshot,
                    period: dayPeriod,
                    previewHoveredTimeModel: modelID,
                    chinese: false,
                    itemCache: itemCache,
                    layoutCache: layoutCache
                )
                .frame(width: frame.width, height: frame.height)
                .environment(\.colorScheme, .dark)
            )
            window.displayIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }

        XCTAssertEqual(itemCache.recomputationCount, 1)
        XCTAssertEqual(colorAssignCalls, 1)
        XCTAssertEqual(layoutCache.recomputationCount, 1)
        window.close()
    }

    @MainActor
    func testAgentTreemapSectionHoverReusesItemsAndColors() throws {
        let snapshot = try makeTreemapCacheTestSnapshot(now: makeTreemapCacheTestDate())
        let dayPeriod = snapshot.period(.day, offset: 0)
        let claudeModels = try XCTUnwrap(dayPeriod.modelsByAgent["claude"])
        var colorAssignCalls = 0
        let itemCache = TreemapItemCache { models in
            colorAssignCalls += 1
            return ModelColor.assign(models)
        }
        let layoutCache = TreemapLayoutCache()
        let frame = NSRect(x: 0, y: 0, width: 320, height: 220)
        let hosting = NSHostingView(rootView: AnyView(EmptyView()))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = frame

        for _ in 0 ..< 4 {
            hosting.rootView = AnyView(
                AgentTreemapSectionView(
                    snapshot: snapshot,
                    period: dayPeriod,
                    agentTotals: dayPeriod.agentTotals,
                    activeAgent: "claude",
                    selectedModelAgent: "claude",
                    models: claudeModels,
                    onSelectAgent: { _ in },
                    chinese: false,
                    itemCache: itemCache,
                    layoutCache: layoutCache
                )
                .frame(width: frame.width, height: frame.height)
                .environment(\.colorScheme, .dark)
            )
            window.displayIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }

        XCTAssertEqual(itemCache.recomputationCount, 1)
        XCTAssertEqual(colorAssignCalls, 1)
        XCTAssertEqual(layoutCache.recomputationCount, 1)
        window.close()
    }

    private final class BackgroundOnlyAPIKeyStore: APIKeyStoring {
        private let lock = NSLock()
        private var storage: [String: String] = [:]
        private var _readCount = 0
        private var _saveCount = 0
        private var _deleteCount = 0
        private var _mainThreadCalls = 0
        private var _shouldFailSave = false
        private var _onRead: (() -> Void)?

        var readCount: Int { lock.withLock { _readCount } }
        var saveCount: Int { lock.withLock { _saveCount } }
        var deleteCount: Int { lock.withLock { _deleteCount } }
        var mainThreadCalls: Int { lock.withLock { _mainThreadCalls } }

        var shouldFailSave: Bool {
            get { lock.withLock { _shouldFailSave } }
            set { lock.withLock { _shouldFailSave = newValue } }
        }

        var onRead: (() -> Void)? {
            get { lock.withLock { _onRead } }
            set { lock.withLock { _onRead = newValue } }
        }

        func seed(_ value: String, account: String = KeychainStore.glmAccount) {
            lock.withLock { storage[account] = value }
        }

        func resetCounts() {
            lock.withLock {
                _readCount = 0
                _saveCount = 0
                _deleteCount = 0
                _mainThreadCalls = 0
            }
        }

        func readKey(account: String) -> String? {
            let isMain = Thread.isMainThread
            let hook: (() -> Void)? = lock.withLock {
                _readCount += 1
                if isMain { _mainThreadCalls += 1 }
                return _onRead
            }
            hook?()
            return lock.withLock {
                let raw = storage[account]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return raw.isEmpty ? nil : raw
            }
        }

        @discardableResult
        func saveKey(_ value: String, account: String) -> Bool {
            let isMain = Thread.isMainThread
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return lock.withLock {
                _saveCount += 1
                if isMain { _mainThreadCalls += 1 }
                guard !_shouldFailSave, !trimmed.isEmpty else { return false }
                storage[account] = trimmed
                return true
            }
        }

        @discardableResult
        func deleteKey(account: String) -> Bool {
            let isMain = Thread.isMainThread
            return lock.withLock {
                _deleteCount += 1
                if isMain { _mainThreadCalls += 1 }
                storage.removeValue(forKey: account)
                return true
            }
        }
    }

    private func makeBackgroundKeychainService(
        keychain: APIKeyStoring,
        defaults: UserDefaults,
        configURL: URL,
        env: [String: String] = [:]
    ) -> TokscaleService {
        TokscaleService(
            keychain: keychain,
            localConfigURL: configURL,
            userDefaults: defaults,
            tokscaleCandidatePaths: [],
            ompCandidatePaths: [],
            agyCandidatePaths: [],
            environmentProvider: { env },
            shellWhichProvider: { _ in nil }
        )
    }

    @MainActor
    func testStoreStartupAndRefreshAPIKeyStateRunOffMainThreadWithSingleRead() throws {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.BgKeychain.Startup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = BackgroundOnlyAPIKeyStore()
        keychain.seed("keychain-secret")
        let service = makeBackgroundKeychainService(
            keychain: keychain,
            defaults: defaults,
            configURL: dir.appending(component: "missing.json")
        )

        let store = Store(service: service, defaults: defaults)
        XCTAssertEqual(keychain.mainThreadCalls, 0)

        let startupLoaded = expectation(description: "startup API key state loaded")
        let startupSub = store.$hasKeychainAPIKey
            .filter { $0 }
            .first()
            .sink { _ in startupLoaded.fulfill() }
        wait(for: [startupLoaded], timeout: 5)
        startupSub.cancel()

        XCTAssertEqual(store.apiKeySource, .keychain)
        XCTAssertTrue(store.hasKeychainAPIKey)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertEqual(keychain.readCount, 1)

        keychain.resetCounts()
        let refreshRead = expectation(description: "refresh API key read completes")
        keychain.onRead = { refreshRead.fulfill() }
        store.refreshAPIKeyState()
        wait(for: [refreshRead], timeout: 5)
        keychain.onRead = nil

        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertEqual(keychain.readCount, 1)
    }

    @MainActor
    func testStoreCheckPrerequisitesUsesReturnedKeyStateOffMainThread() throws {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.BgKeychain.Prereq.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = BackgroundOnlyAPIKeyStore()
        keychain.seed("prereq-secret")
        let service = makeBackgroundKeychainService(
            keychain: keychain,
            defaults: defaults,
            configURL: dir.appending(component: "missing.json")
        )

        let store = Store(service: service, defaults: defaults)
        let startupLoaded = expectation(description: "startup load done")
        let sub = store.$hasKeychainAPIKey.filter { $0 }.first().sink { _ in startupLoaded.fulfill() }
        wait(for: [startupLoaded], timeout: 5)
        sub.cancel()

        keychain.resetCounts()
        let prereqDone = expectation(description: "checkPrerequisites completes")
        var receivedStatus: PrerequisiteStatus?
        store.checkPrerequisites(forceRefresh: false) { status in
            receivedStatus = status
            prereqDone.fulfill()
        }
        wait(for: [prereqDone], timeout: 5)

        XCTAssertEqual(receivedStatus?.apiKeySource, .keychain)
        XCTAssertEqual(receivedStatus?.hasKeychainAPIKey, true)
        XCTAssertEqual(store.apiKeySource, .keychain)
        XCTAssertTrue(store.hasKeychainAPIKey)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertEqual(keychain.readCount, 1)
    }

    @MainActor
    func testStoreSaveAPIKeyRunsOffMainThreadAndResetsTestingOnFailure() async throws {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.BgKeychain.Save.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = BackgroundOnlyAPIKeyStore()
        let service = makeBackgroundKeychainService(
            keychain: keychain,
            defaults: defaults,
            configURL: dir.appending(component: "missing.json"),
            env: ["GLM_API_KEY": "env-fallback"]
        )
        let store = Store(service: service, defaults: defaults)
        let initialLoaded = expectation(description: "initial env state loaded")
        let initSub = store.$apiKeySource.filter { $0 == .environment }.first().sink { _ in initialLoaded.fulfill() }
        await fulfillment(of: [initialLoaded], timeout: 5)
        initSub.cancel()

        keychain.shouldFailSave = true
        keychain.resetCounts()
        let failDone = expectation(description: "failed save resets testing flag")
        let failSub = store.$isTestingAPIKey.dropFirst().filter { !$0 }.first().sink { _ in failDone.fulfill() }
        let failedSave = await store.saveAndTestAPIKey("new-secret")
        XCTAssertFalse(failedSave)
        await fulfillment(of: [failDone], timeout: 5)
        failSub.cancel()
        XCTAssertFalse(store.isTestingAPIKey)
        XCTAssertEqual(store.quotaStatusNotice?.kind, .error)
        XCTAssertEqual(keychain.mainThreadCalls, 0)

        keychain.shouldFailSave = false
        keychain.resetCounts()
        let saveDone = expectation(description: "save and test completes")
        let saveSub = store.$isTestingAPIKey.dropFirst().filter { !$0 }.first().sink { _ in saveDone.fulfill() }
        let succeededSave = await store.saveAndTestAPIKey("new-secret")
        XCTAssertTrue(succeededSave)
        await fulfillment(of: [saveDone], timeout: 5)
        saveSub.cancel()
        XCTAssertEqual(store.apiKeySource, .keychain)
        XCTAssertTrue(store.hasKeychainAPIKey)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertEqual(keychain.saveCount, 1)
        XCTAssertEqual(keychain.readCount, 1)
    }

    @MainActor
    func testStoreClearAPIKeyRunsOffMainThreadAndFallsBackToEnvironment() throws {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.BgKeychain.Clear.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = BackgroundOnlyAPIKeyStore()
        keychain.seed("saved-key")
        let service = makeBackgroundKeychainService(
            keychain: keychain,
            defaults: defaults,
            configURL: dir.appending(component: "missing.json"),
            env: ["GLM_API_KEY": "env-fallback"]
        )
        let store = Store(service: service, defaults: defaults)
        let initialLoaded = expectation(description: "initial keychain state loaded")
        let initSub = store.$hasKeychainAPIKey.filter { $0 }.first().sink { _ in initialLoaded.fulfill() }
        wait(for: [initialLoaded], timeout: 5)
        initSub.cancel()

        keychain.resetCounts()
        let clearDone = expectation(description: "clear reverts to env fallback")
        let clearSub = store.$hasKeychainAPIKey.filter { !$0 }.first().sink { _ in clearDone.fulfill() }
        store.clearSavedAPIKey()
        wait(for: [clearDone], timeout: 5)
        clearSub.cancel()

        XCTAssertEqual(store.apiKeySource, .environment)
        XCTAssertFalse(store.hasKeychainAPIKey)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
        XCTAssertEqual(keychain.deleteCount, 1)
    }

    @MainActor
    func testStoreRevisionGuardPreventsStalePrerequisitesFromOverwritingSave() async throws {
        let dir = try makeTempDir()
        let suiteName = "ZMeterTests.BgKeychain.Revision.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = BackgroundOnlyAPIKeyStore()
        let startupRead = expectation(description: "startup read finishes")
        keychain.onRead = {
            keychain.onRead = nil
            startupRead.fulfill()
        }
        let service = makeBackgroundKeychainService(
            keychain: keychain,
            defaults: defaults,
            configURL: dir.appending(component: "missing.json")
        )
        let store = Store(service: service, defaults: defaults)
        await fulfillment(of: [startupRead], timeout: 5)

        let enteredPrereqRead = expectation(description: "prereq entered keychain read")
        let releasePrereq = DispatchSemaphore(value: 0)
        keychain.onRead = {
            keychain.onRead = nil
            enteredPrereqRead.fulfill()
            releasePrereq.wait()
        }

        let prereqDone = expectation(description: "stale prereq completes")
        store.checkPrerequisites(forceRefresh: false) { _ in prereqDone.fulfill() }
        await fulfillment(of: [enteredPrereqRead], timeout: 5)

        let saveDone = expectation(description: "save completes while prereq is paused")
        let saveSub = store.$isTestingAPIKey.dropFirst().filter { !$0 }.first().sink { _ in saveDone.fulfill() }
        let saved = await store.saveAndTestAPIKey("fresh-key")
        XCTAssertTrue(saved)
        await fulfillment(of: [saveDone], timeout: 5)
        saveSub.cancel()

        releasePrereq.signal()
        await fulfillment(of: [prereqDone], timeout: 5)

        XCTAssertEqual(store.apiKeySource, .keychain)
        XCTAssertTrue(store.hasKeychainAPIKey)
        XCTAssertEqual(store.prerequisites?.apiKeySource, .keychain)
        XCTAssertEqual(store.prerequisites?.hasKeychainAPIKey, true)
        XCTAssertEqual(keychain.mainThreadCalls, 0)
    }

    func testFmtTimeHHMMAndResetStampStyles() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current

        let todayDate = try XCTUnwrap(calendar.date(bySettingHour: 7, minute: 5, second: 0, of: Date()))
        XCTAssertEqual(Fmt.timeHHMM(todayDate), "07:05")
        XCTAssertEqual(Fmt.resetStamp(todayDate, style: .monthDayAmbient, calendar: calendar), "07:05")
        XCTAssertEqual(Fmt.resetStamp(todayDate, style: .monthDayPOSIX, calendar: calendar), "07:05")
        XCTAssertEqual(Fmt.resetStamp(todayDate, style: .numericMonthDay, calendar: calendar), "07:05")
        XCTAssertEqual(Fmt.resetStamp(todayDate, style: .numericMonthDayTime, calendar: calendar), "07:05")

        let nonTodayDate = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2025, month: 4, day: 5, hour: 9, minute: 8))
        )
        let expectedAmbientFormatter = DateFormatter()
        expectedAmbientFormatter.dateFormat = "MMM d"
        XCTAssertEqual(
            Fmt.resetStamp(nonTodayDate, style: .monthDayAmbient, calendar: calendar),
            expectedAmbientFormatter.string(from: nonTodayDate)
        )
        XCTAssertEqual(Fmt.resetStamp(nonTodayDate, style: .monthDayPOSIX, calendar: calendar), "Apr 5")
        XCTAssertEqual(Fmt.resetStamp(nonTodayDate, style: .numericMonthDay, calendar: calendar), "4/5")
        XCTAssertEqual(Fmt.resetStamp(nonTodayDate, style: .numericMonthDayTime, calendar: calendar), "4/5 09:08")
    }

    func testFmtShortDayAndDashboardFormatDayKey() {
        XCTAssertEqual(Fmt.shortDay("2026-04-05"), "4/5")
        XCTAssertEqual(Fmt.shortDay("2026-12-31"), "12/31")
        XCTAssertEqual(Fmt.shortDay("2026-01-09", includeYear: false), "1/9")
        XCTAssertEqual(Fmt.shortDay("2026-04-05", includeYear: true), "2026/4/5")
        XCTAssertEqual(Fmt.shortDay("2025-12-01", includeYear: true), "2025/12/1")
        XCTAssertEqual(Fmt.shortDay("not-a-date"), "not-a-date")
        XCTAssertEqual(Fmt.shortDay(""), "")
        XCTAssertEqual(Fmt.shortDay("2026/04/05"), "2026/04/05")

        XCTAssertEqual(DashboardView.formatDayKey("2026-04-05"), "4/5")
        XCTAssertEqual(DashboardView.formatDayKey("2026-04-05", includeYear: true), "2026/4/5")
        XCTAssertEqual(DashboardView.formatDayKey("invalid"), "invalid")
    }

    func testSnapshotBuilderSharedMondayWeekBoundarySetup() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        calendar.firstWeekday = 1 // Sunday-first input calendar must still produce Monday-first weeks.

        let emptyJSON = GraphJSON(summary: GraphJSON.Summary(totalTokens: 0), contributions: [])

        func assertWeek(_ components: DateComponents, start: String, end: String, span: Int) throws {
            let now = try XCTUnwrap(calendar.date(from: components))
            let built = SnapshotBuilder.build(from: emptyJSON, now: now, calendar: calendar).period(.week)
            let period = SnapshotBuilder.buildPeriodSnapshot(
                period: .week, offset: 0, days: [], now: now, calendar: calendar
            )
            XCTAssertEqual(built.startKey, start)
            XCTAssertEqual(built.endKey, end)
            XCTAssertEqual(built.spanDays, span)
            XCTAssertEqual(period.startKey, start)
            XCTAssertEqual(period.endKey, end)
            XCTAssertEqual(period.spanDays, span)
        }

        try assertWeek(
            DateComponents(year: 2026, month: 4, day: 12, hour: 22, minute: 30),
            start: "2026-04-06", end: "2026-04-12", span: 7
        )
        try assertWeek(
            DateComponents(year: 2026, month: 4, day: 13, hour: 8, minute: 15),
            start: "2026-04-13", end: "2026-04-19", span: 1
        )
        try assertWeek(
            DateComponents(year: 2026, month: 4, day: 15, hour: 12, minute: 0),
            start: "2026-04-13", end: "2026-04-19", span: 3
        )

        let wednesday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 15, hour: 12)))
        let prev = SnapshotBuilder.buildPeriodSnapshot(
            period: .week, offset: -1, days: [], now: wednesday, calendar: calendar
        )
        XCTAssertEqual(prev.startKey, "2026-04-06")
        XCTAssertEqual(prev.endKey, "2026-04-12")
        XCTAssertEqual(prev.spanDays, 7)
    }

    func testWebhookURLValidatorAllowsHTTPSAndLocalHTTPOnly() {
        let validURLs = [
            "https://hooks.slack.com/services/T000/B000/SECRET",
            "https://example.com/webhook",
            "http://localhost:8080/hooks/zmeter",
            "http://127.0.0.1:9000/alerts",
            "http://[::1]:8080/alerts",
            "http://macmini.local:3000/zmeter"
        ]
        for raw in validURLs {
            switch WebhookURLValidator.validate(raw) {
            case .success:
                break
            case let .failure(error):
                XCTFail("Expected \(raw) to be valid, got \(error)")
            }
        }

        XCTAssertEqual(WebhookURLValidator.validate("   "), .failure(.empty))
        XCTAssertEqual(WebhookURLValidator.validate("not a url"), .failure(.malformedURL))
        XCTAssertEqual(WebhookURLValidator.validate("https://"), .failure(.malformedURL))
        XCTAssertEqual(
            WebhookURLValidator.validate("http://example.com/hook"),
            .failure(.insecureRemoteHost)
        )
        XCTAssertEqual(
            WebhookURLValidator.validate("http://192.168.1.50/hook"),
            .failure(.insecureRemoteHost)
        )
        XCTAssertEqual(
            WebhookURLValidator.validate("ftp://localhost/hook"),
            .failure(.unsupportedScheme("ftp"))
        )
        XCTAssertEqual(
            WebhookURLValidator.validate("file:///tmp/hook"),
            .failure(.unsupportedScheme("file"))
        )
    }

    func testWebhookDestinationProviderScopingAndBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "alertsEnabled": true,
          "lowThresholdPercent": 10,
          "notifyOnReset": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(
            QuotaDisplaySettings.self,
            from: Data(legacyJSON.utf8)
        )
        XCTAssertTrue(decodedLegacy.alertsEnabled)
        XCTAssertEqual(decodedLegacy.lowThresholdPercent, 10)
        XCTAssertEqual(decodedLegacy.webhookDestinations, [])

        let scoped = WebhookDestination(
            label: "  Claude Channel  ",
            format: .slack,
            isEnabled: true,
            providerKey: "Claude"
        )
        XCTAssertEqual(scoped.label, "Claude Channel")
        XCTAssertEqual(scoped.providerKey, "claude")
        XCTAssertTrue(scoped.matches(providerKey: "claude"))
        XCTAssertTrue(scoped.matches(providerKey: "Claude"))
        XCTAssertFalse(scoped.matches(providerKey: "z.ai"))

        let unscoped = WebhookDestination(
            label: "",
            format: .json,
            isEnabled: true,
            providerKey: "   "
        )
        XCTAssertNil(unscoped.providerKey)
        XCTAssertTrue(unscoped.matches(providerKey: "claude"))
        XCTAssertTrue(unscoped.matches(providerKey: "z.ai"))
        XCTAssertEqual(unscoped.displayTitle(chinese: false), "JSON")

        let settings = QuotaDisplaySettings(
            alertsEnabled: true,
            webhookDestinations: [scoped, scoped, unscoped]
        )
        XCTAssertEqual(settings.webhookDestinations.count, 2)
        let encoded = try JSONEncoder().encode(settings)
        let roundTripped = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertEqual(roundTripped.webhookDestinations, [scoped, unscoped])
    }

    func testWebhookSlackPayloadSerializationENAndZH() {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let resetDate = now.addingTimeInterval(3600)
        let lowEvent = QuotaAlertEvent(
            providerKey: "claude",
            providerName: "Claude",
            window: .session,
            kind: .low(remainingPercent: 12.4, thresholdPercent: 15, resetsAt: resetDate)
        )
        let resetEvent = QuotaAlertEvent(
            providerKey: "z.ai",
            providerName: "Z.ai",
            window: .weekly,
            kind: .reset(remainingPercent: 98.0, resetsAt: nil)
        )
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let slackLowEN = QuotaWebhookPayloadBuilder.slackPayload(for: lowEvent, chinese: false, calendar: utcCalendar)
        XCTAssertTrue(slackLowEN.text.contains("Claude"))
        XCTAssertTrue(slackLowEN.text.contains("5h"))
        XCTAssertTrue(slackLowEN.text.contains("12%"))
        XCTAssertTrue(slackLowEN.text.contains("15%"))

        let slackLowZH = QuotaWebhookPayloadBuilder.slackPayload(for: lowEvent, chinese: true, calendar: utcCalendar)
        XCTAssertTrue(slackLowZH.text.contains("Claude"))
        XCTAssertTrue(slackLowZH.text.contains("配额偏低"))
        XCTAssertTrue(slackLowZH.text.contains("12%"))

        let slackResetEN = QuotaWebhookPayloadBuilder.slackPayload(
            for: resetEvent,
            chinese: false,
            calendar: utcCalendar
        )
        XCTAssertTrue(slackResetEN.text.contains("Z.ai"))
        XCTAssertTrue(slackResetEN.text.contains("quota reset"))
        XCTAssertTrue(slackResetEN.text.contains("98%"))

        let slackTestZH = QuotaWebhookPayloadBuilder.slackTestPayload(
            destinationLabel: "团队群",
            thresholdPercent: 15,
            chinese: true
        )
        XCTAssertTrue(slackTestZH.text.contains("团队群"))
        XCTAssertTrue(slackTestZH.text.contains("测试消息"))
    }

    func testWebhookJSONPayloadSerializationForAlertAndTest() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let resetDate = now.addingTimeInterval(3600)
        let lowEvent = QuotaAlertEvent(
            providerKey: "claude",
            providerName: "Claude",
            window: .session,
            kind: .low(remainingPercent: 12.4, thresholdPercent: 15, resetsAt: resetDate)
        )
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let jsonLowData = try QuotaWebhookPayloadBuilder.encodeBody(
            for: lowEvent,
            format: .json,
            now: now,
            chinese: false,
            calendar: utcCalendar
        )
        let decodedLow = try JSONDecoder().decode(JSONWebhookPayload.self, from: jsonLowData)
        XCTAssertEqual(decodedLow.source, "zmeter")
        XCTAssertEqual(decodedLow.type, "low")
        XCTAssertEqual(decodedLow.providerKey, "claude")
        XCTAssertEqual(decodedLow.providerName, "Claude")
        XCTAssertEqual(decodedLow.window, "session")
        XCTAssertEqual(decodedLow.remainingPercent, 12)
        XCTAssertEqual(decodedLow.thresholdPercent, 15)
        XCTAssertEqual(decodedLow.resetsAt, QuotaWebhookPayloadBuilder.iso8601Timestamp(resetDate))
        XCTAssertEqual(decodedLow.timestamp, QuotaWebhookPayloadBuilder.iso8601Timestamp(now))

        let dest = WebhookDestination(label: "Ops", format: .json, isEnabled: true, providerKey: "claude")
        let testJSONData = try QuotaWebhookPayloadBuilder.encodeTestBody(
            for: dest,
            thresholdPercent: 10,
            now: now,
            chinese: false
        )
        let decodedTest = try JSONDecoder().decode(JSONWebhookPayload.self, from: testJSONData)
        XCTAssertEqual(decodedTest.type, "test")
        XCTAssertEqual(decodedTest.providerKey, "claude")
        XCTAssertEqual(decodedTest.thresholdPercent, 10)
        XCTAssertEqual(decodedTest.timestamp, QuotaWebhookPayloadBuilder.iso8601Timestamp(now))
    }

    func testWebhookDeliveryClientSuccessRequestContract() async throws {
        let secretURL = try XCTUnwrap(URL(string: "https://hooks.slack.com/services/T111/B222/SUPERSECRETTOKEN"))
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let dest = WebhookDestination(label: "Team", format: .slack, isEnabled: true)

        final class CapturedBox: @unchecked Sendable {
            var request: URLRequest?
        }
        let captured = CapturedBox()

        let okClient = QuotaWebhookDeliveryClient(
            timeout: 10,
            clock: { fixedNow },
            requestHandler: { request in
                captured.request = request
                let response = try XCTUnwrap(
                    HTTPURLResponse(url: secretURL, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (Data("ok".utf8), response)
            }
        )

        let result = await okClient.sendTest(
            to: dest,
            url: secretURL,
            thresholdPercent: 15,
            now: fixedNow,
            chinese: false
        )
        XCTAssertEqual(result, .success(statusCode: 200, date: fixedNow))
        XCTAssertEqual(captured.request?.httpMethod, "POST")
        XCTAssertEqual(captured.request?.timeoutInterval, 10)
        XCTAssertEqual(
            captured.request?.value(forHTTPHeaderField: "Content-Type"),
            "application/json; charset=utf-8"
        )
    }

    func testWebhookDeliveryClientConciseErrorsWithoutURLLeak() async throws {
        let secretURL = try XCTUnwrap(URL(string: "https://hooks.slack.com/services/T111/B222/SUPERSECRETTOKEN"))
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let dest = WebhookDestination(label: "Team", format: .slack, isEnabled: true)

        let httpErrorClient = QuotaWebhookDeliveryClient(
            clock: { fixedNow },
            requestHandler: { _ in
                let response = try XCTUnwrap(
                    HTTPURLResponse(url: secretURL, statusCode: 503, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
        )
        let httpFailure = await httpErrorClient.sendTest(
            to: dest,
            url: secretURL,
            thresholdPercent: 15,
            now: fixedNow,
            chinese: false
        )
        XCTAssertEqual(httpFailure, .failure(message: "HTTP 503", date: fixedNow))

        let timeoutClient = QuotaWebhookDeliveryClient(
            clock: { fixedNow },
            requestHandler: { _ in throw URLError(.timedOut) }
        )
        let timeoutFailure = await timeoutClient.sendTest(
            to: dest,
            url: secretURL,
            thresholdPercent: 15,
            now: fixedNow,
            chinese: false
        )
        if case let .failure(message, _) = timeoutFailure {
            XCTAssertFalse(message.contains("SUPERSECRETTOKEN"))
            XCTAssertFalse(message.contains("hooks.slack.com"))
            XCTAssertEqual(message, L("Request timed out", chinese: false))
        } else {
            XCTFail("Expected timeout failure")
        }
    }

    @MainActor
    func testStoreWebhookKeychainSecretIsolationAndCleanup() async throws {
        let suiteName = "ZMeterWebhookKeychainTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = InMemoryAPIKeyStore()
        let store = Store(defaults: defaults, keychain: keychain)
        let dest = WebhookDestination(label: "Team", format: .slack, isEnabled: true, providerKey: "claude")
        let secretURL = "https://hooks.slack.com/services/T1/B1/CLAUDE_SECRET"

        let insecureError = await store.saveWebhookDestination(dest, rawURL: "http://example.com/insecure")
        XCTAssertEqual(insecureError, .insecureRemoteHost)
        let savedError = await store.saveWebhookDestination(dest, rawURL: secretURL)
        XCTAssertNil(savedError)
        XCTAssertEqual(keychain.readKey(account: dest.keychainAccount), secretURL)
        XCTAssertTrue(store.hasWebhookURL(for: dest.id))

        let persistedData = try XCTUnwrap(defaults.data(forKey: QuotaDisplayPersistence.defaultsKey))
        let persistedJSON = try XCTUnwrap(String(bytes: persistedData, encoding: .utf8))
        XCTAssertFalse(persistedJSON.contains("CLAUDE_SECRET"))
        XCTAssertFalse(persistedJSON.contains("hooks.slack.com"))

        await store.clearWebhookURL(id: dest.id)
        XCTAssertNil(keychain.readKey(account: dest.keychainAccount))
        XCTAssertFalse(store.hasWebhookURL(for: dest.id))

        let reSaveError = await store.saveWebhookDestination(dest, rawURL: secretURL)
        XCTAssertNil(reSaveError)
        await store.removeWebhookDestination(id: dest.id)
        XCTAssertNil(keychain.readKey(account: dest.keychainAccount))
        XCTAssertFalse(store.quotaSettings.webhookDestinations.contains(where: { $0.id == dest.id }))
    }

    private actor WebhookURLRecorder {
        var urls: [String] = []
        func record(_ url: String) { urls.append(url) }
        func snapshot() -> [String] { urls }
    }

    private func makeWebhookTestClient(
        fixedNow: Date,
        recorder: WebhookURLRecorder,
        fanOutExp: XCTestExpectation,
        testExp: XCTestExpectation
    ) -> QuotaWebhookDeliveryClient {
        QuotaWebhookDeliveryClient(
            clock: { fixedNow },
            requestHandler: { request in
                let urlString = request.url?.absoluteString ?? ""
                await recorder.record(urlString)
                let bodyText = request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
                if bodyText.contains("\"type\":\"test\"") { testExp.fulfill() } else { fanOutExp.fulfill() }
                let code = urlString.contains("failing") ? 500 : 200
                let url = try XCTUnwrap(request.url)
                let resp = try XCTUnwrap(
                    HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)
                )
                return (Data(), resp)
            }
        )
    }

    @MainActor
    func testStoreWebhookFanOutAndTestSendWhenNotificationsDenied() async throws {
        let suiteName = "ZMeterWebhookFanOutTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let recorder = WebhookURLRecorder()
        let fanOutExp = expectation(description: "Matching webhooks delivered")
        fanOutExp.expectedFulfillmentCount = 2
        let testExp = expectation(description: "Test webhook delivered")
        let client = makeWebhookTestClient(
            fixedNow: fixedNow,
            recorder: recorder,
            fanOutExp: fanOutExp,
            testExp: testExp
        )

        let store = Store(defaults: defaults, keychain: InMemoryAPIKeyStore(), webhookClient: client, now: { fixedNow })
        store.notificationAuthStatus = .denied

        let claudeSlack = WebhookDestination(label: "Claude", format: .slack, isEnabled: true, providerKey: "claude")
        let allJSON = WebhookDestination(label: "Local", format: .json, isEnabled: true, providerKey: nil)
        let claudeURL = "https://hooks.slack.com/services/T1/B1/CLAUDE_SECRET"
        let localURL = "http://127.0.0.1:8787/failing-hook"
        let claudeSaveErr = await store.saveWebhookDestination(claudeSlack, rawURL: claudeURL)
        XCTAssertNil(claudeSaveErr)
        let allSaveErr = await store.saveWebhookDestination(allJSON, rawURL: localURL)
        XCTAssertNil(allSaveErr)
        let zaiSaveErr = await store.saveWebhookDestination(
            WebhookDestination(label: "Z.ai", format: .json, isEnabled: true, providerKey: "z.ai"),
            rawURL: "https://example.com/zai"
        )
        XCTAssertNil(zaiSaveErr)
        let offSaveErr = await store.saveWebhookDestination(
            WebhookDestination(label: "Off", format: .slack, isEnabled: false, providerKey: nil),
            rawURL: "https://example.com/off"
        )
        XCTAssertNil(offSaveErr)

        let event = QuotaAlertEvent(
            providerKey: "claude",
            providerName: "Claude",
            window: .session,
            kind: .low(remainingPercent: 10, thresholdPercent: 15, resetsAt: nil)
        )
        store.deliverAlertEvents([event], now: fixedNow)
        await fulfillment(of: [fanOutExp], timeout: 2.0)
        let delivered = await recorder.snapshot()
        XCTAssertEqual(Set(delivered), Set([claudeURL, localURL]))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.webhookDeliveryStatuses[claudeSlack.id], .succeeded(date: fixedNow))
        XCTAssertEqual(store.webhookDeliveryStatuses[allJSON.id], .failed(message: "HTTP 500", date: fixedNow))

        let testSendErr = await store.sendTestWebhook(id: allJSON.id)
        XCTAssertNil(testSendErr)
        await fulfillment(of: [testExp], timeout: 2.0)
    }

    private func makeMockWebhookSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebhookDeliveryMockURLProtocol.self]
        return URLSession(configuration: config)
    }

    func testWebhookDeliveryClientBlocksHTTPRedirectsWithoutFollowingTarget() async throws {
        let webhookURL = try XCTUnwrap(URL(string: "https://hooks.example.com/services/T1/B2/SECRETTOKEN"))
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let destination = WebhookDestination(label: "Team", format: .slack, isEnabled: true)

        for rawTarget in ["http://127.0.0.1/internal", "http://192.168.1.50/hook"] {
            let targetURL = try XCTUnwrap(URL(string: rawTarget))
            WebhookDeliveryMockURLProtocol.configure { proto, request in
                guard let requestURL = request.url else {
                    proto.client?.urlProtocol(proto, didFailWithError: URLError(.badURL))
                    return
                }
                if requestURL == webhookURL {
                    let redirectResponse = HTTPURLResponse(
                        url: requestURL,
                        statusCode: 307,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Location": targetURL.absoluteString]
                    )
                    if let redirectResponse {
                        proto.client?.urlProtocol(
                            proto,
                            wasRedirectedTo: URLRequest(url: targetURL),
                            redirectResponse: redirectResponse
                        )
                        return
                    }
                }
                if let okResponse = HTTPURLResponse(
                    url: requestURL, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
                ) {
                    proto.client?.urlProtocol(proto, didReceive: okResponse, cacheStoragePolicy: .notAllowed)
                }
                proto.client?.urlProtocolDidFinishLoading(proto)
            }
            defer { WebhookDeliveryMockURLProtocol.reset() }

            let session = makeMockWebhookSession()
            defer { session.invalidateAndCancel() }
            let client = QuotaWebhookDeliveryClient(timeout: 5, session: session, clock: { fixedNow })
            let result = await client.sendTest(
                to: destination, url: webhookURL, thresholdPercent: 15, now: fixedNow, chinese: false
            )

            XCTAssertEqual(result, .failure(message: "HTTP 307", date: fixedNow))
            XCTAssertEqual(WebhookDeliveryMockURLProtocol.requestedURLs(), [webhookURL.absoluteString])
            if case let .failure(message, _) = result {
                XCTAssertFalse(message.contains("SECRETTOKEN"))
                XCTAssertFalse(message.contains("hooks.example.com"))
                XCTAssertFalse(message.contains(rawTarget))
            }
        }
    }

    func testWebhookDeliveryClientSucceedsWithoutBufferingLargeStreamedResponse() async throws {
        let webhookURL = try XCTUnwrap(URL(string: "https://hooks.example.com/services/T1/B2/STREAMED"))
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        let destination = WebhookDestination(label: "Team", format: .json, isEnabled: true)
        let stopExpectation = expectation(description: "Streamed response task cancelled after headers")
        let fulfilledStop = LockedBox(false)

        WebhookDeliveryMockURLProtocol.configure(
            startHandler: { proto, request in
                let response = request.url.flatMap { requestURL in
                    HTTPURLResponse(
                        url: requestURL,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Length": "1073741824"]
                    )
                }
                guard let response else {
                    proto.client?.urlProtocol(proto, didFailWithError: URLError(.badServerResponse))
                    return
                }
                // On macOS 27.3 CFNetwork, URLProtocol holds didReceive until finishLoading;
                // send a small chunk with a 1 GiB Content-Length header and finish so the test
                // verifies HeaderOnlyWebhookTaskDelegate returns 200 OK without buffering the body
                // and cancels the task upon receiving headers.
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                proto.client?.urlProtocol(proto, didLoad: Data(repeating: 0x41, count: 64))
                proto.client?.urlProtocolDidFinishLoading(proto)
            },
            stopHandler: {
                let shouldFulfill = fulfilledStop.withLock { alreadyFulfilled in
                    if alreadyFulfilled { return false }
                    alreadyFulfilled = true
                    return true
                }
                if shouldFulfill { stopExpectation.fulfill() }
            }
        )
        defer { WebhookDeliveryMockURLProtocol.reset() }

        let session = makeMockWebhookSession()
        defer { session.invalidateAndCancel() }
        let client = QuotaWebhookDeliveryClient(timeout: 2, session: session, clock: { fixedNow })
        let result = await client.sendTest(
            to: destination, url: webhookURL, thresholdPercent: 15, now: fixedNow, chinese: false
        )

        XCTAssertEqual(result, .success(statusCode: 200, date: fixedNow))
        await fulfillment(of: [stopExpectation], timeout: 2.0)
    }
}

private final class WebhookDeliveryMockURLProtocol: URLProtocol {
    typealias StartHandler = @Sendable (URLProtocol, URLRequest) -> Void

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var startHandler: StartHandler?
        private var stopHandler: (@Sendable () -> Void)?
        private var requestedURLs: [String] = []

        func configure(startHandler: @escaping StartHandler, stopHandler: (@Sendable () -> Void)? = nil) {
            lock.lock()
            self.startHandler = startHandler
            self.stopHandler = stopHandler
            requestedURLs = []
            lock.unlock()
        }

        func reset() {
            lock.lock()
            startHandler = nil
            stopHandler = nil
            requestedURLs = []
            lock.unlock()
        }

        func recordAndGetStartHandler(for urlString: String) -> StartHandler? {
            lock.lock()
            requestedURLs.append(urlString)
            let handler = startHandler
            lock.unlock()
            return handler
        }

        func currentStopHandler() -> (@Sendable () -> Void)? {
            lock.lock()
            let handler = stopHandler
            lock.unlock()
            return handler
        }

        func snapshotRequestedURLs() -> [String] {
            lock.lock()
            let snapshot = requestedURLs
            lock.unlock()
            return snapshot
        }
    }

    private static let state = State()

    static func configure(startHandler: @escaping StartHandler, stopHandler: (@Sendable () -> Void)? = nil) {
        state.configure(startHandler: startHandler, stopHandler: stopHandler)
    }

    static func reset() {
        state.reset()
    }

    static func requestedURLs() -> [String] {
        state.snapshotRequestedURLs()
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let urlString = request.url?.absoluteString ?? ""
        guard let handler = Self.state.recordAndGetStartHandler(for: urlString) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        handler(self, request)
    }

    override func stopLoading() {
        Self.state.currentStopHandler()?()
    }
}
