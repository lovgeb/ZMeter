import AppKit
import Foundation
import ZMeterCore

extension Store {
    func updateStatuslineConfig(_ update: (inout StatuslineConfig) -> Void) {
        var next = statuslineConfig
        update(&next)
        let sanitized = next.sanitized
        guard sanitized != statuslineConfig else { return }
        statuslineConfig = sanitized
        StatuslineConfigPersistence.save(sanitized, to: defaults)
    }

    func toggleStatuslineSegment(_ segment: StatuslineSegment) {
        updateStatuslineConfig { config in
            config.toggle(segment)
        }
    }

    func setStatuslineANSIMode(_ mode: StatuslineANSIMode) {
        updateStatuslineConfig { config in
            config.ansiMode = mode
        }
    }

    func refreshClaudeCodeStatus() {
        claudeCodeStatus = ClaudeCodeSettingsInstaller.status()
    }

    @discardableResult
    func installClaudeCodeStatusline(
        settingsURL: URL = ClaudeCodeSettingsInstaller.defaultSettingsURL
    ) -> Result<ClaudeCodeInstallResult, Error> {
        do {
            let result = try ClaudeCodeSettingsInstaller.install(
                command: ClaudeCodeSettingsInstaller.defaultStatuslineCommand,
                settingsURL: settingsURL
            )
            claudeCodeStatus = ClaudeCodeSettingsInstaller.status(settingsURL: settingsURL)
            let message = result.backupPath != nil
                ? L("Installed statusLine to ~/.claude/settings.json (backup saved).")
                : L("Installed statusLine to ~/.claude/settings.json.")
            claudeCodeNotice = QuotaStatusNotice(kind: .success, message: message)
            return .success(result)
        } catch {
            claudeCodeNotice = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(error.localizedDescription)
            )
            return .failure(error)
        }
    }

    @discardableResult
    func resetClaudeCodeStatusline(
        settingsURL: URL = ClaudeCodeSettingsInstaller.defaultSettingsURL
    ) -> Result<ClaudeCodeResetResult, Error> {
        do {
            let result = try ClaudeCodeSettingsInstaller.reset(settingsURL: settingsURL)
            claudeCodeStatus = ClaudeCodeSettingsInstaller.status(settingsURL: settingsURL)
            let message = result.removedEntry
                ? L("Removed statusLine from ~/.claude/settings.json (backup saved).")
                : L("No statusLine entry found in ~/.claude/settings.json.")
            claudeCodeNotice = QuotaStatusNotice(kind: .success, message: message)
            return .success(result)
        } catch {
            claudeCodeNotice = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(error.localizedDescription)
            )
            return .failure(error)
        }
    }

    func copyStatuslineSnippet() {
        let snippet = ClaudeCodeSettingsInstaller.shellSnippet()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
    }
}
