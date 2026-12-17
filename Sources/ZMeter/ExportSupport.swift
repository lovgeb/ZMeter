import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZMeterCore

// MARK: - Shared Export Pipeline

@MainActor
enum ExportPipeline {
    /// Renders a SwiftUI view into PNG data at the requested display scale
    /// (defaults to 2x for sharp shareable report cards), surfacing typed
    /// render or encoding failures.
    static func renderPNGResult<Content: View>(
        _ content: Content,
        scale: CGFloat = 2
    ) -> Result<Data, ReportExportError> {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return .failure(.imageRenderFailed)
        }
        guard let png = rep.representation(using: .png, properties: [:]) else {
            return .failure(.pngEncodingFailed)
        }
        return .success(png)
    }

    /// Renders a SwiftUI view into PNG data at the requested display scale
    /// (defaults to 2x for sharp shareable report cards).
    static func renderPNG<Content: View>(
        _ content: Content,
        scale: CGFloat = 2
    ) -> Data? {
        try? renderPNGResult(content, scale: scale).get()
    }

    /// Presents a macOS save panel, activating the accessory app so the sheet
    /// appears in front of other windows.
    static func savePanel(name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        // accessory apps are never active; without this the panel lands behind
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Logs the export error with the caller's context prefix and shows a
    /// modal warning alert.
    static func presentError(_ error: Error, logPrefix: String) {
        print("\(logPrefix) \(error)")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("Export failed")
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// Writes exported bytes to disk, presenting an error dialog on failure.
    @discardableResult
    static func write(_ data: Data, to url: URL, logPrefix: String) -> URL? {
        do {
            try data.write(to: url)
            return url
        } catch {
            presentError(error, logPrefix: logPrefix)
            return nil
        }
    }

    /// Presents a save panel, builds the export payload only if confirmed, and
    /// writes it to the chosen destination.
    @discardableResult
    static func save(
        name: String,
        type: UTType,
        logPrefix: String,
        makeData: () -> Data?
    ) -> URL? {
        guard let url = savePanel(name: name, type: type) else { return nil }
        guard let data = makeData() else { return nil }
        return write(data, to: url, logPrefix: logPrefix)
    }

    /// Presents a save panel (or custom chooser), renders PNG data with typed
    /// error reporting, and writes it to disk.
    @discardableResult
    static func saveImage(
        chooseURL: () -> URL?,
        renderPNG: () -> Result<Data, ReportExportError>,
        writeData: (Data, URL) throws -> Void = { try $0.write(to: $1) },
        onError: (Error) -> Void
    ) -> URL? {
        guard let url = chooseURL() else { return nil }
        let png: Data
        switch renderPNG() {
        case .success(let encoded):
            png = encoded
        case .failure(let error):
            onError(error)
            return nil
        }
        do {
            try writeData(png, url)
            return url
        } catch {
            onError(error)
            return nil
        }
    }
}

// MARK: - Shared RFC 4180 CSV Encoding

enum CSVEncoding {
    /// Escapes a single CSV field per RFC 4180, quoting values that contain
    /// commas, double quotes, line feeds, or carriage returns.
    static func escape(_ field: String) -> String {
        let needsQuotes = field.unicodeScalars.contains { scalar in
            scalar == "," || scalar == "\"" || scalar == "\n" || scalar == "\r"
        }
        guard needsQuotes else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Encodes a single CSV row.
    static func row(_ fields: [String]) -> String {
        fields.map(escape).joined(separator: ",")
    }

    /// Encodes CSV lines as UTF-8 with BOM and CRLF line endings so Excel and
    /// Numbers open non-ASCII content cleanly.
    static func encode(lines: [String]) -> Data {
        Data(("\u{FEFF}" + lines.joined(separator: "\r\n")).utf8)
    }
}

// MARK: - Shared Light-Theme Export Card Style

enum ExportCardStyle {
    static let ink = Color(white: 0.11)
    static let sub = Color(white: 0.38)
    static let hairline = Color(red: 0.90, green: 0.92, blue: 0.95)
    static let headerRule = Color(red: 0.83, green: 0.86, blue: 0.90)
    static let cardBorder = Color.black.opacity(0.08)
    static let canvasTop = Color(red: 0.968, green: 0.974, blue: 0.984)
    static let canvasBottom = Color(red: 0.948, green: 0.956, blue: 0.970)

    static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = prefersChinese ? "yyyy年M月d日 HH:mm" : "MMM d, HH:mm"
        return formatter
    }()

    static func formattedStamp(from date: Date) -> String {
        stampFormatter.string(from: date)
    }
}

private struct ExportCanvasModifier: ViewModifier {
    let width: CGFloat
    let padding: CGFloat

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(width: width, alignment: .topLeading)
            .background(
                LinearGradient(
                    colors: [ExportCardStyle.canvasTop, ExportCardStyle.canvasBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .foregroundStyle(ExportCardStyle.ink)
            .environment(\.colorScheme, .light)
    }
}

private struct ExportCardSurfaceModifier: ViewModifier {
    var elevated: Bool = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white, in: shape)
            .overlay(shape.strokeBorder(ExportCardStyle.cardBorder, lineWidth: 0.6))
            .shadow(color: .black.opacity(elevated ? 0.045 : 0.03), radius: 1, y: 0.5)
            .shadow(color: .black.opacity(elevated ? 0.05 : 0.035), radius: elevated ? 7 : 4, y: 2)
    }
}

extension View {
    func exportCardCanvas(width: CGFloat, padding: CGFloat) -> some View {
        modifier(ExportCanvasModifier(width: width, padding: padding))
    }

    func exportCardSurface(elevated: Bool = false) -> some View {
        modifier(ExportCardSurfaceModifier(elevated: elevated))
    }
}
