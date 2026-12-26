import Foundation

public struct CLIRuntimeDependencies {
    public let tokscaleService: TokscaleService?
    public let readStdin: (() -> String?)?
    public let fetchQuotaDiagnostics: ((TokscaleService, UserDefaults) -> Result<QuotaFetchResult, Error>)?
    public let logger: ZMeterLogger

    public init(
        tokscaleService: TokscaleService? = nil,
        readStdin: (() -> String?)? = nil,
        fetchQuotaDiagnostics: ((TokscaleService, UserDefaults) -> Result<QuotaFetchResult, Error>)? = nil,
        logger: ZMeterLogger = .shared
    ) {
        self.tokscaleService = tokscaleService
        self.readStdin = readStdin
        self.fetchQuotaDiagnostics = fetchQuotaDiagnostics
        self.logger = logger
    }
}

public extension CLIFormatter {
    static let helpText = """
    Usage: zmeter <command> [options]

    Commands:
      statusline                           Print a compact one-line summary for shell prompts, tmux, or Claude Code
      usage                                Print merged token usage across tokscale and ZMeter local readers
      quota                                Print active provider quotas
      cost                                 Print estimated API-equivalent USD spend across today, week, month, and all
      diagnose                             Inspect binaries, credential sources, visibility, and live quota health
      config providers list                List built-in providers, visibility, and active credential sources
      config providers enable <provider>   Show a provider in ZMeter quota views
      config providers disable <provider>  Hide a provider from ZMeter quota views
      config providers set-key <provider> --stdin
                                           Store a provider API key in macOS Keychain from standard input
      config providers clear-key <provider>
                                           Remove a provider API key from macOS Keychain
      config validate                      Validate preferences, subscriptions, binaries, and credentials
      config preferences export            Export portable preferences as versioned JSON (stdout or --file)
      config preferences import            Validate and import portable preferences from --file

    Options:
      --format text|json                   Output format (default: text)
      --provider <name>                    Filter output to a specific provider (e.g. claude, codex, z.ai)
      --orientation remaining|used         Override quota orientation for text output (default: saved preference)
      --no-fetch                           Skip live quota network fetches in 'diagnose'
      --output <path>                      Write redacted diagnostic report to a file in 'diagnose'
      --stdin                              Read API key from standard input (required for 'config providers set-key')
      --file <path>                        Destination or source JSON file for 'config preferences export|import'
      --defaults-domain <domain>           Override UserDefaults domain for 'diagnose' and 'config' commands
      --fresh                              Force a live fetch instead of reading the snapshot cache
      --max-age <seconds>                  Maximum cache age before marking stale or refreshing
      --cache <path>                       Override snapshot cache file path
      -h, --help                           Show this help message
      -v, --version                        Show CLI version
    """
}

public struct CLIBinaryDiagnostic: Codable, Equatable, Sendable {
    public let name: String
    public let installed: Bool
    public let resolvedPath: String?
    public let required: Bool

    public init(name: String, installed: Bool, resolvedPath: String?, required: Bool) {
        self.name = name
        self.installed = installed
        self.resolvedPath = resolvedPath
        self.required = required
    }
}

public struct CLIProviderDiagnostic: Codable, Equatable, Sendable {
    public let key: String
    public let displayName: String
    public let enabled: Bool
    public let hidden: Bool
    public let credentialSource: String
    public let hasKeychainKey: Bool
    public let environmentVariables: [String]
    public let supportsLocalConfig: Bool
    public let quotaDetected: Bool?

    public init(
        key: String,
        displayName: String,
        enabled: Bool,
        hidden: Bool,
        credentialSource: String,
        hasKeychainKey: Bool,
        environmentVariables: [String],
        supportsLocalConfig: Bool,
        quotaDetected: Bool?
    ) {
        self.key = key
        self.displayName = displayName
        self.enabled = enabled
        self.hidden = hidden
        self.credentialSource = credentialSource
        self.hasKeychainKey = hasKeychainKey
        self.environmentVariables = environmentVariables
        self.supportsLocalConfig = supportsLocalConfig
        self.quotaDetected = quotaDetected
    }
}

public struct CLIDiagnosePayload: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let generatedAt: Date
    public let healthy: Bool
    public let fetchSkipped: Bool
    public let providerFilter: String?
    public let defaultsDomain: String?
    public let binaries: [CLIBinaryDiagnostic]
    public let providers: [CLIProviderDiagnostic]
    public let sourceHealth: [SourceHealth]
    public let fetchError: String?
    public let recentErrors: [String]
    public let nextSteps: [String]

    public init(
        schemaVersion: Int = CLIDiagnosePayload.currentSchemaVersion,
        generatedAt: Date,
        healthy: Bool,
        fetchSkipped: Bool,
        providerFilter: String?,
        defaultsDomain: String?,
        binaries: [CLIBinaryDiagnostic],
        providers: [CLIProviderDiagnostic],
        sourceHealth: [SourceHealth],
        fetchError: String?,
        recentErrors: [String],
        nextSteps: [String]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.healthy = healthy
        self.fetchSkipped = fetchSkipped
        self.providerFilter = providerFilter
        self.defaultsDomain = defaultsDomain
        self.binaries = binaries
        self.providers = providers
        self.sourceHealth = sourceHealth
        self.fetchError = fetchError
        self.recentErrors = recentErrors
        self.nextSteps = nextSteps
    }
}

public extension CLIFormatter {
    static func formatDiagnoseJSON(_ payload: CLIDiagnosePayload) throws -> String {
        let encoder = SnapshotCache.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        let raw = String(bytes: data, encoding: .utf8) ?? ""
        return ZMeterLogger.redact(raw)
    }

    static func formatDiagnoseText(_ payload: CLIDiagnosePayload) -> String {
        var lines: [String] = []
        let statusLabel = payload.healthy ? "healthy" : "issues detected"
        let modeSuffix = payload.fetchSkipped ? " · fetch skipped" : ""
        lines.append("ZMeter Diagnose [\(statusLabel)\(modeSuffix)]")

        lines.append("")
        lines.append("Binaries:")
        for binary in payload.binaries {
            let state = binary.installed ? (binary.resolvedPath ?? "installed") : "not found"
            let req = binary.required ? "required" : "optional"
            lines.append("  \(binary.name) (\(req)): \(state)")
        }

        lines.append("")
        lines.append("Providers:")
        for provider in payload.providers {
            let visibility = provider.enabled ? "enabled" : "hidden"
            let keychainFlag = provider.hasKeychainKey ? "keychain:yes" : "keychain:no"
            let quotaPart = provider.quotaDetected.map { $0 ? " · quota:ok" : " · quota:none" } ?? ""
            lines.append(
                "  \(provider.key) (\(provider.displayName)): \(visibility) · "
                    + "source:\(provider.credentialSource) · \(keychainFlag)\(quotaPart)"
            )
        }

        appendDiagnoseHealthLines(payload, into: &lines)
        return ZMeterLogger.redact(lines.joined(separator: "\n"))
    }

    private static func appendDiagnoseHealthLines(
        _ payload: CLIDiagnosePayload,
        into lines: inout [String]
    ) {
        if !payload.fetchSkipped {
            lines.append("")
            lines.append("Source Health:")
            if payload.sourceHealth.isEmpty {
                lines.append("  (none)")
            } else {
                for entry in payload.sourceHealth {
                    let messagePart = entry.message.map { " — \($0)" } ?? ""
                    lines.append("  \(entry.source.rawValue): \(entry.status.rawValue)\(messagePart)")
                }
            }
            if let fetchError = payload.fetchError {
                lines.append("  Fetch error: \(fetchError)")
            }
        }
        if !payload.recentErrors.isEmpty {
            lines.append("")
            lines.append("Recent Errors:")
            for line in payload.recentErrors {
                lines.append("  \(line)")
            }
        }
        if !payload.nextSteps.isEmpty {
            lines.append("")
            lines.append("Next Steps:")
            for step in payload.nextSteps {
                lines.append("  - \(step)")
            }
        }
    }
}
