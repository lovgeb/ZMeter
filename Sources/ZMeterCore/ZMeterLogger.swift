import Foundation
import OSLog

/// Shared structured logger writing to `OSLog` and a size-bounded rotating JSONL file
/// at `~/Library/Logs/ZMeter/zmeter.log`. All messages, metadata, and exported diagnostics
/// are redacted to strip API keys, OAuth/Bearer tokens, and home directory usernames.
public final class ZMeterLogger: @unchecked Sendable {
    public enum Level: String, Codable, Equatable, Sendable {
        case debug
        case info
        case warning
        case error
    }

    public struct LogEntry: Codable, Equatable, Sendable {
        public let timestamp: String
        public let level: Level
        public let category: String
        public let stage: String?
        public let code: Int32?
        public let message: String
        public let metadata: [String: String]?
    }

    public struct DiagnosticHeader: Codable, Equatable, Sendable {
        public let type: String
        public let timestamp: String
        public let appVersion: String
        public let osVersion: String
        public let isQuotaStale: Bool
        public let lastSuccessfulQuotaFetch: String?
        public let errorMessage: String?
        public let sourceHealth: [SourceHealth]
    }

    public static let shared = ZMeterLogger()

    public static let defaultMaxFileSizeBytes: UInt64 = 2 * 1024 * 1024 // 2 MB
    public static let defaultMaxRotatedFiles: Int = 3
    public static let troubleshootingURL = URL(string: "https://github.com/lovgeb/ZMeter#readme")!

    public static var defaultLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs/ZMeter", directoryHint: .isDirectory)
            .appending(component: "zmeter.log", directoryHint: .notDirectory)
    }

    public let logURL: URL
    public let maxFileSizeBytes: UInt64
    public let maxRotatedFiles: Int

    private let lock = NSLock()
    private let osLogger: Logger
    private let homePath: String
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return enc
    }()

    public init(
        logURL: URL = ZMeterLogger.defaultLogURL,
        maxFileSizeBytes: UInt64 = ZMeterLogger.defaultMaxFileSizeBytes,
        maxRotatedFiles: Int = ZMeterLogger.defaultMaxRotatedFiles,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    ) {
        self.logURL = logURL
        self.maxFileSizeBytes = max(1024, maxFileSizeBytes)
        self.maxRotatedFiles = max(1, maxRotatedFiles)
        self.homePath = Self.normalizeHomePath(homePath)
        osLogger = Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "com.zmeter.app",
            category: "ZMeter"
        )
    }

    public func log(
        level: Level,
        category: String,
        stage: String? = nil,
        code: Int32? = nil,
        message: String,
        metadata: [String: String]? = nil,
        at date: Date = Date()
    ) {
        let snapshot = Self.makeRedactionSnapshot(homePath: homePath)
        let safeMessage = Self.redact(message, using: snapshot)
        let safeMeta: [String: String]? = metadata.map { dict in
            var cleaned: [String: String] = [:]
            for (key, value) in dict {
                cleaned[key] = Self.redact(value, using: snapshot)
            }
            return cleaned
        }

        let entry = LogEntry(
            timestamp: Self.isoTimestamp(date),
            level: level,
            category: category,
            stage: stage,
            code: code,
            message: safeMessage,
            metadata: safeMeta
        )

        emitOSLog(entry)
        writeJSONL(entry)
    }

    public func debug(
        _ message: String,
        category: String,
        stage: String? = nil,
        code: Int32? = nil,
        metadata: [String: String]? = nil
    ) {
        log(level: .debug, category: category, stage: stage, code: code, message: message, metadata: metadata)
    }

    public func info(
        _ message: String,
        category: String,
        stage: String? = nil,
        code: Int32? = nil,
        metadata: [String: String]? = nil
    ) {
        log(level: .info, category: category, stage: stage, code: code, message: message, metadata: metadata)
    }

    public func warning(
        _ message: String,
        category: String,
        stage: String? = nil,
        code: Int32? = nil,
        metadata: [String: String]? = nil
    ) {
        log(level: .warning, category: category, stage: stage, code: code, message: message, metadata: metadata)
    }

    public func error(
        _ message: String,
        category: String,
        stage: String? = nil,
        code: Int32? = nil,
        metadata: [String: String]? = nil
    ) {
        log(level: .error, category: category, stage: stage, code: code, message: message, metadata: metadata)
    }

    /// Reads up to `maxLines` recent redacted lines from the active log file.
    public func recentLines(maxLines: Int = 80) -> [String] {
        recentLines(maxLines: maxLines, snapshot: nil)
    }

    private func recentLines(maxLines: Int, snapshot: RedactionSnapshot?) -> [String] {
        guard maxLines > 0 else { return [] }
        lock.lock()
        let data = ZMeterLogFileSecurity.readSecureTailOfRegularFile(at: logURL, maxLines: maxLines)
        lock.unlock()

        guard let data, let content = String(bytes: data, encoding: .utf8) else { return [] }
        let keptLines = content.split(whereSeparator: \.isNewline).suffix(maxLines)
        guard !keptLines.isEmpty else { return [] }

        let activeSnapshot = snapshot ?? Self.makeRedactionSnapshot(homePath: homePath)
        return keptLines.map { Self.redact(String($0), using: activeSnapshot) }
    }

    /// Builds a redacted JSONL diagnostic bundle suitable for clipboard sharing or bug reports.
    public func exportDiagnosticBundle(
        quotaHealth: QuotaHealthState,
        lastSuccessfulQuotaFetch: Date?,
        errorMessage: String?,
        maxLogLines: Int = 80,
        at date: Date = Date()
    ) -> String {
        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let snapshot = Self.makeRedactionSnapshot(homePath: homePath)
        let redactedSources = quotaHealth.sources.map { item in
            SourceHealth(
                source: item.source,
                status: item.status,
                timestamp: item.timestamp,
                errorCategory: item.errorCategory,
                exitCode: item.exitCode,
                message: item.message.map { Self.redact($0, using: snapshot) }
            )
        }
        let header = DiagnosticHeader(
            type: "diagnostics_header",
            timestamp: Self.isoTimestamp(date),
            appVersion: appVersion,
            osVersion: Self.redact(osVersion, using: snapshot),
            isQuotaStale: quotaHealth.isDegraded,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch.map { Self.isoTimestamp($0) },
            errorMessage: errorMessage.map { Self.redact($0, using: snapshot) },
            sourceHealth: redactedSources
        )

        var lines: [String] = []
        if let data = try? encoder.encode(header), let headerLine = String(bytes: data, encoding: .utf8) {
            lines.append(Self.redact(headerLine, using: snapshot))
        }
        lines.append(contentsOf: recentLines(maxLines: maxLogLines, snapshot: snapshot))
        return lines.joined(separator: "\n")
    }

    /// Ensures the log directory and file exist so Finder always has a file to reveal.
    public func ensureLogFileExists() {
        lock.lock()
        let exists = FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false))
        lock.unlock()
        if !exists {
            info("ZMeter log initialized", category: "diagnostics")
        }
    }

    // MARK: - Redaction

    private static let secretsLock = NSLock()
    private static var registeredSensitiveValuesByKey: [String: String] = [:]

    /// Registers or clears an in-memory sensitive value under a logical key (for example,
    /// `KeychainStore.glmAccount`). Passing `nil` or a value shorter than 4 characters clears the slot.
    public static func registerSensitiveValue(_ value: String?, forKey key: String) {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        secretsLock.lock()
        defer { secretsLock.unlock() }
        if let trimmed, trimmed.count >= 4 {
            registeredSensitiveValuesByKey[key] = trimmed
        } else {
            registeredSensitiveValuesByKey.removeValue(forKey: key)
        }
    }

    private static func activeSensitiveValues() -> [String] {
        secretsLock.lock()
        defer { secretsLock.unlock() }
        return Array(registeredSensitiveValuesByKey.values)
    }

    private static let nonSecretZMeterEnvKeys: Set<String> = [
        "ZMETER_DEBUG",
        "ZMETER_WINDOW",
        "ZMETER_LANG",
        "ZMETER_SETTINGS",
        "ZMETER_SETUP",
        "ZMETER_UNCLIPPED",
        "ZMETER_AGENT",
        "ZMETER_SUBS",
        "ZMETER_EXPORT_TEST"
    ]

    private static let envKeyRegex: NSRegularExpression? = {
        let nonSecretLookahead = nonSecretZMeterEnvKeys
            .sorted()
            .map { $0.replacingOccurrences(of: "ZMETER_", with: "") + "\\b" }
            .joined(separator: "|")
        let names = [
            "GLM_API_KEY", "ZAI_API_KEY", "ANTHROPIC_API_KEY", "OPENAI_API_KEY",
            "GOOGLE_API_KEY", "GEMINI_API_KEY", "GITHUB_TOKEN", "COPILOT_API_KEY",
            "MOONSHOT_API_KEY", "KIMI_API_KEY", "MINIMAX_API_KEY", "OPENCODE_API_KEY",
            "CURSOR_API_KEY", "ZMETER_(?!\(nonSecretLookahead))[A-Z0-9_]+"
        ].joined(separator: "|")
        return try? NSRegularExpression(pattern: #"(?i)\b("# + names + #")(\s*[:=]\s*["']?)([^\s"',;\}]+)(["']?)"#)
    }()

    private static let bearerHeaderRegex = try? NSRegularExpression(
        pattern: #"(?i)(Authorization\s*:\s*Bearer\s+)[^\s"',;\}]+"#
    )
    private static let bearerTokenRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(Bearer\s+)[A-Za-z0-9\-._~+/]+=*"#
    )
    private static let secretFieldRegex = try? NSRegularExpression(
        pattern: #"(?i)("?(?:api[_-]?key|access[_-]?token|refresh[_-]?token|oauth[_-]?token|id[_-]?token|client[_-]?secret|auth[_-]?token|token|secret)"?\s*[:=]\s*"?)([^\s"',;\}]+)("?)"#
    )
    private static let tokenPrefixRegex = try? NSRegularExpression(
        pattern: #"\b(?:sk-[A-Za-z0-9_\-]{12,}|gh[pousr]_[A-Za-z0-9_]{12,}|AIza[A-Za-z0-9_\-]{16,}|ya29\.[A-Za-z0-9_\-\.]{16,}|eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,})\b"#
    )
    private static let macUserPathRegex = try? NSRegularExpression(
        pattern: #"/Users/[^/\s"']+"#
    )
    private static let linuxUserPathRegex = try? NSRegularExpression(
        pattern: #"/home/[^/\s"']+"#
    )

    private struct RedactionSnapshot: Sendable {
        let sortedSecrets: [String]
        let normalizedHomePath: String?
    }

    public static func redact(
        _ input: String,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
        extraSecrets: [String] = []
    ) -> String {
        guard !input.isEmpty else { return input }
        let snapshot = makeRedactionSnapshot(homePath: homePath, extraSecrets: extraSecrets)
        return redact(input, using: snapshot)
    }

    private static func makeRedactionSnapshot(
        homePath: String,
        extraSecrets: [String] = []
    ) -> RedactionSnapshot {
        let env = ProcessInfo.processInfo.environment
        var secretSet = Set(extraSecrets.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        secretSet.formUnion(activeSensitiveValues())
        for key in ProviderCredentialRegistry.allEnvironmentVariables {
            if let value = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), value.count >= 4 {
                secretSet.insert(value)
            }
        }
        for (key, rawValue) in env where key.hasPrefix("ZMETER_") && !nonSecretZMeterEnvKeys.contains(key) {
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.count >= 4 {
                secretSet.insert(value)
            }
        }
        let sortedSecrets = secretSet
            .filter { $0.count >= 4 }
            .sorted { $0.count > $1.count }
        let normalized = normalizeHomePath(homePath)
        let effectiveHomePath = (!homePath.isEmpty && normalized != "/") ? normalized : nil
        return RedactionSnapshot(sortedSecrets: sortedSecrets, normalizedHomePath: effectiveHomePath)
    }

    private static func redact(_ input: String, using snapshot: RedactionSnapshot) -> String {
        guard !input.isEmpty else { return input }
        var result = input

        // 1. Strip registered active secrets, live environment API keys, and caller-supplied secrets.
        for secret in snapshot.sortedSecrets {
            result = result.replacingOccurrences(of: secret, with: "[REDACTED]")
        }

        // 2. Strip named API key env assignments.
        result = replaceMatches(in: result, regex: envKeyRegex, template: "$1$2[REDACTED]$4")

        // 3. Strip Bearer / Authorization headers.
        result = replaceMatches(in: result, regex: bearerHeaderRegex, template: "$1[REDACTED]")
        result = replaceMatches(in: result, regex: bearerTokenRegex, template: "$1[REDACTED]")

        // 4. Strip JSON / key-value secret fields.
        result = replaceMatches(in: result, regex: secretFieldRegex, template: "$1[REDACTED]$3")

        // 5. Strip known API key / OAuth / JWT token formats.
        result = replaceMatches(in: result, regex: tokenPrefixRegex, template: "[REDACTED]")

        // 6. Strip home directory path and macOS/Linux usernames.
        if let normalizedHomePath = snapshot.normalizedHomePath {
            result = result.replacingOccurrences(of: normalizedHomePath, with: "~")
        }
        result = replaceMatches(in: result, regex: macUserPathRegex, template: "/Users/<redacted>")
        result = replaceMatches(in: result, regex: linuxUserPathRegex, template: "/home/<redacted>")

        return result
    }

    private static func replaceMatches(
        in string: String,
        regex: NSRegularExpression?,
        template: String
    ) -> String {
        guard let regex else { return string }
        let range = NSRange(string.startIndex ..< string.endIndex, in: string)
        return regex.stringByReplacingMatches(in: string, options: [], range: range, withTemplate: template)
    }

    // MARK: - Persistence & Rotation

    private func emitOSLog(_ entry: LogEntry) {
        let stagePart = entry.stage.map { " [\($0)]" } ?? ""
        let codePart = entry.code.map { " (code=\($0))" } ?? ""
        let formatted = "[\(entry.category)]\(stagePart)\(codePart) \(entry.message)"
        switch entry.level {
        case .debug:
            osLogger.debug("\(formatted)")
        case .info:
            osLogger.info("\(formatted)")
        case .warning:
            osLogger.warning("\(formatted)")
        case .error:
            osLogger.error("\(formatted)")
        }
    }

    private func writeJSONL(_ entry: LogEntry) {
        guard var lineData = try? encoder.encode(entry) else { return }
        lineData.append(0x0A) // newline

        lock.lock()
        defer { lock.unlock() }

        let fileManager = FileManager.default
        let dir = logURL.deletingLastPathComponent()
        guard ZMeterLogFileSecurity.prepareSecureDirectory(at: dir, fileManager: fileManager) else { return }

        rotateIfNeeded(appendingBytes: UInt64(lineData.count), fileManager: fileManager)

        ZMeterLogFileSecurity.appendSecurely(lineData, to: logURL)
    }

    private func rotateIfNeeded(appendingBytes: UInt64, fileManager: FileManager) {
        guard let attrs = try? fileManager.attributesOfItem(atPath: logURL.path(percentEncoded: false)) else { return }
        let isRegular = (attrs[.type] as? FileAttributeType) == .typeRegular
        let currentSize = attrs[.size] as? UInt64 ?? 0
        guard isRegular, currentSize + appendingBytes > maxFileSizeBytes else { return }

        let rotatedPaths = (1 ... maxRotatedFiles).map { rotatedURL(index: $0).path(percentEncoded: false) }
        guard rotatedPaths.allSatisfy(ZMeterLogFileSecurity.isAbsentOrRegularFile) else { return }

        // Remove oldest rotated file if at limit
        let oldest = rotatedURL(index: maxRotatedFiles)
        if ZMeterLogFileSecurity.isRegularFile(atPath: oldest.path(percentEncoded: false)) {
            try? fileManager.removeItem(at: oldest)
        }

        // Shift .2 -> .3, .1 -> .2
        if maxRotatedFiles > 1 {
            for index in stride(from: maxRotatedFiles - 1, through: 1, by: -1) {
                moveRegularLogFile(from: rotatedURL(index: index), to: rotatedURL(index: index + 1), using: fileManager)
            }
        }

        // Move active zmeter.log -> zmeter.log.1
        moveRegularLogFile(from: logURL, to: rotatedURL(index: 1), using: fileManager)
    }

    private func moveRegularLogFile(from source: URL, to destination: URL, using fileManager: FileManager) {
        guard ZMeterLogFileSecurity.isRegularFile(atPath: source.path(percentEncoded: false)) else { return }
        ZMeterLogFileSecurity.tightenRegularFilePermissions(atPath: source.path(percentEncoded: false))
        if ZMeterLogFileSecurity.isRegularFile(atPath: destination.path(percentEncoded: false)) {
            try? fileManager.removeItem(at: destination)
        }
        try? fileManager.moveItem(at: source, to: destination)
    }

    public func rotatedURL(index: Int) -> URL {
        logURL.appendingPathExtension("\(index)")
    }

    private static func isoTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}

private extension ZMeterLogger {
    static func normalizeHomePath(_ path: String) -> String {
        var normalized = path
        while normalized.count > 1, normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }
}
