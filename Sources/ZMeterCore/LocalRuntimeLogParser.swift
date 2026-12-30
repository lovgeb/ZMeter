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
            ), let text = String(bytes: data, encoding: .utf8) else {
                continue
            }
            let fileMatchesDay = fileURL.lastPathComponent.contains(dayPrefix)
            let tokens = parseDailyTokens(from: text, dayPrefix: dayPrefix, fileMatchesDay: fileMatchesDay)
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
        ), let text = String(bytes: data, encoding: .utf8) else {
            return 0
        }
        let dayPrefix = isoDayKey(for: now, calendar: calendar)
        return parseDailyTokens(from: text, dayPrefix: dayPrefix, fileMatchesDay: false)
    }

    /// Sums token metrics from log text for lines belonging to `dayPrefix` (`YYYY-MM-DD`).
    public static func parseDailyTokens(
        from text: String,
        dayPrefix: String,
        fileMatchesDay: Bool
    ) -> Int {
        var total = 0
        var activeLineDate: String?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if let extractedDate = extractLeadingISODate(from: line) {
                activeLineDate = extractedDate
            }

            let lineMatchesDay: Bool = if let activeLineDate {
                activeLineDate == dayPrefix
            } else {
                fileMatchesDay || line.contains(dayPrefix)
            }
            guard lineMatchesDay else { continue }

            let lineTokens = extractTokensFromLine(line)
            if lineTokens > 0 {
                total = total.addingSaturating(lineTokens)
            }
        }
        return total
    }

    static func isoDayKey(for date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func recentLogFiles(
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

    private static func extractLeadingISODate(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let candidate = trimmed.hasPrefix("[") ? String(trimmed.dropFirst()) : trimmed
        guard candidate.count >= 10 else { return nil }
        let prefix = String(candidate.prefix(10))
        let chars = Array(prefix)
        guard chars[4] == "-", chars[7] == "-" else { return nil }
        let digitIndices = [0, 1, 2, 3, 5, 6, 8, 9]
        guard digitIndices.allSatisfy({ chars[$0].isASCII && chars[$0].isNumber }) else { return nil }
        return prefix
    }

    private static func extractTokensFromLine(_ line: String) -> Int {
        if let total = firstIntegerMetric(in: line, keys: ["total_tokens", "totalTokens"]) {
            return total
        }
        let prompt = firstIntegerMetric(
            in: line,
            keys: ["prompt_tokens", "promptTokens", "input_tokens", "prompt_n"]
        ) ?? 0
        let completion = firstIntegerMetric(
            in: line,
            keys: ["completion_tokens", "completionTokens", "output_tokens", "predicted_n", "generated_tokens"]
        ) ?? 0
        return prompt.addingSaturating(completion)
    }

    private static func firstIntegerMetric(in line: String, keys: [String]) -> Int? {
        for key in keys {
            if let value = extractInteger(afterKey: key, in: line) {
                return value
            }
        }
        return nil
    }

    private static func extractInteger(afterKey key: String, in line: String) -> Int? {
        guard let keyRange = line.range(of: key) else { return nil }
        var index = keyRange.upperBound
        while index < line.endIndex {
            let char = line[index]
            if char == "\"" || char == "'" || char == ":" || char == "=" || char == " " || char == "\t" {
                index = line.index(after: index)
                continue
            }
            break
        }
        let start = index
        while index < line.endIndex, line[index].isASCII, line[index].isNumber {
            index = line.index(after: index)
        }
        guard start < index, let parsed = Int(line[start ..< index]), parsed >= 0 else {
            return nil
        }
        return parsed
    }
}
