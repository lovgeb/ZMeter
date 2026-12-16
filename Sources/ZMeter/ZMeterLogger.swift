import AppKit
import Foundation
import OSLog

/// Shared structured logger writing to `OSLog` and a size-bounded rotating JSONL file
/// at `~/Library/Logs/ZMeter/zmeter.log`. All messages, metadata, and exported diagnostics
/// are redacted to strip API keys, OAuth/Bearer tokens, and home directory usernames.
final class ZMeterLogger: @unchecked Sendable {
    enum Level: String, Codable, Equatable, Sendable {
        case debug
        case info
        case warning
        case error
    }

    struct LogEntry: Codable, Equatable, Sendable {
        let timestamp: String
        let level: Level
        let category: String
        let stage: String?
        let code: Int32?
        let message: String
        let metadata: [String: String]?
    }

    struct DiagnosticHeader: Codable, Equatable, Sendable {
        let type: String
        let timestamp: String
        let appVersion: String
        let osVersion: String
        let isQuotaStale: Bool
        let lastSuccessfulQuotaFetch: String?
        let errorMessage: String?
        let sourceHealth: [SourceHealth]
    }

    static let shared = ZMeterLogger()

    static let defaultMaxFileSizeBytes: UInt64 = 2 * 1024 * 1024 // 2 MB
    static let defaultMaxRotatedFiles: Int = 3
    static let troubleshootingURL = URL(string: "https://github.com/lovgeb/ZMeter#readme")!

    static var defaultLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ZMeter", isDirectory: true)
            .appendingPathComponent("zmeter.log", isDirectory: false)
    }

    let logURL: URL
    let maxFileSizeBytes: UInt64
    let maxRotatedFiles: Int

    private let lock = NSLock()
    private let osLogger: Logger
    private let homePath: String
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()

    init(
        logURL: URL = ZMeterLogger.defaultLogURL,
        maxFileSizeBytes: UInt64 = ZMeterLogger.defaultMaxFileSizeBytes,
        maxRotatedFiles: Int = ZMeterLogger.defaultMaxRotatedFiles,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.logURL = logURL
        self.maxFileSizeBytes = max(1024, maxFileSizeBytes)
        self.maxRotatedFiles = max(1, maxRotatedFiles)
        self.homePath = homePath
        self.osLogger = Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "com.zmeter.app",
            category: "ZMeter"
        )
    }

    func log(
        level: Level,
        category: String,
        stage: String? = nil,
        code: Int32? = nil,
        message: String,
        metadata: [String: String]? = nil,
        at date: Date = Date()
    ) {
        let safeMessage = Self.redact(message, homePath: homePath)
        let safeMeta: [String: String]? = metadata.map { dict in
            var cleaned: [String: String] = [:]
            for (k, v) in dict {
                cleaned[k] = Self.redact(v, homePath: homePath)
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

    func debug(_ message: String, category: String, stage: String? = nil, code: Int32? = nil, metadata: [String: String]? = nil) {
        log(level: .debug, category: category, stage: stage, code: code, message: message, metadata: metadata)
    }

    func info(_ message: String, category: String, stage: String? = nil, code: Int32? = nil, metadata: [String: String]? = nil) {
        log(level: .info, category: category, stage: stage, code: code, message: message, metadata: metadata)
    }

    func warning(_ message: String, category: String, stage: String? = nil, code: Int32? = nil, metadata: [String: String]? = nil) {
        log(level: .warning, category: category, stage: stage, code: code, message: message, metadata: metadata)
    }

    func error(_ message: String, category: String, stage: String? = nil, code: Int32? = nil, metadata: [String: String]? = nil) {
        log(level: .error, category: category, stage: stage, code: code, message: message, metadata: metadata)
    }

    /// Reads up to `maxLines` recent redacted lines from the active log file.
    func recentLines(maxLines: Int = 80) -> [String] {
        guard maxLines > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: logURL),
              let content = String(data: data, encoding: .utf8) else {
            return []
        }
        let lines = content
            .split(whereSeparator: \.isNewline)
            .map { Self.redact(String($0), homePath: homePath) }
        if lines.count <= maxLines {
            return lines
        }
        return Array(lines.suffix(maxLines))
    }

    /// Builds a redacted JSONL diagnostic bundle suitable for clipboard sharing or bug reports.
    func exportDiagnosticBundle(
        quotaHealth: QuotaHealthState,
        lastSuccessfulQuotaFetch: Date?,
        errorMessage: String?,
        maxLogLines: Int = 80,
        at date: Date = Date()
    ) -> String {
        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let redactedSources = quotaHealth.sources.map { item in
            SourceHealth(
                source: item.source,
                status: item.status,
                timestamp: item.timestamp,
                errorCategory: item.errorCategory,
                exitCode: item.exitCode,
                message: item.message.map { Self.redact($0, homePath: homePath) }
            )
        }
        let header = DiagnosticHeader(
            type: "diagnostics_header",
            timestamp: Self.isoTimestamp(date),
            appVersion: appVersion,
            osVersion: Self.redact(osVersion, homePath: homePath),
            isQuotaStale: quotaHealth.isDegraded,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch.map { Self.isoTimestamp($0) },
            errorMessage: errorMessage.map { Self.redact($0, homePath: homePath) },
            sourceHealth: redactedSources
        )

        var lines: [String] = []
        if let data = try? encoder.encode(header),
           let headerLine = String(data: data, encoding: .utf8) {
            lines.append(Self.redact(headerLine, homePath: homePath))
        }
        lines.append(contentsOf: recentLines(maxLines: maxLogLines))
        return lines.joined(separator: "\n")
    }

    /// Ensures the log directory and file exist so Finder always has a file to reveal.
    func ensureLogFileExists() {
        lock.lock()
        let exists = FileManager.default.fileExists(atPath: logURL.path)
        lock.unlock()
        if !exists {
            info("ZMeter log initialized", category: "diagnostics")
        }
    }

    @MainActor
    func revealLogInFinder() {
        ensureLogFileExists()
        NSWorkspace.shared.activateFileViewerSelecting([logURL])
    }

    @MainActor
    @discardableResult
    func copyDiagnosticsToPasteboard(
        quotaHealth: QuotaHealthState,
        lastSuccessfulQuotaFetch: Date?,
        errorMessage: String?
    ) -> String {
        let bundle = exportDiagnosticBundle(
            quotaHealth: quotaHealth,
            lastSuccessfulQuotaFetch: lastSuccessfulQuotaFetch,
            errorMessage: errorMessage
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(bundle, forType: .string)
        info("Copied redacted diagnostics bundle", category: "diagnostics")
        return bundle
    }

    @MainActor
    func openTroubleshootingGuide() {
        NSWorkspace.shared.open(Self.troubleshootingURL)
    }

    // MARK: - Redaction

    private static let envKeyRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(GLM_API_KEY|ZAI_API_KEY)(\s*[:=]\s*["']?)([^\s"',;\}]+)(["']?)"#
    )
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

    static func redact(
        _ input: String,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path,
        extraSecrets: [String] = []
    ) -> String {
        guard !input.isEmpty else { return input }
        var result = input

        // 1. Strip live environment API keys if present in output.
        let env = ProcessInfo.processInfo.environment
        var secrets = extraSecrets
        for key in ["GLM_API_KEY", "ZAI_API_KEY"] {
            if let value = env[key], value.count >= 4 {
                secrets.append(value)
            }
        }
        for secret in secrets where secret.count >= 4 {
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
        if !homePath.isEmpty && homePath != "/" {
            result = result.replacingOccurrences(of: homePath, with: "~")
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
        let range = NSRange(string.startIndex..<string.endIndex, in: string)
        return regex.stringByReplacingMatches(in: string, options: [], range: range, withTemplate: template)
    }

    // MARK: - Persistence & Rotation

    private func emitOSLog(_ entry: LogEntry) {
        let stagePart = entry.stage.map { " [\($0)]" } ?? ""
        let codePart = entry.code.map { " (code=\($0))" } ?? ""
        let formatted = "[\(entry.category)]\(stagePart)\(codePart) \(entry.message)"
        switch entry.level {
        case .debug:
            osLogger.debug("\(formatted, privacy: .public)")
        case .info:
            osLogger.info("\(formatted, privacy: .public)")
        case .warning:
            osLogger.warning("\(formatted, privacy: .public)")
        case .error:
            osLogger.error("\(formatted, privacy: .public)")
        }
    }

    private func writeJSONL(_ entry: LogEntry) {
        guard var lineData = try? encoder.encode(entry) else { return }
        lineData.append(0x0A) // newline

        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        let dir = logURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        rotateIfNeeded(appendingBytes: UInt64(lineData.count), fileManager: fm)

        if !fm.fileExists(atPath: logURL.path) {
            fm.createFile(atPath: logURL.path, contents: lineData)
            return
        }

        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            handle.write(lineData)
        } else {
            try? lineData.write(to: logURL, options: .atomic)
        }
    }

    private func rotateIfNeeded(appendingBytes: UInt64, fileManager fm: FileManager) {
        guard let attrs = try? fm.attributesOfItem(atPath: logURL.path),
              let currentSize = attrs[.size] as? UInt64 else {
            return
        }
        guard currentSize + appendingBytes > maxFileSizeBytes else { return }

        // Remove oldest rotated file if at limit
        let oldest = rotatedURL(index: maxRotatedFiles)
        if fm.fileExists(atPath: oldest.path) {
            try? fm.removeItem(at: oldest)
        }

        // Shift .2 -> .3, .1 -> .2
        if maxRotatedFiles > 1 {
            for idx in stride(from: maxRotatedFiles - 1, through: 1, by: -1) {
                let src = rotatedURL(index: idx)
                let dst = rotatedURL(index: idx + 1)
                if fm.fileExists(atPath: src.path) {
                    if fm.fileExists(atPath: dst.path) {
                        try? fm.removeItem(at: dst)
                    }
                    try? fm.moveItem(at: src, to: dst)
                }
            }
        }

        // Move active zmeter.log -> zmeter.log.1
        let firstRotated = rotatedURL(index: 1)
        if fm.fileExists(atPath: firstRotated.path) {
            try? fm.removeItem(at: firstRotated)
        }
        try? fm.moveItem(at: logURL, to: firstRotated)
    }

    func rotatedURL(index: Int) -> URL {
        logURL.appendingPathExtension("\(index)")
    }

    private static func isoTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
