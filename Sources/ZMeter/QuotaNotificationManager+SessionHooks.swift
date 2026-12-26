import Foundation
import ZMeterCore

extension QuotaNotificationManager {
    static let notificationKindUserInfoKey = "zmeter.notificationKind"
    static let sessionNotificationKindValue = "session"
    static let termProgramUserInfoKey = "zmeter.termProgram"
    static let itermSessionIDUserInfoKey = "zmeter.itermSessionID"
    static let tmuxUserInfoKey = "zmeter.tmux"
    static let tmuxPaneUserInfoKey = "zmeter.tmuxPane"
    static let pidUserInfoKey = "zmeter.pid"

    func deliverSessionEvent(
        _ event: ClaudeCodeSessionNotificationEvent,
        chinese: Bool = prefersChinese
    ) {
        onDeliverSessionEvent?(event)
        guard authStatus == .authorized else { return }
        let copy = Self.sessionNotificationContent(for: event, chinese: chinese)
        let identifier = "zmeter.session.\(event.sessionID).\(event.kind.rawValue)"
        let userInfo = Self.makeSessionUserInfo(for: event.terminal)
        postNotification(identifier: identifier, title: copy.title, body: copy.body, userInfo: userInfo)
    }

    static func sessionNotificationContent(
        for event: ClaudeCodeSessionNotificationEvent,
        chinese: Bool = prefersChinese
    ) -> (title: String, body: String) {
        let project = event.projectName
        let focusHint = event.terminal.focusHint(chinese: chinese)
        switch event.kind {
        case .needsInput:
            let title = chinese
                ? "Claude Code 等待输入 · \(project)"
                : "Claude Code needs input · \(project)"
            let detail = event.summary ?? L("Waiting for your response", chinese: chinese)
            return (title, "\(detail)\n\(focusHint)")
        case .finished:
            let title = chinese
                ? "Claude Code 已完成 · \(project)"
                : "Claude Code finished · \(project)"
            let detail = event.summary ?? L("Turn completed", chinese: chinese)
            return (title, "\(detail) · \(focusHint)")
        case .failed:
            let title = chinese
                ? "Claude Code 失败 · \(project)"
                : "Claude Code failed · \(project)"
            let detail = event.summary ?? L("Session stopped with an error", chinese: chinese)
            return (title, "\(detail) · \(focusHint)")
        }
    }

    static func makeSessionUserInfo(for terminal: TerminalContext) -> [AnyHashable: Any] {
        var userInfo: [AnyHashable: Any] = [
            notificationKindUserInfoKey: sessionNotificationKindValue
        ]
        if let termProgram = terminal.termProgram {
            userInfo[termProgramUserInfoKey] = termProgram
        }
        if let itermSessionID = terminal.itermSessionID {
            userInfo[itermSessionIDUserInfoKey] = itermSessionID
        }
        if let tmux = terminal.tmux {
            userInfo[tmuxUserInfoKey] = tmux
        }
        if let tmuxPane = terminal.tmuxPane {
            userInfo[tmuxPaneUserInfoKey] = tmuxPane
        }
        if let pid = terminal.pid {
            userInfo[pidUserInfoKey] = pid
        }
        return userInfo
    }

    nonisolated static func sessionTerminalContext(from userInfo: [AnyHashable: Any]) -> TerminalContext? {
        guard (userInfo[notificationKindUserInfoKey] as? String) == sessionNotificationKindValue else {
            return nil
        }
        return TerminalContext(
            termProgram: userInfo[termProgramUserInfoKey] as? String,
            itermSessionID: userInfo[itermSessionIDUserInfoKey] as? String,
            tmux: userInfo[tmuxUserInfoKey] as? String,
            tmuxPane: userInfo[tmuxPaneUserInfoKey] as? String,
            pid: userInfo[pidUserInfoKey] as? Int
        )
    }

    func handleNotificationUserInfo(_ userInfo: [AnyHashable: Any]) {
        if let terminalContext = Self.sessionTerminalContext(from: userInfo) {
            onSessionNotificationClick?(terminalContext)
        } else {
            onNotificationClick?()
        }
    }
}
