import Foundation

/// Pure in-memory state machine tracking active Claude Code hook sessions.
public struct ClaudeCodeSessionTracker: Equatable, Sendable {
    public static let defaultStaleSessionTimeout: TimeInterval = 6 * 3600
    public static let maxTrackedSessions = 128

    public let maxSessions: Int
    public private(set) var sessions: [String: ClaudeCodeSessionRecord] = [:]

    public init(maxSessions: Int = ClaudeCodeSessionTracker.maxTrackedSessions) {
        self.maxSessions = max(1, maxSessions)
    }

    public var activeSessions: [ClaudeCodeSessionRecord] {
        sessions.values
            .filter(\.state.isActiveForKeepAwake)
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public var hasActiveWorkingSessions: Bool {
        sessions.values.contains { $0.state.isActiveForKeepAwake }
    }

    @discardableResult
    public mutating func ingest(
        _ payload: ClaudeCodeHookPayload,
        settings: QuotaDisplaySettings,
        now: Date = Date()
    ) -> ClaudeCodeSessionNotificationEvent? {
        pruneStaleSessions(now: now)
        let context = ResolvedContext(payload: payload, existing: sessions[payload.sessionID], now: now)

        switch payload.eventName {
        case .sessionStart, .userPromptSubmit:
            recordSession(context: context, state: .working)
            return nil
        case .preToolUse:
            return handlePreToolUse(payload: payload, context: context, settings: settings)
        case .postToolUse:
            if payload.toolName == ClaudeCodeHookPayload.askUserQuestionToolName {
                recordSession(context: context, state: .working)
            }
            return nil
        case .stop, .taskCompleted:
            return handleStop(payload: payload, context: context, settings: settings)
        case .stopFailure:
            return handleStopFailure(payload: payload, context: context, settings: settings)
        case .sessionEnd:
            sessions.removeValue(forKey: payload.sessionID)
            return nil
        case .unknown:
            return nil
        }
    }

    public mutating func pruneStaleSessions(
        now: Date = Date(),
        maxAge: TimeInterval = ClaudeCodeSessionTracker.defaultStaleSessionTimeout
    ) {
        sessions = sessions.filter { _, record in
            now.timeIntervalSince(record.updatedAt) < maxAge
        }
    }

    public mutating func reset() {
        sessions.removeAll()
    }

    private struct ResolvedContext {
        let sessionID: String
        let cwd: String?
        let projectName: String
        let terminal: TerminalContext
        let startedAt: Date
        let now: Date
        let previousState: ClaudeCodeSessionState?

        init(payload: ClaudeCodeHookPayload, existing: ClaudeCodeSessionRecord?, now: Date) {
            sessionID = payload.sessionID
            cwd = payload.cwd ?? existing?.cwd
            projectName = payload.cwd != nil ? payload.projectName : (existing?.projectName ?? payload.projectName)
            terminal = payload.terminal.merged(with: existing?.terminal ?? .empty)
            startedAt = existing?.startedAt ?? now
            self.now = now
            previousState = existing?.state
        }
    }

    private mutating func recordSession(context: ResolvedContext, state: ClaudeCodeSessionState) {
        sessions[context.sessionID] = ClaudeCodeSessionRecord(
            sessionID: context.sessionID,
            cwd: context.cwd,
            projectName: context.projectName,
            terminal: context.terminal,
            state: state,
            startedAt: context.startedAt,
            updatedAt: context.now
        )
        evictExcessSessions(preserving: context.sessionID)
    }

    private mutating func evictExcessSessions(preserving protectedSessionID: String) {
        guard sessions.count > maxSessions else { return }
        let overflow = sessions.count - maxSessions
        let candidates = sessions.values
            .filter { $0.sessionID != protectedSessionID }
            .sorted { lhs, rhs in
                let lhsActive = lhs.state.isActiveForKeepAwake
                let rhsActive = rhs.state.isActiveForKeepAwake
                if lhsActive != rhsActive {
                    return !lhsActive
                }
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt < rhs.updatedAt
                }
                return lhs.sessionID < rhs.sessionID
            }
        for record in candidates.prefix(overflow) {
            sessions.removeValue(forKey: record.sessionID)
        }
    }

    private mutating func handlePreToolUse(
        payload: ClaudeCodeHookPayload,
        context: ResolvedContext,
        settings: QuotaDisplaySettings
    ) -> ClaudeCodeSessionNotificationEvent? {
        guard payload.toolName == ClaudeCodeHookPayload.askUserQuestionToolName else {
            return nil
        }
        recordSession(context: context, state: .needsInput(promptSummary: payload.summary))
        guard settings.notifyOnSessionNeedsInput else { return nil }
        return ClaudeCodeSessionNotificationEvent(
            sessionID: context.sessionID,
            kind: .needsInput,
            projectName: context.projectName,
            summary: payload.summary,
            terminal: context.terminal,
            timestamp: context.now
        )
    }

    private mutating func handleStop(
        payload: ClaudeCodeHookPayload,
        context: ResolvedContext,
        settings: QuotaDisplaySettings
    ) -> ClaudeCodeSessionNotificationEvent? {
        let wasAlreadyFinished = context.previousState == .finished
        recordSession(context: context, state: .finished)
        guard settings.notifyOnSessionFinished, !wasAlreadyFinished else { return nil }
        return ClaudeCodeSessionNotificationEvent(
            sessionID: context.sessionID,
            kind: .finished,
            projectName: context.projectName,
            summary: payload.summary,
            terminal: context.terminal,
            timestamp: context.now
        )
    }

    private mutating func handleStopFailure(
        payload: ClaudeCodeHookPayload,
        context: ResolvedContext,
        settings: QuotaDisplaySettings
    ) -> ClaudeCodeSessionNotificationEvent? {
        recordSession(context: context, state: .failed(summary: payload.summary))
        guard settings.notifyOnSessionFailed else { return nil }
        return ClaudeCodeSessionNotificationEvent(
            sessionID: context.sessionID,
            kind: .failed,
            projectName: context.projectName,
            summary: payload.summary,
            terminal: context.terminal,
            timestamp: context.now
        )
    }
}
