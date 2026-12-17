import AppKit
import Foundation
import ZMeterCore

extension ZMeterLogger {
    @MainActor
    func revealLogInFinder() {
        ensureLogFileExists()
        NSWorkspace.shared.activateFileViewerSelecting([logURL])
    }

    @MainActor
    @discardableResult
    func copyDiagnosticsToPasteboard(
        quotaHealth: QuotaHealthState,
        lastSuccessfulQuotaFetch: Date?,
        errorMessage: String?
    ) -> String {
        let bundle = exportDiagnosticBundle(
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            errorMessage: errorMessage
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(bundle, forType: .string)
        info("Copied redacted diagnostics bundle", category: "diagnostics")
        return bundle
    }

    @MainActor
    func openTroubleshootingGuide() {
        NSWorkspace.shared.open(Self.troubleshootingURL)
    }
}
