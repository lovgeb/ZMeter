import Foundation

/// Reads Windsurf (and Devin Desktop) local quota state from `state.vscdb` via `ReadOnlySQLite`
/// using WAL-safe scratch-copy fallback. Never prompts macOS Keychain for safe-storage decryption.
public enum WindsurfLocalQuotaReader {
    public enum ReadResult: Equatable, Sendable {
        case quota(ProviderQuota, LocalIDEQuotaMetadata)
        case missing(LocalIDEQuotaMetadata)
        case encrypted(LocalIDEQuotaMetadata)
        case unreadable(LocalIDEQuotaMetadata)

        public var metadata: LocalIDEQuotaMetadata {
            switch self {
            case let .quota(_, meta), let .missing(meta), let .encrypted(meta), let .unreadable(meta):
                meta
            }
        }

        public var providerQuota: ProviderQuota? {
            if case let .quota(quota, _) = self {
                return quota
            }
            return nil
        }
    }

    public static let defaultMissingCacheTTL: TimeInterval = 30
    static let dailyWindowDuration: TimeInterval = 86400
    static let maxValueBytes = 512 * 1024
    static let maxRowsScanned = 32

    private static let encryptedPrefixes = [
        "windsurf-safe-storage:v1",
        "codeium-safe-storage:v1",
        "safe-storage:v1",
        "v10",
        "v11"
    ]
    private static let cache = WindsurfQuotaCache()

    public static var defaultStateDBURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Windsurf/User/globalStorage/state.vscdb")
    }

    /// Clears all cached Windsurf `state.vscdb` probe results.
    public static func invalidateCache() {
        cache.invalidateAll()
    }

    /// Reads Windsurf daily/weekly quotas and message/flow-action credits from `state.vscdb`.
    public static func readQuota(
        at dbURL: URL = defaultStateDBURL,
        now: Date = Date(),
        logger: ZMeterLogger = .shared
    ) -> ReadResult {
        readQuota(
            at: dbURL,
            now: now,
            missingCacheTTL: defaultMissingCacheTTL,
            logger: logger,
            openDatabase: defaultDatabaseOpener
        )
    }

    static func readQuota(
        at dbURL: URL,
        now: Date = Date(),
        missingCacheTTL: TimeInterval = defaultMissingCacheTTL,
        logger: ZMeterLogger = .shared,
        openDatabase: (String, ZMeterLogger) throws -> [(key: String, value: String)] = defaultDatabaseOpener
    ) -> ReadResult {
        let normalizedPath = dbURL.standardizedFileURL.path(percentEncoded: false)
        let currentSignature = ReadOnlySQLite.fileSignature(at: normalizedPath)

        if let cached = cache.lookup(
            normalizedPath: normalizedPath,
            currentSignature: currentSignature,
            now: now,
            missingCacheTTL: missingCacheTTL
        ) {
            return cached
        }

        let result: ReadResult
        let storedSignature: SQLiteFileSignature?
        do {
            let rows = try openDatabase(normalizedPath, logger)
            result = parseRows(rows, sourcePath: normalizedPath, now: now)
            storedSignature = resolvedPostOpenSignature(
                preOpen: currentSignature,
                postOpen: ReadOnlySQLite.fileSignature(at: normalizedPath)
            )
        } catch let error as ReadOnlySQLite.SQLiteError where error == .notFound {
            result = .missing(LocalIDEQuotaMetadata(
                providerKey: "windsurf",
                sourcePath: normalizedPath,
                lastReadAt: now,
                state: .missing
            ))
            storedSignature = nil
        } catch {
            result = .unreadable(LocalIDEQuotaMetadata(
                providerKey: "windsurf",
                sourcePath: normalizedPath,
                lastReadAt: now,
                state: .unreadable(ZMeterLogger.redact(error.localizedDescription))
            ))
            storedSignature = resolvedPostOpenSignature(
                preOpen: currentSignature,
                postOpen: ReadOnlySQLite.fileSignature(at: normalizedPath)
            )
        }

        cache.store(result, for: normalizedPath, signature: storedSignature, cachedAt: now)
        return result
    }

    private static func defaultDatabaseOpener(
        path: String,
        logger: ZMeterLogger
    ) throws -> [(key: String, value: String)] {
        try ReadOnlySQLite.withDatabase(
            at: path,
            tempPrefix: "windsurf-state",
            logger: logger
        ) { database in
            var rows: [(key: String, value: String)] = []
            let sql = """
            SELECT key, value FROM ItemTable
            WHERE key LIKE '%windsurf%'
               OR key LIKE '%codeium%'
               OR key LIKE '%quota%'
               OR key LIKE '%planStatus%'
               OR key LIKE '%userStatus%'
            LIMIT \(maxRowsScanned)
            """
            try database.query(sql) { stmt in
                guard let key = ReadOnlySQLite.text(stmt, 0),
                      let value = ReadOnlySQLite.text(stmt, 1),
                      value.utf8.count <= maxValueBytes else { return }
                rows.append((key: key, value: value))
            }
            return rows
        }
    }

    static func parseRows(
        _ rows: [(key: String, value: String)],
        sourcePath: String,
        now: Date
    ) -> ReadResult {
        var sawEncrypted = false
        var sawMalformed = false

        for row in rows {
            let trimmed = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if isEncryptedStorageValue(trimmed) {
                sawEncrypted = true
                continue
            }
            let unwrapped = unwrapJSONStringIfNeeded(trimmed)
            if isEncryptedStorageValue(unwrapped) {
                sawEncrypted = true
                continue
            }
            guard let object = parseJSONObject(from: unwrapped) else {
                if looksLikeQuotaKey(row.key) {
                    sawMalformed = true
                }
                continue
            }
            if let parsed = parseQuotaPayload(object, sourcePath: sourcePath, now: now) {
                return .quota(parsed.quota, parsed.metadata)
            }
        }

        if sawEncrypted {
            return .encrypted(LocalIDEQuotaMetadata(
                providerKey: "windsurf",
                sourcePath: sourcePath,
                lastReadAt: now,
                state: .encrypted
            ))
        }
        if sawMalformed {
            return .unreadable(LocalIDEQuotaMetadata(
                providerKey: "windsurf",
                sourcePath: sourcePath,
                lastReadAt: now,
                state: .unreadable("Malformed Windsurf quota JSON")
            ))
        }
        return .missing(LocalIDEQuotaMetadata(
            providerKey: "windsurf",
            sourcePath: sourcePath,
            lastReadAt: now,
            state: .missing
        ))
    }

    private static func looksLikeQuotaKey(_ key: String) -> Bool {
        let lower = key.lowercased()
        return lower.contains("quota") || lower.contains("planstatus") || lower.contains("userstatus")
    }

    private static func isEncryptedStorageValue(_ value: String) -> Bool {
        let lower = value.lowercased()
        if encryptedPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        if value.hasPrefix("{"),
           let data = value.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (json["type"] as? String)?.lowercased() == "buffer",
           json["data"] is [Any]
        {
            return true
        }
        return false
    }

    private static func unwrapJSONStringIfNeeded(_ value: String) -> String {
        guard value.hasPrefix("\""),
              let data = value.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(String.self, from: data) else { return value }
        return decoded
    }

    private static func resolvedPostOpenSignature(
        preOpen: SQLiteFileSignature?,
        postOpen: SQLiteFileSignature?
    ) -> SQLiteFileSignature? {
        guard let preOpen, let postOpen else { return preOpen }
        if preOpen == postOpen { return preOpen }
        if preOpen.dbMtime == postOpen.dbMtime,
           preOpen.dbSize == postOpen.dbSize,
           (preOpen.walSize ?? 0) == 0,
           postOpen.walSize == 0
        {
            return postOpen
        }
        return preOpen
    }
}

private final class WindsurfQuotaCache: @unchecked Sendable {
    private struct Entry {
        let result: WindsurfLocalQuotaReader.ReadResult
        let signature: SQLiteFileSignature?
        let cachedAt: Date
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func lookup(
        normalizedPath: String,
        currentSignature: SQLiteFileSignature?,
        now: Date,
        missingCacheTTL: TimeInterval
    ) -> WindsurfLocalQuotaReader.ReadResult? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[normalizedPath] else { return nil }
        if let cachedSig = entry.signature, let currentSignature, cachedSig == currentSignature {
            return entry.result
        }
        if entry.signature == nil, currentSignature == nil,
           now.timeIntervalSince(entry.cachedAt) < missingCacheTTL
        {
            return entry.result
        }
        return nil
    }

    func store(
        _ result: WindsurfLocalQuotaReader.ReadResult,
        for normalizedPath: String,
        signature: SQLiteFileSignature?,
        cachedAt: Date
    ) {
        lock.lock()
        entries[normalizedPath] = Entry(result: result, signature: signature, cachedAt: cachedAt)
        lock.unlock()
    }

    func invalidateAll() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}
