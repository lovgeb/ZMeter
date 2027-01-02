import Foundation
import UniformTypeIdentifiers
import ZMeterCore

extension ReportExporter {
    static func defaultHTMLFilename(for report: some ReportData) -> String {
        "zmeter-\(report.key).html"
    }

    @discardableResult
    static func saveHTML(
        _ report: some ReportData & Sendable,
        options: ReportHTMLOptions = ReportHTMLOptions(),
        onExportStateChange: ((Bool) -> Void)? = nil
    ) async -> URL? {
        await saveHTML(
            report,
            options: options,
            chooseURL: {
                ExportPipeline.savePanel(
                    name: defaultHTMLFilename(for: report),
                    type: .html
                )
            },
            onError: { ExportPipeline.presentError($0, logPrefix: errorLogPrefix) },
            onExportStateChange: onExportStateChange
        )
    }

    @discardableResult
    static func saveHTML(
        _ report: some ReportData & Sendable,
        options: ReportHTMLOptions = ReportHTMLOptions(),
        chooseURL: () -> URL?,
        writeData: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1) },
        onError: (Error) -> Void,
        onExportStateChange: ((Bool) -> Void)? = nil
    ) async -> URL? {
        await ExportPipeline.saveDataAsync(
            chooseURL: chooseURL,
            makeData: {
                try ReportHTMLExporter.generateData(for: report, options: options)
            },
            writeData: writeData,
            onError: onError,
            onExportStateChange: onExportStateChange
        )
    }
}
