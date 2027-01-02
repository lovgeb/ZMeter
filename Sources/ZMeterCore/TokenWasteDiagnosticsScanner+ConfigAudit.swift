import Foundation

struct ConfigAuditScanSummary {
    let findings: [TokenWasteFinding]
    let coverageNotices: [TokenWasteCoverageNotice]
    let scannedAnyConfig: Bool
}

private struct MCPConfigCollection {
    let servers: Set<String>
    let primaryBasename: String?
    let scannedAny: Bool
}

private struct ClaudeMDSizeScan {
    let largestBytes: Int64
    let oversizedCount: Int
    let scannedAny: Bool
}

extension TokenWasteDiagnosticsScanner {
    private static let oversizedClaudeMDThresholdBytes: Int64 = 8 * 1024
    private static let highSeverityClaudeMDThresholdBytes: Int64 = 20 * 1024
    private static let recommendedMaxBashOutputLength = 30000
    private static let idleMCPTokensPerTurn = 650

    func auditLocalConfigs(
        transcriptSummary: TranscriptWasteScanSummary,
        pricingResolver _: LocalPricingResolver
    ) -> ConfigAuditScanSummary {
        var findings: [TokenWasteFinding] = []
        var notices: [TokenWasteCoverageNotice] = []
        var scannedAnyConfig = false

        let effectiveTurns = max(25, transcriptSummary.totalTurnCount)
        let costPerToken = transcriptSummary.averageCostPerTokenUSD

        let audits: [(finding: TokenWasteFinding?, scannedAny: Bool)] = [
            auditMCPConfigurations(
                observedMCPServers: transcriptSummary.observedMCPServers,
                effectiveTurns: effectiveTurns,
                costPerToken: costPerToken,
                notices: &notices
            ),
            auditSettingsBashCap(effectiveTurns: effectiveTurns, costPerToken: costPerToken, notices: &notices),
            auditClaudeMDFiles(effectiveTurns: effectiveTurns, costPerToken: costPerToken, notices: &notices),
            auditExtensionDirectories(
                observedExtensions: transcriptSummary.observedExtensions,
                effectiveTurns: effectiveTurns,
                costPerToken: costPerToken
            )
        ]
        for audit in audits {
            scannedAnyConfig = scannedAnyConfig || audit.scannedAny
            if let finding = audit.finding { findings.append(finding) }
        }

        return ConfigAuditScanSummary(
            findings: findings,
            coverageNotices: notices,
            scannedAnyConfig: scannedAnyConfig
        )
    }

    private func auditMCPConfigurations(
        observedMCPServers: Set<String>,
        effectiveTurns: Int,
        costPerToken: Double,
        notices: inout [TokenWasteCoverageNotice]
    ) -> (finding: TokenWasteFinding?, scannedAny: Bool) {
        let collected = collectConfiguredMCPServers(notices: &notices)
        let idleServers = collected.servers.filter { !observedMCPServers.contains($0.lowercased()) }
        guard !idleServers.isEmpty else {
            return (nil, collected.scannedAny)
        }

        let count = idleServers.count
        let basename = collected.primaryBasename ?? ".mcp.json"
        let boundedWasted = max(0, count * Self.idleMCPTokensPerTurn * min(effectiveTurns, 1500))
        let savingsUSD = Double(boundedWasted) * costPerToken
        let serverLabel = count == 1 ? L("1 idle server") : String(format: L("%d idle servers"), count)
        let severity: TokenWasteSeverity = count >= 4 ? .high : .medium
        let summaryFormat = L("Found %d unused MCP servers in %@ adding tool schema overhead every turn.")
        let stepOne = String(
            format: L("Review mcpServers in %@ and remove servers you no longer use."),
            basename
        )

        let finding = TokenWasteFinding(
            id: TokenWasteFindingKind.unusedMCPServers.rawValue,
            kind: .unusedMCPServers,
            category: .configAudits,
            severity: severity,
            title: L("Unused MCP Servers"),
            summary: String(format: summaryFormat, count, basename),
            impactSubtitle: "\(basename) · \(serverLabel)",
            remediationSteps: [
                stepOne,
                L("Use project-scoped MCP configs instead of loading global servers in every session.")
            ],
            affectedFileBasename: basename,
            estimatedWastedTokens: boundedWasted,
            estimatedSavingsUSD: savingsUSD
        )
        return (finding, collected.scannedAny)
    }

    private func collectConfiguredMCPServers(
        notices: inout [TokenWasteCoverageNotice]
    ) -> MCPConfigCollection {
        let home = resolvedHomeDirectory
        var candidates: [URL] = [
            home.appending(component: ".claude.json"),
            home.appending(component: ".mcp.json"),
            home.appending(path: ".claude/.mcp.json", directoryHint: .notDirectory)
        ]
        for dir in projectConfigDirectories {
            candidates.append(dir.appending(component: ".mcp.json"))
        }

        var configuredServers = Set<String>()
        var primaryBasename: String?
        var scannedAny = false

        for url in candidates {
            let basename = Self.sanitizedBasename(from: url.lastPathComponent)
            guard let json = readOptionalJSONObject(at: url, basename: basename, notices: &notices) else {
                continue
            }
            scannedAny = true
            let servers = extractMCPServerNames(from: json)
            if !servers.isEmpty {
                configuredServers.formUnion(servers)
                if primaryBasename == nil {
                    primaryBasename = basename
                }
            }
        }
        return MCPConfigCollection(servers: configuredServers, primaryBasename: primaryBasename, scannedAny: scannedAny)
    }

    private func extractMCPServerNames(from json: [String: Any]) -> Set<String> {
        var names = Set<String>()
        if let servers = json["mcpServers"] as? [String: Any] {
            for key in servers.keys {
                names.insert(Self.sanitizedBasename(from: key).lowercased())
            }
        }
        if let projects = json["projects"] as? [String: Any] {
            for value in projects.values {
                if let projectConfig = value as? [String: Any],
                   let servers = projectConfig["mcpServers"] as? [String: Any]
                {
                    for key in servers.keys {
                        names.insert(Self.sanitizedBasename(from: key).lowercased())
                    }
                }
            }
        }
        return names
    }

    private func auditSettingsBashCap(
        effectiveTurns: Int,
        costPerToken: Double,
        notices: inout [TokenWasteCoverageNotice]
    ) -> (finding: TokenWasteFinding?, scannedAny: Bool) {
        let settingsURL = resolvedHomeDirectory
            .appending(path: ".claude/settings.json", directoryHint: .notDirectory)
        let basename = "settings.json"
        guard let json = readOptionalJSONObject(at: settingsURL, basename: basename, notices: &notices) else {
            return (nil, false)
        }

        let envDict = json["env"] as? [String: Any]
        let rawCap = envDict?["BASH_MAX_OUTPUT_LENGTH"] ?? json["BASH_MAX_OUTPUT_LENGTH"]
        let parsedCap = parsePositiveInt(rawCap)
        if let parsedCap, parsedCap <= Self.recommendedMaxBashOutputLength {
            return (nil, true)
        }

        let wastedTokens = min(effectiveTurns, 1000) * 1200
        let savingsUSD = Double(wastedTokens) * costPerToken
        let summary = if let parsedCap {
            String(
                format: L("BASH_MAX_OUTPUT_LENGTH in settings.json is %d chars, allowing verbose output bloat."),
                parsedCap
            )
        } else {
            L("BASH_MAX_OUTPUT_LENGTH is unset in settings.json, allowing large outputs to bloat context.")
        }

        let finding = TokenWasteFinding(
            id: TokenWasteFindingKind.uncappedBashOutput.rawValue,
            kind: .uncappedBashOutput,
            category: .configAudits,
            severity: .medium,
            title: L("Uncapped BASH_MAX_OUTPUT_LENGTH"),
            summary: summary,
            impactSubtitle: basename,
            remediationSteps: [
                L("Open ~/.claude/settings.json and set env.BASH_MAX_OUTPUT_LENGTH to \"30000\" (or lower)."),
                L("Pipe verbose test or build commands through tail or focused grep filters.")
            ],
            affectedFileBasename: basename,
            estimatedWastedTokens: wastedTokens,
            estimatedSavingsUSD: savingsUSD
        )
        return (finding, true)
    }

    private func auditClaudeMDFiles(
        effectiveTurns: Int,
        costPerToken: Double,
        notices: inout [TokenWasteCoverageNotice]
    ) -> (finding: TokenWasteFinding?, scannedAny: Bool) {
        let scan = scanClaudeMDFileSizes(notices: &notices)
        guard scan.oversizedCount > 0 else {
            return (nil, scan.scannedAny)
        }

        let kilobytes = Double(scan.largestBytes) / 1024.0
        let formattedKB = String(format: "%.1f KB", kilobytes)
        let excessBytes = max(0, scan.largestBytes - Self.oversizedClaudeMDThresholdBytes)
        let excessTokensPerTurn = Int(min(Int64(50000), excessBytes / 4))
        let wastedTokens = excessTokensPerTurn * min(effectiveTurns, 1500)
        let savingsUSD = Double(wastedTokens) * costPerToken
        let severity: TokenWasteSeverity = scan.largestBytes >= Self.highSeverityClaudeMDThresholdBytes
            ? .high
            : .medium
        let summaryFormat = L("CLAUDE.md is %@ and injected every turn, adding recurring prompt token overhead.")

        let finding = TokenWasteFinding(
            id: TokenWasteFindingKind.oversizedClaudeMD.rawValue,
            kind: .oversizedClaudeMD,
            category: .configAudits,
            severity: severity,
            title: L("Oversized CLAUDE.md"),
            summary: String(format: summaryFormat, formattedKB),
            impactSubtitle: String(format: L("%@ loaded every turn"), formattedKB),
            remediationSteps: [
                L("Trim CLAUDE.md below 8 KB by moving reference docs into on-demand files."),
                L("Keep only high-signal build commands, guardrails, and architecture pointers.")
            ],
            affectedFileBasename: "CLAUDE.md",
            estimatedWastedTokens: wastedTokens,
            estimatedSavingsUSD: savingsUSD
        )
        return (finding, scan.scannedAny)
    }

    private func scanClaudeMDFileSizes(
        notices: inout [TokenWasteCoverageNotice]
    ) -> ClaudeMDSizeScan {
        let home = resolvedHomeDirectory
        var candidates: [URL] = [
            home.appending(path: ".claude/CLAUDE.md", directoryHint: .notDirectory),
            home.appending(component: "CLAUDE.md")
        ]
        for dir in projectConfigDirectories {
            candidates.append(dir.appending(component: "CLAUDE.md"))
        }

        var largestBytes: Int64 = 0
        var oversizedCount = 0
        var scannedAny = false

        for url in candidates {
            let path = url.path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            guard let metadata = BoundedFileReader.readMetadata(at: url, followSymlinks: false) else {
                notices.append(TokenWasteCoverageNotice(
                    id: "unreadable-claude-md-\(notices.count)",
                    targetName: "CLAUDE.md",
                    reason: L("unreadable or symlinked")
                ))
                continue
            }
            scannedAny = true
            if metadata.size > Self.oversizedClaudeMDThresholdBytes {
                oversizedCount += 1
                largestBytes = max(largestBytes, metadata.size)
            }
        }
        return ClaudeMDSizeScan(largestBytes: largestBytes, oversizedCount: oversizedCount, scannedAny: scannedAny)
    }

    private func auditExtensionDirectories(
        observedExtensions: Set<String>,
        effectiveTurns: Int,
        costPerToken: Double
    ) -> (finding: TokenWasteFinding?, scannedAny: Bool) {
        let claudeDir = resolvedHomeDirectory.appending(path: ".claude", directoryHint: .isDirectory)
        let folders = ["skills", "agents", "commands"]
        var totalEntries = 0
        var populatedFolders: [String] = []
        var scannedAny = false

        for folder in folders {
            let folderURL = claudeDir.appending(path: folder, directoryHint: .isDirectory)
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            scannedAny = true
            if !items.isEmpty {
                totalEntries += items.count
                populatedFolders.append("\(folder)/")
            }
        }

        let hasBloat = totalEntries >= 10 || (totalEntries >= 5 && observedExtensions.isEmpty)
        guard hasBloat else {
            return (nil, scannedAny)
        }

        let wastedTokens = totalEntries * 220 * min(effectiveTurns, 1000)
        let savingsUSD = Double(wastedTokens) * costPerToken
        let folderList = populatedFolders.joined(separator: ", ")

        let finding = TokenWasteFinding(
            id: TokenWasteFindingKind.unusedAgentExtensions.rawValue,
            kind: .unusedAgentExtensions,
            category: .configAudits,
            severity: .low,
            title: L("Unused Skills, Agents, or Commands"),
            summary: String(
                format: L("Found %d local extension entries across %@ whose metadata adds recurring prompt overhead."),
                totalEntries,
                folderList
            ),
            impactSubtitle: String(format: L("%d local entries"), totalEntries),
            remediationSteps: [
                L("Archive or remove unused entries under ~/.claude/skills/, agents/, and commands/."),
                L("Keep only actively used workflows installed so prompt metadata stays compact.")
            ],
            affectedFileBasename: populatedFolders.first,
            estimatedWastedTokens: wastedTokens,
            estimatedSavingsUSD: savingsUSD
        )
        return (finding, scannedAny)
    }

    private func readOptionalJSONObject(
        at url: URL,
        basename: String,
        notices: inout [TokenWasteCoverageNotice]
    ) -> [String: Any]? {
        let path = url.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        guard let data = BoundedFileReader.readData(
            at: url,
            maxBytes: BoundedFileReader.maxLocalConfigBytes,
            followSymlinks: false
        ) else {
            notices.append(TokenWasteCoverageNotice(
                id: "unreadable-\(basename)-\(notices.count)",
                targetName: basename,
                reason: L("unreadable or oversized")
            ))
            return nil
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            notices.append(TokenWasteCoverageNotice(
                id: "malformed-\(basename)-\(notices.count)",
                targetName: basename,
                reason: L("malformed JSON")
            ))
            return nil
        }
        return json
    }

    private func parsePositiveInt(_ value: Any?) -> Int? {
        if let intValue = value as? Int { return intValue > 0 ? intValue : nil }
        if let number = value as? NSNumber { return number.intValue > 0 ? number.intValue : nil }
        if let stringValue = value as? String,
           let parsed = Int(stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed > 0
        {
            return parsed
        }
        return nil
    }
}
