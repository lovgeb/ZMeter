import Foundation

public struct CLICostPeriodPayload: Codable, Equatable, Sendable {
    public let estimatedCostUSD: Double
    public let tokens: Int
    public let pricedTokens: Int
    public let unpricedTokens: Int

    public init(from bucket: Bucket) {
        estimatedCostUSD = bucket.estimatedCostUSD
        tokens = bucket.tokens
        pricedTokens = bucket.pricedTokens
        unpricedTokens = bucket.unpricedTokens
    }
}

public struct CLICostModelPayload: Codable, Equatable, Sendable {
    public let agent: String
    public let model: String
    public let estimatedCostUSD: Double
    public let tokens: Int
    public let pricedTokens: Int

    public init(
        agent: String,
        model: String,
        estimatedCostUSD: Double,
        tokens: Int,
        pricedTokens: Int
    ) {
        self.agent = agent
        self.model = model
        self.estimatedCostUSD = estimatedCostUSD
        self.tokens = tokens
        self.pricedTokens = pricedTokens
    }
}

public struct CLICostPayload: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let stale: Bool
    public let ageSeconds: Int
    public let provider: String?
    public let today: CLICostPeriodPayload
    public let week: CLICostPeriodPayload
    public let month: CLICostPeriodPayload
    public let all: CLICostPeriodPayload
    public let models: [CLICostModelPayload]
}

public extension CLIFormatter {
    static func formatCostText(
        _ snapshot: CachedSnapshot,
        provider: String? = nil,
        stale: Bool,
        ageSeconds: Int
    ) -> String {
        let filterKey = normalizedProviderFilter(provider)
        let scoped = filteredSnapshot(snapshot, provider: filterKey)
        let freshness = stale ? "stale (\(formatCompactAge(ageSeconds)))" : "fresh (\(formatCompactAge(ageSeconds)))"
        let scopeLabel = filterKey.map { " (\($0))" } ?? ""

        var lines: [String] = []
        lines.append("ZMeter Cost\(scopeLabel) [\(freshness)]")
        lines.append("Today: \(Fmt.usd(scoped.today.estimatedCostUSD)) (\(Fmt.tokens(scoped.today.tokens)) tok)")
        lines.append("Week:  \(Fmt.usd(scoped.week.estimatedCostUSD)) (\(Fmt.tokens(scoped.week.tokens)) tok)")
        lines.append("Month: \(Fmt.usd(scoped.month.estimatedCostUSD)) (\(Fmt.tokens(scoped.month.tokens)) tok)")
        lines.append("All:   \(Fmt.usd(scoped.all.estimatedCostUSD)) (\(Fmt.tokens(scoped.all.tokens)) tok)")

        let models = costModelRows(from: scoped)
        if !models.isEmpty {
            lines.append("")
            lines.append("Models:")
            for row in models.prefix(10) {
                let agentName = AgentNaming.displayName(for: row.agent)
                lines.append(
                    "  \(row.model) (\(agentName)): \(Fmt.usd(row.estimatedCostUSD))"
                        + " · \(Fmt.tokens(row.tokens)) tok"
                )
            }
        }
        return lines.joined(separator: "\n")
    }

    static func formatCostJSON(
        _ snapshot: CachedSnapshot,
        provider: String? = nil,
        stale: Bool,
        ageSeconds: Int
    ) throws -> String {
        let filterKey = normalizedProviderFilter(provider)
        let scoped = filteredSnapshot(snapshot, provider: filterKey)
        let payload = CLICostPayload(
            schemaVersion: scoped.schemaVersion,
            generatedAt: scoped.generatedAt,
            stale: stale,
            ageSeconds: max(0, ageSeconds),
            provider: filterKey,
            today: CLICostPeriodPayload(from: scoped.today),
            week: CLICostPeriodPayload(from: scoped.week),
            month: CLICostPeriodPayload(from: scoped.month),
            all: CLICostPeriodPayload(from: scoped.all),
            models: costModelRows(from: scoped)
        )
        let encoder = SnapshotCache.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    private static func costModelRows(from snapshot: CachedSnapshot) -> [CLICostModelPayload] {
        var rows: [CLICostModelPayload] = []
        for agent in snapshot.agents {
            for model in agent.models {
                rows.append(CLICostModelPayload(
                    agent: agent.id,
                    model: model.model,
                    estimatedCostUSD: model.estimatedCostUSD,
                    tokens: model.tokens,
                    pricedTokens: model.pricedTokens
                ))
            }
        }
        return rows.sorted { lhs, rhs in
            if lhs.estimatedCostUSD != rhs.estimatedCostUSD {
                return lhs.estimatedCostUSD > rhs.estimatedCostUSD
            }
            if lhs.tokens != rhs.tokens {
                return lhs.tokens > rhs.tokens
            }
            return lhs.model < rhs.model
        }
    }
}

extension ZMeterCLIRunner {
    func runCost(options: ZMeterCLIOptions, now: Date) -> ZMeterCLIOutput {
        let snapshot: CachedSnapshot
        if !options.fresh, let cached = cache.read(), !cached.isStale(maxAge: options.maxAge, now: now) {
            snapshot = cached
        } else {
            do {
                snapshot = try fetchUsageLive(now)
            } catch {
                return errorOutput(error)
            }
        }

        let age = SafeNumerics.safeSaturatingRoundedInt(snapshot.ageSeconds(relativeTo: now)) ?? 0
        let stale = snapshot.isStale(maxAge: options.maxAge, now: now)
        do {
            let output: String = switch options.format {
            case .text:
                CLIFormatter.formatCostText(
                    snapshot,
                    provider: options.provider,
                    stale: stale,
                    ageSeconds: age
                )
            case .json:
                try CLIFormatter.formatCostJSON(
                    snapshot,
                    provider: options.provider,
                    stale: stale,
                    ageSeconds: age
                )
            }
            return ZMeterCLIOutput(exitCode: 0, stdout: output)
        } catch {
            return errorOutput(error)
        }
    }
}
