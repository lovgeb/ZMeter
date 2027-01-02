import CryptoKit
import Foundation

/// Read-only local diagnostics scanner for Session Explorer's Optimize tab.
///
/// Inspects local session transcripts from `SessionFileDiscovery` roots and local
/// agent configuration metadata on a `.utility` background queue without modifying
/// any user files or altering `SessionIndexScanner`'s `session-index-v2.json` cache.
public final class TokenWasteDiagnosticsScanner: @unchecked Sendable {
    public static let shared = TokenWasteDiagnosticsScanner()

    private let queue = DispatchQueue(label: "zmeter.diagnostics.waste", qos: .utility)
    private let lock = NSLock()
    let customClaudeRoots: [URL]?
    let customOmpRoots: [URL]?
    let customCodexRoots: [URL]?
    let customHomeDirectory: URL?
    let projectConfigDirectories: [URL]

    var nowProvider: () -> Date = Date.init
    var timeZoneProvider: () -> TimeZone = { Calendar.current.timeZone }

    public init(
        claudeRoots: [URL]? = nil,
        ompRoots: [URL]? = nil,
        codexRoots: [URL]? = nil,
        homeDirectory: URL? = nil,
        projectConfigDirectories: [URL] = []
    ) {
        customClaudeRoots = claudeRoots
        customOmpRoots = ompRoots
        customCodexRoots = codexRoots
        customHomeDirectory = homeDirectory
        self.projectConfigDirectories = projectConfigDirectories
    }

    /// Runs a read-only local diagnostic scan asynchronously on a `.utility` background queue.
    public func scan(
        timeWindow: TokenWasteTimeWindow = .last30Days,
        pricingResolver: LocalPricingResolver = LocalPricingResolver(),
        completion: @escaping @Sendable (TokenWasteDiagnosticsReport) -> Void
    ) {
        queue.async {
            let report = self.scanSync(timeWindow: timeWindow, pricingResolver: pricingResolver)
            completion(report)
        }
    }

    /// Runs a read-only local diagnostic scan synchronously.
    public func scanSync(
        timeWindow: TokenWasteTimeWindow = .last30Days,
        pricingResolver: LocalPricingResolver = LocalPricingResolver()
    ) -> TokenWasteDiagnosticsReport {
        lock.lock()
        defer { lock.unlock() }

        let now = nowProvider()
        let timeZone = timeZoneProvider()
        let cutoffDate = resolveCutoffDate(for: timeWindow, now: now, timeZone: timeZone)

        let transcriptSummary = scanTranscripts(
            cutoffDate: cutoffDate,
            timeZone: timeZone,
            pricingResolver: pricingResolver
        )
        let configSummary = auditLocalConfigs(
            transcriptSummary: transcriptSummary,
            pricingResolver: pricingResolver
        )

        let allFindings = sortFindings(transcriptSummary.findings + configSummary.findings)
        let totalWastedTokens = allFindings.reduce(0) { $0.addingSaturating($1.estimatedWastedTokens) }
        let totalSavingsUSD = allFindings.reduce(0.0) { $0 + $1.estimatedSavingsUSD }
        let score = computeHealthScore(
            findings: allFindings,
            totalSpendUSD: transcriptSummary.totalSpendUSD,
            totalSavingsUSD: totalSavingsUSD
        )
        let scannedSources = buildScannedSources(
            observedAgents: transcriptSummary.observedAgents,
            scannedAnyConfig: configSummary.scannedAnyConfig
        )

        return TokenWasteDiagnosticsReport(
            generatedAt: now,
            timeWindow: timeWindow,
            healthGrade: TokenWasteHealthGrade.from(score: score),
            healthScore: score,
            totalEstimatedWastedTokens: totalWastedTokens,
            totalEstimatedSavingsUSD: totalSavingsUSD,
            scannedSessionCount: transcriptSummary.scannedSessionCount,
            scannedSources: scannedSources,
            coverageNotices: configSummary.coverageNotices,
            findings: allFindings
        )
    }

    var resolvedHomeDirectory: URL {
        customHomeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private func resolveCutoffDate(
        for timeWindow: TokenWasteTimeWindow,
        now: Date,
        timeZone: TimeZone
    ) -> Date? {
        guard let days = timeWindow.days else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(byAdding: .day, value: -days, to: now)
    }

    private func buildScannedSources(
        observedAgents: Set<JSONLSessionSourceKind>,
        scannedAnyConfig: Bool
    ) -> [String] {
        var sources: [String] = []
        if observedAgents.contains(.claude) {
            sources.append(AgentNaming.displayName(for: "claude"))
        }
        if observedAgents.contains(.codex) {
            sources.append(AgentNaming.displayName(for: "codex"))
        }
        if observedAgents.contains(.omp) {
            sources.append(AgentNaming.displayName(for: OmpReader.clientID))
        }
        if scannedAnyConfig {
            sources.append(L("local configs"))
        }
        if sources.isEmpty {
            sources.append(L("local configs"))
        }
        return sources
    }

    static func opaqueDigest(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func sanitizedBasename(from raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let leaf = normalized.split(separator: "/").last.map(String.init) ?? raw
        let scalars = leaf.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            return "config"
        }
        return cleaned.count > 64 ? String(cleaned.prefix(64)) : cleaned
    }
}
