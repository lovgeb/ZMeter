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

extension ExportPipeline {
    /// Presents a save panel (or custom chooser) on `@MainActor`, then builds
    /// and writes the payload off `@MainActor` inside `Task.detached` so large
    /// exports never block the menu bar popover.
    @discardableResult
    static func saveDataAsync(
        chooseURL: () -> URL?,
        makeData: @escaping @Sendable () throws -> Data,
        writeData: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1) },
        onError: (Error) -> Void,
        onExportStateChange: ((Bool) -> Void)? = nil
    ) async -> URL? {
        guard let url = chooseURL() else { return nil }
        onExportStateChange?(true)
        defer { onExportStateChange?(false) }

        let result: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let data = try makeData()
                try writeData(data, url)
                return .success(url)
            } catch {
                return .failure(error)
            }
        }.value

        switch result {
        case let .success(savedURL):
            return savedURL
        case let .failure(error):
            onError(error)
            return nil
        }
    }
}
