import Foundation

/// Reads Kiro's local access token from `kiro-cli`'s SQLite database via `ReadOnlySQLite`
/// with WAL-safe scratch-copy fallback. Never prompts macOS Keychain or spawns `kiro-cli`.
public enum KiroLocalTokenReader {
    public enum ReadResult: Equatable, Sendable {
        case token(String)
        case missing
        case unreadable
    }

    public static let sensitiveValueKey = "provider.kiro.local-token"
    public static let defaultMissingCacheTTL: TimeInterval = 30
    public static let tokenKeys: [String] = [
        "kirocli:odic:token",
        "kirocli:social:token",
        "codewhisperer:odic:token",
        "codewhisperer:social:token"
    ]

    private static let cache = KiroTokenCache()

    /// Test hook invoked whenever `readAccessTokenResult` opens SQLite on a cache miss.
    static var onDatabaseOpen: ((String) -> Void)? {
        get { cache.onDatabaseOpen }
        set { cache.onDatabaseOpen = newValue }
    }

    public static var defaultDatabaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/kiro-cli/data.sqlite3")
    }

    /// Clears all cached `kiro-cli` SQLite token probe results.
    public static func invalidateCache() {
        cache.invalidateAll()
    }

    /// Reads an access token from `kiro-cli`'s `auth_kv` table, registering any resolved token
    /// with `ZMeterLogger` and returning `.missing` or `.unreadable` on unavailable databases.
    public static func readAccessTokenResult(
        at dbURL: URL = defaultDatabaseURL,
        logger: ZMeterLogger = .shared
    ) -> ReadResult {
        readAccessTokenResult(
            at: dbURL,
            logger: logger,
            now: Date(),
            missingCacheTTL: defaultMissingCacheTTL,
            openDatabase: defaultDatabaseOpener
        )
    }

    static func readAccessTokenResult(
        at dbURL: URL,
        logger: ZMeterLogger = .shared,
        now: Date = Date(),
        missingCacheTTL: TimeInterval = defaultMissingCacheTTL,
        openDatabase: (String, ZMeterLogger) throws -> [String: String] = defaultDatabaseOpener
    ) -> ReadResult {
        let normalizedPath = dbURL.standardizedFileURL.path(percentEncoded: false)
        let currentSignature = ReadOnlySQLite.fileSignature(at: normalizedPath)

        if let cached = cache.lookup(
            normalizedPath: normalizedPath,
            currentSignature: currentSignature,
            now: now,
            missingCacheTTL: missingCacheTTL
        ) {
            if case let .token(value) = cached {
                ZMeterLogger.registerSensitiveValue(value, forKey: sensitiveValueKey)
            }
            return cached
        }

        let result: ReadResult
        let storedSignature: SQLiteFileSignature?
        do {
            cache.notifyDatabaseOpen(normalizedPath)
            let rows = try openDatabase(normalizedPath, logger)
            result = classifyStoredRows(rows)
            storedSignature = resolvedPostOpenSignature(
                preOpen: currentSignature,
                postOpen: ReadOnlySQLite.fileSignature(at: normalizedPath)
            )
        } catch let error as ReadOnlySQLite.SQLiteError where error == .notFound {
            result = .missing
            storedSignature = nil
        } catch {
            result = .unreadable
            storedSignature = resolvedPostOpenSignature(
                preOpen: currentSignature,
                postOpen: ReadOnlySQLite.fileSignature(at: normalizedPath)
            )
        }

        cache.store(
            result,
            for: normalizedPath,
            signature: storedSignature,
            cachedAt: now
        )
        return result
    }

    public static func readAccessToken(
        at dbURL: URL = defaultDatabaseURL,
        logger: ZMeterLogger = .shared
    ) -> String? {
        guard case let .token(value) = readAccessTokenResult(at: dbURL, logger: logger) else {
            return nil
        }
        return value
    }

    static func classifyStoredRows(_ rows: [String: String]) -> ReadResult {
        var sawMalformedPayload = false
        for key in tokenKeys {
            guard let rawValue = rows[key] else { continue }
            switch classifyStoredValue(rawValue) {
            case let .token(token):
                return .token(token)
            case .unreadable:
                sawMalformedPayload = true
            case .missing:
                continue
            }
        }
        return sawMalformedPayload ? .unreadable : .missing
    }

    static func classifyStoredValue(_ rawValue: String?) -> ReadResult {
        guard let rawValue else { return .missing }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .missing }

        if trimmed.hasPrefix("{") {
            return extractTokenFromJSON(trimmed)
        }

        let unwrapped = unwrapJSONStringIfNeeded(trimmed)
        if unwrapped.hasPrefix("{") {
            return extractTokenFromJSON(unwrapped)
        }

        let cleaned = unwrapped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              !cleaned.contains("\n"),
              !cleaned.contains("\r") else { return .unreadable }
        ZMeterLogger.registerSensitiveValue(cleaned, forKey: sensitiveValueKey)
        return .token(cleaned)
    }

    private static func extractTokenFromJSON(_ jsonText: String) -> ReadResult {
        guard let data = jsonText.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .unreadable
        }
        let rawToken = (object["access_token"] as? String)
            ?? (object["accessToken"] as? String)
            ?? (object["token"] as? String)
        guard let rawToken else { return .missing }
        let cleaned = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return .missing }
        guard !cleaned.contains("\n"), !cleaned.contains("\r") else { return .unreadable }
        ZMeterLogger.registerSensitiveValue(cleaned, forKey: sensitiveValueKey)
        return .token(cleaned)
    }

    private static func unwrapJSONStringIfNeeded(_ value: String) -> String {
        guard value.hasPrefix("\""), value.hasSuffix("\""),
              let data = value.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(String.self, from: data) else { return value }
        return decoded
    }

    private static func resolvedPostOpenSignature(
        preOpen: SQLiteFileSignature?,
        postOpen: SQLiteFileSignature?
    ) -> SQLiteFileSignature? {
        guard let preOpen, let postOpen else { return preOpen }
        if preOpen == postOpen {
            return preOpen
        }
        if preOpen.dbMtime == postOpen.dbMtime,
           preOpen.dbSize == postOpen.dbSize,
           (preOpen.walSize ?? 0) == 0,
           postOpen.walSize == 0
        {
            return postOpen
        }
        return preOpen
    }

    private static func defaultDatabaseOpener(path: String, logger: ZMeterLogger) throws -> [String: String] {
        try ReadOnlySQLite.withDatabase(
            at: path,
            tempPrefix: "kiro-state",
            logger: logger
        ) { database in
            let quotedKeys = tokenKeys.map { "'\($0)'" }.joined(separator: ", ")
            var rows: [String: String] = [:]
            try database.query(
                "SELECT key, value FROM auth_kv WHERE key IN (\(quotedKeys))"
            ) { stmt in
                if let key = ReadOnlySQLite.text(stmt, 0),
                   let value = ReadOnlySQLite.text(stmt, 1)
                {
                    rows[key] = value
                }
            }
            return rows
        }
    }
}

private final class KiroTokenCache: @unchecked Sendable {
    private struct CacheEntry {
        let signature: SQLiteFileSignature?
        let result: KiroLocalTokenReader.ReadResult
        let cachedAt: Date
    }

    private let lock = NSLock()
    private var entries: [String: CacheEntry] = [:]
    private var databaseOpenHook: ((String) -> Void)?

    var onDatabaseOpen: ((String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return databaseOpenHook
        }
        set {
            lock.lock()
            databaseOpenHook = newValue
            lock.unlock()
        }
    }

    func notifyDatabaseOpen(_ normalizedPath: String) {
        lock.lock()
        let hook = databaseOpenHook
        lock.unlock()
        hook?(normalizedPath)
    }

    func lookup(
        normalizedPath: String,
        currentSignature: SQLiteFileSignature?,
        now: Date,
        missingCacheTTL: TimeInterval
    ) -> KiroLocalTokenReader.ReadResult? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[normalizedPath] else { return nil }

        if let currentSignature {
            return entry.signature == currentSignature ? entry.result : nil
        }

        if entry.signature == nil, entry.result == .missing, missingCacheTTL > 0 {
            let elapsed = now.timeIntervalSince(entry.cachedAt)
            if elapsed >= 0, elapsed < missingCacheTTL {
                return .missing
            }
            entries.removeValue(forKey: normalizedPath)
        }
        return nil
    }

    func store(
        _ result: KiroLocalTokenReader.ReadResult,
        for normalizedPath: String,
        signature: SQLiteFileSignature?,
        cachedAt: Date
    ) {
        lock.lock()
        entries[normalizedPath] = CacheEntry(
            signature: signature,
            result: result,
            cachedAt: cachedAt
        )
        lock.unlock()
    }

    func invalidateAll() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}
