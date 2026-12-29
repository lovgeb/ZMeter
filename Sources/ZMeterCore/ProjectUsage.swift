import CryptoKit
import Foundation

/// Sanitized, zero-PII identity for a local project working directory.
/// Never stores raw absolute paths or local usernames.
public struct ProjectIdentity: Codable, Equatable, Hashable, Sendable {
    public let projectKey: String
    public let leafName: String
    public let shortHash: String

    public init(projectKey: String, leafName: String, shortHash: String) {
        self.projectKey = projectKey
        self.leafName = leafName
        self.shortHash = shortHash
    }
}

/// Pure lexical path sanitizer that reduces any working directory to its leaf
/// folder name plus an opaque, non-reversible SHA-256 disambiguator.
public enum ProjectPathSanitizer {
    /// Sanitizes a raw working directory path into a zero-PII `ProjectIdentity`.
    /// Returns `nil` for empty, whitespace-only, or root-only paths.
    public static func sanitize(_ rawPath: String?) -> ProjectIdentity? {
        guard let rawPath else { return nil }
        let normalized = lexicallyNormalize(rawPath)
        guard !normalized.isEmpty, normalized != "/" else { return nil }

        let components = normalized.split(separator: "/").map(String.init)
        guard let rawLeaf = components.last, !rawLeaf.isEmpty, rawLeaf != ".", rawLeaf != ".." else {
            return nil
        }

        let leaf = rawLeaf.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leaf.isEmpty else { return nil }

        let fullDigest = sha256Hex(normalized)
        let keyHash = String(fullDigest.prefix(8))
        let shortHash = String(fullDigest.prefix(4))
        return ProjectIdentity(
            projectKey: "\(leaf)#\(keyHash)",
            leafName: leaf,
            shortHash: shortHash
        )
    }

    /// Computes a deterministic opaque cache key for a local session file URL
    /// so disk caches never persist raw absolute paths or usernames.
    public static func fileCacheKey(for url: URL) -> String {
        sha256Hex(lexicallyNormalize(url.path(percentEncoded: false)))
    }

    /// Resolves human-readable display names for a set of project identities.
    /// Unique leaf names render as-is; colliding leaf names from different parent
    /// directories receive a short non-PII hex disambiguator (e.g. `api-gateway (4a2f)`).
    public static func displayNames(for identities: [ProjectIdentity]) -> [String: String] {
        var byLeaf: [String: [ProjectIdentity]] = [:]
        var seenKeys = Set<String>()
        for identity in identities where seenKeys.insert(identity.projectKey).inserted {
            byLeaf[identity.leafName, default: []].append(identity)
        }

        var result: [String: String] = [:]
        for (leaf, group) in byLeaf {
            if group.count <= 1 {
                if let only = group.first {
                    result[only.projectKey] = leaf
                }
                continue
            }
            let suffixLength = resolveDisambiguatorLength(for: group)
            for identity in group {
                let hashPart = extractKeyHash(from: identity)
                let suffix = String(hashPart.prefix(suffixLength))
                result[identity.projectKey] = "\(leaf) (\(suffix))"
            }
        }
        return result
    }

    /// Pure lexical path normalization (no filesystem stat or symlink resolution).
    static func lexicallyNormalize(_ raw: String) -> String {
        let trimmed = raw
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let isAbsolute = trimmed.hasPrefix("/")
        var stack: [String] = []
        for segment in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(segment)
            if part == "." {
                continue
            }
            if part == ".." {
                if !stack.isEmpty, stack.last != ".." {
                    stack.removeLast()
                } else if !isAbsolute {
                    stack.append("..")
                }
                continue
            }
            stack.append(part)
        }

        if isAbsolute {
            return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
        }
        return stack.joined(separator: "/")
    }

    static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func resolveDisambiguatorLength(for group: [ProjectIdentity]) -> Int {
        for length in [4, 6, 8] {
            let prefixes = Set(group.map { String(extractKeyHash(from: $0).prefix(length)) })
            if prefixes.count == group.count {
                return length
            }
        }
        return 8
    }

    private static func extractKeyHash(from identity: ProjectIdentity) -> String {
        if let hashIndex = identity.projectKey.lastIndex(of: "#") {
            let suffix = identity.projectKey[identity.projectKey.index(after: hashIndex)...]
            if !suffix.isEmpty {
                return String(suffix)
            }
        }
        return identity.shortHash
    }
}

/// Token and optional explicit cost totals for a single `(date, project, client, model)` cell.
public struct ProjectDayUsage: Codable, Equatable, Sendable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var reasoning = 0
    public var explicitCostUSD: Double = 0
    public var explicitPricedTokens = 0

    public init(
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        explicitCostUSD: Double = 0,
        explicitPricedTokens: Int = 0
    ) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.explicitCostUSD = explicitCostUSD
        self.explicitPricedTokens = explicitPricedTokens
    }

    public var tokens: Int {
        SafeNumerics.sumSaturating(input, output, cacheRead, cacheWrite, reasoning)
    }

    public mutating func add(_ other: ProjectDayUsage) {
        input = input.addingSaturating(other.input)
        output = output.addingSaturating(other.output)
        cacheRead = cacheRead.addingSaturating(other.cacheRead)
        cacheWrite = cacheWrite.addingSaturating(other.cacheWrite)
        reasoning = reasoning.addingSaturating(other.reasoning)
        if other.explicitCostUSD.isFinite, other.explicitCostUSD > 0 {
            explicitCostUSD += other.explicitCostUSD
            explicitPricedTokens = explicitPricedTokens.addingSaturating(other.explicitPricedTokens)
        }
    }
}

/// date ("yyyy-MM-dd") → projectKey → clientID → rawModelID → usage
public typealias ProjectDailyUsageTable = [String: [String: [String: [String: ProjectDayUsage]]]]

/// Aggregated zero-PII per-project usage across local session scanners and workspace-aware readers.
public struct ProjectUsageSummary: Equatable, Sendable {
    public var identities: [String: ProjectIdentity]
    public var daily: ProjectDailyUsageTable
    public var revision: UInt64

    public init(
        identities: [String: ProjectIdentity] = [:],
        daily: ProjectDailyUsageTable = [:],
        revision: UInt64 = 0
    ) {
        self.identities = identities
        self.daily = daily
        self.revision = revision
    }

    public var isEmpty: Bool {
        daily.isEmpty
    }

    public mutating func record(
        identity: ProjectIdentity,
        date: String,
        client: String,
        model: String,
        usage: ProjectDayUsage
    ) {
        guard usage.tokens > 0 else { return }
        identities[identity.projectKey] = identity
        let modelKey = model.lowercased()
        daily[date, default: [:]][identity.projectKey, default: [:]][client, default: [:]][
            modelKey,
            default: ProjectDayUsage()
        ].add(usage)
    }

    public mutating func merge(_ other: ProjectUsageSummary) {
        for (key, identity) in other.identities {
            identities[key] = identity
        }
        for (date, byProject) in other.daily {
            for (projectKey, byClient) in byProject {
                for (client, byModel) in byClient {
                    for (model, usage) in byModel where usage.tokens > 0 {
                        daily[date, default: [:]][projectKey, default: [:]][client, default: [:]][
                            model,
                            default: ProjectDayUsage()
                        ].add(usage)
                    }
                }
            }
        }
    }

    public func merging(_ other: ProjectUsageSummary?) -> ProjectUsageSummary {
        guard let other, !other.isEmpty else { return self }
        var copy = self
        copy.merge(other)
        return copy
    }

    public static func == (lhs: ProjectUsageSummary, rhs: ProjectUsageSummary) -> Bool {
        lhs.identities == rhs.identities && lhs.daily == rhs.daily
    }
}

/// Single `(agent, model)` entry inside a project's expanded inline breakdown.
public struct ProjectAgentModelUsage: Codable, Identifiable, Equatable, Sendable {
    public var id: String { "\(client)|\(model)" }
    public let client: String
    public let model: String
    public let tokens: Int
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    public let reasoning: Int
    public let estimatedCostUSD: Double
    public let pricedTokens: Int

    public init(
        client: String,
        model: String,
        tokens: Int,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        estimatedCostUSD: Double = 0,
        pricedTokens: Int = 0
    ) {
        self.client = client
        self.model = model
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.estimatedCostUSD = estimatedCostUSD
        self.pricedTokens = pricedTokens
    }

    public var hasEstimatedCost: Bool {
        estimatedCostUSD.isFinite && estimatedCostUSD > 0.0001
    }
}

/// Aggregated per-project totals and agent/model sub-breakdown for a single `PeriodSnapshot`.
public struct ProjectPeriodUsage: Codable, Identifiable, Equatable, Sendable {
    public static let unattributedID = "__unattributed__"

    public let id: String
    public let name: String
    public let isUnattributed: Bool
    public let tokens: Int
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    public let reasoning: Int
    public let estimatedCostUSD: Double
    public let pricedTokens: Int
    public let share: Double
    public let breakdown: [ProjectAgentModelUsage]

    public init(
        id: String,
        name: String,
        isUnattributed: Bool = false,
        tokens: Int,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        estimatedCostUSD: Double = 0,
        pricedTokens: Int = 0,
        share: Double = 0,
        breakdown: [ProjectAgentModelUsage] = []
    ) {
        self.id = id
        self.name = name
        self.isUnattributed = isUnattributed
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.estimatedCostUSD = estimatedCostUSD
        self.pricedTokens = pricedTokens
        self.share = share
        self.breakdown = breakdown
    }

    public var hasEstimatedCost: Bool {
        estimatedCostUSD.isFinite && estimatedCostUSD > 0.0001
    }
}
