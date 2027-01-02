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
    static let dailyWindowDuration: TimeInterval = 86_400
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
            guard let data = unwrapped.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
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

    private static func parseQuotaPayload(
        _ root: [String: Any],
        sourcePath: String,
        now: Date
    ) -> (quota: ProviderQuota, metadata: LocalIDEQuotaMetadata)? {
        let payload = unwrapNestedPayload(root)
        let dailyWindow = parseWindow(
            from: payload,
            nestedKeys: ["daily", "dailyQuota", "daily_quota"],
            percentKeys: ["dailyRemainingPercent", "daily_remaining_percent", "dailyPercentLeft"],
            usedPercentKeys: ["dailyUsedPercent", "daily_used_percent", "dailyPercentUsed"],
            resetKeys: ["dailyResetsAt", "daily_resets_at", "dailyResetAt"]
        )
        let weeklyWindow = parseWindow(
            from: payload,
            nestedKeys: ["weekly", "weeklyQuota", "weekly_quota"],
            percentKeys: ["weeklyRemainingPercent", "weekly_remaining_percent", "weeklyPercentLeft"],
            usedPercentKeys: ["weeklyUsedPercent", "weekly_used_percent", "weeklyPercentUsed"],
            resetKeys: ["weeklyResetsAt", "weekly_resets_at", "weeklyResetAt"]
        )
        let messages = parseCreditBucket(
            from: payload,
            nestedKeys: ["messages", "messageCredits", "promptCredits", "prompt_credits"],
            usedKeys: ["usedPromptCredits", "used_prompt_credits", "usedMessageCredits"],
            remainingKeys: ["remainingPromptCredits", "remaining_prompt_credits", "remainingMessageCredits"],
            limitKeys: [
                "availablePromptCredits",
                "available_prompt_credits",
                "totalPromptCredits",
                "messageCreditLimit"
            ]
        )
        let flowActions = parseCreditBucket(
            from: payload,
            nestedKeys: ["flowActions", "flowCredits", "flow_credits", "flowActionCredits"],
            usedKeys: ["usedFlowCredits", "used_flow_credits", "usedFlowActionCredits"],
            remainingKeys: ["remainingFlowCredits", "remaining_flow_credits", "remainingFlowActionCredits"],
            limitKeys: [
                "availableFlowCredits",
                "available_flow_credits",
                "totalFlowCredits",
                "flowActionCreditLimit"
            ]
        )

        let metrics = buildMetrics(
            daily: dailyWindow,
            weekly: weeklyWindow,
            messages: messages,
            flowActions: flowActions
        )
        guard !metrics.isEmpty else { return nil }

        let plan = extractPlanName(from: payload) ?? extractPlanName(from: root) ?? "Windsurf"
        let quota = ProviderQuota(
            provider: "Windsurf",
            canonicalKey: "windsurf",
            plan: plan,
            sessionRemainingPercent: dailyWindow?.remainingPercent,
            sessionResetsAt: dailyWindow?.resetsAt,
            sessionWindowDuration: dailyWindow != nil ? dailyWindowDuration : nil,
            weeklyRemainingPercent: weeklyWindow?.remainingPercent,
            weeklyResetsAt: weeklyWindow?.resetsAt,
            weeklyWindowDuration: weeklyWindow != nil ? QuotaWindowDuration.weekly : nil,
            metrics: metrics
        )
        let summary = buildSummary(daily: dailyWindow, weekly: weeklyWindow, messages: messages, flow: flowActions)
        let metadata = LocalIDEQuotaMetadata(
            providerKey: "windsurf",
            sourcePath: sourcePath,
            detectedIDE: "Windsurf",
            lastReadAt: now,
            summary: summary,
            state: .healthy
        )
        return (quota, metadata)
    }

    private struct ParsedWindow {
        let remainingPercent: Double
        let resetsAt: Date?
    }

    private struct ParsedCreditBucket {
        let remaining: Double
        let limit: Double?

        var remainingPercent: Double? {
            guard let limit, limit > 0 else { return nil }
            return SafeNumerics.clampedPercent((remaining / limit) * 100.0)
        }

        var formattedLabel: String {
            let remText = formatCredit(remaining)
            if let limit, limit > 0 {
                return "\(remText) / \(formatCredit(limit))"
            }
            return remText
        }
    }

    private static func unwrapNestedPayload(_ root: [String: Any]) -> [String: Any] {
        for key in ["planStatus", "plan_status", "userStatus", "user_status", "quota", "data"] {
            if let nested = root[key] as? [String: Any] {
                return nested
            }
        }
        return root
    }

    private static func parseWindow(
        from dict: [String: Any],
        nestedKeys: [String],
        percentKeys: [String],
        usedPercentKeys: [String],
        resetKeys: [String]
    ) -> ParsedWindow? {
        for key in nestedKeys {
            if let nested = dict[key] as? [String: Any],
               let parsed = parseWindowObject(nested)
            {
                return parsed
            }
        }
        if let remaining = firstPercent(in: dict, keys: percentKeys) {
            return ParsedWindow(remainingPercent: remaining, resetsAt: firstDate(in: dict, keys: resetKeys))
        }
        if let used = firstPercent(in: dict, keys: usedPercentKeys),
           let remaining = SafeNumerics.clampedPercent(100.0 - used)
        {
            return ParsedWindow(remainingPercent: remaining, resetsAt: firstDate(in: dict, keys: resetKeys))
        }
        return nil
    }

    private static func parseWindowObject(_ dict: [String: Any]) -> ParsedWindow? {
        let resetsAt = firstDate(in: dict, keys: ["resetsAt", "resets_at", "resetAt", "reset_at", "nextReset"])
        if let rem = firstPercent(in: dict, keys: ["remainingPercent", "remaining_percent", "percentLeft"]) {
            return ParsedWindow(remainingPercent: rem, resetsAt: resetsAt)
        }
        if let used = firstPercent(in: dict, keys: ["usedPercent", "used_percent", "percentUsed"]),
           let rem = SafeNumerics.clampedPercent(100.0 - used)
        {
            return ParsedWindow(remainingPercent: rem, resetsAt: resetsAt)
        }
        if let limit = firstDouble(in: dict, keys: ["limit", "total", "max", "maximum"]), limit > 0 {
            if let remaining = firstDouble(in: dict, keys: ["remaining", "left", "available"]),
               let pct = SafeNumerics.clampedPercent((remaining / limit) * 100.0)
            {
                return ParsedWindow(remainingPercent: pct, resetsAt: resetsAt)
            }
            if let used = firstDouble(in: dict, keys: ["used", "current"]),
               let pct = SafeNumerics.clampedPercent(((limit - used) / limit) * 100.0)
            {
                return ParsedWindow(remainingPercent: pct, resetsAt: resetsAt)
            }
        }
        return nil
    }

    private static func parseCreditBucket(
        from dict: [String: Any],
        nestedKeys: [String],
        usedKeys: [String],
        remainingKeys: [String],
        limitKeys: [String]
    ) -> ParsedCreditBucket? {
        for key in nestedKeys {
            if let nested = dict[key] as? [String: Any] {
                let limit = firstDouble(in: nested, keys: ["limit", "total", "available", "max", "maximum"])
                if let rem = firstDouble(in: nested, keys: ["remaining", "left"]) {
                    return ParsedCreditBucket(remaining: max(0, rem), limit: limit)
                }
                if let used = firstDouble(in: nested, keys: ["used", "current"]), let limit, limit > 0 {
                    return ParsedCreditBucket(remaining: max(0, limit - used), limit: limit)
                }
            }
        }
        let limit = firstDouble(in: dict, keys: limitKeys)
        if let rem = firstDouble(in: dict, keys: remainingKeys) {
            return ParsedCreditBucket(remaining: max(0, rem), limit: limit)
        }
        if let used = firstDouble(in: dict, keys: usedKeys), let limit, limit > 0 {
            return ParsedCreditBucket(remaining: max(0, limit - used), limit: limit)
        }
        return nil
    }

    private static func buildMetrics(
        daily: ParsedWindow?,
        weekly: ParsedWindow?,
        messages: ParsedCreditBucket?,
        flowActions: ParsedCreditBucket?
    ) -> [QuotaMetricItem] {
        var items: [QuotaMetricItem] = []
        if let daily {
            items.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.daily.rawValue,
                remainingPercent: daily.remainingPercent,
                remainingLabel: nil,
                resetsAt: daily.resetsAt,
                windowDuration: dailyWindowDuration
            ))
        }
        if let weekly {
            items.append(QuotaMetricItem(
                label: "Weekly",
                remainingPercent: weekly.remainingPercent,
                remainingLabel: nil,
                resetsAt: weekly.resetsAt,
                windowDuration: QuotaWindowDuration.weekly
            ))
        }
        if let messages {
            items.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.messages.rawValue,
                remainingPercent: messages.remainingPercent,
                remainingLabel: messages.formattedLabel,
                resetsAt: nil
            ))
        }
        if let flowActions {
            items.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.flowActions.rawValue,
                remainingPercent: flowActions.remainingPercent,
                remainingLabel: flowActions.formattedLabel,
                resetsAt: nil
            ))
        }
        return items
    }

    private static func buildSummary(
        daily: ParsedWindow?,
        weekly: ParsedWindow?,
        messages: ParsedCreditBucket?,
        flow: ParsedCreditBucket?
    ) -> String {
        if daily != nil, weekly != nil {
            return "Daily & Weekly credits"
        }
        if daily != nil {
            return "Daily credits"
        }
        if weekly != nil {
            return "Weekly credits"
        }
        if messages != nil || flow != nil {
            return "Message & Flow credits"
        }
        return "Local IDE state"
    }

    private static func extractPlanName(from dict: [String: Any]) -> String? {
        for key in ["planName", "plan_name", "plan", "tier", "planTier"] {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
            if let planInfo = dict[key] as? [String: Any],
               let name = planInfo["planName"] as? String ?? planInfo["name"] as? String
            {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func firstPercent(in dict: [String: Any], keys: [String]) -> Double? {
        guard let raw = firstDouble(in: dict, keys: keys) else { return nil }
        return SafeNumerics.clampedPercent(raw)
    }

    private static func firstDouble(in dict: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let num = raw as? NSNumber {
                let val = num.doubleValue
                if val.isFinite { return val }
            }
            if let str = raw as? String, let val = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)),
               val.isFinite
            {
                return val
            }
        }
        return nil
    }

    private static func firstDate(in dict: [String: Any], keys: [String]) -> Date? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let str = raw as? String, let date = QuotaParser.parseDate(str) {
                return date
            }
            if let num = raw as? NSNumber {
                let seconds = num.doubleValue
                if seconds.isFinite, seconds > 1_000_000_000 {
                    let epoch = seconds > 10_000_000_000 ? seconds / 1000.0 : seconds
                    return Date(timeIntervalSince1970: epoch)
                }
            }
        }
        return nil
    }

    private static func formatCredit(_ value: Double) -> String {
        let clamped = value.isFinite ? max(0, value) : 0
        if clamped.rounded() == clamped {
            return String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), clamped)
        }
        return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), clamped)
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
