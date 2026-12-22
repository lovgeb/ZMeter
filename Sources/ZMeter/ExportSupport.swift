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
    static func renderPNGResult(
        _ content: some View,
        scale: CGFloat = 2
    ) -> Result<Data, ReportExportError> {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else
        {
            return .failure(.imageRenderFailed)
        }
        guard let png = rep.representation(using: .png, properties: [:]) else {
            return .failure(.pngEncodingFailed)
        }
        return .success(png)
    }

    /// Renders a SwiftUI view into PNG data at the requested display scale
    /// (defaults to 2x for sharp shareable report cards).
    static func renderPNG(
        _ content: some View,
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
        guard let url = savePanel(name: name, type: type), let data = makeData() else { return nil }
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
        case let .success(encoded):
            png = encoded
        case let .failure(error):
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

protocol ExportCardStyled {}

extension ExportCardStyled {
    var ink: Color { ExportCardStyle.ink }
    var sub: Color { ExportCardStyle.sub }
    var hairline: Color { ExportCardStyle.hairline }
    var headerRule: Color { ExportCardStyle.headerRule }
    var cardBorder: Color { ExportCardStyle.cardBorder }

    func exportTableHead(
        _ label: String,
        width: CGFloat,
        alignment: HorizontalAlignment = .trailing,
        tracking: CGFloat = 0
    ) -> some View {
        Text(label)
            .font(.system(size: 8.5, weight: .semibold))
            .tracking(tracking)
            .foregroundStyle(sub)
            .frame(width: width, alignment: alignment == .leading ? .leading : .trailing)
    }

    @ViewBuilder
    func exportTableCell(
        _ text: String,
        width: CGFloat,
        color: Color? = nil,
        weight: Font.Weight = .semibold,
        style: ExportTableCellStyle = .report
    ) -> some View {
        let base = Text(text)
            .font(.system(size: style.fontSize, weight: weight, design: style.fontDesign).monospacedDigit())
            .foregroundStyle(color ?? ink)
        if let lineLimit = style.lineLimit, let minimumScaleFactor = style.minimumScaleFactor {
            base
                .lineLimit(lineLimit)
                .minimumScaleFactor(minimumScaleFactor)
                .frame(width: width, alignment: .trailing)
        } else if let multilineAlignment = style.multilineAlignment {
            base
                .multilineTextAlignment(multilineAlignment)
                .frame(width: width, alignment: .trailing)
        } else {
            base
                .frame(width: width, alignment: .trailing)
        }
    }
}

struct ExportTableCellStyle {
    var fontSize: CGFloat = 11
    var fontDesign: Font.Design = .default
    var multilineAlignment: TextAlignment? = .trailing
    var lineLimit: Int?
    var minimumScaleFactor: CGFloat?

    static let report = ExportTableCellStyle()
    static let ledger = ExportTableCellStyle(
        fontSize: 10,
        fontDesign: .rounded,
        multilineAlignment: nil,
        lineLimit: 1,
        minimumScaleFactor: 0.8
    )
}

struct ExportCardHeader: View, ExportCardStyled {
    let eyebrow: String
    let title: String
    let generatedAt: Date
    let accent: Color
    let titleSize: CGFloat

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 5) {
                    Circle()
                        .fill(accent)
                        .frame(width: 6, height: 6)
                    Text(eyebrow)
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(prefersChinese ? 0 : 1.0)
                        .foregroundStyle(accent)
                }
                Text(title)
                    .font(.system(size: titleSize, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(ink)
            }
            Spacer()
            Text(L("generated at") + " " + ExportCardStyle.formattedStamp(from: generatedAt))
                .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                .foregroundStyle(sub)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.90), in: Capsule())
                .overlay { Capsule().strokeBorder(cardBorder, lineWidth: 0.6) }
        }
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
            .overlay { shape.strokeBorder(ExportCardStyle.cardBorder, lineWidth: 0.6) }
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
