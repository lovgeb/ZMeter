import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import ZMeterCore

// MARK: - Modal Panel Coordinator

/// Implemented by `AppDelegate` to suspend transient popover dismissal while
/// modal file panels or alerts are running.
@MainActor
protocol ModalPanelSuspending: AnyObject {
    func beginModalPanelSession()
    func endModalPanelSession()
    func activateForModalPanel()
}

/// Coordinates modal `NSSavePanel`, `NSOpenPanel`, and `NSAlert` presentations
/// so the transient menu bar popover stays open until the dialog finishes.
@MainActor
enum ModalPanelCoordinator {
    weak static var suspender: (any ModalPanelSuspending)?

    @discardableResult
    static func runModal<T>(_ present: () throws -> T) rethrows -> T {
        if let suspender {
            suspender.beginModalPanelSession()
            defer { suspender.endModalPanelSession() }
            suspender.activateForModalPanel()
            return try present()
        }
        NSApp?.activate(ignoringOtherApps: true)
        return try present()
    }
}

// MARK: - Shared Export Pipeline

@MainActor
enum ExportPipeline {
    /// Captures a SwiftUI view into a `CGImage` at the requested display scale
    /// (defaults to 2x for sharp shareable report cards).
    static func renderCGImage(_ content: some View, scale: CGFloat = 2) -> Result<CGImage, ReportExportError> {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        guard let cgImage = renderer.cgImage else {
            return .failure(.imageRenderFailed)
        }
        return .success(cgImage)
    }

    /// Encodes a `CGImage` directly to PNG bytes via `ImageIO` without an
    /// intermediate uncompressed TIFF buffer. Safe to run off `@MainActor`.
    nonisolated static func encodePNG(_ cgImage: CGImage) -> Result<Data, ReportExportError> {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return .failure(.pngEncodingFailed)
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            return .failure(.pngEncodingFailed)
        }
        return .success(mutableData as Data)
    }

    /// Renders a SwiftUI view into PNG data at the requested display scale
    /// (defaults to 2x for sharp shareable report cards), surfacing typed
    /// render or encoding failures.
    static func renderPNGResult(_ content: some View, scale: CGFloat = 2) -> Result<Data, ReportExportError> {
        renderCGImage(content, scale: scale).flatMap(encodePNG)
    }

    /// Renders a SwiftUI view into PNG data at the requested display scale
    /// (defaults to 2x for sharp shareable report cards).
    static func renderPNG(_ content: some View, scale: CGFloat = 2) -> Data? {
        try? renderPNGResult(content, scale: scale).get()
    }

    /// Presents a macOS save panel, suspending transient popover dismissal and
    /// activating the accessory app so the sheet appears in front of other windows.
    static func savePanel(name: String, type: UTType) -> URL? {
        ModalPanelCoordinator.runModal {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name
            panel.allowedContentTypes = [type]
            panel.canCreateDirectories = true
            return panel.runModal() == .OK ? panel.url : nil
        }
    }

    /// Logs the export error with the caller's context prefix and shows a
    /// modal warning alert.
    static func presentError(_ error: Error, logPrefix: String) {
        print("\(logPrefix) \(error)")
        ModalPanelCoordinator.runModal {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("Export failed")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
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
    static func save(name: String, type: UTType, logPrefix: String, makeData: () -> Data?) -> URL? {
        guard let url = savePanel(name: name, type: type), let data = makeData() else { return nil }
        return write(data, to: url, logPrefix: logPrefix)
    }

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

    /// Presents a save panel (or custom chooser) on `@MainActor`, captures a
    /// `CGImage` on `@MainActor` (allowing callers to await async icon
    /// prewarming first), then encodes PNG bytes and writes them to disk off
    /// the main thread before reporting errors or returning the URL on
    /// `@MainActor`.
    @discardableResult
    static func saveImage(
        chooseURL: () -> URL?,
        captureImage: () async -> Result<CGImage, ReportExportError>,
        encodeImage: @escaping @Sendable (CGImage) -> Result<Data, ReportExportError> = { encodePNG($0) },
        writeData: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1) },
        onError: (Error) -> Void,
        onExportStateChange: ((Bool) -> Void)? = nil
    ) async -> URL? {
        guard let url = chooseURL() else { return nil }
        onExportStateChange?(true)
        defer { onExportStateChange?(false) }
        let cgImage: CGImage
        switch await captureImage() {
        case let .success(captured):
            cgImage = captured
        case let .failure(error):
            onError(error)
            return nil
        }

        let writeResult: Result<URL, Error> = await Task.detached(priority: .userInitiated) {
            let png: Data
            switch encodeImage(cgImage) {
            case let .success(encoded):
                png = encoded
            case let .failure(error):
                return .failure(error)
            }
            do {
                try writeData(png, url)
                return .success(url)
            } catch {
                return .failure(error)
            }
        }.value

        switch writeResult {
        case let .success(savedURL):
            return savedURL
        case let .failure(error):
            onError(error)
            return nil
        }
    }

    /// Presents a save panel (or custom chooser), renders PNG data with typed
    /// error reporting, and writes it to disk synchronously.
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

@MainActor
enum ReportExportRenderer {
    static func renderPNGResult(
        clientIDs: [String], scale: CGFloat = 2, content: some View
    ) -> Result<Data, ReportExportError> {
        AgentIcon.prewarmSync(clientIDs: clientIDs)
        return ExportPipeline.renderPNGResult(content, scale: scale)
    }

    static func captureCGImage(
        clientIDs: [String], scale: CGFloat = 2, content: some View
    ) async -> Result<CGImage, ReportExportError> {
        await AgentIcon.prewarmAsync(clientIDs: clientIDs)
        return ExportPipeline.renderCGImage(content, scale: scale)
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

    static func formattedStamp(
        from date: Date, calendar: Calendar = .current, locale: Locale? = nil, chinese: Bool = prefersChinese
    ) -> String {
        SharedDateFormatter.exportTimestamp(for: date, calendar: calendar, locale: locale, chinese: chinese)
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
        _ label: String, width: CGFloat, alignment: HorizontalAlignment = .trailing, tracking: CGFloat = 0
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

    func exportTableHeaderRule() -> some View {
        padding(.bottom, 4)
            .overlay(alignment: .bottom) { Rectangle().fill(ExportCardStyle.headerRule).frame(height: 0.8) }
    }

    func exportTableRowDivider(index: Int, count: Int) -> some View {
        overlay(alignment: .bottom) {
            if index < count - 1 { Rectangle().fill(ExportCardStyle.hairline).frame(height: 0.6) }
        }
    }
}
