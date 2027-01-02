import Foundation
import UniformTypeIdentifiers
import ZMeterCore

/// Formula-safe RFC 4180 CSV exporter for the Session Explorer's visible session table.
enum SessionExplorerCSVExporter {
    static func makeCSVData(
        sessions: [IndexedSession],
        currencyContext: CurrencyDisplayContext
    ) -> Data {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        let header = CSVEncoding.row([
            "session_id",
            "date",
            "started_at",
            "ended_at",
            "agent",
            "primary_model",
            "models_used",
            "input_tokens",
            "output_tokens",
            "cache_read_tokens",
            "cache_write_tokens",
            "reasoning_tokens",
            "total_tokens",
            "cache_share_pct",
            "turns",
            "estimated_cost_usd",
            "estimated_cost_\(currencyContext.currency.rawValue.lowercased())",
            "estimated_cache_savings_usd"
        ])

        var lines: [String] = [header]
        lines.reserveCapacity(sessions.count + 1)
        for session in sessions {
            lines.append(csvRow(for: session, iso: iso, currencyContext: currencyContext))
        }

        return CSVEncoding.encode(lines: lines)
    }

    private static func csvRow(
        for session: IndexedSession,
        iso: ISO8601DateFormatter,
        currencyContext: CurrencyDisplayContext
    ) -> String {
        let cachePct = session.cacheShare.map { String(format: "%.1f", $0 * 100.0) } ?? ""
        let convertedCost = currencyContext.exchangeRates.convertFromUSD(
            session.estimatedCostUSD,
            to: currencyContext.currency
        )
        let decimals = currencyContext.currency.decimalPlaces
        let convertedString = String(format: "%.\(decimals)f", convertedCost)
        return CSVEncoding.row([
            .text(session.id),
            .text(session.dayKey),
            .text(iso.string(from: session.startedAt)),
            .text(iso.string(from: session.endedAt)),
            .text(session.agentDisplayName),
            .text(session.primaryModel),
            .text(session.modelsUsed.joined(separator: "; ")),
            .numeric("\(session.inputTokens)"),
            .numeric("\(session.outputTokens)"),
            .numeric("\(session.cacheReadTokens)"),
            .numeric("\(session.cacheWriteTokens)"),
            .numeric("\(session.reasoningTokens)"),
            .numeric("\(session.totalTokens)"),
            cachePct.isEmpty ? .text("") : .numeric(cachePct),
            .numeric("\(session.turnCount)"),
            .numeric(String(format: "%.4f", session.estimatedCostUSD)),
            .numeric(convertedString),
            .numeric(String(format: "%.4f", session.estimatedCacheSavingsUSD))
        ])
    }

    static func exportNoticeDetail(sessionCount: Int, chinese: Bool = prefersChinese) -> String {
        let clamped = max(0, sessionCount)
        let unit = clamped == 1 ? L("session", chinese: chinese) : L("sessions", chinese: chinese)
        return "\(clamped) \(unit)"
    }

    @MainActor
    @discardableResult
    static func exportWithSavePanel(
        sessions: [IndexedSession],
        dateTag: String,
        currencyContext: CurrencyDisplayContext
    ) -> URL? {
        let filename = "zmeter-sessions-\(dateTag).csv"
        return ExportPipeline.save(
            name: filename,
            type: .commaSeparatedText,
            logPrefix: "[ZMeter] session CSV export failed:"
        ) {
            makeCSVData(sessions: sessions, currencyContext: currencyContext)
        }
    }
}
