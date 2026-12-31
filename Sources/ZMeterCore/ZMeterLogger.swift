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

    static let defaultMaxPendingEntries = 1024

    private struct PendingLogItem: Sendable {
        let level: Level
        let category: String
        let stage: String?
        let code: Int32?
        let message: String
        let metadata: [String: String]?
        let date: Date
    }

    private let queue: DispatchQueue
    private let pendingLock = NSLock()
    private var pendingCount = 0
    private var droppedCount = 0
    private let maxPendingEntries: Int
    private let osLogger: Logger
    private let homePath: String
    private let writer: ZMeterLogFileWriter
    private let timestampFormatter: ISO8601DateFormatter
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return enc
    }()

    struct Configuration {
        let logURL: URL
        let maxFileSizeBytes: UInt64
        let maxRotatedFiles: Int
        let homePath: String
        let maxPendingEntries: Int
        let validationInterval: Int
    }

    private struct DiagnosticQueueSnapshot {
        let timestamp: String
        let lastSuccessfulQuotaFetch: String?
        let tailData: Data?
    }

    public convenience init(
        logURL: URL = ZMeterLogger.defaultLogURL,
        maxFileSizeBytes: UInt64 = ZMeterLogger.defaultMaxFileSizeBytes,
        maxRotatedFiles: Int = ZMeterLogger.defaultMaxRotatedFiles,
        homePath: String = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
    ) {
        self.init(
            configuration: Configuration(
                logURL: logURL,
                maxFileSizeBytes: maxFileSizeBytes,
                maxRotatedFiles: maxRotatedFiles,
                homePath: homePath,
                maxPendingEntries: Self.defaultMaxPendingEntries,
                validationInterval: ZMeterLogFileWriter.defaultValidationInterval
            )
        )
    }

    init(configuration: Configuration) {
        let resolvedMaxFileSize = max(1024, configuration.maxFileSizeBytes)
        let resolvedMaxRotatedFiles = max(1, configuration.maxRotatedFiles)
        logURL = configuration.logURL
        maxFileSizeBytes = resolvedMaxFileSize
        maxRotatedFiles = resolvedMaxRotatedFiles
        homePath = Self.normalizeHomePath(configuration.homePath)
        maxPendingEntries = max(1, configuration.maxPendingEntries)
        queue = DispatchQueue(label: "com.zmeter.logger", qos: .utility)
        writer = ZMeterLogFileWriter(
            logURL: configuration.logURL,
            maxFileSizeBytes: resolvedMaxFileSize,
            maxRotatedFiles: resolvedMaxRotatedFiles,
            validationInterval: configuration.validationInterval
        )
        timestampFormatter = Self.makeISO8601DateFormatter()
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
        pendingLock.lock()
        if pendingCount >= maxPendingEntries {
            droppedCount += 1
            pendingLock.unlock()
            return
        }
        pendingCount += 1
        pendingLock.unlock()

        let item = PendingLogItem(
            level: level,
            category: category,
            stage: stage,
            code: code,
            message: message,
            metadata: metadata,
            date: date
        )
        queue.async {
            defer {
                self.pendingLock.lock()
                self.pendingCount -= 1
                self.pendingLock.unlock()
            }
            self.processQueuedItem(item)
        }
    }

    /// Synchronously waits for all previously enqueued log entries to be processed and written,
    /// then closes any cached file descriptor.
    public func flush() {
        queue.sync {
            writer.closeDescriptor()
        }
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
        guard maxLines > 0 else {
            queue.sync {}
            return []
        }
        let data = queue.sync {
            ZMeterLogFileSecurity.readSecureTailOfRegularFile(at: logURL, maxLines: maxLines)
        }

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

        let queueSnapshot: DiagnosticQueueSnapshot = queue.sync {
            let timestamp = timestampFormatter.string(from: date)
            let lastFetch = lastSuccessfulQuotaFetch.map { timestampFormatter.string(from: $0) }
            let data = maxLogLines > 0
                ? ZMeterLogFileSecurity.readSecureTailOfRegularFile(at: logURL, maxLines: maxLogLines)
                : nil
            return DiagnosticQueueSnapshot(
                timestamp: timestamp,
                lastSuccessfulQuotaFetch: lastFetch,
                tailData: data
            )
        }

        let header = DiagnosticHeader(
            type: "diagnostics_header",
            timestamp: queueSnapshot.timestamp,
            appVersion: appVersion,
            osVersion: Self.redact(osVersion, using: snapshot),
            isQuotaStale: quotaHealth.isDegraded,
            lastSuccessfulQuotaFetch: queueSnapshot.lastSuccessfulQuotaFetch,
            errorMessage: errorMessage.map { Self.redact($0, using: snapshot) },
            sourceHealth: redactedSources
        )

        var lines: [String] = []
        if let data = try? encoder.encode(header), let headerLine = String(bytes: data, encoding: .utf8) {
            lines.append(Self.redact(headerLine, using: snapshot))
        }
        if let tailData = queueSnapshot.tailData, let content = String(bytes: tailData, encoding: .utf8) {
            let keptLines = content.split(whereSeparator: \.isNewline).suffix(maxLogLines)
            lines.append(contentsOf: keptLines.map { Self.redact(String($0), using: snapshot) })
        }
        return lines.joined(separator: "\n")
    }

    /// Ensures the log directory and file exist so Finder always has a file to reveal.
    public func ensureLogFileExists() {
        let exists = queue.sync {
            FileManager.default.fileExists(atPath: logURL.path(percentEncoded: false))
        }
        if !exists {
            info("ZMeter log initialized", category: "diagnostics")
            queue.sync {}
        }
    }

    // MARK: - Persistence & Rotation

    private func processQueuedItem(_ item: PendingLogItem) {
        let snapshot = Self.makeRedactionSnapshot(homePath: homePath)
        let safeMessage = Self.redact(item.message, using: snapshot)
        let safeMeta: [String: String]? = item.metadata.map { dict in
            var cleaned: [String: String] = [:]
            for (key, value) in dict {
                cleaned[key] = Self.redact(value, using: snapshot)
            }
            return cleaned
        }

        let entry = LogEntry(
            timestamp: timestampFormatter.string(from: item.date),
            level: item.level,
            category: item.category,
            stage: item.stage,
            code: item.code,
            message: safeMessage,
            metadata: safeMeta
        )

        emitOSLog(entry)
        writeJSONL(entry)
    }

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
        writer.write(lineData)
    }

    public func rotatedURL(index: Int) -> URL {
        writer.rotatedURL(index: index)
    }

    // MARK: - Testing Hooks

    var descriptorOpenCountForTesting: Int {
        queue.sync { writer.openCount }
    }

    var droppedEntryCountForTesting: Int {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        return droppedCount
    }

    func enqueueBlockForTesting(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    private static func makeISO8601DateFormatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }
}
