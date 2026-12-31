import Foundation

/// Shared version and cache staleness metadata used across the app and loopback API.
public enum ZMeterAppInfo {
    public static let version = "0.1.0"
    public static let defaultQueryMaxAge: TimeInterval = 300
}

/// JSON payload returned by `GET /v1/usage` and MCP `usage_summary`.
public struct LocalAPIUsagePayload: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let quotaUpdatedAt: Date?
    public let stale: Bool
    public let isQuotaStale: Bool
    public let ageSeconds: Int
    public let activeDays: Int
    public let today: Bucket
    public let week: Bucket
    public let month: Bucket
    public let all: Bucket
    public let agents: [AgentUsage]
    public let liveAgents: [LiveAgent]
    public let localRuntimes: [LocalRuntimeSnapshot]
    public let quotas: [ProviderQuota]
    public let statusBarProviderKeys: [String]

    public init(
        schemaVersion: Int,
        generatedAt: Date,
        quotaUpdatedAt: Date?,
        stale: Bool,
        isQuotaStale: Bool,
        ageSeconds: Int,
        activeDays: Int,
        today: Bucket,
        week: Bucket,
        month: Bucket,
        all: Bucket,
        agents: [AgentUsage],
        liveAgents: [LiveAgent],
        localRuntimes: [LocalRuntimeSnapshot] = [],
        quotas: [ProviderQuota],
        statusBarProviderKeys: [String]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.quotaUpdatedAt = quotaUpdatedAt
        self.stale = stale
        self.isQuotaStale = isQuotaStale
        self.ageSeconds = ageSeconds
        self.activeDays = activeDays
        self.today = today
        self.week = week
        self.month = month
        self.all = all
        self.agents = agents
        self.liveAgents = liveAgents
        self.localRuntimes = localRuntimes
        self.quotas = quotas
        self.statusBarProviderKeys = statusBarProviderKeys
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        quotaUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .quotaUpdatedAt)
        stale = try container.decode(Bool.self, forKey: .stale)
        isQuotaStale = try container.decode(Bool.self, forKey: .isQuotaStale)
        ageSeconds = try container.decode(Int.self, forKey: .ageSeconds)
        activeDays = try container.decode(Int.self, forKey: .activeDays)
        today = try container.decode(Bucket.self, forKey: .today)
        week = try container.decode(Bucket.self, forKey: .week)
        month = try container.decode(Bucket.self, forKey: .month)
        all = try container.decode(Bucket.self, forKey: .all)
        agents = try container.decode([AgentUsage].self, forKey: .agents)
        liveAgents = try container.decode([LiveAgent].self, forKey: .liveAgents)
        localRuntimes = try container.decodeIfPresent([LocalRuntimeSnapshot].self, forKey: .localRuntimes) ?? []
        quotas = try container.decode([ProviderQuota].self, forKey: .quotas)
        statusBarProviderKeys = try container.decode([String].self, forKey: .statusBarProviderKeys)
    }
}

/// JSON payload returned by `GET /v1/quota` and MCP `quota_status`.
public struct LocalAPIQuotaPayload: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let quotaUpdatedAt: Date?
    public let stale: Bool
    public let isQuotaStale: Bool
    public let ageSeconds: Int
    public let statusBarProviderKeys: [String]
    public let quotas: [ProviderQuota]
}

/// Zero-PII health status of a single quota data source exposed over the local loopback API.
public struct LocalAPISourceHealth: Codable, Equatable, Sendable {
    public let source: String
    public let status: String
    public let timestamp: Date
    public let errorCategory: String?
    public let exitCode: Int32?

    public init(from health: SourceHealth) {
        source = health.source.rawValue
        status = health.status.rawValue
        timestamp = health.timestamp
        errorCategory = health.errorCategory?.rawValue
        exitCode = health.exitCode
    }
}

/// JSON payload returned by `GET /v1/health` and MCP `provider_health`.
public struct LocalAPIHealthPayload: Codable, Equatable, Sendable {
    public let status: String
    public let version: String
    public let generatedAt: Date
    public let quotaUpdatedAt: Date?
    public let isQuotaStale: Bool
    public let hasFailure: Bool
    public let sources: [LocalAPISourceHealth]
    public let providerStatuses: [ProviderServiceStatus]

    public init(
        status: String,
        version: String,
        generatedAt: Date,
        quotaUpdatedAt: Date?,
        isQuotaStale: Bool,
        hasFailure: Bool,
        sources: [LocalAPISourceHealth],
        providerStatuses: [ProviderServiceStatus]
    ) {
        self.status = status
        self.version = version
        self.generatedAt = generatedAt
        self.quotaUpdatedAt = quotaUpdatedAt
        self.isQuotaStale = isQuotaStale
        self.hasFailure = hasFailure
        self.sources = sources
        self.providerStatuses = providerStatuses
    }
}

/// Immutable, zero-PII snapshot of `Store` state served by the loopback HTTP API and MCP server.
public struct LocalAPIStateSnapshot: Equatable, Sendable {
    public let cachedSnapshot: CachedSnapshot
    public let quotaSettings: QuotaDisplaySettings
    public let quotaDefaultContext: QuotaDefaultContext
    public let quotaHealth: QuotaHealthState
    public let providerStatuses: [String: ProviderServiceStatus]
    public let quotaHistory: QuotaHistorySnapshot
    public let sessions: [IndexedSession]
    public let capturedAt: Date

    public init(
        cachedSnapshot: CachedSnapshot,
        quotaSettings: QuotaDisplaySettings = .default,
        quotaDefaultContext: QuotaDefaultContext = .empty,
        quotaHealth: QuotaHealthState = QuotaHealthState(),
        providerStatuses: [String: ProviderServiceStatus] = [:],
        quotaHistory: QuotaHistorySnapshot = QuotaHistorySnapshot(updatedAt: Date(timeIntervalSince1970: 0)),
        sessions: [IndexedSession] = [],
        capturedAt: Date? = nil
    ) {
        self.cachedSnapshot = cachedSnapshot
        self.quotaSettings = quotaSettings
        self.quotaDefaultContext = quotaDefaultContext
        self.quotaHealth = quotaHealth
        self.providerStatuses = providerStatuses
        self.quotaHistory = quotaHistory
        self.sessions = sessions
        self.capturedAt = capturedAt ?? cachedSnapshot.generatedAt
    }

    public static func empty(at date: Date = Date()) -> LocalAPIStateSnapshot {
        LocalAPIStateSnapshot(
            cachedSnapshot: CachedSnapshot(generatedAt: date),
            quotaHistory: QuotaHistorySnapshot(updatedAt: date),
            capturedAt: date
        )
    }
}

/// Thread-safe value box so background HTTP/MCP handlers can read `Store` state
/// without ever blocking `@MainActor` or holding locks across I/O.
public final class LocalAPIStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: LocalAPIStateSnapshot
    private var currentRevision: Int = 0

    public init(initial: LocalAPIStateSnapshot = .empty()) {
        storage = initial
    }

    public var snapshot: LocalAPIStateSnapshot {
        lock.lock()
        let current = storage
        lock.unlock()
        return current
    }

    public var revision: Int {
        lock.lock()
        let current = currentRevision
        lock.unlock()
        return current
    }

    public func readWithRevision() -> (snapshot: LocalAPIStateSnapshot, revision: Int) {
        lock.lock()
        let current = (storage, currentRevision)
        lock.unlock()
        return current
    }

    public func update(_ next: LocalAPIStateSnapshot) {
        lock.lock()
        storage = next
        currentRevision &+= 1
        lock.unlock()
    }
}

/// Manages the local port discovery file (`~/.config/zmeter/api-port`) written when
/// the loopback server starts and removed on stop or app termination.
public enum LocalAPIPortFile {
    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".config/zmeter", directoryHint: .isDirectory)
            .appending(component: "api-port", directoryHint: .notDirectory)
    }

    public static func write(port: Int, to url: URL = defaultURL) throws {
        let validPort = QuotaDisplaySettings.sanitizeLocalAPIPort(port)
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path(percentEncoded: false)) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let data = Data("\(validPort)\n".utf8)
        try data.write(to: url, options: .atomic)
    }

    public static func read(from url: URL = defaultURL) -> Int? {
        guard let data = try? Data(contentsOf: url), let raw = String(bytes: data, encoding: .utf8) else {
            return nil
        }
        return QuotaDisplaySettings.parseLocalAPIPort(raw)
    }

    public static func remove(at url: URL = defaultURL) {
        let fileManager = FileManager.default
        let pathString = url.path(percentEncoded: false)
        guard fileManager.fileExists(atPath: pathString) else { return }
        try? fileManager.removeItem(at: url)
    }
}

/// Ready-to-copy client configuration snippets rendered in Settings.
public enum LocalAPISnippets {
    public static func httpCurlSnippet(port: Int) -> String {
        let validPort = QuotaDisplaySettings.sanitizeLocalAPIPort(port)
        return "curl -s http://127.0.0.1:\(validPort)/v1/quota"
    }

    public static func mcpConfigJSON(port: Int) -> String {
        let validPort = QuotaDisplaySettings.sanitizeLocalAPIPort(port)
        return """
        {
          "mcpServers": {
            "zmeter": {
              "type": "http",
              "url": "http://127.0.0.1:\(validPort)/mcp"
            }
          }
        }
        """
    }
}
