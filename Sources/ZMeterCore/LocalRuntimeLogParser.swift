import Foundation

/// Bounded local server log parser for extracting daily local token counts from
/// LM Studio (`~/.lmstudio/server-logs`) and oMLX (`~/.omlx/logs/server.log`).
public enum LocalRuntimeLogParser {
    public static let maxLogFileBytes = 2 * 1024 * 1024
    public static let maxScannedLogFiles = 8

    public static var defaultLMStudioLogsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".lmstudio/server-logs", directoryHint: .isDirectory)
    }

    public static var defaultOMLXLogFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".omlx/logs/server.log", directoryHint: .notDirectory)
    }

    public static func parseLMStudioDailyTokens(
        logsDirectory: URL = defaultLMStudioLogsDirectory,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        let dayPrefix = isoDayKey(for: now, calendar: calendar)
        let candidateFiles = recentLogFiles(in: logsDirectory, dayPrefix: dayPrefix, now: now, calendar: calendar)
        var total = 0
        for fileURL in candidateFiles {
            guard let data = BoundedFileReader.readData(
                at: fileURL,
                maxBytes: maxLogFileBytes,
                followSymlinks: false
            ) else {
                continue
            }
            let fileMatchesDay = fileURL.lastPathComponent.contains(dayPrefix)
            let tokens = LocalRuntimeLogScanner.scanData(
                data,
                initialActiveDate: nil,
                dayPrefix: dayPrefix,
                fileMatchesDay: fileMatchesDay
            ).totalTokens
            total = total.addingSaturating(tokens)
        }
        return total
    }

    public static func parseOMLXDailyTokens(
        logFileURL: URL = defaultOMLXLogFile,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        guard let data = BoundedFileReader.readData(
            at: logFileURL,
            maxBytes: maxLogFileBytes,
            followSymlinks: false
        ) else {
            return 0
        }
        let dayPrefix = isoDayKey(for: now, calendar: calendar)
        return LocalRuntimeLogScanner.scanData(
            data,
            initialActiveDate: nil,
            dayPrefix: dayPrefix,
            fileMatchesDay: false
        ).totalTokens
    }

    /// Sums token metrics from log text for lines belonging to `dayPrefix` (`YYYY-MM-DD`).
    public static func parseDailyTokens(
        from text: String,
        dayPrefix: String,
        fileMatchesDay: Bool
    ) -> Int {
        LocalRuntimeLogScanner.scanString(
            text,
            dayPrefix: dayPrefix,
            fileMatchesDay: fileMatchesDay
        )
    }

    static func isoDayKey(for date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func recentLogFiles(
        in directory: URL,
        dayPrefix: String,
        now: Date,
        calendar: Calendar
    ) -> [URL] {
        let fileManager = FileManager.default
        let dirPath = directory.path(percentEncoded: false)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: dirPath, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        let monthPrefix = String(dayPrefix.prefix(7))
        var searchDirs = [directory]
        let monthSubdir = directory.appending(component: monthPrefix, directoryHint: .isDirectory)
        var subIsDir: ObjCBool = false
        if fileManager.fileExists(atPath: monthSubdir.path(percentEncoded: false), isDirectory: &subIsDir),
           subIsDir.boolValue
        {
            searchDirs.append(monthSubdir)
        }

        var files: [(url: URL, mtime: Date)] = []
        for searchDir in searchDirs {
            guard let items = try? fileManager.contentsOfDirectory(
                at: searchDir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for item in items {
                let ext = item.pathExtension.lowercased()
                guard ext == "log" || ext == "jsonl" || ext == "txt" else { continue }
                let values = try? item.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile != false else { continue }
                let mtime = values?.contentModificationDate ?? .distantPast
                if item.lastPathComponent.contains(dayPrefix) || calendar.isDate(mtime, inSameDayAs: now) {
                    files.append((item, mtime))
                }
            }
        }

        return files
            .sorted { $0.mtime > $1.mtime }
            .prefix(maxScannedLogFiles)
            .map(\.url)
    }
}
