import AppKit
import Foundation
import ZMeterCore

@MainActor
extension ZMeterLogger {
    func revealLogInFinder() {
        ensureLogFileExists()
        NSWorkspace.shared.activateFileViewerSelecting([logURL])
    }

    @discardableResult
    func copyDiagnosticsToPasteboard(
        quotaHealth: QuotaHealthState,
        lastSuccessfulQuotaFetch: Date?,
        errorMessage: String?
    ) async -> String {
        let logger = self
        let bundle = await Task.detached(priority: .userInitiated) {
            logger.exportDiagnosticBundle(
                quotaHealth: quotaHealth,
                lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
                errorMessage: errorMessage
            )
        }.value
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(bundle, forType: .string)
        info("Copied redacted diagnostics bundle", category: "diagnostics")
        return bundle
    }

    func openTroubleshootingGuide() {
        NSWorkspace.shared.open(Self.troubleshootingURL)
    }
}
