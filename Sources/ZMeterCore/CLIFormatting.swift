import Foundation

public enum CLIOutputFormat: String, Equatable, Sendable {
    case text
    case json
}

public enum ZMeterCLICommand: Equatable, Sendable {
    case statusline
    case usage
    case quota
    case cost
    case configPreferencesExport
    case configPreferencesImport
    case help
    case version
}

public enum ZMeterCLIParseError: Error, LocalizedError, Equatable, Sendable {
    case unknownCommand(String)
    case unknownFlag(String)
    case missingValue(String)
    case missingRequiredOption(String)
    case invalidFormat(String)
    case invalidMaxAge(String)

    public var errorDescription: String? {
        switch self {
        case let .unknownCommand(cmd):
            "Unknown command '\(cmd)'. Run 'zmeter --help' for usage."
        case let .unknownFlag(flag):
            "Unknown option '\(flag)'. Run 'zmeter --help' for usage."
        case let .missingValue(flag):
            "Option '\(flag)' requires a value."
        case let .missingRequiredOption(flag):
            "Option '\(flag)' is required."
        case let .invalidFormat(value):
            "Invalid format '\(value)'. Expected 'text' or 'json'."
        case let .invalidMaxAge(value):
            "Invalid --max-age value '\(value)'. Expected non-negative number of seconds."
        }
    }
}

public struct ZMeterCLIOptions: Equatable, Sendable {
    public static let defaultStatuslineMaxAge: TimeInterval = 600
    public static let defaultQueryMaxAge: TimeInterval = 300

    public let command: ZMeterCLICommand
    public let format: CLIOutputFormat
    public let fresh: Bool
    public let maxAge: TimeInterval
    public let cacheURL: URL?
    public let fileURL: URL?
    public let defaultsDomain: String?
    public let provider: String?

    public init(
        command: ZMeterCLICommand,
        format: CLIOutputFormat = .text,
        fresh: Bool = false,
        maxAge: TimeInterval? = nil,
        cacheURL: URL? = nil,
        fileURL: URL? = nil,
        defaultsDomain: String? = nil,
        provider: String? = nil
    ) {
        self.command = command
        self.format = format
        self.fresh = fresh
        self.maxAge = maxAge ?? (
            command == .statusline ? Self.defaultStatuslineMaxAge : Self.defaultQueryMaxAge
        )
        self.cacheURL = cacheURL
        self.fileURL = fileURL
        self.defaultsDomain = defaultsDomain
        self.provider = provider
    }

    private struct StandardFlagState {
        var format: CLIOutputFormat = .text
        var fresh = false
        var maxAge: TimeInterval?
        var cacheURL: URL?
        var provider: String?
        var requestedHelp = false
    }

    public static func parse(_ arguments: [String]) throws -> ZMeterCLIOptions {
        guard let first = arguments.first else {
            return ZMeterCLIOptions(command: .help)
        }
        if first == "-h" || first == "--help" || first == "help" {
            return ZMeterCLIOptions(command: .help)
        }
        if first == "-v" || first == "--version" || first == "version" {
            return ZMeterCLIOptions(command: .version)
        }
        if first == "config" {
            return try parseConfigCommand(arguments)
        }

        let command = try parseStandardCommand(first)
        var state = StandardFlagState()
        var index = 1
        while index < arguments.count {
            try applyStandardFlag(arguments[index], arguments: arguments, index: &index, state: &state)
            if state.requestedHelp {
                return ZMeterCLIOptions(command: .help)
            }
            index += 1
        }

        return ZMeterCLIOptions(
            command: command,
            format: state.format,
            fresh: state.fresh,
            maxAge: state.maxAge,
            cacheURL: state.cacheURL,
            provider: state.provider
        )
    }

    private static func parseStandardCommand(_ token: String) throws -> ZMeterCLICommand {
        switch token {
        case "statusline": .statusline
        case "usage": .usage
        case "quota": .quota
        case "cost": .cost
        default: throw ZMeterCLIParseError.unknownCommand(token)
        }
    }

    private static func applyStandardFlag(
        _ arg: String,
        arguments: [String],
        index: inout Int,
        state: inout StandardFlagState
    ) throws {
        if arg == "-h" || arg == "--help" {
            state.requestedHelp = true
            return
        }
        if arg == "--fresh" {
            state.fresh = true
            return
        }
        if let value = try inlineOrNextOptionValue(
            arg: arg,
            names: ["--format", "-f"],
            prefix: "--format=",
            arguments: arguments,
            index: &index
        ) {
            state.format = try parseFormatValue(value)
            return
        }
        if let value = try inlineOrNextOptionValue(
            arg: arg,
            names: ["--max-age"],
            prefix: "--max-age=",
            arguments: arguments,
            index: &index
        ) {
            state.maxAge = try parseMaxAgeValue(value)
            return
        }
        if let value = try inlineOrNextOptionValue(
            arg: arg,
            names: ["--cache"],
            prefix: "--cache=",
            arguments: arguments,
            index: &index
        ) {
            let validated = try parseNonEmptyOptionValue(value, flag: "--cache")
            state.cacheURL = URL(filePath: validated)
            return
        }
        if let value = try inlineOrNextOptionValue(
            arg: arg,
            names: ["--provider"],
            prefix: "--provider=",
            arguments: arguments,
            index: &index
        ) {
            state.provider = try parseNonEmptyOptionValue(value, flag: "--provider")
            return
        }
        throw ZMeterCLIParseError.unknownFlag(arg)
    }

    private static func inlineOrNextOptionValue(
        arg: String,
        names: [String],
        prefix: String,
        arguments: [String],
        index: inout Int
    ) throws -> String? {
        if names.contains(arg) {
            return try nextOptionValue(arguments: arguments, index: &index, flag: arg)
        }
        if arg.hasPrefix(prefix) {
            return String(arg.dropFirst(prefix.count))
        }
        return nil
    }

    private static func parseConfigCommand(_ arguments: [String]) throws -> ZMeterCLIOptions {
        guard arguments.count >= 2 else {
            return ZMeterCLIOptions(command: .help)
        }
        let subcommand = arguments[1]
        if subcommand == "-h" || subcommand == "--help" {
            return ZMeterCLIOptions(command: .help)
        }
        guard subcommand == "preferences" else {
            throw ZMeterCLIParseError.unknownCommand("config \(subcommand)")
        }
        guard arguments.count >= 3 else {
            return ZMeterCLIOptions(command: .help)
        }
        let action = arguments[2]
        if action == "-h" || action == "--help" {
            return ZMeterCLIOptions(command: .help)
        }
        let command: ZMeterCLICommand
        switch action {
        case "export":
            command = .configPreferencesExport
        case "import":
            command = .configPreferencesImport
        default:
            throw ZMeterCLIParseError.unknownCommand("config preferences \(action)")
        }
        return try parseConfigPreferencesOptions(arguments, command: command)
    }

    private struct ConfigPreferencesFlags {
        var format: CLIOutputFormat = .text
        var fileURL: URL?
        var defaultsDomain: String?
        var showHelp = false
    }

    private static func parseConfigPreferencesOptions(
        _ arguments: [String],
        command: ZMeterCLICommand
    ) throws -> ZMeterCLIOptions {
        var flags = ConfigPreferencesFlags()
        var index = 3
        while index < arguments.count {
            try applyConfigPreferencesFlag(arguments: arguments, index: &index, flags: &flags)
            if flags.showHelp {
                return ZMeterCLIOptions(command: .help)
            }
            index += 1
        }
        if command == .configPreferencesImport, flags.fileURL == nil {
            throw ZMeterCLIParseError.missingRequiredOption("--file")
        }
        return ZMeterCLIOptions(
            command: command,
            format: flags.format,
            fileURL: flags.fileURL,
            defaultsDomain: flags.defaultsDomain
        )
    }

    private static func applyConfigPreferencesFlag(
        arguments: [String],
        index: inout Int,
        flags: inout ConfigPreferencesFlags
    ) throws {
        let arg = arguments[index]
        switch arg {
        case "-h", "--help":
            flags.showHelp = true
        case "--format", "-f":
            let raw = try nextOptionValue(arguments: arguments, index: &index, flag: arg)
            flags.format = try parseFormatValue(raw)
        case let flag where flag.hasPrefix("--format="):
            let raw = String(flag.dropFirst("--format=".count))
            flags.format = try parseFormatValue(raw)
        case "--file":
            let raw = try nextOptionValue(arguments: arguments, index: &index, flag: arg)
            flags.fileURL = try parseFileURLValue(raw, flag: arg)
        case let flag where flag.hasPrefix("--file="):
            let raw = String(flag.dropFirst("--file=".count))
            flags.fileURL = try parseFileURLValue(raw, flag: "--file")
        case "--defaults-domain":
            let raw = try nextOptionValue(arguments: arguments, index: &index, flag: arg)
            flags.defaultsDomain = try parseNonEmptyOptionValue(raw, flag: arg)
        case let flag where flag.hasPrefix("--defaults-domain="):
            let raw = String(flag.dropFirst("--defaults-domain=".count))
            flags.defaultsDomain = try parseNonEmptyOptionValue(raw, flag: "--defaults-domain")
        default:
            throw ZMeterCLIParseError.unknownFlag(arg)
        }
    }

    private static func nextOptionValue(
        arguments: [String],
        index: inout Int,
        flag: String
    ) throws -> String {
        index += 1
        guard index < arguments.count else {
            throw ZMeterCLIParseError.missingValue(flag)
        }
        return arguments[index]
    }

    private static func parseFormatValue(_ raw: String) throws -> CLIOutputFormat {
        guard let parsed = CLIOutputFormat(rawValue: raw.lowercased()) else {
            throw ZMeterCLIParseError.invalidFormat(raw)
        }
        return parsed
    }

    private static func parseMaxAgeValue(_ raw: String) throws -> TimeInterval {
        guard let seconds = Double(raw), seconds.isFinite, seconds >= 0 else {
            throw ZMeterCLIParseError.invalidMaxAge(raw)
        }
        return seconds
    }

    private static func parseNonEmptyOptionValue(_ raw: String, flag: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ZMeterCLIParseError.missingValue(flag)
        }
        return trimmed
    }

    private static func parseFileURLValue(_ raw: String, flag: String) throws -> URL {
        let trimmed = try parseNonEmptyOptionValue(raw, flag: flag)
        return URL(filePath: (trimmed as NSString).expandingTildeInPath)
    }
}

public struct CLIPreferencesResultPayload: Codable, Equatable, Sendable {
    public let action: String
    public let schemaVersion: Int
    public let filePath: String?
    public let subscriptionAgentCount: Int
    public let subscriptionCount: Int
    public let defaultsDomain: String?
}

public struct CLIUsagePayload: Codable, Equatable, Sendable {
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
    public let quotas: [ProviderQuota]
    public let statusBarProviderKeys: [String]
}

public struct CLIQuotaPayload: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let generatedAt: Date
    public let quotaUpdatedAt: Date?
    public let stale: Bool
    public let isQuotaStale: Bool
    public let ageSeconds: Int
    public let statusBarProviderKeys: [String]
    public let quotas: [ProviderQuota]
}

public enum CLIFormatter {
    public static let helpText = """
    Usage: zmeter <command> [options]

    Commands:
      statusline                 Print a compact one-line summary for shell prompts, tmux, or Claude Code
      usage                      Print merged token usage across tokscale and ZMeter local readers
      quota                      Print active provider quotas
      cost                       Print estimated API-equivalent USD spend across today, week, month, and all
      config preferences export  Export portable preferences as versioned JSON (stdout or --file)
      config preferences import  Validate and import portable preferences from --file

    Options:
      --format text|json         Output format for 'usage', 'quota', 'cost', and 'config preferences' (default: text)
      --provider <name>          Filter output to a specific provider (e.g. claude, codex, z.ai)
      --file <path>              Destination or source JSON file for 'config preferences export|import'
      --defaults-domain <domain> Override UserDefaults domain for 'config preferences export|import'
      --fresh                    Force a live fetch instead of reading the snapshot cache
      --max-age <seconds>        Maximum cache age before marking stale or refreshing
      --cache <path>             Override snapshot cache file path
      -h, --help                 Show this help message
      -v, --version              Show CLI version
    """

    public static func orderedActiveQuotas(
        from snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings,
        context: QuotaDefaultContext? = nil
    ) -> [ProviderQuota] {
        let resolvedContext = context ?? defaultContext(from: snapshot)
        let resolved = settings.resolvedStatusBarQuotas(from: snapshot.quotas, context: resolvedContext)
        if settings.hasCustomized || snapshot.statusBarProviderKeys.isEmpty {
            return resolved
        }
        let byKey = Dictionary(
            snapshot.quotas
                .filter { $0.hasWindowQuota && !settings.isProviderHidden($0.canonicalKey) }
                .map { ($0.canonicalKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let cachedOrder = snapshot.statusBarProviderKeys.compactMap { byKey[$0] }
        return cachedOrder.isEmpty ? resolved : cachedOrder
    }

    public static func formatStatusline(
        _ snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings = .default,
        context: QuotaDefaultContext? = nil,
        config: StatuslineConfig = .default,
        provider: String? = nil,
        maxAge: TimeInterval = ZMeterCLIOptions.defaultStatuslineMaxAge,
        now: Date = Date()
    ) -> String {
        renderStatusline(
            snapshot,
            settings: settings,
            context: context,
            config: config,
            provider: provider,
            maxAge: maxAge,
            now: now
        )
    }

    public static func formatUsageText(
        _ snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings = .default,
        context: QuotaDefaultContext? = nil,
        stale: Bool,
        ageSeconds: Int
    ) -> String {
        var lines: [String] = []
        let freshness = stale ? "stale (\(formatCompactAge(ageSeconds)))" : "fresh (\(formatCompactAge(ageSeconds)))"
        lines.append("ZMeter Usage [\(freshness)]")
        lines.append(
            "Today: \(Fmt.tokens(snapshot.today.tokens)) tok"
                + " (in \(Fmt.tokens(snapshot.today.input))"
                + " · out \(Fmt.tokens(snapshot.today.output))"
                + " · cache \(Fmt.tokens(snapshot.today.cacheRead)))"
        )
        lines.append("Week:  \(Fmt.tokens(snapshot.week.tokens)) tok")
        lines.append("Month: \(Fmt.tokens(snapshot.month.tokens)) tok")
        lines.append("All:   \(Fmt.tokens(snapshot.all.tokens)) tok (\(snapshot.activeDays) active days)")

        if !snapshot.agents.isEmpty {
            lines.append("")
            lines.append("Agents:")
            for agent in snapshot.agents.prefix(10) {
                let name = AgentNaming.displayName(for: agent.id)
                lines.append(
                    "  \(name): today \(Fmt.tokens(agent.today.tokens))"
                        + " · month \(Fmt.tokens(agent.month.tokens))"
                        + " · all \(Fmt.tokens(agent.all.tokens))"
                )
            }
        }

        if !snapshot.liveAgents.isEmpty {
            lines.append("")
            let activeList = snapshot.liveAgents
                .map { AgentNaming.displayName(for: $0.id) }
                .joined(separator: ", ")
            lines.append("Working now: \(activeList)")
        }

        let visibleQuotas = prioritizedQuotas(from: snapshot, settings: settings, context: context)
        if !visibleQuotas.isEmpty {
            lines.append("")
            lines.append("Quotas:")
            for quota in visibleQuotas {
                lines.append("  \(formatQuotaLine(quota))")
            }
        }

        return lines.joined(separator: "\n")
    }

    public static func formatUsageJSON(
        _ snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings = .default,
        context: QuotaDefaultContext? = nil,
        stale: Bool,
        ageSeconds: Int
    ) throws -> String {
        let visibleQuotas = prioritizedQuotas(from: snapshot, settings: settings, context: context)
        let activeKeys = orderedActiveQuotas(from: snapshot, settings: settings, context: context).map(\.canonicalKey)
        let payload = CLIUsagePayload(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: snapshot.generatedAt,
            quotaUpdatedAt: snapshot.quotaUpdatedAt,
            stale: stale,
            isQuotaStale: snapshot.isQuotaStale,
            ageSeconds: max(0, ageSeconds),
            activeDays: snapshot.activeDays,
            today: snapshot.today,
            week: snapshot.week,
            month: snapshot.month,
            all: snapshot.all,
            agents: snapshot.agents,
            liveAgents: snapshot.liveAgents,
            quotas: visibleQuotas,
            statusBarProviderKeys: activeKeys
        )
        let encoder = SnapshotCache.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        return String(decoding: data, as: UTF8.self)
    }

    public static func formatQuotaText(
        _ snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings = .default,
        context: QuotaDefaultContext? = nil,
        stale: Bool,
        ageSeconds: Int
    ) -> String {
        let freshness = stale || snapshot.isQuotaStale
            ? "stale (\(formatCompactAge(ageSeconds)))"
            : "fresh (\(formatCompactAge(ageSeconds)))"
        var lines = ["ZMeter Quotas [\(freshness)]"]

        let ordered = prioritizedQuotas(from: snapshot, settings: settings, context: context)
        if ordered.isEmpty {
            lines.append("No provider quotas detected.")
            return lines.joined(separator: "\n")
        }

        for quota in ordered {
            lines.append("  \(formatQuotaLine(quota))")
        }
        return lines.joined(separator: "\n")
    }

    public static func formatQuotaJSON(
        _ snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings = .default,
        context: QuotaDefaultContext? = nil,
        stale: Bool,
        ageSeconds: Int
    ) throws -> String {
        let ordered = prioritizedQuotas(from: snapshot, settings: settings, context: context)
        let activeKeys = orderedActiveQuotas(from: snapshot, settings: settings, context: context).map(\.canonicalKey)
        let payload = CLIQuotaPayload(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: snapshot.generatedAt,
            quotaUpdatedAt: snapshot.quotaUpdatedAt,
            stale: stale,
            isQuotaStale: snapshot.isQuotaStale,
            ageSeconds: max(0, ageSeconds),
            statusBarProviderKeys: activeKeys,
            quotas: ordered
        )
        let encoder = SnapshotCache.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        return String(decoding: data, as: UTF8.self)
    }

    private static func prioritizedQuotas(
        from snapshot: CachedSnapshot,
        settings: QuotaDisplaySettings,
        context: QuotaDefaultContext? = nil
    ) -> [ProviderQuota] {
        let active = orderedActiveQuotas(from: snapshot, settings: settings, context: context)
        let activeKeys = Set(active.map(\.canonicalKey))
        let remaining = snapshot.quotas.filter {
            !activeKeys.contains($0.canonicalKey) && !settings.isProviderHidden($0.canonicalKey)
        }
        return active + remaining
    }

    private static func formatQuotaLine(_ quota: ProviderQuota) -> String {
        var segments: [String] = []
        if let session = quota.sessionRemainingPercent.flatMap(SafeNumerics.clampedRoundedPercent) {
            segments.append("5h \(session)% left")
        }
        if let weekly = quota.weeklyRemainingPercent.flatMap(SafeNumerics.clampedRoundedPercent) {
            segments.append("7d \(weekly)% left")
        }
        if segments.isEmpty {
            segments = quota.metrics.compactMap { metric in
                if let pct = metric.remainingPercent.flatMap(SafeNumerics.clampedRoundedPercent) {
                    return "\(metric.label) \(pct)%"
                }
                if let label = metric.remainingLabel {
                    return "\(metric.label) \(label)"
                }
                return nil
            }
        }
        let planSuffix = quota.plan.isEmpty ? "" : " (\(quota.plan))"
        let summary = segments.isEmpty ? "no metrics" : segments.joined(separator: " · ")
        return "\(quota.provider)\(planSuffix): \(summary)"
    }

    static func formatCompactAge(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            return "\(clamped)s"
        }
        let minutes = clamped / 60
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "\(hours)h"
        }
        return "\(hours / 24)d"
    }
}

public extension CLIFormatter {
    static func defaultContext(
        from snapshot: CachedSnapshot,
        subscribedProviderKeys: Set<String> = []
    ) -> QuotaDefaultContext {
        var usageByProvider: [String: Int] = [:]
        for agent in snapshot.agents {
            let tokens = agent.month.tokens > 0 ? agent.month.tokens : agent.today.tokens
            guard tokens > 0 else { continue }
            let key = SubscriptionAttribution.canonicalKey(for: agent.id)
            guard !key.isEmpty else { continue }
            usageByProvider[key, default: 0] += tokens
        }
        return QuotaDefaultContext(
            subscribedProviderKeys: subscribedProviderKeys,
            providerTokenUsage: usageByProvider
        )
    }

    static func formatPreferencesResultText(
        action: String,
        bundle: PortablePreferencesBundle,
        fileURL: URL
    ) -> String {
        let verb = action == "import" ? "Imported" : "Exported"
        let prep = action == "import" ? "from" : "to"
        let path = fileURL.path(percentEncoded: false)
        return "\(verb) portable preferences (schema v\(bundle.schemaVersion)) \(prep) \(path)"
    }

    static func formatPreferencesResultJSON(
        action: String,
        bundle: PortablePreferencesBundle,
        fileURL: URL?,
        defaultsDomain: String?
    ) throws -> String {
        let totalSubscriptions = bundle.subscriptions.values.reduce(0) { $0 + $1.count }
        let payload = CLIPreferencesResultPayload(
            action: action,
            schemaVersion: bundle.schemaVersion,
            filePath: fileURL?.path(percentEncoded: false),
            subscriptionAgentCount: bundle.subscriptions.count,
            subscriptionCount: totalSubscriptions,
            defaultsDomain: defaultsDomain
        )
        let encoder = PortablePreferencesStore.makeEncoder()
        let data = try encoder.encode(payload)
        return String(bytes: data, encoding: .utf8) ?? ""
    }
}

public struct ZMeterCLIOutput: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public struct ZMeterCLIRunner {
    public static let cliVersion = "0.1.0"

    private let cache: SnapshotCache
    private let defaults: UserDefaults
    private let now: () -> Date
    private let fetchUsageLive: (Date) throws -> CachedSnapshot
    private let fetchQuotaLive: (Date) throws -> CachedSnapshot

    public init(
        cache: SnapshotCache = .shared,
        defaults: UserDefaults = ZMeterDefaults.shared,
        now: @escaping () -> Date = Date.init,
        fetchUsageLive: ((Date) throws -> CachedSnapshot)? = nil,
        fetchQuotaLive: ((Date) throws -> CachedSnapshot)? = nil
    ) {
        self.cache = cache
        self.defaults = defaults
        self.now = now
        let loader = LiveDataLoader(cache: cache, defaults: defaults)
        self.fetchUsageLive = fetchUsageLive ?? { try loader.loadUsageAndQuota(now: $0) }
        self.fetchQuotaLive = fetchQuotaLive ?? { try loader.loadQuotaOnly(now: $0) }
    }

    public static func run(arguments: [String]) -> ZMeterCLIOutput {
        do {
            let options = try ZMeterCLIOptions.parse(arguments)
            let cache = options.cacheURL.map { SnapshotCache(cacheURL: $0) } ?? .shared
            let defaults = try ZMeterDefaults.resolveUserDefaults(forDomain: options.defaultsDomain)
            let runner = ZMeterCLIRunner(cache: cache, defaults: defaults)
            return runner.execute(options)
        } catch {
            return ZMeterCLIOutput(
                exitCode: 2,
                stderr: "Error: \(ZMeterLogger.redact(error.localizedDescription))"
            )
        }
    }

    public func execute(_ options: ZMeterCLIOptions) -> ZMeterCLIOutput {
        let currentDate = now()
        let settings = QuotaDisplayPersistence.load(from: defaults)

        switch options.command {
        case .help:
            return ZMeterCLIOutput(exitCode: 0, stdout: CLIFormatter.helpText)
        case .version:
            return ZMeterCLIOutput(exitCode: 0, stdout: "zmeter \(Self.cliVersion)")
        case .statusline:
            return runStatusline(options: options, settings: settings, now: currentDate)
        case .usage:
            return runUsage(options: options, settings: settings, now: currentDate)
        case .quota:
            return runQuota(options: options, settings: settings, now: currentDate)
        case .cost:
            return runCost(options: options, now: currentDate)
        case .configPreferencesExport:
            return runConfigPreferencesExport(options: options)
        case .configPreferencesImport:
            return runConfigPreferencesImport(options: options)
        }
    }

    private func runConfigPreferencesExport(options: ZMeterCLIOptions) -> ZMeterCLIOutput {
        do {
            let targetDefaults = try options.defaultsDomain.map {
                try ZMeterDefaults.resolveUserDefaults(forDomain: $0)
            } ?? defaults
            return try runConfigPreferencesExport(options: options, targetDefaults: targetDefaults)
        } catch {
            return errorOutput(error)
        }
    }

    private func runConfigPreferencesExport(
        options: ZMeterCLIOptions,
        targetDefaults: UserDefaults
    ) throws -> ZMeterCLIOutput {
        if let fileURL = options.fileURL {
            let bundle = try PortablePreferencesStore.exportToFile(at: fileURL, from: targetDefaults)
            let output: String = switch options.format {
            case .text:
                CLIFormatter.formatPreferencesResultText(
                    action: "export",
                    bundle: bundle,
                    fileURL: fileURL
                )
            case .json:
                try CLIFormatter.formatPreferencesResultJSON(
                    action: "export",
                    bundle: bundle,
                    fileURL: fileURL,
                    defaultsDomain: options.defaultsDomain
                )
            }
            return ZMeterCLIOutput(exitCode: 0, stdout: output)
        }
        let bundle = PortablePreferencesStore.exportBundle(from: targetDefaults)
        let json = try PortablePreferencesStore.encodeString(bundle)
        return ZMeterCLIOutput(exitCode: 0, stdout: json)
    }

    private func runConfigPreferencesImport(options: ZMeterCLIOptions) -> ZMeterCLIOutput {
        guard let fileURL = options.fileURL else {
            return errorOutput(ZMeterCLIParseError.missingRequiredOption("--file"))
        }
        do {
            let targetDefaults = try options.defaultsDomain.map {
                try ZMeterDefaults.resolveUserDefaults(forDomain: $0)
            } ?? defaults
            let bundle = try PortablePreferencesStore.importFromFile(at: fileURL, into: targetDefaults)
            let output: String = switch options.format {
            case .text:
                CLIFormatter.formatPreferencesResultText(
                    action: "import",
                    bundle: bundle,
                    fileURL: fileURL
                )
            case .json:
                try CLIFormatter.formatPreferencesResultJSON(
                    action: "import",
                    bundle: bundle,
                    fileURL: fileURL,
                    defaultsDomain: options.defaultsDomain
                )
            }
            return ZMeterCLIOutput(exitCode: 0, stdout: output)
        } catch {
            return errorOutput(error)
        }
    }

    private func runStatusline(
        options: ZMeterCLIOptions,
        settings: QuotaDisplaySettings,
        now: Date
    ) -> ZMeterCLIOutput {
        let config = StatuslineConfigPersistence.load(from: defaults)
        if options.fresh {
            do {
                let snapshot = try fetchUsageLive(now)
                let line = CLIFormatter.formatStatusline(
                    snapshot,
                    settings: settings,
                    context: quotaDefaultContext(for: snapshot),
                    config: config,
                    provider: options.provider,
                    maxAge: options.maxAge,
                    now: now
                )
                return ZMeterCLIOutput(exitCode: 0, stdout: line)
            } catch {
                return errorOutput(error)
            }
        }

        guard let snapshot = cache.read() else {
            return ZMeterCLIOutput(exitCode: 0, stdout: "ZMeter: no cache")
        }
        let line = CLIFormatter.formatStatusline(
            snapshot,
            settings: settings,
            context: quotaDefaultContext(for: snapshot),
            config: config,
            provider: options.provider,
            maxAge: options.maxAge,
            now: now
        )
        return ZMeterCLIOutput(exitCode: 0, stdout: line)
    }

    private func runUsage(
        options: ZMeterCLIOptions,
        settings: QuotaDisplaySettings,
        now: Date
    ) -> ZMeterCLIOutput {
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

        let scoped = CLIFormatter.filteredSnapshot(snapshot, provider: options.provider)
        let age = SafeNumerics.safeSaturatingRoundedInt(snapshot.ageSeconds(relativeTo: now)) ?? 0
        let stale = snapshot.isStale(maxAge: options.maxAge, now: now)
        let context = quotaDefaultContext(for: snapshot)
        do {
            let output: String = switch options.format {
            case .text:
                CLIFormatter.formatUsageText(
                    scoped,
                    settings: settings,
                    context: context,
                    stale: stale,
                    ageSeconds: age
                )
            case .json:
                try CLIFormatter.formatUsageJSON(
                    scoped,
                    settings: settings,
                    context: context,
                    stale: stale,
                    ageSeconds: age
                )
            }
            return ZMeterCLIOutput(exitCode: 0, stdout: output)
        } catch {
            return errorOutput(error)
        }
    }

    private func runQuota(
        options: ZMeterCLIOptions,
        settings: QuotaDisplaySettings,
        now: Date
    ) -> ZMeterCLIOutput {
        let snapshot: CachedSnapshot
        if !options.fresh, let cached = cache.read(), !cached.isStale(maxAge: options.maxAge, now: now) {
            snapshot = cached
        } else {
            do {
                snapshot = try fetchQuotaLive(now)
            } catch {
                return errorOutput(error)
            }
        }

        let scoped = CLIFormatter.filteredSnapshot(snapshot, provider: options.provider)
        let age = SafeNumerics.safeSaturatingRoundedInt(snapshot.ageSeconds(relativeTo: now)) ?? 0
        let stale = snapshot.isStale(maxAge: options.maxAge, now: now)
        let context = quotaDefaultContext(for: snapshot)
        do {
            let output: String = switch options.format {
            case .text:
                CLIFormatter.formatQuotaText(
                    scoped,
                    settings: settings,
                    context: context,
                    stale: stale,
                    ageSeconds: age
                )
            case .json:
                try CLIFormatter.formatQuotaJSON(
                    scoped,
                    settings: settings,
                    context: context,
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

private extension ZMeterCLIRunner {
    func quotaDefaultContext(for snapshot: CachedSnapshot) -> QuotaDefaultContext {
        let subscribedKeys = Set(
            SubscriptionPersistence.load(from: defaults).keys.map {
                SubscriptionAttribution.canonicalKey(for: $0)
            }
        )
        return CLIFormatter.defaultContext(from: snapshot, subscribedProviderKeys: subscribedKeys)
    }

    func errorOutput(_ error: Error) -> ZMeterCLIOutput {
        let rawMessage: String = switch error {
        case let tokError as TokscaleError:
            tokError.localizedDescription(chinese: false)
        case let quotaFailure as QuotaFetchFailure:
            if let tokError = quotaFailure.underlying as? TokscaleError {
                tokError.localizedDescription(chinese: false)
            } else {
                quotaFailure.localizedDescription
            }
        default:
            error.localizedDescription
        }
        return ZMeterCLIOutput(
            exitCode: 1,
            stderr: "Error: \(ZMeterLogger.redact(rawMessage))"
        )
    }
}

private extension ZMeterCLIRunner {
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
