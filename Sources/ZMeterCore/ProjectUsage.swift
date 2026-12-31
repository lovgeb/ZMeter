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

/// date ("yyyy-MM-dd") → projectKey → gitBranch → clientID → rawModelID → usage
public typealias ProjectDailyBranchUsageTable = [String: [String: [String: [String: [String: ProjectDayUsage]]]]]

/// Aggregated zero-PII per-project usage across local session scanners and workspace-aware readers.
public struct ProjectUsageSummary: Equatable, Sendable {
    public var identities: [String: ProjectIdentity]
    public var daily: ProjectDailyUsageTable
    public var dailyByBranch: ProjectDailyBranchUsageTable
    public var revision: UInt64

    public init(
        identities: [String: ProjectIdentity] = [:],
        daily: ProjectDailyUsageTable = [:],
        dailyByBranch: ProjectDailyBranchUsageTable = [:],
        revision: UInt64 = 0
    ) {
        self.identities = identities
        self.daily = daily
        self.dailyByBranch = dailyByBranch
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
        branch: String? = nil,
        usage: ProjectDayUsage
    ) {
        guard usage.tokens > 0 else { return }
        identities[identity.projectKey] = identity
        let modelKey = model.lowercased()
        daily[date, default: [:]][identity.projectKey, default: [:]][client, default: [:]][
            modelKey,
            default: ProjectDayUsage()
        ].add(usage)
        if let sanitizedBranch = ProjectPathSanitizer.sanitizeBranch(branch) {
            dailyByBranch[date, default: [:]][identity.projectKey, default: [:]][
                sanitizedBranch,
                default: [:]
            ][client, default: [:]][modelKey, default: ProjectDayUsage()].add(usage)
        }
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
        mergeBranches(other.dailyByBranch)
    }

    private mutating func mergeBranches(_ otherBranches: ProjectDailyBranchUsageTable) {
        for (date, byProject) in otherBranches {
            for (projectKey, byBranch) in byProject {
                for (branch, byClient) in byBranch {
                    for (client, byModel) in byClient {
                        for (model, usage) in byModel where usage.tokens > 0 {
                            dailyByBranch[date, default: [:]][projectKey, default: [:]][
                                branch,
                                default: [:]
                            ][client, default: [:]][model, default: ProjectDayUsage()].add(usage)
                        }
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
        lhs.identities == rhs.identities
            && lhs.daily == rhs.daily
            && lhs.dailyByBranch == rhs.dailyByBranch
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

/// Single Git branch entry inside a project's expanded branch breakdown.
public struct ProjectBranchUsage: Codable, Identifiable, Equatable, Sendable {
    public var id: String { branch }
    public let branch: String
    public let tokens: Int
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    public let reasoning: Int
    public let estimatedCostUSD: Double
    public let pricedTokens: Int
    public let share: Double

    public init(
        branch: String,
        tokens: Int,
        input: Int = 0,
        output: Int = 0,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        reasoning: Int = 0,
        estimatedCostUSD: Double = 0,
        pricedTokens: Int = 0,
        share: Double = 0
    ) {
        self.branch = branch
        self.tokens = tokens
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.estimatedCostUSD = estimatedCostUSD
        self.pricedTokens = pricedTokens
        self.share = share
    }

    public var hasEstimatedCost: Bool {
        estimatedCostUSD.isFinite && estimatedCostUSD > 0.0001
    }
}

/// Aggregated per-project totals and agent/model/branch sub-breakdowns for a single `PeriodSnapshot`.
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
    public let branchBreakdown: [ProjectBranchUsage]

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
        breakdown: [ProjectAgentModelUsage] = [],
        branchBreakdown: [ProjectBranchUsage] = []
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
        self.branchBreakdown = branchBreakdown
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case isUnattributed
        case tokens
        case input
        case output
        case cacheRead
        case cacheWrite
        case reasoning
        case estimatedCostUSD
        case pricedTokens
        case share
        case breakdown
        case branchBreakdown
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        isUnattributed = try container.decode(Bool.self, forKey: .isUnattributed)
        tokens = try container.decode(Int.self, forKey: .tokens)
        input = try container.decode(Int.self, forKey: .input)
        output = try container.decode(Int.self, forKey: .output)
        cacheRead = try container.decode(Int.self, forKey: .cacheRead)
        cacheWrite = try container.decode(Int.self, forKey: .cacheWrite)
        reasoning = try container.decode(Int.self, forKey: .reasoning)
        estimatedCostUSD = try container.decode(Double.self, forKey: .estimatedCostUSD)
        pricedTokens = try container.decode(Int.self, forKey: .pricedTokens)
        share = try container.decode(Double.self, forKey: .share)
        breakdown = try container.decodeIfPresent([ProjectAgentModelUsage].self, forKey: .breakdown) ?? []
        branchBreakdown = try container.decodeIfPresent([ProjectBranchUsage].self, forKey: .branchBreakdown) ?? []
    }

    public var hasEstimatedCost: Bool {
        estimatedCostUSD.isFinite && estimatedCostUSD > 0.0001
    }
}
