import Foundation

/// Diagnostic counters for verifying incremental byte-offset log tailing and queue isolation.
struct LocalRuntimeLogReadMetrics: Equatable, Sendable {
    var cacheHits: Int = 0
    var incrementalReads: Int = 0
    var fullReads: Int = 0
    var totalBytesRead: Int64 = 0
    var executedOnLogQueueCount: Int = 0
    var executedOffLogQueueCount: Int = 0
    var cachedFileCount: Int = 0
}

private struct CachedLogFileState {
    let canonicalPath: String
    let deviceID: Int64
    let inode: UInt64
    let size: Int64
    let mtimeSeconds: Int64
    let mtimeNanoseconds: Int64
    let committedOffset: Int64
    let committedTokens: Int
    let ephemeralTokens: Int
    let committedActiveDate: ISODateKey?
    let dayKey: String

    var totalTokens: Int {
        committedTokens.addingSaturating(ephemeralTokens)
    }

    func matchesUnchanged(
        _ metadata: BoundedFileReader.FileMetadata,
        dayKey: String
    ) -> Bool {
        self.dayKey == dayKey
            && deviceID == metadata.deviceID
            && inode == metadata.inode
            && size == metadata.size
            && mtimeSeconds == metadata.mtimeSeconds
            && mtimeNanoseconds == metadata.mtimeNanoseconds
    }

    func canTailIncrementally(
        with metadata: BoundedFileReader.FileMetadata,
        dayKey: String
    ) -> Bool {
        self.dayKey == dayKey
            && deviceID == metadata.deviceID
            && inode == metadata.inode
            && metadata.size > size
            && committedOffset >= 0
            && committedOffset <= metadata.size
    }
}

/// Stateful incremental byte-offset reader for LM Studio and oMLX log files.
/// Designed to be accessed exclusively on `LocalRuntimeCollector`'s serial utility queue.
final class LocalRuntimeIncrementalLogReader: @unchecked Sendable {
    private var lmStudioFiles: [String: CachedLogFileState] = [:]
    private var lmStudioDayKey: String?
    private var omlxFiles: [String: CachedLogFileState] = [:]
    private var omlxDayKey: String?
    private var metrics = LocalRuntimeLogReadMetrics()

    func recordQueueExecution(isOnLogQueue: Bool) {
        if isOnLogQueue {
            metrics.executedOnLogQueueCount += 1
        } else {
            metrics.executedOffLogQueueCount += 1
        }
    }

    func snapshotMetrics() -> LocalRuntimeLogReadMetrics {
        var snapshot = metrics
        snapshot.cachedFileCount = lmStudioFiles.count + omlxFiles.count
        return snapshot
    }

    func pruneUnmonitored(keeping monitored: Set<LocalRuntimeKind>) {
        if !monitored.contains(.lmstudio) {
            lmStudioFiles.removeAll()
            lmStudioDayKey = nil
        }
        if !monitored.contains(.omlx) {
            omlxFiles.removeAll()
            omlxDayKey = nil
        }
    }

    func readLMStudioDailyTokens(
        logsDirectory: URL,
        now: Date,
        calendar: Calendar
    ) -> Int {
        let dayPrefix = LocalRuntimeLogParser.isoDayKey(for: now, calendar: calendar)
        if lmStudioDayKey != dayPrefix {
            lmStudioFiles.removeAll()
            lmStudioDayKey = dayPrefix
        }

        let candidateFiles = LocalRuntimeLogParser.recentLogFiles(
            in: logsDirectory,
            dayPrefix: dayPrefix,
            now: now,
            calendar: calendar
        )
        var activeKeys = Set<String>()
        var total = 0

        for fileURL in candidateFiles {
            let key = Self.canonicalPath(for: fileURL)
            activeKeys.insert(key)
            let fileMatchesDay = fileURL.lastPathComponent.contains(dayPrefix)
            let tokens = readFileTokens(
                at: fileURL,
                canonicalPath: key,
                dayPrefix: dayPrefix,
                fileMatchesDay: fileMatchesDay,
                cache: &lmStudioFiles
            )
            total = total.addingSaturating(tokens)
        }

        lmStudioFiles = lmStudioFiles.filter { activeKeys.contains($0.key) }
        return total
    }

    func readOMLXDailyTokens(
        logFileURL: URL,
        now: Date,
        calendar: Calendar
    ) -> Int {
        let dayPrefix = LocalRuntimeLogParser.isoDayKey(for: now, calendar: calendar)
        if omlxDayKey != dayPrefix {
            omlxFiles.removeAll()
            omlxDayKey = dayPrefix
        }

        let key = Self.canonicalPath(for: logFileURL)
        let tokens = readFileTokens(
            at: logFileURL,
            canonicalPath: key,
            dayPrefix: dayPrefix,
            fileMatchesDay: false,
            cache: &omlxFiles
        )
        omlxFiles = omlxFiles.filter { $0.key == key }
        return tokens
    }

    private func readFileTokens(
        at fileURL: URL,
        canonicalPath: String,
        dayPrefix: String,
        fileMatchesDay: Bool,
        cache: inout [String: CachedLogFileState]
    ) -> Int {
        guard let metadata = Self.validMetadata(at: fileURL) else {
            cache.removeValue(forKey: canonicalPath)
            return 0
        }

        if let cached = cache[canonicalPath] {
            if cached.matchesUnchanged(metadata, dayKey: dayPrefix) {
                metrics.cacheHits += 1
                return cached.totalTokens
            }
            if cached.canTailIncrementally(with: metadata, dayKey: dayPrefix),
               let updated = tryIncrementalTail(
                   at: fileURL,
                   cached: cached,
                   dayPrefix: dayPrefix,
                   fileMatchesDay: fileMatchesDay
               )
            {
                cache[canonicalPath] = updated
                return updated.totalTokens
            }
        }

        guard let fullState = readFullFile(
            at: fileURL,
            canonicalPath: canonicalPath,
            dayPrefix: dayPrefix,
            fileMatchesDay: fileMatchesDay
        ) else {
            cache.removeValue(forKey: canonicalPath)
            return 0
        }
        cache[canonicalPath] = fullState
        return fullState.totalTokens
    }

    private func tryIncrementalTail(
        at fileURL: URL,
        cached: CachedLogFileState,
        dayPrefix: String,
        fileMatchesDay: Bool
    ) -> CachedLogFileState? {
        guard let readResult = BoundedFileReader.readData(
            at: fileURL,
            fromOffset: cached.committedOffset,
            maxBytes: LocalRuntimeLogParser.maxLogFileBytes,
            followSymlinks: false
        ) else {
            return nil
        }

        let meta = readResult.metadata
        guard meta.deviceID == cached.deviceID, meta.inode == cached.inode, meta.size >= cached.committedOffset else {
            return nil
        }

        metrics.incrementalReads += 1
        metrics.totalBytesRead += Int64(readResult.data.count)

        let parsed = LocalRuntimeLogScanner.scanData(
            readResult.data,
            initialActiveDate: cached.committedActiveDate,
            dayPrefix: dayPrefix,
            fileMatchesDay: fileMatchesDay
        )

        return CachedLogFileState(
            canonicalPath: cached.canonicalPath,
            deviceID: meta.deviceID,
            inode: meta.inode,
            size: meta.size,
            mtimeSeconds: meta.mtimeSeconds,
            mtimeNanoseconds: meta.mtimeNanoseconds,
            committedOffset: cached.committedOffset + Int64(parsed.committedByteCount),
            committedTokens: cached.committedTokens.addingSaturating(parsed.committedTokens),
            ephemeralTokens: parsed.ephemeralTokens,
            committedActiveDate: parsed.committedActiveDate,
            dayKey: dayPrefix
        )
    }

    private func readFullFile(
        at fileURL: URL,
        canonicalPath: String,
        dayPrefix: String,
        fileMatchesDay: Bool
    ) -> CachedLogFileState? {
        guard let readResult = BoundedFileReader.readData(
            at: fileURL,
            fromOffset: 0,
            maxBytes: LocalRuntimeLogParser.maxLogFileBytes,
            followSymlinks: false
        ) else {
            return nil
        }

        metrics.fullReads += 1
        metrics.totalBytesRead += Int64(readResult.data.count)

        let parsed = LocalRuntimeLogScanner.scanData(
            readResult.data,
            initialActiveDate: nil,
            dayPrefix: dayPrefix,
            fileMatchesDay: fileMatchesDay
        )
        let meta = readResult.metadata

        return CachedLogFileState(
            canonicalPath: canonicalPath,
            deviceID: meta.deviceID,
            inode: meta.inode,
            size: meta.size,
            mtimeSeconds: meta.mtimeSeconds,
            mtimeNanoseconds: meta.mtimeNanoseconds,
            committedOffset: Int64(parsed.committedByteCount),
            committedTokens: parsed.committedTokens,
            ephemeralTokens: parsed.ephemeralTokens,
            committedActiveDate: parsed.committedActiveDate,
            dayKey: dayPrefix
        )
    }

    private static func validMetadata(at fileURL: URL) -> BoundedFileReader.FileMetadata? {
        guard let metadata = BoundedFileReader.readMetadata(at: fileURL, followSymlinks: false) else { return nil }
        if metadata.size < 0 || UInt64(metadata.size) > UInt64(LocalRuntimeLogParser.maxLogFileBytes) {
            return nil
        }
        return metadata
    }

    private static func canonicalPath(for url: URL) -> String {
        POSIXFileSecurity.trimmedTrailingSlash(url.standardizedFileURL.path(percentEncoded: false))
    }
}
