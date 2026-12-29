import SwiftUI
import ZMeterCore

extension LocalAPISettingsSection {
    enum EnablePortResolution: Equatable {
        case useExistingPort
        case applyAndStart(port: Int)
        case invalidPort
    }

    struct StatusPresentation {
        let label: String
        let dotColor: Color
        let textColor: Color
    }

    nonisolated static func hasPendingPortChange(portInput: String, savedPort: Int) -> Bool {
        portInput.trimmingCharacters(in: .whitespacesAndNewlines) != String(savedPort)
    }

    nonisolated static func resolvePortForEnable(portInput: String, savedPort: Int) -> EnablePortResolution {
        guard hasPendingPortChange(portInput: portInput, savedPort: savedPort) else {
            return .useExistingPort
        }
        guard let parsed = QuotaDisplaySettings.parseLocalAPIPort(portInput) else {
            return .invalidPort
        }
        return .applyAndStart(port: parsed)
    }

    nonisolated static func isSnippetCopyAvailable(for status: LocalAPIServerStatus) -> Bool {
        if case .listening = status {
            return true
        }
        return false
    }

    static func statusPresentation(
        for status: LocalAPIServerStatus,
        colorScheme: ColorScheme
    ) -> StatusPresentation {
        switch status {
        case let .listening(port):
            let positive = ZColor.positive(for: colorScheme)
            return StatusPresentation(
                label: "\(L("Listening")) · 127.0.0.1:\(port)",
                dotColor: positive,
                textColor: positive
            )
        case let .starting(port):
            return StatusPresentation(
                label: "\(L("Starting")) · 127.0.0.1:\(port)",
                dotColor: Color.secondary.opacity(0.6),
                textColor: .secondary
            )
        case let .portConflict(port):
            let warning = ZColor.warning(for: colorScheme)
            return StatusPresentation(
                label: String(format: L("Port %d in use"), port),
                dotColor: warning,
                textColor: warning
            )
        case let .failed(port, _):
            let critical = ZColor.critical(for: colorScheme)
            return StatusPresentation(
                label: "\(L("Error")) · :\(port)",
                dotColor: critical,
                textColor: critical
            )
        case .stopped:
            return StatusPresentation(
                label: L("Stopped"),
                dotColor: Color.secondary.opacity(0.45),
                textColor: .secondary
            )
        }
    }
}
