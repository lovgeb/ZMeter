import Foundation

extension AntigravityReader {
    func loadTokscaleWatermarks(at url: URL, cached: AntigravityManifestCache?) -> AntigravityManifestOutcome {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            let missingSignature = AntigravityManifestSignature(exists: false, mtime: .distantPast, size: 0)
            if let cached, cached.signature == missingSignature {
                return .unchanged(cached.watermarks)
            }
            return .updated(AntigravityManifestCache(signature: missingSignature, watermarks: [:]))
        }

        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let signature = AntigravityManifestSignature(
            exists: true,
            mtime: values?.contentModificationDate ?? .distantPast,
            size: values?.fileSize ?? 0
        )
        if let cached, cached.signature == signature {
            return .unchanged(cached.watermarks)
        }

        let maxBytes = BoundedFileReader.maxAntigravityManifestBytes
        let data = BoundedFileReader.readData(at: url, maxBytes: maxBytes)
        let manifest = data.flatMap { try? JSONDecoder().decode(AntigravityManifestFile.self, from: $0) }
        guard let manifest else {
            if let cached, cached.signature.exists {
                return .unchanged(cached.watermarks)
            }
            return .readError
        }

        var map: [String: Date] = [:]
        for session in manifest.sessions ?? [] {
            if let modifiedMillis = session.lastModifiedMs {
                map[session.sessionId] = Date(timeIntervalSince1970: Double(modifiedMillis) / 1000.0)
            } else {
                map[session.sessionId] = .distantFuture
            }
        }
        return .updated(AntigravityManifestCache(signature: signature, watermarks: map))
    }

    // swiftlint:disable:next function_parameter_count
    func tailParse(
        _ file: URL,
        existing: CachedSession?,
        stat: TranscriptFileStat,
        minTimestamp: Double?,
        window: TranscriptCacheWindow,
        dates: ReaderDateParsers
    ) -> CachedSession? {
        var latestModelDate = existing?.latestModelDate
        var latestModel = existing?.latestModel
        var lastModel = existing?.lastModel

        guard let result = TranscriptTailParser(dates: dates).parse(
            file,
            existing: existing,
            window: window,
            prefilter: { $0.range(of: Self.inputNeedle) != nil || $0.range(of: Self.outputNeedle) != nil },
            extract: { entry in
                if let modelName = entry["model"] as? String, !modelName.isEmpty { lastModel = modelName }
                let input = SafeNumerics.clampNonNegative((entry["input_tokens"] as? NSNumber)?.intValue ?? 0)
                let output = SafeNumerics.clampNonNegative((entry["output_tokens"] as? NSNumber)?.intValue ?? 0)
                let cacheRead = SafeNumerics.clampNonNegative((entry["cache_read_tokens"] as? NSNumber)?.intValue ?? 0)
                let step = SafeNumerics.sumSaturating(input, output, cacheRead)
                guard step > 0, let stamp = entry["created_at"] as? String, let date = dates.parseISO8601(stamp) else {
                    return nil
                }
                let tsSec = date.timeIntervalSince1970
                if let minTimestamp, tsSec <= minTimestamp { return nil }

                // CHECKPOINT rows omit `model`; inherit the most recent model in the same transcript.
                let rawModel = (entry["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? lastModel ?? "unknown"
                if rawModel != "unknown", tsSec >= (latestModelDate ?? -Double.infinity) {
                    latestModelDate = tsSec
                    latestModel = rawModel
                }
                let usage = DayModelUsage(messages: 1, input: input, output: output, cacheRead: cacheRead)
                return TranscriptTailRecord(date: date, rawModel: rawModel, usage: usage)
            }
        ) else { return nil }

        return CachedSession(
            mtime: stat.mtimeSec, size: stat.size, offset: result.offset, minTimestamp: minTimestamp,
            lastModel: lastModel, daily: result.daily, last: result.last,
            latestModelDate: latestModelDate, latestModel: latestModel,
            hourTokens: result.hourTokens, hourMessages: result.hourMessages, hourStamp: result.hourStamp
        )
    }

    /// Lightweight read-only check on `conversation_summaries.db` so long tool
    /// executions or thinking phases keep Antigravity lit on the working card.
    func probeRunningSession(
        dbURL: URL,
        cached: AntigravitySummariesState?,
        now: Date
    ) -> AntigravitySummariesProbe {
        let dbPath = dbURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: dbPath) else {
            return AntigravitySummariesProbe(
                isActive: false, openedDatabase: false, nextCache: nil, shouldClearCache: true
            )
        }

        let currentSignature = ReadOnlySQLite.fileSignature(at: dbPath)
        if let currentSignature, let cached, cached.signature == currentSignature {
            return AntigravitySummariesProbe(
                isActive: isWithinActiveWindow(cached.latestActiveModified, now: now),
                openedDatabase: false,
                nextCache: nil,
                shouldClearCache: false
            )
        }

        let sql = """
        SELECT MAX(datetime(last_modified_time))
        FROM conversation_summaries
        WHERE (status = 'CASCADE_RUN_STATUS_RUNNING' OR not_fully_idle = 1)
          AND datetime(last_modified_time) IS NOT NULL
        """
        let formatter = Self.makeSQLiteDateFormatter()
        let latestModified: Date?
        do {
            latestModified = try ReadOnlySQLite.withDatabase(at: dbPath, tempPrefix: "agy-sum") { database in
                var normalized: String?
                try database.query(sql) { stmt in
                    normalized = ReadOnlySQLite.text(stmt, 0)
                }
                return normalized.flatMap { formatter.date(from: $0) }
            }
        } catch {
            return AntigravitySummariesProbe(
                isActive: false, openedDatabase: true, nextCache: nil, shouldClearCache: false
            )
        }

        let nextCache = currentSignature.map {
            AntigravitySummariesState(signature: $0, latestActiveModified: latestModified)
        }
        return AntigravitySummariesProbe(
            isActive: isWithinActiveWindow(latestModified, now: now),
            openedDatabase: true,
            nextCache: nextCache,
            shouldClearCache: false
        )
    }

    static func makeSQLiteDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    func isWithinActiveWindow(_ modified: Date?, now: Date) -> Bool {
        guard let modified else { return false }
        return modified >= now.addingTimeInterval(-Self.activeWindow)
    }
}
