import Foundation

/// Typed errors surfaced when rendering, encoding, or copying an exported report fails.
public enum ReportExportError: LocalizedError, Equatable {
    case imageRenderFailed
    case pngEncodingFailed
    case tiffEncodingFailed
    case clipboardWriteFailed
    case jsonEncodingFailed
    case htmlEncodingFailed

    public var errorDescription: String? {
        localizedDescription(chinese: prefersChinese)
    }

    public func localizedDescription(chinese: Bool) -> String {
        switch self {
        case .imageRenderFailed:
            L("Could not render the report image. Please try exporting again.", chinese: chinese)
        case .pngEncodingFailed:
            L("Could not encode the report image as PNG. Please try exporting again.", chinese: chinese)
        case .tiffEncodingFailed:
            L("Could not encode the report image as TIFF. Please try exporting again.", chinese: chinese)
        case .clipboardWriteFailed:
            L("Could not copy the report image to the clipboard. Please try again.", chinese: chinese)
        case .jsonEncodingFailed:
            L("Could not encode the usage report as JSON. Please try exporting again.", chinese: chinese)
        case .htmlEncodingFailed:
            L("Could not generate the interactive HTML report. Please try exporting again.", chinese: chinese)
        }
    }
}
