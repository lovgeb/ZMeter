import Foundation
import ZMeterCore

extension Store {
    var hasActiveHookSessions: Bool {
        claudeSessionTracker.hasActiveWorkingSessions
    }

    func refreshClaudeHooksStatus(
        settingsURL: URL = ClaudeCodeHookInstaller.defaultSettingsURL
    ) {
        claudeHooksStatus = ClaudeCodeHookInstaller.status(settingsURL: settingsURL)
    }

    func startClaudeCodeHookServerIfEnabled() {
        guard quotaSettings.claudeHooksEnabled else { return }
        startClaudeCodeHookServer()
    }

    func startClaudeCodeHookServer() {
        let port = UInt16(QuotaDisplaySettings.sanitizeClaudeHooksPort(quotaSettings.claudeHooksPort))
        let server = ensureClaudeHookServer()
        do {
            _ = try server.start(port: port)
            claudeHookServerState = server.state
        } catch {
            claudeHookServerState = server.state
            claudeHooksNotice = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(error.localizedDescription)
            )
        }
    }

    func stopClaudeCodeHookServer() {
        claudeHookServer?.stop()
        claudeHookServerState = claudeHookServer?.state ?? .stopped
    }

    private func ensureClaudeHookServer() -> ClaudeCodeHookServer {
        if let existing = claudeHookServer {
            return existing
        }
        let server = ClaudeCodeHookServer(
            onPayload: { [weak self] payload in
                Task { @MainActor [weak self] in
                    self?.handleClaudeHookPayload(payload)
                }
            },
            onStateChange: { [weak self] state in
                Task { @MainActor [weak self] in
                    self?.claudeHookServerState = state
                }
            }
        )
        claudeHookServer = server
        return server
    }

    @discardableResult
    func installClaudeCodeHooks(
        settingsURL: URL = ClaudeCodeHookInstaller.defaultSettingsURL
    ) -> Result<ClaudeCodeHooksInstallResult, Error> {
        let port = QuotaDisplaySettings.sanitizeClaudeHooksPort(quotaSettings.claudeHooksPort)
        do {
            let result = try ClaudeCodeHookInstaller.install(port: port, settingsURL: settingsURL)
            claudeHooksStatus = ClaudeCodeHookInstaller.status(settingsURL: settingsURL)
            var next = quotaSettings
            next.setClaudeHooksEnabled(true)
            next.setClaudeHooksPort(port)
            applyQuotaSettings(next)
            notificationManager.requestAuthorizationIfNeeded { [weak self] status in
                self?.notificationAuthStatus = status
            }
            startClaudeCodeHookServer()
            if case .listening = claudeHookServerState {
                let message = result.backupPath != nil
                    ? L("Installed Claude Code hooks to ~/.claude/settings.json (backup saved).")
                    : L("Installed Claude Code hooks to ~/.claude/settings.json.")
                claudeHooksNotice = QuotaStatusNotice(kind: .success, message: message)
            }
            return .success(result)
        } catch {
            claudeHooksNotice = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(error.localizedDescription)
            )
            return .failure(error)
        }
    }

    @discardableResult
    func removeClaudeCodeHooks(
        settingsURL: URL = ClaudeCodeHookInstaller.defaultSettingsURL
    ) -> Result<ClaudeCodeHooksRemoveResult, Error> {
        do {
            let result = try ClaudeCodeHookInstaller.remove(settingsURL: settingsURL)
            claudeHooksStatus = ClaudeCodeHookInstaller.status(settingsURL: settingsURL)
            var next = quotaSettings
            next.setClaudeHooksEnabled(false)
            applyQuotaSettings(next)
            stopClaudeCodeHookServer()
            claudeSessionTracker.reset()
            activeHookSessions = []
            syncKeepAwake()
            let message = result.removedEntryCount > 0
                ? L("Removed ZMeter hooks from ~/.claude/settings.json (backup saved).")
                : L("No ZMeter hooks found in ~/.claude/settings.json.")
            claudeHooksNotice = QuotaStatusNotice(kind: .success, message: message)
            return .success(result)
        } catch {
            claudeHooksNotice = QuotaStatusNotice(
                kind: .error,
                message: ZMeterLogger.redact(error.localizedDescription)
            )
            return .failure(error)
        }
    }

    func setClaudeHooksPort(
        _ port: Int,
        settingsURL: URL = ClaudeCodeHookInstaller.defaultSettingsURL
    ) {
        let sanitized = QuotaDisplaySettings.sanitizeClaudeHooksPort(port)
        guard sanitized != quotaSettings.claudeHooksPort else { return }
        var next = quotaSettings
        next.setClaudeHooksPort(sanitized)
        applyQuotaSettings(next)
        if claudeHooksStatus.isInstalled {
            _ = installClaudeCodeHooks(settingsURL: settingsURL)
        } else if claudeHookServerState.isListening {
            startClaudeCodeHookServer()
        }
    }

    func setNotifyOnSessionNeedsInput(_ enabled: Bool) {
        var next = quotaSettings
        next.setNotifyOnSessionNeedsInput(enabled)
        applyQuotaSettings(next)
    }

    func setNotifyOnSessionFinished(_ enabled: Bool) {
        var next = quotaSettings
        next.setNotifyOnSessionFinished(enabled)
        applyQuotaSettings(next)
    }

    func setNotifyOnSessionFailed(_ enabled: Bool) {
        var next = quotaSettings
        next.setNotifyOnSessionFailed(enabled)
        applyQuotaSettings(next)
    }

    func handleClaudeHookPayload(_ payload: ClaudeCodeHookPayload) {
        let currentTime = now()
        let event = claudeSessionTracker.ingest(payload, settings: quotaSettings, now: currentTime)
        activeHookSessions = claudeSessionTracker.activeSessions
        if claudeSessionTracker.hasActiveWorkingSessions {
            recordClaudeHookActivity(at: currentTime)
        }
        syncKeepAwake()
        if let event {
            notificationManager.deliverSessionEvent(event)
        }
    }

    func focusTerminal(_ context: TerminalContext) {
        let helper = terminalFocusHelper
        Task(priority: .userInitiated) {
            _ = await helper.focus(context)
        }
    }
}
