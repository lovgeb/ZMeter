import Foundation

/// Time window used to scope local transcript waste diagnostics.
public enum TokenWasteTimeWindow: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case last7Days
    case last30Days
    case allTime

    public var id: String { rawValue }

    public var days: Int? {
        switch self {
        case .last7Days: 7
        case .last30Days: 30
        case .allTime: nil
        }
    }

    public var label: String {
        switch self {
        case .last7Days: L("Last 7 Days")
        case .last30Days: L("Last 30 Days")
        case .allTime: L("All Time")
        }
    }

    public var shortSuffix: String {
        switch self {
        case .last7Days: "/ 7d"
        case .last30Days: "/ 30d"
        case .allTime: L("total")
        }
    }
}

/// High-level diagnostic category for grouping and filtering findings.
public enum TokenWasteCategory: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case transcriptWaste
    case configAudits

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .transcriptWaste: L("Transcript Waste")
        case .configAudits: L("Config Audits")
        }
    }
}

/// Toolbar filter pill selection for the Optimize diagnostics workspace.
public enum TokenWasteCategoryFilter: String, CaseIterable, Equatable, Sendable, Identifiable {
    case all
    case transcriptWaste
    case configAudits

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: L("All")
        case .transcriptWaste: L("Transcript Waste")
        case .configAudits: L("Config Audits")
        }
    }

    public func matches(_ category: TokenWasteCategory) -> Bool {
        switch self {
        case .all: true
        case .transcriptWaste: category == .transcriptWaste
        case .configAudits: category == .configAudits
        }
    }
}

/// Priority severity assigned to each diagnostic finding.
public enum TokenWasteSeverity: String, CaseIterable, Codable, Equatable, Sendable, Comparable {
    case low
    case medium
    case high

    private var sortRank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }

    public static func < (lhs: TokenWasteSeverity, rhs: TokenWasteSeverity) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    public var badgeLabel: String {
        switch self {
        case .low: L("LOW")
        case .medium: L("MEDIUM")
        case .high: L("HIGH")
        }
    }
}

/// Letter grade summarizing overall local setup and transcript efficiency (A+ to F).
public enum TokenWasteHealthGrade: String, CaseIterable, Codable, Equatable, Sendable {
    case gradeAPlus = "A+"
    case gradeA = "A"
    case gradeAMinus = "A-"
    case gradeBPlus = "B+"
    case gradeB = "B"
    case gradeBMinus = "B-"
    case gradeCPlus = "C+"
    case gradeC = "C"
    case gradeCMinus = "C-"
    case gradeD = "D"
    case gradeF = "F"

    private static let thresholds: [(minScore: Int, grade: TokenWasteHealthGrade)] = [
        (97, .gradeAPlus),
        (93, .gradeA),
        (90, .gradeAMinus),
        (87, .gradeBPlus),
        (83, .gradeB),
        (80, .gradeBMinus),
        (75, .gradeCPlus),
        (70, .gradeC),
        (65, .gradeCMinus),
        (55, .gradeD)
    ]

    public static func from(score: Int) -> TokenWasteHealthGrade {
        for entry in thresholds where score >= entry.minScore {
            return entry.grade
        }
        return .gradeF
    }
}

/// Specific diagnostic pattern detected by `TokenWasteDiagnosticsScanner`.
public enum TokenWasteFindingKind: String, CaseIterable, Codable, Equatable, Sendable {
    case repeatedFileRereads
    case junkDirectoryReads
    case lowReadToEditRatio
    case turnRetryLoops
    case contextHeavySessions
    case costOutliers
    case unusedMCPServers
    case uncappedBashOutput
    case oversizedClaudeMD
    case unusedAgentExtensions
}

/// Zero-PII diagnostic finding produced by local transcript and config inspection.
/// Never stores prompt text, message contents, secret values, or raw absolute paths.
public struct TokenWasteFinding: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: TokenWasteFindingKind
    public let category: TokenWasteCategory
    public let severity: TokenWasteSeverity
    public let title: String
    public let summary: String
    public let impactSubtitle: String
    public let remediationSteps: [String]
    public let affectedSessionIDs: [String]
    public let affectedFileBasename: String?
    public let estimatedWastedTokens: Int
    public let estimatedSavingsUSD: Double

    public init(
        id: String,
        kind: TokenWasteFindingKind,
        category: TokenWasteCategory,
        severity: TokenWasteSeverity,
        title: String,
        summary: String,
        impactSubtitle: String,
        remediationSteps: [String],
        affectedSessionIDs: [String] = [],
        affectedFileBasename: String? = nil,
        estimatedWastedTokens: Int = 0,
        estimatedSavingsUSD: Double = 0
    ) {
        self.id = id
        self.kind = kind
        self.category = category
        self.severity = severity
        self.title = title
        self.summary = summary
        self.impactSubtitle = impactSubtitle
        self.remediationSteps = remediationSteps
        self.affectedSessionIDs = affectedSessionIDs
        self.affectedFileBasename = affectedFileBasename
        self.estimatedWastedTokens = SafeNumerics.clampNonNegative(estimatedWastedTokens)
        self.estimatedSavingsUSD = (estimatedSavingsUSD.isFinite && estimatedSavingsUSD > 0)
            ? estimatedSavingsUSD
            : 0
    }

    /// Plain-text manual remediation steps formatted for clipboard copy.
    public var copyableGuidanceText: String {
        var lines: [String] = [
            "[\(severity.badgeLabel)] \(title)",
            summary
        ]
        if let affectedFileBasename, !affectedFileBasename.isEmpty {
            lines.append("Target: \(affectedFileBasename)")
        }
        if !remediationSteps.isEmpty {
            lines.append("Manual fix steps:")
            for (index, step) in remediationSteps.enumerated() {
                lines.append("\(index + 1). \(step)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Non-fatal note explaining why a local config source had partial coverage.
/// Stores only a sanitized basename/label and a short status reason.
public struct TokenWasteCoverageNotice: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let targetName: String
    public let reason: String

    public init(id: String, targetName: String, reason: String) {
        self.id = id
        self.targetName = targetName
        self.reason = reason
    }
}

/// Complete read-only diagnostics report rendered by Session Explorer's Optimize mode.
public struct TokenWasteDiagnosticsReport: Codable, Equatable, Sendable {
    public let generatedAt: Date
    public let timeWindow: TokenWasteTimeWindow
    public let healthGrade: TokenWasteHealthGrade
    public let healthScore: Int
    public let totalEstimatedWastedTokens: Int
    public let totalEstimatedSavingsUSD: Double
    public let scannedSessionCount: Int
    public let scannedSources: [String]
    public let coverageNotices: [TokenWasteCoverageNotice]
    public let findings: [TokenWasteFinding]

    public init(
        generatedAt: Date,
        timeWindow: TokenWasteTimeWindow,
        healthGrade: TokenWasteHealthGrade,
        healthScore: Int,
        totalEstimatedWastedTokens: Int,
        totalEstimatedSavingsUSD: Double,
        scannedSessionCount: Int,
        scannedSources: [String],
        coverageNotices: [TokenWasteCoverageNotice],
        findings: [TokenWasteFinding]
    ) {
        self.generatedAt = generatedAt
        self.timeWindow = timeWindow
        self.healthGrade = healthGrade
        self.healthScore = max(0, min(100, healthScore))
        self.totalEstimatedWastedTokens = SafeNumerics.clampNonNegative(totalEstimatedWastedTokens)
        self.totalEstimatedSavingsUSD = (totalEstimatedSavingsUSD.isFinite && totalEstimatedSavingsUSD > 0)
            ? totalEstimatedSavingsUSD
            : 0
        self.scannedSessionCount = SafeNumerics.clampNonNegative(scannedSessionCount)
        self.scannedSources = scannedSources
        self.coverageNotices = coverageNotices
        self.findings = findings
    }

    public func findings(for filter: TokenWasteCategoryFilter) -> [TokenWasteFinding] {
        findings.filter { filter.matches($0.category) }
    }

    public var transcriptFindings: [TokenWasteFinding] {
        findings.filter { $0.category == .transcriptWaste }
    }

    public var configFindings: [TokenWasteFinding] {
        findings.filter { $0.category == .configAudits }
    }

    public var transcriptSavingsUSD: Double {
        transcriptFindings.reduce(0) { $0 + $1.estimatedSavingsUSD }
    }

    public var configSavingsUSD: Double {
        configFindings.reduce(0) { $0 + $1.estimatedSavingsUSD }
    }

    public var isPartialCoverage: Bool {
        !coverageNotices.isEmpty
    }
}
