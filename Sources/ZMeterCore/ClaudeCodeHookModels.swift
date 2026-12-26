import Foundation

/// Hook event names emitted by Claude Code to ZMeter's loopback receiver.
public enum ClaudeCodeHookEventName: Equatable, Hashable, Sendable {
    case sessionStart
    case sessionEnd
    case userPromptSubmit
    case stop
    case stopFailure
    case taskCompleted
    case preToolUse
    case postToolUse
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "SessionStart":
            self = .sessionStart
        case "SessionEnd":
            self = .sessionEnd
        case "UserPromptSubmit":
            self = .userPromptSubmit
        case "Stop":
            self = .stop
        case "StopFailure":
            self = .stopFailure
        case "TaskCompleted":
            self = .taskCompleted
        case "PreToolUse":
            self = .preToolUse
        case "PostToolUse":
            self = .postToolUse
        default:
            self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .sessionStart: "SessionStart"
        case .sessionEnd: "SessionEnd"
        case .userPromptSubmit: "UserPromptSubmit"
        case .stop: "Stop"
        case .stopFailure: "StopFailure"
        case .taskCompleted: "TaskCompleted"
        case .preToolUse: "PreToolUse"
        case .postToolUse: "PostToolUse"
        case let .unknown(raw): raw
        }
    }
}

/// Terminal environment metadata captured when a Claude Code hook fires.
public struct TerminalContext: Codable, Equatable, Hashable, Sendable {
    public let termProgram: String?
    public let itermSessionID: String?
    public let tmux: String?
    public let tmuxPane: String?
    public let pid: Int?

    public init(
        termProgram: String? = nil,
        itermSessionID: String? = nil,
        tmux: String? = nil,
        tmuxPane: String? = nil,
        pid: Int? = nil
    ) {
        self.termProgram = Self.cleaned(termProgram)
        self.itermSessionID = Self.cleaned(itermSessionID)
        self.tmux = Self.cleaned(tmux)
        self.tmuxPane = Self.cleaned(tmuxPane)
        self.pid = (pid ?? 0) > 0 ? pid : nil
    }

    public static let empty = TerminalContext()

    public var hasTarget: Bool {
        termProgram != nil || itermSessionID != nil || tmuxPane != nil
    }

    public var displayTerminalName: String? {
        guard let raw = termProgram?.lowercased() else {
            return itermSessionID != nil ? "iTerm2" : nil
        }
        if raw.contains("iterm") { return "iTerm2" }
        if raw.contains("ghostty") { return "Ghostty" }
        if raw.contains("apple_terminal") || raw == "terminal" { return "Terminal" }
        if raw.contains("warp") { return "Warp" }
        if raw.contains("wezterm") { return "WezTerm" }
        return termProgram
    }

    public func focusHint(chinese: Bool = prefersChinese) -> String {
        let terminalName = displayTerminalName ?? L("Terminal", chinese: chinese)
        if let pane = tmuxPane {
            return chinese
                ? "点击聚焦 \(terminalName) · 窗格 \(pane)"
                : "Click to focus \(terminalName) · pane \(pane)"
        }
        return chinese
            ? "点击聚焦 \(terminalName)"
            : "Click to focus \(terminalName)"
    }

    public func merged(with fallback: TerminalContext) -> TerminalContext {
        TerminalContext(
            termProgram: termProgram ?? fallback.termProgram,
            itermSessionID: itermSessionID ?? fallback.itermSessionID,
            tmux: tmux ?? fallback.tmux,
            tmuxPane: tmuxPane ?? fallback.tmuxPane,
            pid: pid ?? fallback.pid
        )
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Sanitized in-memory representation of a Claude Code hook POST payload.
/// Raw transcripts and secrets are never persisted; only short redacted metadata is retained.
public struct ClaudeCodeHookPayload: Equatable, Sendable {
    public static let askUserQuestionToolName = "AskUserQuestion"
    public static let maxSummaryLength = 140

    public let sessionID: String
    public let eventName: ClaudeCodeHookEventName
    public let cwd: String?
    public let toolName: String?
    public let summary: String?
    public let terminal: TerminalContext

    public init(
        sessionID: String,
        eventName: ClaudeCodeHookEventName,
        cwd: String? = nil,
        toolName: String? = nil,
        summary: String? = nil,
        terminal: TerminalContext = .empty
    ) {
        self.sessionID = sessionID
        self.eventName = eventName
        self.cwd = cwd
        self.toolName = toolName
        self.summary = Self.sanitizeSummary(summary)
        self.terminal = terminal
    }

    public var projectName: String {
        guard let cwd, !cwd.isEmpty else {
            return "Claude Code"
        }
        let url = URL(filePath: cwd)
        let last = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return (last.isEmpty || last == "/") ? "Claude Code" : last
    }

    public static func parse(
        jsonData: Data,
        headers: [String: String] = [:]
    ) -> ClaudeCodeHookPayload? {
        guard let rawObject = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }

        let lowerHeaders = Dictionary(
            headers.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )

        let rawEvent = stringValue(rawObject["hook_event_name"])
            ?? stringValue(rawObject["event"])
            ?? stringValue(lowerHeaders["x-zmeter-event"])
        guard let rawEvent, !rawEvent.isEmpty else {
            return nil
        }

        let eventName = ClaudeCodeHookEventName(rawValue: rawEvent)
        let sessionID = stringValue(rawObject["session_id"])
            ?? stringValue(rawObject["sessionId"])
            ?? "claude-\(stringValue(lowerHeaders["x-zmeter-pid"]) ?? "default")"
        let cwd = stringValue(rawObject["cwd"])
        let toolName = stringValue(rawObject["tool_name"]) ?? stringValue(rawObject["toolName"])

        let headerTerminal = TerminalContext(
            termProgram: lowerHeaders["x-zmeter-term-program"],
            itermSessionID: lowerHeaders["x-zmeter-iterm-session-id"],
            tmux: lowerHeaders["x-zmeter-tmux"],
            tmuxPane: lowerHeaders["x-zmeter-tmux-pane"],
            pid: lowerHeaders["x-zmeter-pid"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        )
        let bodyTerminal = TerminalContext(
            termProgram: stringValue(rawObject["term_program"]),
            itermSessionID: stringValue(rawObject["iterm_session_id"]),
            tmux: stringValue(rawObject["tmux"]),
            tmuxPane: stringValue(rawObject["tmux_pane"]),
            pid: intValue(rawObject["pid"])
        )
        let summary = extractSummary(from: rawObject, eventName: eventName)

        return ClaudeCodeHookPayload(
            sessionID: sessionID,
            eventName: eventName,
            cwd: cwd,
            toolName: toolName,
            summary: summary,
            terminal: headerTerminal.merged(with: bodyTerminal)
        )
    }

    private static func extractSummary(
        from object: [String: Any],
        eventName: ClaudeCodeHookEventName
    ) -> String? {
        switch eventName {
        case .preToolUse:
            extractPreToolSummary(from: object)
        case .stopFailure:
            stringValue(object["error"])
                ?? stringValue(object["error_message"])
                ?? stringValue(object["reason"])
                ?? stringValue(object["message"])
        case .stop, .taskCompleted:
            stringValue(object["stop_reason"]) ?? stringValue(object["message"])
        default:
            nil
        }
    }

    private static func extractPreToolSummary(from object: [String: Any]) -> String? {
        if let toolInput = object["tool_input"] as? [String: Any] {
            let questions = toolInput["questions"] as? [[String: Any]]
            if let firstQuestion = stringValue(questions?.first?["question"]) {
                return firstQuestion
            }
            let direct = stringValue(toolInput["question"])
                ?? stringValue(toolInput["prompt"])
                ?? stringValue(toolInput["message"])
            if let direct {
                return direct
            }
        }
        return stringValue(object["message"])
    }

    private static func sanitizeSummary(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        let redacted = ZMeterLogger.redact(collapsed)
        if redacted.count <= maxSummaryLength {
            return redacted
        }
        return String(redacted.prefix(maxSummaryLength - 1)) + "…"
    }

    private static func stringValue(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let intVal = value as? Int { return intVal }
        if let numVal = value as? NSNumber { return numVal.intValue }
        if let strVal = value as? String { return Int(strVal.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
}

/// Transient in-memory lifecycle state for a Claude Code session.
public enum ClaudeCodeSessionState: Equatable, Sendable {
    case working
    case needsInput(promptSummary: String?)
    case finished
    case failed(summary: String?)

    public var isActiveForKeepAwake: Bool {
        switch self {
        case .working, .needsInput:
            true
        case .finished, .failed:
            false
        }
    }
}

/// Transient in-memory metadata for a single Claude Code session.
public struct ClaudeCodeSessionRecord: Identifiable, Equatable, Sendable {
    public var id: String { sessionID }
    public let sessionID: String
    public var cwd: String?
    public var projectName: String
    public var terminal: TerminalContext
    public var state: ClaudeCodeSessionState
    public let startedAt: Date
    public var updatedAt: Date

    public init(
        sessionID: String,
        cwd: String?,
        projectName: String,
        terminal: TerminalContext,
        state: ClaudeCodeSessionState,
        startedAt: Date,
        updatedAt: Date
    ) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.projectName = projectName
        self.terminal = terminal
        self.state = state
        self.startedAt = startedAt
        self.updatedAt = updatedAt
    }
}

/// User-facing notification event emitted by `ClaudeCodeSessionTracker`.
public struct ClaudeCodeSessionNotificationEvent: Equatable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable {
        case needsInput
        case finished
        case failed
    }

    public let sessionID: String
    public let kind: Kind
    public let projectName: String
    public let summary: String?
    public let terminal: TerminalContext
    public let timestamp: Date

    public init(
        sessionID: String,
        kind: Kind,
        projectName: String,
        summary: String?,
        terminal: TerminalContext,
        timestamp: Date
    ) {
        self.sessionID = sessionID
        self.kind = kind
        self.projectName = projectName
        self.summary = summary
        self.terminal = terminal
        self.timestamp = timestamp
    }
}

public enum ClaudeCodeHookServerState: Equatable, Sendable {
    case stopped
    case listening(host: String, port: UInt16)
    case failed(reason: String)

    public var isListening: Bool {
        if case .listening = self { return true }
        return false
    }

    public var boundPort: UInt16? {
        if case let .listening(_, port) = self { return port }
        return nil
    }
}

public enum ClaudeCodeHookServerError: Error, LocalizedError, Equatable, Sendable {
    case socketFailed(Int32)
    case bindFailed(port: UInt16, code: Int32)
    case listenFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case let .socketFailed(code):
            "Socket creation failed (errno \(code))"
        case let .bindFailed(port, code):
            "Could not bind 127.0.0.1:\(port) (errno \(code))"
        case let .listenFailed(code):
            "Socket listen failed (errno \(code))"
        }
    }
}
