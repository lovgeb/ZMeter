import Foundation

/// Reads Cursor's local access token from `state.vscdb` via `ReadOnlySQLite` with
/// WAL-safe scratch-copy fallback. Never prompts macOS Keychain for safe-storage decryption.
public enum CursorLocalTokenReader {
    public enum ReadResult: Equatable, Sendable {
        case token(String)
        case encrypted
        case missing
        case unreadable
    }

    public static let sensitiveValueKey = "provider.cursor.local-token"
    public static let accessTokenItemKey = "cursorAuth/accessToken"
    public static let defaultMissingCacheTTL: TimeInterval = 30
    private static let encryptedPrefixes = ["cursor-safe-storage:v1", "v10", "v11"]
    private static let cache = CursorTokenCache()

    /// Test hook invoked whenever `readAccessTokenResult` opens SQLite on a cache miss.
    static var onDatabaseOpen: ((String) -> Void)? {
        get { cache.onDatabaseOpen }
        set { cache.onDatabaseOpen = newValue }
    }

    public static var defaultStateDBURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    }

    /// Clears all cached `state.vscdb` token probe results.
    public static func invalidateCache() {
        cache.invalidateAll()
    }

    /// Reads `cursorAuth/accessToken` from Cursor's `ItemTable`, registering any resolved token
    /// with `ZMeterLogger` and returning `.encrypted` for `cursor-safe-storage:v1` entries.
    public static func readAccessTokenResult(
        at dbURL: URL = defaultStateDBURL,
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
        openDatabase: (String, ZMeterLogger) throws -> String? = defaultDatabaseOpener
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
            let rawValue = try openDatabase(normalizedPath, logger)
            result = classifyStoredValue(rawValue)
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

    private static func resolvedPostOpenSignature(
        preOpen: SQLiteFileSignature?,
        postOpen: SQLiteFileSignature?
    ) -> SQLiteFileSignature? {
        guard let preOpen, let postOpen else { return preOpen }
        if preOpen == postOpen {
            return preOpen
        }
        // Opening a WAL-mode database read-only can materialize or touch an empty
        // 0-byte `-wal` sidecar that SQLite leaves behind on read-only close.
        if preOpen.dbMtime == postOpen.dbMtime,
           preOpen.dbSize == postOpen.dbSize,
           (preOpen.walSize ?? 0) == 0,
           postOpen.walSize == 0
        {
            return postOpen
        }
        return preOpen
    }

    private static func defaultDatabaseOpener(path: String, logger: ZMeterLogger) throws -> String? {
        try ReadOnlySQLite.withDatabase(
            at: path,
            tempPrefix: "cursor-state",
            logger: logger
        ) { database in
            var found: String?
            try database.query(
                "SELECT value FROM ItemTable WHERE key = '\(accessTokenItemKey)' LIMIT 1"
            ) { stmt in
                if found == nil {
                    found = ReadOnlySQLite.text(stmt, 0)
                }
            }
            return found
        }
    }

    public static func readAccessToken(
        at dbURL: URL = defaultStateDBURL,
        logger: ZMeterLogger = .shared
    ) -> String? {
        guard case let .token(value) = readAccessTokenResult(at: dbURL, logger: logger) else {
            return nil
        }
        return value
    }

    /// Extracts the Cursor user ID (e.g. `user_01...`) from a plain JWT's `sub` claim when available.
    public static func extractUserID(fromJWT token: String) -> String? {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3,
              let payloadData = decodeBase64URL(String(segments[1])),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any],
              let sub = (json["sub"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sub.isEmpty else { return nil }
        let userID: String = if let pipeIndex = sub.lastIndex(of: "|") {
            String(sub[sub.index(after: pipeIndex)...])
        } else {
            sub
        }
        let trimmed = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(";"),
              !trimmed.contains("\r"),
              !trimmed.contains("\n") else { return nil }
        return trimmed
    }

    static func classifyStoredValue(_ rawValue: String?) -> ReadResult {
        guard let rawValue else { return .missing }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .missing }

        if isEncryptedStorageValue(trimmed) {
            return .encrypted
        }

        let unwrapped = unwrapJSONStringIfNeeded(trimmed)
        if isEncryptedStorageValue(unwrapped) {
            return .encrypted
        }

        let cleaned = unwrapped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              !cleaned.contains("\n"),
              !cleaned.contains("\r") else { return .unreadable }

        ZMeterLogger.registerSensitiveValue(cleaned, forKey: sensitiveValueKey)
        return .token(cleaned)
    }

    private static func isEncryptedStorageValue(_ value: String) -> Bool {
        let lower = value.lowercased()
        if encryptedPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        if value.hasPrefix("{"),
           let data = value.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let type = json["type"] as? String,
           type.caseInsensitiveCompare("Buffer") == .orderedSame
        {
            return true
        }
        return false
    }

    private static func unwrapJSONStringIfNeeded(_ value: String) -> String {
        guard value.hasPrefix("\""), value.hasSuffix("\""),
              let data = value.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(String.self, from: data) else { return value }
        return decoded
    }

    private static func decodeBase64URL(_ input: String) -> Data? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }
}

private final class CursorTokenCache: @unchecked Sendable {
    private struct CacheEntry {
        let signature: SQLiteFileSignature?
        let result: CursorLocalTokenReader.ReadResult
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
    ) -> CursorLocalTokenReader.ReadResult? {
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
        _ result: CursorLocalTokenReader.ReadResult,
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
