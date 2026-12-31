import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import XCTest
@testable import ZMeter
@testable import ZMeterCore

private final class ClipboardTestLockBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private func makeClipboardTestCGImage(width: Int = 48, height: Int = 24) throws -> CGImage {
    let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(red: 0.15, green: 0.55, blue: 0.35, alpha: 1.0)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return try XCTUnwrap(context.makeImage())
}

final class ReportJSONExportTests: XCTestCase {
    private func utcCalendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        return calendar
    }

    private func makeSampleMarchReport() -> MonthReport {
        let claudeModel = ModelSegment(
            model: "claude-sonnet-4",
            tokens: 1500,
            input: 1000,
            output: 400,
            cacheRead: 50,
            cacheWrite: 30,
            reasoning: 20
        )
        let daySegment = ModelSegment(
            model: "claude",
            tokens: 1500,
            input: 0,
            output: 0,
            cacheRead: 0,
            cacheWrite: 0,
            reasoning: 0
        )
        return MonthReport(
            key: "2026-03",
            tokens: 1500,
            input: 1000,
            output: 400,
            cacheRead: 50,
            cacheWrite: 30,
            reasoning: 20,
            messages: 12,
            agents: [
                MonthlyAgentRow(
                    id: "claude",
                    tokens: 1500,
                    input: 1000,
                    output: 400,
                    cacheRead: 50,
                    cacheWrite: 30,
                    reasoning: 20,
                    messages: 12,
                    activeDays: 2,
                    models: [claudeModel]
                )
            ],
            models: [claudeModel],
            days: [DayContribution(date: "2026-03-10", segments: [daySegment], totalTokens: 1500)],
            prev: ReportPrev(key: "2026-02", tokens: 900, messages: 5, activeDays: 1)
        )
    }

    func testMonthlyJSONExportIncludesSchemaSortedKeysISO8601AndScopedSubscriptions() throws {
        let calendar = try utcCalendar()
        let generatedAt = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 3, day: 15, hour: 10, minute: 30, second: 0
        )))
        let march = makeSampleMarchReport()
        let marchSub = AgentSubscription(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID(),
            amount: 20, currency: .usd, cycle: .monthly, startDate: "2026-03-01"
        )
        let februarySub = AgentSubscription(
            id: UUID(uuidString: "22222222-2222-2222-2222-222222222222") ?? UUID(),
            amount: 15, currency: .usd, cycle: .monthly, startDate: "2026-02-01"
        )
        let undatedExtraSub = AgentSubscription(
            id: UUID(uuidString: "33333333-3333-3333-3333-333333333333") ?? UUID(),
            amount: 10, currency: .usd, cycle: .monthly, startDate: nil
        )
        let data = try ReportJSONEncoder.encodeMonthly(
            [march],
            subscriptions: ["claude": [marchSub, februarySub], "codex": [undatedExtraSub]],
            generatedAt: generatedAt,
            calendar: calendar
        )
        let jsonText = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(jsonText.contains("\"generatedAt\" : \"2026-03-15T10:30:00Z\""))
        let generatedAtIdx = try XCTUnwrap(jsonText.range(of: "\"generatedAt\"")?.lowerBound)
        let kindIdx = try XCTUnwrap(jsonText.range(of: "\"kind\"")?.lowerBound)
        let reportsIdx = try XCTUnwrap(jsonText.range(of: "\"reports\"")?.lowerBound)
        let schemaIdx = try XCTUnwrap(jsonText.range(of: "\"schemaVersion\"")?.lowerBound)
        XCTAssertTrue(generatedAtIdx < kindIdx && kindIdx < reportsIdx && reportsIdx < schemaIdx)

        let decoded = try ReportJSONEncoder.makeDecoder().decode(ReportJSONExport.self, from: data)
        XCTAssertEqual(decoded.schemaVersion, ReportJSONExport.currentSchemaVersion)
        XCTAssertEqual(decoded.kind, .monthly)
        XCTAssertEqual(decoded.generatedAt, generatedAt)
        XCTAssertEqual(decoded.totals.tokens, 1500)
        XCTAssertEqual(decoded.totals.activeDays, 1)

        let period = try XCTUnwrap(decoded.reports.first)
        XCTAssertEqual(period.key, "2026-03")
        XCTAssertEqual(period.previous?.key, "2026-02")
        XCTAssertEqual(period.models.map(\.model), ["claude-sonnet-4"])
        XCTAssertEqual(period.series.first?.date, "2026-03-10")
        XCTAssertEqual(period.series.first?.agents.first?.displayName, "Claude Code")
        XCTAssertEqual(period.subscriptions["claude"], [marchSub])
        XCTAssertEqual(period.subscriptions["codex"], [undatedExtraSub])
        XCTAssertEqual(period.agents.map(\.id), ["claude", "codex"])
        XCTAssertEqual(period.agents.first?.subscriptions, [marchSub])
        XCTAssertEqual(period.agents.last?.tokens, 0)
        XCTAssertEqual(period.agents.last?.subscriptions, [undatedExtraSub])
    }

    func testEmptyMonthsYearsAndSubscriptionsProduceValidJSON() throws {
        let calendar = try utcCalendar()
        let fixedDate = Date(timeIntervalSince1970: 1_767_225_600)

        let emptyMonthsData = try ReportJSONEncoder.encodeMonthly(
            [],
            subscriptions: [:],
            generatedAt: fixedDate,
            calendar: calendar
        )
        let decodedMonths = try ReportJSONEncoder.makeDecoder().decode(
            ReportJSONExport.self,
            from: emptyMonthsData
        )
        XCTAssertEqual(decodedMonths.schemaVersion, ReportJSONExport.currentSchemaVersion)
        XCTAssertEqual(decodedMonths.kind, .monthly)
        XCTAssertEqual(decodedMonths.totals, ReportJSONTotals())
        XCTAssertTrue(decodedMonths.reports.isEmpty)

        let emptyYearsData = try ReportJSONEncoder.encodeYearly(
            [],
            subscriptions: [:],
            generatedAt: fixedDate,
            calendar: calendar
        )
        let decodedYears = try ReportJSONEncoder.makeDecoder().decode(
            ReportJSONExport.self,
            from: emptyYearsData
        )
        XCTAssertEqual(decodedYears.kind, .yearly)
        XCTAssertEqual(decodedYears.totals, ReportJSONTotals())
        XCTAssertTrue(decodedYears.reports.isEmpty)
    }

    func testYearlyJSONExportExcludesInactiveUndatedSubscriptionsForFinishedYear() throws {
        let calendar = try utcCalendar()
        let generatedAt = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1)))

        let year2025 = YearReport(
            key: "2025",
            tokens: 4000,
            input: 3000,
            output: 1000,
            messages: 20,
            activeDays: 5,
            agents: [MonthlyAgentRow(id: "claude", tokens: 4000, input: 3000, output: 1000, activeDays: 5)]
        )
        let claudeUndated = AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: nil)
        let codexUndated = AgentSubscription(amount: 20, currency: .usd, cycle: .monthly, startDate: nil)

        let data = try ReportJSONEncoder.encodeYearly(
            [year2025],
            subscriptions: ["claude": [claudeUndated], "codex": [codexUndated]],
            generatedAt: generatedAt,
            calendar: calendar
        )
        let decoded = try ReportJSONEncoder.makeDecoder().decode(ReportJSONExport.self, from: data)
        let period = try XCTUnwrap(decoded.reports.first)
        XCTAssertEqual(period.subscriptions["claude"], [claudeUndated])
        XCTAssertNil(period.subscriptions["codex"])
        XCTAssertEqual(period.agents.map(\.id), ["claude"])
    }

    func testDuplicateDisplayNameTieBreakingMatchesBetweenScopeAndJSONEncoder() throws {
        let calendar = try utcCalendar()
        let generatedAt = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 15)))
        let march = makeSampleMarchReport()
        let mcodeSub = AgentSubscription(
            id: UUID(uuidString: "44444444-4444-4444-4444-444444444444") ?? UUID(),
            amount: 12, currency: .usd, cycle: .monthly, startDate: "2026-03-01"
        )
        let micodeSub = AgentSubscription(
            id: UUID(uuidString: "55555555-5555-5555-5555-555555555555") ?? UUID(),
            amount: 18, currency: .usd, cycle: .monthly, startDate: "2026-03-01"
        )
        let subscriptions = ["micode": [micodeSub], "mcode": [mcodeSub]]

        XCTAssertEqual(AgentNaming.displayName(for: "mcode"), "MiMo Code")
        XCTAssertEqual(AgentNaming.displayName(for: "micode"), "MiMo Code")

        let scoped = ReportSubscriptionScope.filteredSubscriptions(
            for: march,
            from: subscriptions,
            at: generatedAt,
            calendar: calendar
        )
        let rows = ReportSubscriptionScope.agentRows(for: march, filteredSubscriptions: scoped)
        let jsonExport = ReportJSONEncoder.monthlyExport(
            months: [march],
            subscriptions: subscriptions,
            generatedAt: generatedAt,
            calendar: calendar
        )
        let jsonPeriod = try XCTUnwrap(jsonExport.reports.first)

        XCTAssertEqual(rows.extraSubscribed.map(\.id), ["mcode", "micode"])
        XCTAssertEqual(rows.all.map(\.id), ["claude", "mcode", "micode"])
        XCTAssertEqual(jsonPeriod.agents.map(\.id), rows.all.map(\.id))
        XCTAssertEqual(jsonPeriod.subscriptions, scoped)
    }
}

final class ClipboardImageExportTests: XCTestCase {
    @MainActor
    func testCopyImageEncodesPNGAndTIFFOffMainThreadAndWritesPasteboard() async throws {
        let image = try makeClipboardTestCGImage(width: 48, height: 24)
        let encodeOffMain = ClipboardTestLockBox(false)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var capturedError: Error?

        let copied = await ExportPipeline.copyImage(
            captureImage: {
                XCTAssertTrue(Thread.isMainThread)
                return .success(image)
            },
            encodeImage: { cgImage in
                encodeOffMain.withLock { $0 = !Thread.isMainThread }
                return ExportPipeline.encodeClipboardImage(cgImage)
            },
            writePasteboard: { payload in
                XCTAssertTrue(Thread.isMainThread)
                return ExportPipeline.writeImageToPasteboard(payload, pasteboard: pasteboard)
            },
            onError: { capturedError = $0 }
        )

        XCTAssertTrue(copied)
        XCTAssertNil(capturedError)
        XCTAssertTrue(encodeOffMain.withLock { $0 })

        let pngData = try XCTUnwrap(pasteboard.data(forType: .png))
        let tiffData = try XCTUnwrap(pasteboard.data(forType: .tiff))
        XCTAssertEqual(Array(pngData.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        let tiffSource = try XCTUnwrap(CGImageSourceCreateWithData(tiffData as CFData, nil))
        let decodedTIFF = try XCTUnwrap(CGImageSourceCreateImageAtIndex(tiffSource, 0, nil))
        XCTAssertEqual(decodedTIFF.width, 48)
        XCTAssertEqual(decodedTIFF.height, 24)
    }

    @MainActor
    func testCopyImageFailurePreservesExistingClipboardDataAndReportsError() async throws {
        let image = try makeClipboardTestCGImage()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("existing-clipboard-value", forType: .string)

        var captureError: Error?
        let captureCopied = await ExportPipeline.copyImage(
            captureImage: { .failure(.imageRenderFailed) },
            writePasteboard: { ExportPipeline.writeImageToPasteboard($0, pasteboard: pasteboard) },
            onError: { captureError = $0 }
        )
        XCTAssertFalse(captureCopied)
        XCTAssertEqual(captureError as? ReportExportError, .imageRenderFailed)
        XCTAssertEqual(pasteboard.string(forType: .string), "existing-clipboard-value")

        var encodeError: Error?
        let encodeCopied = await ExportPipeline.copyImage(
            captureImage: { .success(image) },
            encodeImage: { _ in .failure(.tiffEncodingFailed) },
            writePasteboard: { ExportPipeline.writeImageToPasteboard($0, pasteboard: pasteboard) },
            onError: { encodeError = $0 }
        )
        XCTAssertFalse(encodeCopied)
        XCTAssertEqual(encodeError as? ReportExportError, .tiffEncodingFailed)
        XCTAssertEqual(pasteboard.string(forType: .string), "existing-clipboard-value")

        var writeError: Error?
        let writeCopied = await ExportPipeline.copyImage(
            captureImage: { .success(image) },
            writePasteboard: { _ in .failure(.clipboardWriteFailed) },
            onError: { writeError = $0 }
        )
        XCTAssertFalse(writeCopied)
        XCTAssertEqual(writeError as? ReportExportError, .clipboardWriteFailed)
        XCTAssertEqual(pasteboard.string(forType: .string), "existing-clipboard-value")
    }

    @MainActor
    func testClipboardExportNoticeAndErrorDescriptions() {
        let notice = Store.ExportNotice(copiedLabel: "2026-03")
        XCTAssertNil(notice.url)
        XCTAssertEqual(notice.destination, .clipboard("2026-03"))

        let root = ExportNoticeBanner(notice: notice) {}
            .environment(\.colorScheme, .dark)
            .padding(8)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: ZMetrics.popoverWidth, height: 80)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hosting.fittingSize.width, 100)

        for error: ReportExportError in [
            .imageRenderFailed,
            .pngEncodingFailed,
            .tiffEncodingFailed,
            .clipboardWriteFailed,
            .jsonEncodingFailed
        ] {
            XCTAssertFalse(error.localizedDescription(chinese: false).isEmpty)
            XCTAssertFalse(error.localizedDescription(chinese: true).isEmpty)
        }
    }
}
