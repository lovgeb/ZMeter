import AppKit
import ImageIO
import UniformTypeIdentifiers
import ZMeterCore

/// Pre-encoded PNG and TIFF representations ready to write to `NSPasteboard`.
struct EncodedClipboardImage: Equatable, Sendable {
    let png: Data
    let tiff: Data
}

extension ExportPipeline {
    /// Encodes a `CGImage` directly to TIFF bytes via `ImageIO`. Safe to run off `@MainActor`.
    nonisolated static func encodeTIFF(_ cgImage: CGImage) -> Result<Data, ReportExportError> {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.tiff.identifier as CFString,
            1,
            nil
        ) else {
            return .failure(.tiffEncodingFailed)
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            return .failure(.tiffEncodingFailed)
        }
        return .success(mutableData as Data)
    }

    /// Encodes both PNG and TIFF payloads from a `CGImage` off `@MainActor`.
    nonisolated static func encodeClipboardImage(
        _ cgImage: CGImage
    ) -> Result<EncodedClipboardImage, ReportExportError> {
        let png: Data
        switch encodePNG(cgImage) {
        case let .success(data):
            png = data
        case let .failure(error):
            return .failure(error)
        }
        let tiff: Data
        switch encodeTIFF(cgImage) {
        case let .success(data):
            tiff = data
        case let .failure(error):
            return .failure(error)
        }
        return .success(EncodedClipboardImage(png: png, tiff: tiff))
    }

    /// Writes PNG and TIFF representations to `pasteboard` without clearing existing
    /// clipboard contents until the pasteboard item is populated.
    static func writeImageToPasteboard(
        _ image: EncodedClipboardImage,
        pasteboard: NSPasteboard = .general
    ) -> Result<Void, ReportExportError> {
        let item = NSPasteboardItem()
        let wrotePNG = item.setData(image.png, forType: .png)
        let wroteTIFF = item.setData(image.tiff, forType: .tiff)
        guard wrotePNG, wroteTIFF else {
            return .failure(.clipboardWriteFailed)
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            return .failure(.clipboardWriteFailed)
        }
        return .success(())
    }

    /// Captures a `CGImage` on `@MainActor`, encodes PNG and TIFF payloads off
    /// `@MainActor`, and writes them to `NSPasteboard` on `@MainActor`.
    @discardableResult
    static func copyImage(
        captureImage: () async -> Result<CGImage, ReportExportError>,
        encodeImage: @escaping @Sendable (CGImage) -> Result<EncodedClipboardImage, ReportExportError> = {
            encodeClipboardImage($0)
        },
        writePasteboard: @MainActor (EncodedClipboardImage) -> Result<Void, ReportExportError> = {
            writeImageToPasteboard($0)
        },
        onError: (Error) -> Void
    ) async -> Bool {
        let cgImage: CGImage
        switch await captureImage() {
        case let .success(captured):
            cgImage = captured
        case let .failure(error):
            onError(error)
            return false
        }

        let encodedResult: Result<EncodedClipboardImage, ReportExportError> = await Task.detached(
            priority: .userInitiated
        ) {
            encodeImage(cgImage)
        }.value

        let encoded: EncodedClipboardImage
        switch encodedResult {
        case let .success(payload):
            encoded = payload
        case let .failure(error):
            onError(error)
            return false
        }

        switch writePasteboard(encoded) {
        case .success:
            return true
        case let .failure(error):
            onError(error)
            return false
        }
    }

    /// Presents a save panel, builds a throwing export payload only if confirmed,
    /// and writes it to disk while reporting encoding or I/O failures.
    @discardableResult
    static func saveThrowing(
        name: String,
        type: UTType,
        logPrefix: String,
        makeData: () throws -> Data
    ) -> URL? {
        guard let url = savePanel(name: name, type: type) else { return nil }
        do {
            let data = try makeData()
            return write(data, to: url, logPrefix: logPrefix)
        } catch {
            presentError(error, logPrefix: logPrefix)
            return nil
        }
    }
}
