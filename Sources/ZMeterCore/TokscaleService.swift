import Foundation

public enum TokscaleError: Error, Equatable {
    case binaryNotFound
    case timedOut(tool: String, seconds: Int, stderr: String = "")
    case executionFailed(exitCode: Int32, message: String)
    case invalidOutput
    case outputLimitExceeded(tool: String, limitBytes: Int)

    public static func formatByteLimit(_ bytes: Int) -> String {
        let clamped = max(0, bytes)
        let mebibyte = 1024 * 1024
        if clamped >= mebibyte, clamped.isMultiple(of: mebibyte) {
            return "\(clamped / mebibyte) MiB"
        }
        if clamped >= 1024, clamped.isMultiple(of: 1024) {
            return "\(clamped / 1024) KiB"
        }
        return "\(clamped) B"
    }

    public func localizedDescription(chinese: Bool) -> String {
        switch self {
        case .binaryNotFound:
            return L("tokscale CLI not found — install with: npm install -g tokscale", chinese: chinese)
        case let .timedOut(tool, seconds, _):
            return String(format: L("%@ timed out after %ds", chinese: chinese), tool, Int32(seconds))
        case let .executionFailed(code, message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return String(format: L("tokscale exited with code %d", chinese: chinese), code)
            }
            return String(format: L("tokscale exited with code %d: %@", chinese: chinese), code, message)
        case .invalidOutput:
            return L("tokscale returned unexpected output", chinese: chinese)
        case let .outputLimitExceeded(tool, limitBytes):
            return String(
                format: L("%@ output exceeded %@ limit", chinese: chinese),
                tool,
                Self.formatByteLimit(limitBytes)
            )
        }
    }
}

extension TokscaleError: LocalizedError {
    public var errorDescription: String? {
        localizedDescription(chinese: prefersChinese)
    }
}

/// Structured user-facing error model separating localized guidance from raw CLI diagnostics.
public struct ScanError: Equatable {
    public enum Kind: Equatable {
        case binaryNotFound
        case timedOut(tool: String, seconds: Int)
        case executionFailed(exitCode: Int32)
        case invalidOutput
        case general
    }

    public let kind: Kind
    public let title: String
    public let summary: String
    public let remediationCommand: String?
    public let technicalDetails: String?

    public init(
        kind: Kind = .general,
        title: String,
        summary: String,
        remediationCommand: String? = nil,
        technicalDetails: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.summary = summary
        self.remediationCommand = remediationCommand
        self.technicalDetails = technicalDetails
    }

    public static func from(_ error: Error, chinese: Bool = prefersChinese) -> ScanError {
        if let tokscaleError = error as? TokscaleError {
            return from(tokscaleError, chinese: chinese)
        }
        let message = ZMeterLogger.redact(error.localizedDescription)
        return ScanError(
            kind: .general,
            title: L("Usage scan failed", chinese: chinese),
            summary: message,
            remediationCommand: nil,
            technicalDetails: message.isEmpty ? nil : message
        )
    }

    public static func from(_ error: TokscaleError, chinese: Bool = prefersChinese) -> ScanError {
        switch error {
        case .binaryNotFound:
            return ScanError(
                kind: .binaryNotFound,
                title: L("tokscale CLI not found", chinese: chinese),
                summary: L("Install tokscale so ZMeter can scan your local agent sessions.", chinese: chinese),
                remediationCommand: "npm install -g tokscale",
                technicalDetails: nil
            )
        case let .timedOut(tool, seconds, stderr):
            let redactedTool = ZMeterLogger.redact(tool)
            let header = "\(redactedTool) timed out after \(seconds)s"
            let redactedStderr = ZMeterLogger.redact(stderr)
            let trimmedStderr = redactedStderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let details = trimmedStderr.isEmpty ? header : "\(header)\n\(redactedStderr)"
            return ScanError(
                kind: .timedOut(tool: tool, seconds: seconds),
                title: L("Usage scan timed out", chinese: chinese),
                summary: ZMeterLogger.redact(String(
                    format: L("%@ did not finish within %d seconds.", chinese: chinese),
                    redactedTool,
                    Int32(seconds)
                )),
                remediationCommand: nil,
                technicalDetails: details
            )
        case let .executionFailed(exitCode, message):
            let header = "tokscale exited with code \(exitCode)"
            let redactedMessage = ZMeterLogger.redact(message)
            let trimmed = redactedMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            let details = trimmed.isEmpty ? header : "\(header)\n\(redactedMessage)"
            return ScanError(
                kind: .executionFailed(exitCode: exitCode),
                title: L("Usage scan failed", chinese: chinese),
                summary: L("ZMeter could not read local agent sessions from tokscale.", chinese: chinese),
                remediationCommand: nil,
                technicalDetails: details
            )
        case .invalidOutput:
            return ScanError(
                kind: .invalidOutput,
                title: L("Unexpected scan output", chinese: chinese),
                summary: L("tokscale returned data that ZMeter could not parse.", chinese: chinese),
                remediationCommand: nil,
                technicalDetails: L("tokscale returned unexpected output", chinese: chinese)
            )
        case let .outputLimitExceeded(tool, limitBytes):
            return outputLimitExceededError(tool: tool, limitBytes: limitBytes, chinese: chinese)
        }
    }

    private static func outputLimitExceededError(
        tool: String,
        limitBytes: Int,
        chinese: Bool
    ) -> ScanError {
        let limitText = TokscaleError.formatByteLimit(limitBytes)
        return ScanError(
            kind: .invalidOutput,
            title: L("Unexpected scan output", chinese: chinese),
            summary: String(
                format: L("%@ output exceeded the %@ safety limit.", chinese: chinese),
                tool,
                limitText
            ),
            remediationCommand: nil,
            technicalDetails: "\(tool) output exceeded \(limitText) limit"
        )
    }
}

public enum QuotaSource: Codable, Equatable, Hashable, Sendable {
    case tokscale
    case omp
    case agy
    case amp
    case localExtension(id: String)
    case directAPI(provider: String)
    case webSession(provider: String)
    case localIDE(provider: String)

    public var rawValue: String {
        switch self {
        case .tokscale: "tokscale"
        case .omp: "omp"
        case .agy: "agy"
        case .amp: "amp"
        case let .localExtension(id): "extension:\(id)"
        case let .directAPI(provider): "direct_api:\(provider)"
        case let .webSession(provider): "web_session:\(provider)"
        case let .localIDE(provider): "local_ide:\(provider)"
        }
    }

    public var displayName: String {
        displayName(chinese: prefersChinese)
    }

    public func displayName(chinese: Bool) -> String {
        switch self {
        case .tokscale:
            return L("Quota CLI", chinese: chinese)
        case .omp:
            return L("OAuth Quota", chinese: chinese)
        case .agy:
            return L("Antigravity", chinese: chinese)
        case .amp:
            return "Amp"
        case let .localExtension(id):
            return id
        case let .directAPI(provider):
            let name = ProviderCatalog.entry(for: provider)?.displayName(chinese: chinese)
                ?? QuotaParser.displayName(forProvider: provider)
            return "\(name) API"
        case let .webSession(provider):
            let name = ProviderCatalog.entry(for: provider)?.displayName(chinese: chinese)
                ?? QuotaParser.displayName(forProvider: provider)
            return "\(name) \(L("Web Session", chinese: chinese))"
        case let .localIDE(provider):
            let name = ProviderCatalog.entry(for: provider)?.displayName(chinese: chinese)
                ?? QuotaParser.displayName(forProvider: provider)
            return "\(name) \(L("Local IDE", chinese: chinese))"
        }
    }

    public var reauthCommand: String? {
        switch self {
        case .omp: "omp login"
        case .agy: "agy login"
        case .amp: "amp login"
        case .tokscale: "tokscale login"
        case .localExtension, .directAPI, .webSession, .localIDE: nil
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "tokscale":
            self = .tokscale
        case "omp":
            self = .omp
        case "agy":
            self = .agy
        case "amp":
            self = .amp
        default:
            if raw.hasPrefix("extension:") {
                self = .localExtension(id: String(raw.dropFirst("extension:".count)))
            } else if raw.hasPrefix("direct_api:") {
                self = .directAPI(provider: String(raw.dropFirst("direct_api:".count)))
            } else if raw.hasPrefix("web_session:") {
                self = .webSession(provider: String(raw.dropFirst("web_session:".count)))
            } else if raw.hasPrefix("local_ide:") {
                self = .localIDE(provider: String(raw.dropFirst("local_ide:".count)))
            } else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unknown QuotaSource '\(raw)'"
                )
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum QuotaErrorCategory: String, Codable, Equatable, Sendable {
    case binaryNotFound = "binary_not_found"
    case authExpired = "auth_expired"
    case rateLimited = "rate_limited"
    case timeout
    case executionFailed = "execution_failed"
    case invalidOutput = "invalid_output"
    case unknown

    public func shortLabel(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .binaryNotFound:
            L("CLI not found", chinese: chinese)
        case .authExpired:
            L("expired credentials", chinese: chinese)
        case .rateLimited:
            L("rate limited", chinese: chinese)
        case .timeout:
            L("timed out", chinese: chinese)
        case .executionFailed:
            L("command failed", chinese: chinese)
        case .invalidOutput:
            L("invalid output", chinese: chinese)
        case .unknown:
            L("fetch error", chinese: chinese)
        }
    }

    public static func categorize(_ error: Error) -> (category: QuotaErrorCategory, exitCode: Int32?, message: String) {
        if let tokError = error as? TokscaleError {
            switch tokError {
            case .binaryNotFound:
                return (.binaryNotFound, nil, tokError.localizedDescription)
            case .invalidOutput:
                return (.invalidOutput, nil, tokError.localizedDescription)
            case .outputLimitExceeded:
                return (.invalidOutput, nil, tokError.localizedDescription)
            case let .timedOut(_, _, stderr):
                let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleaned = ZMeterLogger.redact(detail.isEmpty ? tokError.localizedDescription : detail)
                return (.timeout, nil, cleaned)
            case let .executionFailed(code, rawMessage):
                let cleaned = ZMeterLogger.redact(rawMessage.trimmingCharacters(in: .whitespacesAndNewlines))
                let lower = cleaned.lowercased()
                if code == -1 || lower.contains("timed out") || lower.contains("timeout") {
                    return (.timeout, code, cleaned)
                }
                let isAuth = code == 401
                    || code == 403
                    || lower.contains("401")
                    || lower.contains("403")
                    || lower.contains("unauthorized")
                    || lower.contains("forbidden")
                    || lower.contains("expired")
                    || lower.contains("invalid api key")
                    || lower.contains("invalid_api_key")
                    || lower.contains("credentials")
                    || lower.contains("not logged in")
                if isAuth {
                    return (.authExpired, code, cleaned)
                }
                return (.executionFailed, code, cleaned)
            }
        }
        if let directInfo = DirectAPIBalancePoller.categorizeError(error) {
            return (directInfo.category, directInfo.exitCode, directInfo.message)
        }
        return (.unknown, nil, ZMeterLogger.redact(error.localizedDescription))
    }
}

public struct SourceHealth: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case healthy
        case failed
        case notInstalled = "not_installed"
    }

    public var id: String { source.rawValue }
    public let source: QuotaSource
    public let status: Status
    public let timestamp: Date
    public let errorCategory: QuotaErrorCategory?
    public let exitCode: Int32?
    public let message: String?

    public static func healthy(source: QuotaSource, at date: Date = Date()) -> SourceHealth {
        SourceHealth(
            source: source,
            status: .healthy,
            timestamp: date,
            errorCategory: nil,
            exitCode: nil,
            message: nil
        )
    }

    public static func notInstalled(source: QuotaSource, at date: Date = Date()) -> SourceHealth {
        SourceHealth(
            source: source,
            status: .notInstalled,
            timestamp: date,
            errorCategory: nil,
            exitCode: nil,
            message: nil
        )
    }

    public static func failed(source: QuotaSource, error: Error, at date: Date = Date()) -> SourceHealth {
        let info = QuotaErrorCategory.categorize(error)
        let trimmed = info.message.isEmpty ? nil : String(info.message.prefix(200))
        return SourceHealth(
            source: source,
            status: .failed,
            timestamp: date,
            errorCategory: info.category,
            exitCode: info.exitCode,
            message: trimmed
        )
    }

    public func summaryText(chinese: Bool = prefersChinese) -> String {
        let sourceName = source.displayName(chinese: chinese)
        guard status == .failed else {
            return "\(sourceName): \(status.rawValue)"
        }
        if case .directAPI = source {
            let reason = DirectAPIBalancePoller.localizedSourceFailureReason(
                errorCategory: errorCategory, exitCode: exitCode, message: message, chinese: chinese
            )
            return chinese ? "\(sourceName)：\(reason)" : "\(sourceName): \(reason)"
        }
        let reason = (errorCategory ?? .unknown).shortLabel(chinese: chinese)
        let detail = (exitCode.flatMap { $0 > 0 ? $0 : nil }).map {
            (chinese ? "退出码 \($0)" : "exit \($0)") + " · \(reason)"
        } ?? reason
        return chinese ? "\(sourceName) 获取失败（\(detail)）" : "\(sourceName) failed (\(detail))"
    }
}

public struct QuotaHealthState: Equatable, Sendable {
    public var sources: [SourceHealth] = []
    public var isStale: Bool = false
    public var isDismissed: Bool = false

    public init(
        sources: [SourceHealth] = [],
        isStale: Bool = false,
        isDismissed: Bool = false
    ) {
        self.sources = sources
        self.isStale = isStale
        self.isDismissed = isDismissed
    }

    public var failedSources: [SourceHealth] {
        sources.filter { $0.status == .failed }
    }

    public var authExpiredSources: [SourceHealth] {
        failedSources.filter { $0.errorCategory == .authExpired }
    }

    public var hasFailure: Bool {
        !failedSources.isEmpty
    }

    public var isDegraded: Bool {
        isStale || hasFailure
    }

    public func failureSummary(chinese: Bool = prefersChinese) -> String {
        let parts = failedSources.map { $0.summaryText(chinese: chinese) }
        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        return L("Quota data may be outdated", chinese: chinese)
    }

    public static func staleAgeLabel(since date: Date?, now: Date = Date(), chinese: Bool = prefersChinese) -> String? {
        guard let date else { return nil }
        let rawElapsed = floor(now.timeIntervalSince(date))
        guard let elapsed = SafeNumerics.safeSaturatingRoundedInt(rawElapsed) else { return nil }
        let minutes = elapsed / 60
        if minutes < 1 {
            return chinese ? "刚刚" : "just now"
        }
        if minutes < 60 {
            return chinese ? "\(minutes) 分钟前" : "\(minutes)m ago"
        }
        let hours = minutes / 60
        if hours < 24 {
            return chinese ? "\(hours) 小时前" : "\(hours)h ago"
        }
        let days = hours / 24
        return chinese ? "\(days) 天前" : "\(days)d ago"
    }
}

public struct QuotaFetchFailure: Error, LocalizedError {
    public let underlying: Error
    public let sourceHealth: [SourceHealth]

    public var errorDescription: String? {
        underlying.localizedDescription
    }
}

public struct QuotaFetchResult: Equatable, Sendable {
    public let quotas: [ProviderQuota]
    /// Display names for OAuth accounts detected by `omp` with no live quota data (no PII).
    public let unavailableProviders: [String]
    /// Per-source health entries (`tokscale`, `omp`, `agy`) recorded on this refresh cycle.
    public let sourceHealth: [SourceHealth]

    public init(
        quotas: [ProviderQuota],
        unavailableProviders: [String],
        sourceHealth: [SourceHealth] = []
    ) {
        self.quotas = quotas
        self.unavailableProviders = unavailableProviders
        self.sourceHealth = sourceHealth
    }
}

/// Where the active provider credential was resolved from.
public enum APIKeySource: String, Codable, Equatable, Sendable {
    case keychain
    case sessionKey
    case oauthToken
    case environment
    case localConfig
    case none

    public var isWebSessionBacked: Bool {
        self == .sessionKey || self == .oauthToken
    }

    public func displayLabel(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .keychain:
            L("Keychain", chinese: chinese)
        case .sessionKey:
            L("Session Key", chinese: chinese)
        case .oauthToken:
            L("Browser OAuth", chinese: chinese)
        case .environment:
            L("Environment", chinese: chinese)
        case .localConfig:
            L("Local Config", chinese: chinese)
        case .none:
            L("Not configured", chinese: chinese)
        }
    }
}

/// Resolved Z.ai / Zhipu GLM API key state derived from a single lookup.
public struct APIKeyState: Equatable, Sendable {
    public let source: APIKeySource
    public let hasKeychainKey: Bool

    public init(source: APIKeySource, hasKeychainKey: Bool) {
        self.source = source
        self.hasKeychainKey = hasKeychainKey
    }

    public init(source: APIKeySource) {
        self.source = source
        hasKeychainKey = source == .keychain
    }
}

/// Snapshot of local CLI and credential prerequisites needed by ZMeter.
public struct PrerequisiteStatus: Equatable {
    public let tokscalePath: String?
    public let hasNpx: Bool
    public let ompPath: String?
    public let apiKeySource: APIKeySource
    public let hasKeychainAPIKey: Bool

    public init(
        tokscalePath: String?,
        hasNpx: Bool,
        ompPath: String?,
        apiKeySource: APIKeySource,
        hasKeychainAPIKey: Bool? = nil
    ) {
        self.tokscalePath = tokscalePath
        self.hasNpx = hasNpx
        self.ompPath = ompPath
        self.apiKeySource = apiKeySource
        self.hasKeychainAPIKey = hasKeychainAPIKey ?? (apiKeySource == .keychain)
    }

    public var apiKeyState: APIKeyState {
        APIKeyState(source: apiKeySource, hasKeychainKey: hasKeychainAPIKey)
    }

    public var hasTokscale: Bool { tokscalePath != nil }
    public var hasTokscaleOrNpx: Bool { hasTokscale || hasNpx }
    public var needsTokscaleSetup: Bool { !hasTokscaleOrNpx }
}

/// Runs the tokscale CLI (and optionally `omp usage` / `agy usage`) and converts JSON into app models.
/// GUI apps get a minimal PATH, so binaries are resolved via common install
/// locations first and otherwise through a login shell, then cached in UserDefaults.
public final class TokscaleService {
    public static let defaultsKey = CLITool.tokscale.defaultsKey
    public static let defaultMaxStdoutBytes = 16 * 1024 * 1024
    public static let defaultMaxStderrBytes = 64 * 1024
    public static let defaultKillGracePeriod: TimeInterval = 1
    static let stderrTruncationMarker = "\n...[stderr truncated]"

    public enum CLITool: Hashable {
        case tokscale
        case omp
        case agy
        case amp

        public var command: String {
            switch self {
            case .tokscale: "tokscale"
            case .omp: "omp"
            case .agy: "agy"
            case .amp: "amp"
            }
        }

        public var defaultsKey: String {
            switch self {
            case .tokscale: "tokscalePath"
            case .omp: "ompPath"
            case .agy: "agyPath"
            case .amp: "ampPath"
            }
        }

        var quotaArguments: [String] {
            switch self {
            case .amp: ["usage"]
            case .tokscale, .omp, .agy: ["usage", "--json"]
            }
        }
    }

    private let graphQueue = DispatchQueue(label: "zmeter.tokscale.graph", qos: .utility)
    let quotaQueue = DispatchQueue(label: "zmeter.tokscale.quota", qos: .utility)
    private let hourlyQueue = DispatchQueue(label: "zmeter.tokscale.hourly", qos: .utility)
    let hourlyWorkerQueue = DispatchQueue(
        label: "zmeter.tokscale.hourly.workers",
        qos: .utility,
        attributes: .concurrent
    )
    let quotaWorkerQueue = DispatchQueue(
        label: "zmeter.tokscale.quota.workers",
        qos: .utility,
        attributes: .concurrent
    )
    private let prerequisiteQueue = DispatchQueue(label: "zmeter.tokscale.prereq", qos: .utility)
    let credentialQueue = DispatchQueue(label: "zmeter.tokscale.credentials", qos: .utility)
    private let extensionQueue = DispatchQueue(label: "zmeter.tokscale.extensions", qos: .utility)
    let hourlyBreakdownCache = HourlyBreakdownCache()
    let profileBackendCache = ProfileBackendCache()
    let pathLock = NSLock()
    let keychain: APIKeyStoring
    let localConfigURL: URL
    let cursorStateDBURL: URL?
    let kiroDatabaseURL: URL?
    let ampSecretsURL: URL?
    let windsurfStateDBURL: URL?
    let jetBrainsConfigRoots: [URL]?
    let jetBrainsLogRoots: [URL]?
    let ghAuthTokenProvider: (() -> String?)?
    let userDefaults: UserDefaults
    public let backoffStore: QuotaBackoffStore
    private let negativeCacheTTL: TimeInterval
    let now: () -> Date
    private let tokscaleCandidatePaths: [String]
    private let ompCandidatePaths: [String]
    private let agyCandidatePaths: [String]
    private let ampCandidatePaths: [String]
    let environmentProvider: () -> [String: String]
    let shellWhichProvider: (String) -> String?
    let isExecutableFile: (String) -> Bool
    private let commandRunner: (([String], [String: String], TimeInterval, String) throws -> Data)?
    let connectionProbeRunner: (@Sendable (URLRequest) throws -> Int)?
    let directAPIResponseRunner: DirectAPIHTTPTransport.ResponseRunner?
    let directAPIAsyncResponseRunner: DirectAPIHTTPTransport.AsyncResponseRunner?
    private let maxStdoutBytes: Int
    private let maxStderrBytes: Int
    private let killGracePeriod: TimeInterval
    private final class InFlightLookup {
        let group = DispatchGroup()
        let generation: UInt64
        var result: String?

        init(generation: UInt64) {
            self.generation = generation
        }
    }

    private enum LookupPlan {
        case cached(String)
        case negativelyCached
        case join(InFlightLookup)
        case own(InFlightLookup)
    }

    let extensionHost: LocalExtensionHost
    var cachedBinaries: [CLITool: String] = [:]
    private var negativeLookupTimestamps: [CLITool: Date] = [:]
    private var inFlightLookups: [CLITool: InFlightLookup] = [:]
    private var lookupGenerations: [CLITool: UInt64] = [:]

    public var extensionsDirectoryURL: URL {
        extensionHost.extensionsDirectoryURL
    }

    public init(
        keychain: APIKeyStoring = KeychainStore.shared,
        localConfigURL: URL? = nil,
        cursorStateDBURL: URL? = nil,
        kiroDatabaseURL: URL? = nil,
        ampSecretsURL: URL? = nil,
        windsurfStateDBURL: URL? = nil,
        jetBrainsConfigRoots: [URL]? = nil,
        jetBrainsLogRoots: [URL]? = nil,
        ghAuthTokenProvider: (() -> String?)? = nil,
        extensionsDirectoryURL: URL? = nil,
        userDefaults: UserDefaults = .standard,
        backoffStore: QuotaBackoffStore? = nil,
        negativeCacheTTL: TimeInterval = 900,
        now: @escaping () -> Date = Date.init,
        tokscaleCandidatePaths: [String]? = nil,
        ompCandidatePaths: [String]? = nil,
        agyCandidatePaths: [String]? = nil,
        ampCandidatePaths: [String]? = nil,
        environmentProvider: (() -> [String: String])? = nil,
        shellWhichProvider: ((String) -> String?)? = nil,
        isExecutableFile: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        commandRunner: (([String], [String: String], TimeInterval, String) throws -> Data)? = nil,
        connectionProbeRunner: (@Sendable (URLRequest) throws -> Int)? = nil,
        directAPIResponseRunner: DirectAPIHTTPTransport.ResponseRunner? = nil,
        directAPIAsyncResponseRunner: DirectAPIHTTPTransport.AsyncResponseRunner? = nil,
        maxStdoutBytes: Int = TokscaleService.defaultMaxStdoutBytes,
        maxStderrBytes: Int = TokscaleService.defaultMaxStderrBytes,
        killGracePeriod: TimeInterval = TokscaleService.defaultKillGracePeriod
    ) {
        let rawHome = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let home = rawHome.count > 1 && rawHome.hasSuffix("/") ? String(rawHome.dropLast()) : rawHome
        self.keychain = keychain
        self.localConfigURL = localConfigURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".zcode/cli/config.json")
        let useProductionLocalFallbacks = localConfigURL == nil && shellWhichProvider == nil && commandRunner == nil
            && tokscaleCandidatePaths == nil && ompCandidatePaths == nil && agyCandidatePaths == nil
            && ampCandidatePaths == nil && ampSecretsURL == nil
            && directAPIResponseRunner == nil && connectionProbeRunner == nil && userDefaults === UserDefaults.standard
        self.cursorStateDBURL = cursorStateDBURL
            ?? (useProductionLocalFallbacks ? CursorLocalTokenReader.defaultStateDBURL : nil)
        self.kiroDatabaseURL = kiroDatabaseURL
            ?? (useProductionLocalFallbacks ? KiroLocalTokenReader.defaultDatabaseURL : nil)
        self.ampSecretsURL = ampSecretsURL
            ?? (useProductionLocalFallbacks ? AmpLocalSecretsReader.defaultSecretsURL : nil)
        self.windsurfStateDBURL = windsurfStateDBURL
            ?? (useProductionLocalFallbacks ? WindsurfLocalQuotaReader.defaultStateDBURL : nil)
        self.jetBrainsConfigRoots = jetBrainsConfigRoots
            ?? (useProductionLocalFallbacks ? JetBrainsAIQuotaReader.defaultConfigRoots : nil)
        self.jetBrainsLogRoots = jetBrainsLogRoots
            ?? (useProductionLocalFallbacks ? JetBrainsAIQuotaReader.defaultLogRoots : nil)
        self.ghAuthTokenProvider = ghAuthTokenProvider
            ?? (useProductionLocalFallbacks ? { ProviderCredentialRegistry.readGitHubCLIToken() } : nil)
        self.userDefaults = userDefaults
        self.backoffStore = backoffStore ?? QuotaBackoffStore(defaults: userDefaults)
        self.negativeCacheTTL = negativeCacheTTL
        self.now = now
        self.tokscaleCandidatePaths = tokscaleCandidatePaths ?? Self.defaultTokscalePaths(home: home)
        self.ompCandidatePaths = ompCandidatePaths ?? Self.defaultOmpPaths(home: home)
        self.agyCandidatePaths = agyCandidatePaths ?? Self.defaultAgyPaths(home: home)
        self.ampCandidatePaths = ampCandidatePaths ?? Self.defaultAmpPaths(home: home)
        self.environmentProvider = environmentProvider
            ?? (useProductionLocalFallbacks ? { ProcessInfo.processInfo.environment } : { [:] })
        self.shellWhichProvider = shellWhichProvider ?? Self.shellWhich
        self.isExecutableFile = isExecutableFile
        self.commandRunner = commandRunner
        self.connectionProbeRunner = connectionProbeRunner
        self.directAPIResponseRunner = directAPIResponseRunner
        self.directAPIAsyncResponseRunner = directAPIAsyncResponseRunner
        self.maxStdoutBytes = maxStdoutBytes
        self.maxStderrBytes = maxStderrBytes
        self.killGracePeriod = killGracePeriod
        extensionHost = LocalExtensionHost(
            extensionsDirectoryURL: extensionsDirectoryURL,
            userDefaults: userDefaults,
            isExecutableFile: isExecutableFile
        )
    }

    private let hourKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:00"
        return formatter
    }()

    public func fetchGraph(completion: @escaping (Result<GraphJSON, Error>) -> Void) {
        graphQueue.async { [self] in
            do {
                let output = try run(["graph", "--no-spinner"])
                let trimmed = trimmingLeadingNoise(output)
                guard let json = try? JSONDecoder().decode(GraphJSON.self, from: trimmed) else {
                    throw TokscaleError.invalidOutput
                }
                completion(.success(json))
            } catch {
                completion(.failure(error))
            }
        }
    }

    static func quotaExtraEnvironment(for apiKey: String?) -> [String: String] {
        guard let apiKey else { return [:] }
        return ["GLM_API_KEY": apiKey, "ZAI_API_KEY": apiKey]
    }

    func runTokscaleQuota(extraEnvironment: [String: String]) -> Result<[ProviderQuota], Error> {
        do {
            let output = try run(["usage", "--json"], extraEnvironment: extraEnvironment, timeout: 15)
            let trimmed = trimmingLeadingNoise(output)
            guard let entries = try? JSONDecoder().decode([UsageEntry].self, from: trimmed) else {
                throw TokscaleError.invalidOutput
            }
            return .success(QuotaParser.buildAll(from: entries))
        } catch {
            return .failure(error)
        }
    }

    func runOptionalCLIQuota<T>(
        tool: CLITool,
        parse: (Data) throws -> T
    ) -> Result<T, TokscaleError>? {
        guard let binary = resolveBinary(for: tool) else { return nil }
        return fetchCLIQuota(tool: tool, binary: binary, parse: parse)
    }

    public static func assembleQuotaResult(
        tokscaleResult: Result<[ProviderQuota], Error>,
        ompResult: Result<OmpUsageParser.ParsedResult, TokscaleError>?,
        agyResult: Result<ProviderQuota?, TokscaleError>?,
        ampResult: Result<ProviderQuota?, TokscaleError>? = nil,
        extensionResults: [(id: String, result: Result<[ProviderQuota], Error>)] = [],
        directAPIResults: [(provider: String, result: Result<[ProviderQuota], Error>)] = [],
        webSessionResults: [(provider: String, result: Result<[ProviderQuota], Error>)] = [],
        localIDEResults: [(provider: String, result: Result<[ProviderQuota], Error>)] = [],
        at now: Date = Date(),
        logger: ZMeterLogger = .shared
    ) -> Result<QuotaFetchResult, Error> {
        var sourceHealth: [SourceHealth] = []
        let (tokQuotas, tokError) = collectTokscaleResult(tokscaleResult, at: now, into: &sourceHealth, logger: logger)
        let (ompQuotas, ompUnavailable) = collectOmpResult(ompResult, at: now, into: &sourceHealth, logger: logger)
        let agyQuotas = collectAgyResult(agyResult, at: now, into: &sourceHealth, logger: logger)
        let ampQuotas = collectAmpResult(ampResult, at: now, into: &sourceHealth, logger: logger)
        let batchContext = (now: now, logger: logger)
        let extensionQuotas = collectBatchResults(
            extensionResults, into: &sourceHealth, context: batchContext,
            source: { .localExtension(id: $0.id) }, result: { $0.result }
        )
        let directAPIQuotas = collectBatchResults(
            directAPIResults, into: &sourceHealth, context: batchContext,
            source: { .directAPI(provider: $0.provider) }, result: { $0.result }
        )
        let webSessionQuotas = collectBatchResults(
            webSessionResults, into: &sourceHealth, context: batchContext,
            source: { .webSession(provider: $0.provider) }, result: { $0.result }
        )
        let localIDEQuotas = collectBatchResults(
            localIDEResults, into: &sourceHealth, context: batchContext,
            source: { .localIDE(provider: $0.provider) }, result: { $0.result }
        )

        if let tokError {
            let hasFallback = !ompQuotas.isEmpty || !agyQuotas.isEmpty || !ampQuotas.isEmpty
                || !extensionQuotas.isEmpty || !directAPIQuotas.isEmpty
                || !webSessionQuotas.isEmpty || !localIDEQuotas.isEmpty || !ompUnavailable.isEmpty
            if hasFallback {
                return .success(buildMergedQuotaResult(
                    tokscale: [], omp: ompQuotas, agy: agyQuotas, amp: ampQuotas, extensions: extensionQuotas,
                    directAPI: directAPIQuotas, webSession: webSessionQuotas, localIDE: localIDEQuotas,
                    ompUnavailable: ompUnavailable, sourceHealth: sourceHealth
                ))
            }
            if (tokError as? TokscaleError) == .binaryNotFound,
               !sourceHealth.contains(where: { $0.source != .tokscale && $0.status == .failed })
            {
                return .failure(tokError)
            }
            return .failure(QuotaFetchFailure(underlying: tokError, sourceHealth: sourceHealth))
        }

        return .success(buildMergedQuotaResult(
            tokscale: tokQuotas, omp: ompQuotas, agy: agyQuotas, amp: ampQuotas, extensions: extensionQuotas,
            directAPI: directAPIQuotas, webSession: webSessionQuotas, localIDE: localIDEQuotas,
            ompUnavailable: ompUnavailable, sourceHealth: sourceHealth
        ))
    }

    private static func collectTokscaleResult(
        _ result: Result<[ProviderQuota], Error>,
        at now: Date,
        into sourceHealth: inout [SourceHealth],
        logger: ZMeterLogger
    ) -> ([ProviderQuota], Error?) {
        switch result {
        case let .success(quotas):
            sourceHealth.append(.healthy(source: .tokscale, at: now))
            return (quotas, nil)
        case let .failure(error):
            recordQuotaSourceFailure(source: .tokscale, error: error, at: now, into: &sourceHealth, logger: logger)
            return ([], error)
        }
    }

    private static func collectOmpResult(
        _ result: Result<OmpUsageParser.ParsedResult, TokscaleError>?,
        at now: Date,
        into sourceHealth: inout [SourceHealth],
        logger: ZMeterLogger
    ) -> ([ProviderQuota], [String]) {
        switch result {
        case let .some(.success(parsed)):
            sourceHealth.append(.healthy(source: .omp, at: now))
            return (parsed.quotas, parsed.unavailableProviders)
        case let .some(.failure(error)):
            recordQuotaSourceFailure(source: .omp, error: error, at: now, into: &sourceHealth, logger: logger)
            return ([], [])
        case .none:
            sourceHealth.append(.notInstalled(source: .omp, at: now))
            return ([], [])
        }
    }

    private static func collectAgyResult(
        _ result: Result<ProviderQuota?, TokscaleError>?,
        at now: Date,
        into sourceHealth: inout [SourceHealth],
        logger: ZMeterLogger
    ) -> [ProviderQuota] {
        switch result {
        case let .some(.success(quota)):
            sourceHealth.append(.healthy(source: .agy, at: now))
            return quota.map { [$0] } ?? []
        case let .some(.failure(error)):
            recordQuotaSourceFailure(source: .agy, error: error, at: now, into: &sourceHealth, logger: logger)
            return []
        case .none:
            sourceHealth.append(.notInstalled(source: .agy, at: now))
            return []
        }
    }

    private static func collectAmpResult(
        _ result: Result<ProviderQuota?, TokscaleError>?,
        at now: Date,
        into sourceHealth: inout [SourceHealth],
        logger: ZMeterLogger
    ) -> [ProviderQuota] {
        switch result {
        case let .some(.success(quota)):
            sourceHealth.append(.healthy(source: .amp, at: now))
            return quota.map { [$0] } ?? []
        case let .some(.failure(error)):
            recordQuotaSourceFailure(source: .amp, error: error, at: now, into: &sourceHealth, logger: logger)
            return []
        case .none:
            sourceHealth.append(.notInstalled(source: .amp, at: now))
            return []
        }
    }

    private static func collectBatchResults<Item>(
        _ results: [Item],
        into sourceHealth: inout [SourceHealth],
        context: (now: Date, logger: ZMeterLogger),
        source: (Item) -> QuotaSource,
        result: (Item) -> Result<[ProviderQuota], Error>
    ) -> [ProviderQuota] {
        var collected: [ProviderQuota] = []
        for item in results {
            let itemSource = source(item)
            switch result(item) {
            case let .success(quotas):
                collected.append(contentsOf: quotas)
                sourceHealth.append(.healthy(source: itemSource, at: context.now))
            case let .failure(error):
                recordQuotaSourceFailure(
                    source: itemSource,
                    error: error,
                    at: context.now,
                    into: &sourceHealth,
                    logger: context.logger
                )
            }
        }
        return collected
    }

    private static func recordQuotaSourceFailure(
        source: QuotaSource,
        error: Error,
        at now: Date,
        into sourceHealth: inout [SourceHealth],
        logger: ZMeterLogger
    ) {
        let health = SourceHealth.failed(source: source, error: error, at: now)
        sourceHealth.append(health)
        logger.error(
            health.summaryText(chinese: false),
            category: "quota",
            stage: source.rawValue,
            code: health.exitCode,
            metadata: [
                "source": source.rawValue,
                "category": health.errorCategory?.rawValue ?? QuotaErrorCategory.unknown.rawValue,
                "detail": health.message ?? ""
            ]
        )
    }

    private static func buildMergedQuotaResult(
        tokscale: [ProviderQuota],
        omp: [ProviderQuota],
        agy: [ProviderQuota],
        amp: [ProviderQuota] = [],
        extensions: [ProviderQuota] = [],
        directAPI: [ProviderQuota] = [],
        webSession: [ProviderQuota] = [],
        localIDE: [ProviderQuota] = [],
        ompUnavailable: [String],
        sourceHealth: [SourceHealth]
    ) -> QuotaFetchResult {
        let merged = QuotaParser.merge(
            tokscale: tokscale,
            omp: omp,
            agy: agy,
            amp: amp,
            extensions: extensions,
            directAPI: directAPI,
            webSession: webSession,
            localIDE: localIDE
        )
        let liveKeys = Set(merged.map(\.canonicalKey))
        let unavailable = ompUnavailable.filter { !liveKeys.contains(QuotaParser.canonicalKey(for: $0)) }
        return QuotaFetchResult(quotas: merged, unavailableProviders: unavailable, sourceHealth: sourceHealth)
    }

    func executeExtension(_ discovered: DiscoveredExtension) -> Result<[ProviderQuota], Error> {
        guard discovered.isEnabled else {
            return .failure(TokscaleError.executionFailed(exitCode: -1, message: "Extension is disabled"))
        }
        if let validationError = discovered.validationError {
            return .failure(TokscaleError.executionFailed(exitCode: -1, message: ZMeterLogger.redact(validationError)))
        }
        guard discovered.isValid, let manifest = discovered.manifest, let execPath = discovered.executablePath else {
            return .failure(TokscaleError.executionFailed(exitCode: -1, message: "Invalid extension manifest"))
        }
        let resolvedEnv = LocalExtensionHost.resolvedEnvironment(
            for: discovered,
            keychain: keychain.nonInteractive,
            environment: environmentProvider()
        )
        if !resolvedEnv.missingRequiredSecrets.isEmpty {
            let missing = resolvedEnv.missingRequiredSecrets.joined(separator: ", ")
            return .failure(TokscaleError.executionFailed(
                exitCode: 401,
                message: "Missing required secret(s): \(missing)"
            ))
        }
        let timeout = min(manifest.effectiveTimeoutSeconds, LocalExtensionHost.maxTimeoutSeconds)
        do {
            let output = try runCommand(
                argv: [execPath] + discovered.arguments,
                extraEnvironment: resolvedEnv.environment,
                timeout: timeout,
                toolLabel: manifest.id,
                inheritParentEnvironment: false
            )
            let quotas = try LocalExtensionHost.parseQuotaOutput(output)
            return .success(quotas)
        } catch let tokError as TokscaleError {
            return .failure(tokError)
        } catch {
            return .failure(TokscaleError.executionFailed(
                exitCode: -1,
                message: ZMeterLogger.redact(error.localizedDescription)
            ))
        }
    }

    private func runCLIQuotaCommand(
        tool: CLITool,
        binary: String,
        extraEnvironment: [String: String] = [:]
    ) throws -> Data {
        try runCommand(
            argv: [binary] + tool.quotaArguments,
            extraEnvironment: extraEnvironment,
            timeout: 12,
            toolLabel: tool.command
        )
    }

    private func parseCLIQuotaOutput<T>(
        _ output: Data,
        tool: CLITool,
        parse: (Data) throws -> T
    ) -> Result<T, TokscaleError> {
        let payload = tool == .amp ? output : trimmingLeadingNoise(output)
        do {
            return try .success(parse(payload))
        } catch {
            return .failure(.invalidOutput)
        }
    }

    func fetchCLIQuota<T>(
        tool: CLITool,
        binary: String,
        extraEnvironment: [String: String] = [:],
        parse: (Data) throws -> T
    ) -> Result<T, TokscaleError> {
        let output: Data
        do {
            output = try runCLIQuotaCommand(tool: tool, binary: binary, extraEnvironment: extraEnvironment)
        } catch let error as TokscaleError {
            return .failure(error)
        } catch let initialError {
            if let retryBinary = refreshBinaryAfterFailure(for: tool) {
                do {
                    let retryOutput = try runCLIQuotaCommand(
                        tool: tool,
                        binary: retryBinary,
                        extraEnvironment: extraEnvironment
                    )
                    return parseCLIQuotaOutput(retryOutput, tool: tool, parse: parse)
                } catch let retryError {
                    return .failure(Self.asTokscaleError(retryError))
                }
            }
            return .failure(Self.asTokscaleError(initialError))
        }
        return parseCLIQuotaOutput(output, tool: tool, parse: parse)
    }

    private static func asTokscaleError(_ error: Error) -> TokscaleError {
        if let tokError = error as? TokscaleError {
            return tokError
        }
        return .executionFailed(exitCode: -1, message: error.localizedDescription)
    }

    public static let maxPerClientHourlyQueries = 16
    private static let maxClientFilterLength = 64
    static let maxHourlyConcurrency = 3
    public static let maxProfileQuotaConcurrency = 3

    /// Accepts only non-empty ASCII identifiers matching `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`
    /// so CLI flags (leading `-`), whitespace, control characters, and oversized strings are rejected.
    public static func isValidClientFilter(_ value: String) -> Bool {
        let bytes = value.utf8
        guard !bytes.isEmpty, bytes.count <= maxClientFilterLength, let first = bytes.first,
              isASCIIAlphanumeric(first) else { return false }
        return bytes.dropFirst().allSatisfy { isAllowedClientFilterByte($0) }
    }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (0x30 ... 0x39).contains(byte)
            || (0x41 ... 0x5A).contains(byte)
            || (0x61 ... 0x7A).contains(byte)
    }

    private static func isAllowedClientFilterByte(_ byte: UInt8) -> Bool {
        isASCIIAlphanumeric(byte) || byte == 0x2D || byte == 0x2E || byte == 0x5F
    }

    static func sanitizeClientFilters(
        _ clients: [String],
        maxCount: Int = maxPerClientHourlyQueries
    ) -> [String] {
        guard maxCount > 0 else { return [] }
        var accepted: [String] = []
        var seen: Set<String> = []
        var rejectedCount = 0
        var firstRejected: String?
        var truncated = false

        for client in clients {
            guard isValidClientFilter(client) else {
                rejectedCount += 1
                if firstRejected == nil {
                    firstRejected = String(client.prefix(maxClientFilterLength))
                }
                continue
            }
            guard seen.insert(client).inserted else { continue }
            if accepted.count == maxCount {
                truncated = true
                break
            }
            accepted.append(client)
        }

        if rejectedCount > 0 {
            ZMeterLogger.shared.warning(
                "Skipped \(rejectedCount) invalid hourly client filter(s)",
                category: "hourly",
                stage: "validate",
                metadata: firstRejected.map { ["sample": $0] }
            )
        }
        if truncated {
            ZMeterLogger.shared.warning(
                "Capped hourly per-client queries at \(maxCount)",
                category: "hourly",
                stage: "validate"
            )
        }
        return accepted
    }

    /// Current-hour activity entries ("working now" signal for
    /// tokscale-scanned agents). When `includePerClientBreakdown` is `true`
    /// and multiple clients share the hour, each client is re-queried with
    /// bounded concurrency (`hourly -c <id>`) so the working-now card can show
    /// each agent's own numbers; when `false`, only the single unfiltered
    /// query runs. Returns empty when the hour has no tokens yet.
    public func fetchCurrentHour(
        includePerClientBreakdown: Bool = true,
        completion: @escaping ([HourlyJSON.Entry]) -> Void
    ) {
        hourlyQueue.async { [self] in
            hourKeyFormatter.timeZone = .current
            let hourKey = hourKeyFormatter.string(from: now())

            guard let combined = currentHourEntry(hourKey, clientFilter: nil) else {
                hourlyBreakdownCache.invalidateHour(hourKey)
                completion([])
                return
            }
            let validClients = Self.sanitizeClientFilters(combined.clients)
            let signature = HourlyCombinedSignature(hourKey: hourKey, entry: combined)
            guard includePerClientBreakdown, validClients.count > 1 else {
                if validClients.count > 1 {
                    let key = HourlyBreakdownKey(hourKey: hourKey, clients: validClients)
                    hourlyBreakdownCache.invalidateIfSignatureChanged(key: key, combinedSignature: signature)
                }
                completion(combined.clients.isEmpty ? [] : [combined])
                return
            }

            fetchPerClientEntriesCoalesced(
                hourKey: hourKey,
                clients: validClients,
                combinedSignature: signature
            ) { split in
                completion(split.isEmpty ? [combined] : split)
            }
        }
    }

    /// Fetches per-client current-hour entries (`hourly -c <id>`) for a known
    /// list of active clients using bounded concurrency (max 3 subprocesses).
    public func fetchCurrentHourBreakdown(
        for clients: [String],
        completion: @escaping ([HourlyJSON.Entry]) -> Void
    ) {
        hourlyQueue.async { [self] in
            let validClients = Self.sanitizeClientFilters(clients)
            guard !validClients.isEmpty else {
                completion([])
                return
            }
            hourKeyFormatter.timeZone = .current
            let hourKey = hourKeyFormatter.string(from: now())
            fetchPerClientEntriesCoalesced(
                hourKey: hourKey,
                clients: validClients,
                combinedSignature: nil,
                completion: completion
            )
        }
    }

    func currentHourEntry(_ hourKey: String, clientFilter: String?) -> HourlyJSON.Entry? {
        var arguments = ["hourly", "--today", "--json", "--hide-zero", "--no-spinner"]
        if let clientFilter {
            guard Self.isValidClientFilter(clientFilter) else {
                ZMeterLogger.shared.warning(
                    "Rejected invalid hourly client filter",
                    category: "hourly",
                    stage: "validate",
                    metadata: ["client": String(clientFilter.prefix(Self.maxClientFilterLength))]
                )
                return nil
            }
            arguments += ["-c", clientFilter]
        }
        let output: Data
        do {
            output = try run(arguments)
        } catch {
            let info = QuotaErrorCategory.categorize(error)
            ZMeterLogger.shared.warning(
                "Hourly query failed: \(info.message)",
                category: "hourly",
                stage: "exec",
                code: info.exitCode,
                metadata: clientFilter.map { ["client": $0] }
            )
            return nil
        }
        let trimmed = trimmingLeadingNoise(output)
        do {
            let json = try JSONDecoder().decode(HourlyJSON.self, from: trimmed)
            return json.entries.first { $0.hour == hourKey && $0.tokens > 0 }
        } catch {
            ZMeterLogger.shared.warning(
                "Hourly JSON decode failed: \(error.localizedDescription)",
                category: "hourly",
                stage: "decode",
                metadata: clientFilter.map { ["client": $0] }
            )
            return nil
        }
    }

    /// Resolves a provider's API key in priority order:
    /// 1. Mapped process environment variables
    /// 2. `~/.zcode/cli/config.json` (`model.main.apiKey`) for Z.ai only
    /// 3. macOS Keychain (`KeychainStore.providerAccount(for:)`) and web-session slots.
    public func resolveAPIKeyWithSource(
        forProvider providerKey: String,
        interactionMode: KeychainInteractionMode = .interactive
    ) -> (key: String?, source: APIKeySource) {
        let activeKeychain = interactionMode == .backgroundNonInteractive ? keychain.nonInteractive : keychain
        return ProviderCredentialRegistry.resolveCredential(
            for: providerKey,
            keychain: activeKeychain,
            environment: environmentProvider(),
            localConfigURL: localConfigURL,
            cursorStateDBURL: cursorStateDBURL,
            kiroDatabaseURL: kiroDatabaseURL,
            ghAuthTokenProvider: ghAuthTokenProvider,
            ampSecretsURL: ampSecretsURL
        )
    }

    /// Backward-compatible Z.ai / Zhipu GLM API key resolution.
    public func resolveAPIKeyWithSource() -> (key: String?, source: APIKeySource) {
        resolveAPIKeyWithSource(forProvider: "z.ai")
    }

    public func currentAPIKeySource(
        forProvider providerKey: String,
        interactionMode: KeychainInteractionMode = .interactive
    ) -> APIKeySource {
        resolveAPIKeyWithSource(forProvider: providerKey, interactionMode: interactionMode).source
    }

    public func resolveAPIKeyState(
        forProvider providerKey: String = "z.ai",
        interactionMode: KeychainInteractionMode = .interactive
    ) -> APIKeyState {
        let resolved = resolveAPIKeyWithSource(forProvider: providerKey, interactionMode: interactionMode)
        return resolveAPIKeyState(
            forProvider: providerKey,
            resolvedSource: resolved.source,
            interactionMode: interactionMode
        )
    }

    func resolveAPIKeyState(
        forProvider providerKey: String,
        resolvedSource: APIKeySource,
        interactionMode: KeychainInteractionMode
    ) -> APIKeyState {
        if resolvedSource == .keychain {
            return APIKeyState(source: .keychain, hasKeychainKey: true)
        }
        let canProbeKeychain = (resolvedSource == .environment || resolvedSource == .localConfig)
            && !KeychainAccessPolicy.isDisabled()
        guard canProbeKeychain else {
            return APIKeyState(source: resolvedSource, hasKeychainKey: false)
        }
        let activeKeychain = interactionMode == .backgroundNonInteractive ? keychain.nonInteractive : keychain
        let hasKeychainKey = activeKeychain.readKey(account: KeychainStore.providerAccount(for: providerKey)) != nil
        return APIKeyState(source: resolvedSource, hasKeychainKey: hasKeychainKey)
    }

    public func hasKeychainAPIKey(forProvider providerKey: String) -> Bool {
        let account = KeychainStore.providerAccount(for: providerKey)
        return keychain.readKey(account: account) != nil
    }

    public func hasKeychainAPIKey(account: String) -> Bool {
        keychain.readKey(account: account) != nil
    }

    public func hasKeychainAPIKey(
        account: String,
        completion: @escaping (Bool) -> Void
    ) {
        credentialQueue.async { [self] in
            completion(hasKeychainAPIKey(account: account))
        }
    }

    public func loadAccountProfileKeychainPresence(
        accounts: [String],
        completion: @escaping ([String: Bool]) -> Void
    ) {
        credentialQueue.async { [self] in
            let backgroundKeychain = keychain.nonInteractive
            var presence: [String: Bool] = [:]
            for rawAccount in accounts {
                let account = rawAccount.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !account.isEmpty, presence[account] == nil else { continue }
                presence[account] = backgroundKeychain.readKey(account: account) != nil
            }
            completion(presence)
        }
    }

    public func hasKeychainAPIKey() -> Bool {
        hasKeychainAPIKey(forProvider: "z.ai")
    }

    public func loadAPIKeyState(completion: @escaping (APIKeyState) -> Void) {
        credentialQueue.async { [self] in
            completion(resolveAPIKeyState(interactionMode: .backgroundNonInteractive))
        }
    }

    @discardableResult
    public func saveAPIKeyToKeychain(_ value: String, account: String) -> Bool {
        let saved = keychain.saveKey(value, account: account)
        if saved {
            ZMeterLogger.registerSensitiveValue(value, forKey: account)
        }
        return saved
    }

    public func saveAPIKeyToKeychain(
        _ value: String,
        account: String,
        completion: @escaping (Bool) -> Void
    ) {
        credentialQueue.async { [self] in
            completion(saveAPIKeyToKeychain(value, account: account))
        }
    }

    @discardableResult
    public func saveAPIKeyToKeychain(_ value: String, forProvider providerKey: String) -> Bool {
        saveAPIKeyToKeychain(value, account: KeychainStore.providerAccount(for: providerKey))
    }

    public func saveAPIKeyToKeychain(
        _ value: String,
        forProvider providerKey: String = "z.ai",
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        credentialQueue.async { [self] in
            let saved = saveAPIKeyToKeychain(value, forProvider: providerKey)
            let state = saved
                ? APIKeyState(
                    source: currentAPIKeySource(forProvider: providerKey, interactionMode: .backgroundNonInteractive),
                    hasKeychainKey: true
                )
                : resolveAPIKeyState(forProvider: providerKey, interactionMode: .backgroundNonInteractive)
            completion(saved, state)
        }
    }

    @discardableResult
    public func saveAPIKeyToKeychain(_ value: String) -> Bool {
        saveAPIKeyToKeychain(value, forProvider: "z.ai")
    }

    @discardableResult
    public func deleteAPIKeyFromKeychain(account: String) -> Bool {
        invalidateLocalCredentialCaches()
        let deleted = keychain.deleteKey(account: account)
        if deleted {
            if account == KeychainStore.glmAccount {
                _ = resolveAPIKeyWithSource()
            } else {
                ZMeterLogger.registerSensitiveValue(nil, forKey: account)
            }
        }
        return deleted
    }

    public func deleteAPIKeyFromKeychain(
        account: String,
        completion: @escaping (Bool) -> Void
    ) {
        credentialQueue.async { [self] in
            completion(deleteAPIKeyFromKeychain(account: account))
        }
    }

    @discardableResult
    public func deleteAPIKeyFromKeychain(forProvider providerKey: String) -> Bool {
        invalidateLocalCredentialCaches()
        let account = KeychainStore.providerAccount(for: providerKey)
        let deleted = keychain.deleteKey(account: account)
        if deleted {
            _ = resolveAPIKeyWithSource(forProvider: providerKey)
        }
        return deleted
    }

    @discardableResult
    public func deleteAPIKeyFromKeychain() -> Bool {
        deleteAPIKeyFromKeychain(forProvider: "z.ai")
    }

    public func deleteAPIKeyFromKeychain(
        forProvider providerKey: String = "z.ai",
        completion: @escaping (Bool, APIKeyState) -> Void
    ) {
        credentialQueue.async { [self] in
            invalidateLocalCredentialCaches()
            let account = KeychainStore.providerAccount(for: providerKey)
            let deleted = keychain.deleteKey(account: account)
            let state = deleted
                ? APIKeyState(
                    source: currentAPIKeySource(forProvider: providerKey, interactionMode: .backgroundNonInteractive),
                    hasKeychainKey: false
                )
                : resolveAPIKeyState(forProvider: providerKey, interactionMode: .backgroundNonInteractive)
            completion(deleted, state)
        }
    }

    public func loadAllProviderKeyStates(
        for extensions: [DiscoveredExtension],
        additionalProviderKeys: [String] = [],
        completion: @escaping (
            [String: APIKeySource],
            [String: Bool],
            [String: APIKeySource],
            [String: Bool]
        ) -> Void
    ) {
        credentialQueue.async { [self] in
            keychain.preloadCache()
            var sources: [String: APIKeySource] = [:]
            var presence: [String: Bool] = [:]
            var allKeys = ProviderCredentialRegistry.builtInProviders.map(\.canonicalKey)
            var seen = Set(allKeys)
            for rawKey in additionalProviderKeys {
                let key = ProviderCatalog.normalizeProviderKey(rawKey)
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                allKeys.append(key)
            }
            let backgroundKeychain = keychain.nonInteractive
            for key in allKeys {
                let source = currentAPIKeySource(forProvider: key, interactionMode: .backgroundNonInteractive)
                sources[key] = source
                let apiAccount = KeychainStore.providerAccount(for: key)
                presence[key] = backgroundKeychain.readKey(account: apiAccount) != nil
            }
            var extSources: [String: APIKeySource] = [:]
            var extPresence: [String: Bool] = [:]
            for ext in extensions {
                guard let manifest = ext.manifest else { continue }
                for secret in manifest.secrets {
                    let slot = "\(manifest.id)::\(secret.id)"
                    let source = LocalExtensionHost.resolveSecret(
                        secret,
                        extensionID: manifest.id,
                        keychain: backgroundKeychain,
                        environment: environmentProvider()
                    ).source
                    extSources[slot] = source
                    extPresence[slot] = source == .keychain
                }
            }
            completion(sources, presence, extSources, extPresence)
        }
    }

    public func resolvedTokscaleEnvironment() -> [String: String] {
        ProviderCredentialRegistry.resolvedTokscaleEnvironment(
            keychain: keychain,
            environment: environmentProvider(),
            localConfigURL: localConfigURL
        )
    }

    public func discoverExtensions(forceRefresh: Bool = false) -> [DiscoveredExtension] {
        extensionHost.discoverExtensions(forceRefresh: forceRefresh)
    }

    public func discoverExtensions(
        forceRefresh: Bool = false,
        completion: @escaping ([DiscoveredExtension]) -> Void
    ) {
        extensionQueue.async { [self] in
            completion(extensionHost.discoverExtensions(forceRefresh: forceRefresh))
        }
    }

    public func isExtensionEnabled(_ extensionID: String) -> Bool {
        extensionHost.isExtensionEnabled(extensionID)
    }

    public func setExtensionEnabled(_ enabled: Bool, extensionID: String) {
        extensionHost.setExtensionEnabled(enabled, extensionID: extensionID)
    }

    public func resolveExtensionSecret(
        _ secret: ExtensionSecretDescriptor,
        extensionID: String
    ) -> (value: String?, source: APIKeySource) {
        LocalExtensionHost.resolveSecret(
            secret,
            extensionID: extensionID,
            keychain: keychain,
            environment: environmentProvider()
        )
    }

    public func hasKeychainExtensionSecret(extensionID: String, secretID: String) -> Bool {
        let account = KeychainStore.extensionSecretAccount(extensionID: extensionID, secretID: secretID)
        if keychain.readKey(account: account) != nil {
            return true
        }
        if let legacyAccount = KeychainStore.legacyExtensionSecretAccount(
            extensionID: extensionID,
            secretID: secretID
        ) {
            return keychain.readKey(account: legacyAccount) != nil
        }
        return false
    }

    @discardableResult
    public func saveExtensionSecret(_ value: String, extensionID: String, secretID: String) -> Bool {
        let account = KeychainStore.extensionSecretAccount(extensionID: extensionID, secretID: secretID)
        let saved = keychain.saveKey(value, account: account)
        if saved {
            ZMeterLogger.registerSensitiveValue(value, forKey: account)
            if let legacyAccount = KeychainStore.legacyExtensionSecretAccount(
                extensionID: extensionID,
                secretID: secretID
            ) {
                _ = keychain.deleteKey(account: legacyAccount)
                ZMeterLogger.registerSensitiveValue(nil, forKey: legacyAccount)
            }
        }
        return saved
    }

    public func saveExtensionSecret(
        _ value: String,
        extensionID: String,
        secretID: String,
        completion: @escaping (Bool) -> Void
    ) {
        credentialQueue.async { [self] in
            completion(saveExtensionSecret(value, extensionID: extensionID, secretID: secretID))
        }
    }

    @discardableResult
    public func deleteExtensionSecret(extensionID: String, secretID: String) -> Bool {
        let account = KeychainStore.extensionSecretAccount(extensionID: extensionID, secretID: secretID)
        let deleted = keychain.deleteKey(account: account)
        if deleted {
            ZMeterLogger.registerSensitiveValue(nil, forKey: account)
        }
        if let legacyAccount = KeychainStore.legacyExtensionSecretAccount(
            extensionID: extensionID,
            secretID: secretID
        ) {
            _ = keychain.deleteKey(account: legacyAccount)
            ZMeterLogger.registerSensitiveValue(nil, forKey: legacyAccount)
        }
        return deleted
    }

    public func deleteExtensionSecret(
        extensionID: String,
        secretID: String,
        completion: @escaping (Bool) -> Void
    ) {
        credentialQueue.async { [self] in
            completion(deleteExtensionSecret(extensionID: extensionID, secretID: secretID))
        }
    }

    /// Checks whether `tokscale`, `omp`, and an API key source are available.
    public func checkPrerequisites(forceRefresh: Bool = false) -> PrerequisiteStatus {
        if forceRefresh {
            invalidateBinaryCaches()
            invalidateLocalCredentialCaches()
            (keychain as? KeychainStore)?.invalidateCache()
        }
        let group = DispatchGroup()
        let concurrent = DispatchQueue.global(qos: .utility)
        var tokscale: String?
        var omp: String?

        group.enter()
        concurrent.async { [self] in
            defer { group.leave() }
            tokscale = resolveBinary(for: .tokscale)
        }
        group.enter()
        concurrent.async { [self] in
            defer { group.leave() }
            omp = resolveBinary(for: .omp)
        }
        let keyState = resolveAPIKeyState(interactionMode: .backgroundNonInteractive)
        group.wait()

        return PrerequisiteStatus(
            tokscalePath: tokscale,
            hasNpx: false,
            ompPath: omp,
            apiKeySource: keyState.source,
            hasKeychainAPIKey: keyState.hasKeychainKey
        )
    }

    public func checkPrerequisites(
        forceRefresh: Bool = false,
        completion: @escaping (PrerequisiteStatus) -> Void
    ) {
        prerequisiteQueue.async { [self] in
            let status = checkPrerequisites(forceRefresh: forceRefresh)
            completion(status)
        }
    }

    /// Persists a user-selected `tokscale` executable path after validating it.
    @discardableResult
    public func setCustomTokscalePath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isExecutableFile(trimmed) else {
            return false
        }
        pathLock.lock()
        cachedBinaries[.tokscale] = trimmed
        negativeLookupTimestamps.removeValue(forKey: .tokscale)
        bumpLookupGenerationLocked(for: .tokscale)
        userDefaults.set(trimmed, forKey: CLITool.tokscale.defaultsKey)
        pathLock.unlock()
        return true
    }

    public func invalidateBinaryCaches() {
        pathLock.lock()
        for tool in [CLITool.tokscale, .omp, .agy, .amp] {
            if let cached = cachedBinaries[tool], !isExecutableFile(cached) {
                cachedBinaries.removeValue(forKey: tool)
                userDefaults.removeObject(forKey: tool.defaultsKey)
            }
            bumpLookupGenerationLocked(for: tool)
        }
        negativeLookupTimestamps.removeAll()
        pathLock.unlock()
    }

    // MARK: - Process plumbing

    static let extensionBaseEnvironmentKeys: Set<String> = [
        "PATH", "HOME", "TMPDIR", "USER", "LOGNAME", "SHELL", "LANG"
    ]

    static func filteredExtensionBaseEnvironment(from source: [String: String]) -> [String: String] {
        var filtered: [String: String] = [:]
        for (key, value) in source where extensionBaseEnvironmentKeys.contains(key) || key.hasPrefix("LC_") {
            filtered[key] = value
        }
        return filtered
    }

    public func configureProcess(
        _ process: Process,
        argv: [String],
        extraEnvironment: [String: String],
        inheritParentEnvironment: Bool = true
    ) {
        process.executableURL = URL(filePath: argv[0])
        process.arguments = Array(argv.dropFirst())
        // A login-item launch gets PATH=/usr/bin:/bin:/usr/sbin:/sbin; tokscale
        // is a `#!/usr/bin/env node` script, so the shebang can't resolve unless
        // its own bin dir (where node lives) is prepended to PATH.
        let sourceEnvironment = environmentProvider()
        var environment = inheritParentEnvironment
            ? sourceEnvironment
            : Self.filteredExtensionBaseEnvironment(from: sourceEnvironment)
        let rawBinDir = URL(filePath: argv[0]).deletingLastPathComponent().path(percentEncoded: false)
        let binDir = rawBinDir.count > 1 && rawBinDir.hasSuffix("/") ? String(rawBinDir.dropLast()) : rawBinDir
        let inheritedPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if !inheritedPath.split(separator: ":").contains(Substring(binDir)) {
            environment["PATH"] = binDir + ":" + inheritedPath
        }
        for (key, value) in extraEnvironment {
            environment[key] = value
        }
        process.environment = environment
    }

    func run(
        _ arguments: [String],
        extraEnvironment: [String: String] = [:],
        timeout: TimeInterval = 30
    ) throws -> Data {
        let argv = try launchArguments(for: arguments)
        do {
            return try runCommand(
                argv: argv,
                extraEnvironment: extraEnvironment,
                timeout: timeout,
                toolLabel: "tokscale"
            )
        } catch let error as TokscaleError {
            throw error
        } catch {
            // Cached path can go stale (e.g. node version bump); invalidate cache and retry once.
            invalidateBinary(for: .tokscale)

            let retry = try launchArguments(for: arguments)
            return try runCommand(
                argv: retry,
                extraEnvironment: extraEnvironment,
                timeout: timeout,
                toolLabel: "tokscale"
            )
        }
    }

    func runCommand(
        argv: [String],
        extraEnvironment: [String: String],
        timeout: TimeInterval,
        toolLabel: String,
        inheritParentEnvironment: Bool = true
    ) throws -> Data {
        if let commandRunner {
            return try commandRunner(argv, extraEnvironment, timeout, toolLabel)
        }
        let process = Process()
        configureProcess(
            process,
            argv: argv,
            extraEnvironment: extraEnvironment,
            inheritParentEnvironment: inheritParentEnvironment
        )

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()

        let stateLock = NSLock()
        var timedOut = false
        let terminator = SubprocessTerminator(process: process, killGracePeriod: killGracePeriod)
        let timer = Self.startTimeoutTimer(timeout: timeout) {
            stateLock.lock()
            timedOut = true
            stateLock.unlock()
            terminator.terminate()
        }

        let stderrCapture = StderrCapture(handle: stderr.fileHandleForReading, limit: maxStderrBytes)
        let (outResult, stdoutError) = readBoundedStdout(from: stdout.fileHandleForReading)

        if outResult.truncated || stdoutError != nil {
            timer.cancel()
            terminator.terminate()
            try? stdout.fileHandleForReading.close()
        }

        process.waitUntilExit()
        timer.cancel()
        terminator.cancelPendingKill()
        try? stdout.fileHandleForReading.close()
        let capturedStderr = stderrCapture.finish()

        stateLock.lock()
        let didTimeOut = timedOut
        stateLock.unlock()

        return try resolveCommandOutcome(CommandOutcome(
            outResult: outResult,
            stderrResult: capturedStderr,
            stdoutError: stdoutError,
            didTimeOut: didTimeOut,
            terminationStatus: process.terminationStatus,
            timeout: timeout,
            toolLabel: toolLabel
        ))
    }

    private static func startTimeoutTimer(
        timeout: TimeInterval,
        handler: @escaping () -> Void
    ) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler(handler: handler)
        timer.resume()
        return timer
    }

    private struct CommandOutcome {
        let outResult: BoundedPipeReader.ReadResult
        let stderrResult: BoundedPipeReader.ReadResult
        let stdoutError: Error?
        let didTimeOut: Bool
        let terminationStatus: Int32
        let timeout: TimeInterval
        let toolLabel: String
    }

    private final class StderrCapture {
        private let group = DispatchGroup()
        private let lock = NSLock()
        private let handle: FileHandle
        private var result = BoundedPipeReader.ReadResult(data: Data(), truncated: false)

        init(handle: FileHandle, limit: Int) {
            self.handle = handle
            group.enter()
            DispatchQueue.global(qos: .utility).async { [self] in
                let captured = (try? BoundedPipeReader.readUpToLimit(
                    from: handle,
                    maxBytes: limit,
                    drainOnLimit: true
                )) ?? BoundedPipeReader.ReadResult(data: Data(), truncated: false)
                lock.lock()
                result = captured
                lock.unlock()
                group.leave()
            }
        }

        func finish() -> BoundedPipeReader.ReadResult {
            if group.wait(timeout: .now() + 0.5) == .timedOut {
                try? handle.close()
                _ = group.wait(timeout: .now() + 0.5)
            } else {
                try? handle.close()
            }
            lock.lock()
            let snapshot = result
            lock.unlock()
            return snapshot
        }
    }

    private func resolveCommandOutcome(_ outcome: CommandOutcome) throws -> Data {
        if outcome.outResult.truncated {
            throw TokscaleError.outputLimitExceeded(tool: outcome.toolLabel, limitBytes: maxStdoutBytes)
        }
        if outcome.didTimeOut {
            throw TokscaleError.timedOut(
                tool: outcome.toolLabel,
                seconds: Int(outcome.timeout),
                stderr: Self.formatCapturedStderr(outcome.stderrResult)
            )
        }
        if let stdoutError = outcome.stdoutError {
            throw stdoutError
        }
        guard outcome.terminationStatus == 0 else {
            throw TokscaleError.executionFailed(
                exitCode: outcome.terminationStatus,
                message: Self.formatCapturedStderr(outcome.stderrResult)
            )
        }
        return outcome.outResult.data
    }

    private func readBoundedStdout(from handle: FileHandle) -> (BoundedPipeReader.ReadResult, Error?) {
        do {
            let result = try BoundedPipeReader.readUpToLimit(
                from: handle,
                maxBytes: maxStdoutBytes,
                drainOnLimit: false
            )
            return (result, nil)
        } catch {
            return (BoundedPipeReader.ReadResult(data: Data(), truncated: false), error)
        }
    }

    static func formatCapturedStderr(_ result: BoundedPipeReader.ReadResult) -> String {
        let text = decodeUTF8Lossy(result.data)
        guard result.truncated else { return text }
        if text.isEmpty {
            return "[stderr truncated]"
        }
        return text + stderrTruncationMarker
    }

    private static func decodeUTF8Lossy(_ data: Data) -> String {
        if let decoded = String(bytes: data, encoding: .utf8) {
            return decoded
        }
        var scalars = String.UnicodeScalarView()
        var decoder = UTF8()
        var iterator = data.makeIterator()
        while true {
            switch decoder.decode(&iterator) {
            case let .scalarValue(scalar):
                scalars.append(scalar)
            case .emptyInput:
                return String(scalars)
            case .error:
                scalars.append("\u{FFFD}")
            }
        }
    }

    public func launchArguments(for arguments: [String]) throws -> [String] {
        if let binary = resolveBinary(for: .tokscale) { return [binary] + arguments }
        throw TokscaleError.binaryNotFound
    }

    func candidatePaths(for tool: CLITool) -> [String] {
        switch tool {
        case .tokscale: tokscaleCandidatePaths
        case .omp: ompCandidatePaths
        case .agy: agyCandidatePaths
        case .amp: ampCandidatePaths
        }
    }

    public func resolveBinary(for tool: CLITool) -> String? {
        pathLock.lock()
        let cached = cachedBinaries[tool]
        pathLock.unlock()
        if let cached, isExecutableFile(cached) {
            return cached
        }
        if let saved = userDefaults.string(forKey: tool.defaultsKey),
           isExecutableFile(saved)
        {
            pathLock.lock()
            cachedBinaries[tool] = saved
            negativeLookupTimestamps.removeValue(forKey: tool)
            pathLock.unlock()
            return saved
        }
        if let candidate = candidatePaths(for: tool).first(where: { isExecutableFile($0) }) {
            pathLock.lock()
            cachedBinaries[tool] = candidate
            negativeLookupTimestamps.removeValue(forKey: tool)
            userDefaults.set(candidate, forKey: tool.defaultsKey)
            pathLock.unlock()
            return candidate
        }
        return resolveViaShellWhich(for: tool)
    }

    private func resolveViaShellWhich(for tool: CLITool) -> String? {
        let currentTime = negativeCacheTTL > 0 ? now() : nil
        switch acquireLookupPlan(for: tool, now: currentTime) {
        case let .cached(cached):
            return cached
        case .negativelyCached:
            return nil
        case let .join(existing):
            existing.group.wait()
            return existing.result
        case let .own(lookup):
            let found = shellWhichProvider(tool.command)
            completeLookup(lookup, for: tool, found: found)
            return found
        }
    }

    private func acquireLookupPlan(for tool: CLITool, now currentTime: Date?) -> LookupPlan {
        pathLock.lock()
        defer { pathLock.unlock() }
        if let cached = cachedBinaries[tool], isExecutableFile(cached) {
            return .cached(cached)
        }
        if let currentTime, isNegativelyCachedLocked(tool, now: currentTime) {
            return .negativelyCached
        }
        if let existing = inFlightLookups[tool] {
            return .join(existing)
        }
        let lookup = InFlightLookup(generation: lookupGenerations[tool, default: 0])
        lookup.group.enter()
        inFlightLookups[tool] = lookup
        return .own(lookup)
    }

    private func completeLookup(_ lookup: InFlightLookup, for tool: CLITool, found: String?) {
        let failedTimestamp = (found == nil && negativeCacheTTL > 0) ? now() : nil
        pathLock.lock()
        lookup.result = found
        if inFlightLookups[tool] === lookup {
            inFlightLookups.removeValue(forKey: tool)
        }
        if lookupGenerations[tool, default: 0] == lookup.generation {
            if let found {
                cachedBinaries[tool] = found
                negativeLookupTimestamps.removeValue(forKey: tool)
                userDefaults.set(found, forKey: tool.defaultsKey)
            } else if let failedTimestamp {
                negativeLookupTimestamps[tool] = failedTimestamp
            }
        }
        pathLock.unlock()
        lookup.group.leave()
    }

    private func bumpLookupGenerationLocked(for tool: CLITool) {
        lookupGenerations[tool, default: 0] &+= 1
        inFlightLookups.removeValue(forKey: tool)
    }

    func isNegativelyCached(_ tool: CLITool) -> Bool {
        guard negativeCacheTTL > 0 else { return false }
        let currentTime = now()
        pathLock.lock()
        defer { pathLock.unlock() }
        return isNegativelyCachedLocked(tool, now: currentTime)
    }

    private func isNegativelyCachedLocked(_ tool: CLITool, now currentTime: Date) -> Bool {
        guard let failedAt = negativeLookupTimestamps[tool] else { return false }
        let elapsed = currentTime.timeIntervalSince(failedAt)
        if elapsed >= 0, elapsed < negativeCacheTTL {
            return true
        }
        negativeLookupTimestamps.removeValue(forKey: tool)
        return false
    }

    private func invalidateBinary(for tool: CLITool) {
        pathLock.lock()
        cachedBinaries[tool] = nil
        negativeLookupTimestamps.removeValue(forKey: tool)
        bumpLookupGenerationLocked(for: tool)
        userDefaults.removeObject(forKey: tool.defaultsKey)
        pathLock.unlock()
    }

    private func refreshBinaryAfterFailure(for tool: CLITool) -> String? {
        invalidateBinary(for: tool)
        return resolveBinary(for: tool)
    }

    private static func shellWhich(_ command: String) -> String? {
        guard let data = LoginShellRunner.run("command -v \(command)", timeout: 8) else {
            return nil
        }
        let lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") }
        return lines.last(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    func trimmingLeadingNoise(_ data: Data) -> Data {
        let candidates = [
            data.firstIndex(of: UInt8(ascii: "{")),
            data.firstIndex(of: UInt8(ascii: "["))
        ].compactMap { $0 }
        guard let start = candidates.min() else { return data }
        return Data(data[start...])
    }
}

private extension TokscaleService {
    static func defaultTokscalePaths(home: String) -> [String] {
        [
            "/opt/homebrew/bin/tokscale",
            "/usr/local/bin/tokscale",
            home + "/.npm-global/bin/tokscale",
            home + "/.volta/bin/tokscale"
        ]
    }

    static func defaultOmpPaths(home: String) -> [String] {
        [
            "/opt/homebrew/bin/omp",
            "/usr/local/bin/omp",
            home + "/bin/omp",
            home + "/.local/bin/omp",
            home + "/.bun/bin/omp"
        ]
    }

    static func defaultAgyPaths(home: String) -> [String] {
        [
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            home + "/.local/bin/agy",
            home + "/bin/agy"
        ]
    }

    static func defaultAmpPaths(home: String) -> [String] {
        [
            "/opt/homebrew/bin/amp",
            "/usr/local/bin/amp",
            home + "/.local/bin/amp",
            home + "/.amp/bin/amp",
            home + "/.bun/bin/amp",
            home + "/bin/amp"
        ]
    }
}
