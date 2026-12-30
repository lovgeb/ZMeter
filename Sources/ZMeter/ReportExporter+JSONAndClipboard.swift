import Foundation
import UniformTypeIdentifiers
import ZMeterCore

extension ReportExporter {
    static func jsonData(
        for months: [MonthReport],
        subscriptions: [String: [AgentSubscription]] = [:],
        generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) throws -> Data {
        do {
            return try ReportJSONEncoder.encodeMonthly(
                months,
                subscriptions: subscriptions,
                generatedAt: generatedAt,
                calendar: calendar
            )
        } catch {
            throw ReportExportError.jsonEncodingFailed
        }
    }

    static func yearJSONData(
        for years: [YearReport],
        subscriptions: [String: [AgentSubscription]] = [:],
        generatedAt: Date = Date(),
        calendar: Calendar = .current
    ) throws -> Data {
        do {
            return try ReportJSONEncoder.encodeYearly(
                years,
                subscriptions: subscriptions,
                generatedAt: generatedAt,
                calendar: calendar
            )
        } catch {
            throw ReportExportError.jsonEncodingFailed
        }
    }

    @discardableResult
    static func saveJSON(
        _ months: [MonthReport],
        subscriptions: [String: [AgentSubscription]] = [:]
    ) -> URL? {
        ExportPipeline.saveThrowing(
            name: "ZMeter-monthly-\(months.first?.key ?? "export").json",
            type: .json,
            logPrefix: errorLogPrefix
        ) {
            try jsonData(for: months, subscriptions: subscriptions)
        }
    }

    @discardableResult
    static func saveYearJSON(
        _ years: [YearReport],
        subscriptions: [String: [AgentSubscription]] = [:]
    ) -> URL? {
        ExportPipeline.saveThrowing(
            name: "ZMeter-yearly-\(years.first?.key ?? "export").json",
            type: .json,
            logPrefix: errorLogPrefix
        ) {
            try yearJSONData(for: years, subscriptions: subscriptions)
        }
    }

    @discardableResult
    static func copyImage(
        _ data: some ReportData,
        subscriptions: [String: [AgentSubscription]] = [:],
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) async -> Bool {
        await copyImage(
            data,
            subscriptions: subscriptions,
            currencyContext: currencyContext,
            writePasteboard: { ExportPipeline.writeImageToPasteboard($0) },
            onError: { ExportPipeline.presentError($0, logPrefix: errorLogPrefix) }
        )
    }

    @discardableResult
    static func copyImage(
        _ data: some ReportData,
        subscriptions: [String: [AgentSubscription]] = [:],
        currencyContext: CurrencyDisplayContext = .usdFallback,
        writePasteboard: (EncodedClipboardImage) -> Result<Void, ReportExportError>,
        onError: (Error) -> Void
    ) async -> Bool {
        await ExportPipeline.copyImage(
            captureImage: {
                await captureCGImage(
                    for: data,
                    subscriptions: subscriptions,
                    currencyContext: currencyContext
                )
            },
            writePasteboard: writePasteboard,
            onError: onError
        )
    }
}

extension SubscriptionLedgerExporter {
    @discardableResult
    static func copyImage(
        year: Int,
        subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current,
        currencyContext: CurrencyDisplayContext = .usdFallback
    ) async -> Bool {
        await ExportPipeline.copyImage(
            captureImage: {
                await captureCGImage(
                    year: year,
                    subscriptions: subscriptions,
                    calendar: calendar,
                    currencyContext: currencyContext
                )
            },
            writePasteboard: { ExportPipeline.writeImageToPasteboard($0) },
            onError: { ExportPipeline.presentError($0, logPrefix: errorLogPrefix) }
        )
    }

    @discardableResult
    static func copyImage(
        year: Int,
        subscriptions: [String: [AgentSubscription]],
        calendar: Calendar = .current,
        writePasteboard: (EncodedClipboardImage) -> Result<Void, ReportExportError>,
        onError: (Error) -> Void
    ) async -> Bool {
        await ExportPipeline.copyImage(
            captureImage: { await captureCGImage(year: year, subscriptions: subscriptions, calendar: calendar) },
            writePasteboard: writePasteboard,
            onError: onError
        )
    }
}
