import Foundation

/// Pure, Foundation-only resolver that determines active ("working now") agents,
/// their current-hour stats, last-activity timestamps, and currently running models.
public struct LiveAgentResolver: Sendable {
    public struct ReaderSummaries: Sendable {
        public var autoclaw: AutoClawSummary?
        public var omp: OmpSummary?
        public var deveco: DevecoSummary?
        public var antigravity: AntigravitySummary?
        public var t3Summary: T3Summary?
        public var openchamber: OpenChamberSummary?
        public var localRuntimes: [LocalRuntimeSnapshot]

        public init(
            autoclaw: AutoClawSummary? = nil,
            omp: OmpSummary? = nil,
            deveco: DevecoSummary? = nil,
            antigravity: AntigravitySummary? = nil,
            t3Summary: T3Summary? = nil,
            openchamber: OpenChamberSummary? = nil,
            localRuntimes: [LocalRuntimeSnapshot] = []
        ) {
            self.autoclaw = autoclaw
            self.omp = omp
            self.deveco = deveco
            self.antigravity = antigravity
            self.t3Summary = t3Summary
            self.openchamber = openchamber
            self.localRuntimes = localRuntimes
        }
    }

    public struct Resolution: Equatable, Sendable {
        public let liveAgents: [LiveAgent]
        public let hasActiveAgents: Bool

        public init(liveAgents: [LiveAgent], hasActiveAgents: Bool) {
            self.liveAgents = liveAgents
            self.hasActiveAgents = hasActiveAgents
        }
    }

    public init() {}

    /// Builds a client-keyed lookup from hourly entries using a first-wins policy.
    public static func currentHourByClient(
        from entries: [HourlyJSON.Entry]
    ) -> [String: HourlyJSON.Entry] {
        Dictionary(
            entries.flatMap { entry in entry.clients.map { ($0, entry) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Resolves currently active agents, their hour stats, last-activity stamps,
    /// and running models, returning both the sorted rows and whether any agent
    /// was active before `isAgentInstalled` filtering ran.
    public static func resolve(
        snapshot: UsageSnapshot?,
        currentHourByClient: [String: HourlyJSON.Entry],
        readers: ReaderSummaries = ReaderSummaries(),
        now: Date,
        isAgentInstalled: ((String) -> Bool)? = nil
    ) -> Resolution {
        var working = activeClientIDs(
            currentHourByClient: currentHourByClient,
            readers: readers,
            now: now
        )
        let hasActiveAgents = !working.isEmpty
        if let isAgentInstalled {
            working = working.filter(isAgentInstalled)
        }

        let liveAgents = working.map { id -> LiveAgent in
            let agent = snapshot?.agentByID[id]
            // The hour stats only feed the row when the entry names this one
            // client (per-client splits do; a shared-hour fallback must not
            // double count).
            let hourEntry = currentHourByClient[id].flatMap { $0.clients == [id] ? $0 : nil }
            let hour = hourStat(for: id, hourEntry: hourEntry, readers: readers)
            let last = lastActivity(for: id, readers: readers)
            let models = runningModels(
                id: id,
                agent: agent,
                hourModels: hourEntry?.models,
                readers: readers
            )
            let todayBucket = resolvedTodayBucket(
                id: id,
                agent: agent,
                readers: readers
            )
            return LiveAgent(
                id: id,
                hour: hour,
                lastActivity: last,
                today: todayBucket,
                models: models
            )
        }
        .sorted {
            if $0.today.tokens != $1.today.tokens { return $0.today.tokens > $1.today.tokens }
            return AgentNaming.displayName(for: $0.id) < AgentNaming.displayName(for: $1.id)
        }

        return Resolution(liveAgents: liveAgents, hasActiveAgents: hasActiveAgents)
    }

    /// The working card names what an agent runs now, not today's token
    /// leaders — omp swaps models mid-session, and the morning's model
    /// would outrank the one in use. Best signal first: reader live
    /// sessions, then this hour's models, then today's leaders; today's
    /// tokens order each set. Zero-token rows drop out: tokscale lists
    /// omp's web-search engines ("brave", "exa", …) as models.
    public static func runningModels(
        id: String,
        agent: AgentUsage?,
        hourModels: [String]?,
        readers: ReaderSummaries = ReaderSummaries()
    ) -> [String] {
        switch id {
        case T3Reader.clientID:
            return (readers.t3Summary?.hosted ?? []).map(\.label)
        case OpenChamberReader.clientID:
            return (readers.openchamber?.hosted ?? []).map(\.label)
        default:
            if let runtime = localRuntime(for: id, readers: readers) {
                return Array(runtime.loadedModels.prefix(2).map(\.name))
            }
        }
        let ranked = (agent?.models ?? []).filter { $0.tokens > 0 }.map(\.model)
        var current: [String] = []
        if let live = liveModels(for: id, readers: readers), !live.isEmpty {
            let liveSet = Set(live.map(ModelName.canonical))
            current = ranked.filter(liveSet.contains) + liveSet.subtracting(ranked).sorted()
        } else if let hourModels {
            let inHour = Set(hourModels.map(ModelName.canonical))
            current = ranked.filter(inHour.contains)
        }
        return Array((current.isEmpty ? ranked : current).prefix(2))
    }

    private static func activeClientIDs(
        currentHourByClient: [String: HourlyJSON.Entry],
        readers: ReaderSummaries,
        now: Date
    ) -> Set<String> {
        var working = Set(currentHourByClient.keys)
        if isActive(autoclawLastActivity(readers.autoclaw), window: AutoClawReader.activeWindow, now: now) {
            working.insert(AutoClawReader.clientID)
        }
        if isActive(readers.deveco?.lastActivity, window: DevecoReader.activeWindow, now: now) {
            working.insert(DevecoReader.clientID)
        }
        if isActive(antigravityLastActivity(readers.antigravity), window: AntigravityReader.activeWindow, now: now) {
            working.insert(AntigravityReader.clientID)
        }
        if isActive(readers.t3Summary?.lastActivity, window: T3Reader.activeWindow, now: now) {
            working.insert(T3Reader.clientID)
        }
        if isActive(readers.openchamber?.lastActivity, window: OpenChamberReader.activeWindow, now: now) {
            working.insert(OpenChamberReader.clientID)
        }
        for runtime in readers.localRuntimes where runtime.isActive {
            working.insert(runtime.kind.rawValue)
        }
        return working
    }

    private static func isActive(_ last: Date?, window: TimeInterval, now: Date) -> Bool {
        guard let last else { return false }
        return now.timeIntervalSince(last) < window
    }

    private static func hourStat(
        for id: String,
        hourEntry: HourlyJSON.Entry?,
        readers: ReaderSummaries
    ) -> LiveAgent.HourStat? {
        if id == AntigravityReader.clientID {
            let agHour = readers.antigravity?.currentHour
            let totalTokens = (hourEntry?.tokens ?? 0).addingSaturating(agHour?.tokens ?? 0)
            guard totalTokens > 0 else { return nil }
            let entryMessages = hourEntry?.messageCount ?? 0
            let totalMessages = entryMessages.addingSaturating(agHour?.messages ?? 0)
            return LiveAgent.HourStat(tokens: totalTokens, messages: totalMessages)
        }
        if let entry = hourEntry {
            return LiveAgent.HourStat(
                tokens: entry.tokens,
                messages: entry.messageCount ?? 0
            )
        }
        if id == AutoClawReader.clientID, let current = readers.autoclaw?.currentHour, current.tokens > 0 {
            return LiveAgent.HourStat(
                tokens: current.tokens,
                messages: current.messages
            )
        }
        return nil
    }

    private static func lastActivity(for id: String, readers: ReaderSummaries) -> Date? {
        switch id {
        case AutoClawReader.clientID:
            autoclawLastActivity(readers.autoclaw)
        case DevecoReader.clientID:
            readers.deveco?.lastActivity
        case AntigravityReader.clientID:
            antigravityLastActivity(readers.antigravity)
        case T3Reader.clientID:
            readers.t3Summary?.lastActivity
        case OpenChamberReader.clientID:
            readers.openchamber?.lastActivity
        default:
            localRuntime(for: id, readers: readers)?.lastPolledAt
        }
    }

    private static func localRuntime(for id: String, readers: ReaderSummaries) -> LocalRuntimeSnapshot? {
        readers.localRuntimes.first { $0.kind.rawValue == id && $0.isActive }
    }

    private static func resolvedTodayBucket(
        id: String,
        agent: AgentUsage?,
        readers: ReaderSummaries
    ) -> Bucket {
        if let agent {
            return agent.today
        }
        guard let runtime = localRuntime(for: id, readers: readers), runtime.dailyTokens > 0 else {
            return Bucket()
        }
        var bucket = Bucket()
        bucket.tokens = runtime.dailyTokens
        return bucket
    }

    private static func liveModels(for id: String, readers: ReaderSummaries) -> [String]? {
        switch id {
        case OmpReader.clientID:
            readers.omp?.liveModels
        case AntigravityReader.clientID:
            readers.antigravity?.liveModels
        default:
            nil
        }
    }

    private static func autoclawLastActivity(_ summary: AutoClawSummary?) -> Date? {
        guard let summary else { return nil }
        return [summary.lastActivity, summary.lastWrite].compactMap { $0 }.max()
    }

    private static func antigravityLastActivity(_ summary: AntigravitySummary?) -> Date? {
        guard let summary else { return nil }
        return [summary.lastActivity, summary.lastWrite].compactMap { $0 }.max()
    }
}
