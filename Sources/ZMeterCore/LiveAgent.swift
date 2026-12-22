import Foundation

/// One row of the "working now" card: an agent with recent activity plus
/// the details the card and CLI can honestly show for it.
public struct LiveAgent: Codable, Identifiable, Equatable, Sendable {
    public struct HourStat: Codable, Equatable, Sendable {
        public let tokens: Int
        public let messages: Int

        public init(tokens: Int, messages: Int) {
            self.tokens = tokens
            self.messages = messages
        }
    }

    public let id: String
    /// current-hour stats from tokscale hourly — only set when the hour's
    /// single active client is this agent (a shared hour can't be split)
    public let hour: HourStat?
    /// precise last-activity stamp where a reader knows it (AutoClaw/DevEco)
    public let lastActivity: Date?
    public let today: Bucket
    /// the models it runs now, top two (see LiveAgentResolver.runningModels)
    public let models: [String]

    public init(
        id: String,
        hour: HourStat?,
        lastActivity: Date?,
        today: Bucket,
        models: [String]
    ) {
        self.id = id
        self.hour = hour
        self.lastActivity = lastActivity
        self.today = today
        self.models = models
    }

    public static func == (lhs: LiveAgent, rhs: LiveAgent) -> Bool {
        lhs.id == rhs.id && lhs.hour == rhs.hour && lhs.lastActivity == rhs.lastActivity
            && lhs.today.tokens == rhs.today.tokens
            && lhs.models == rhs.models
    }
}
