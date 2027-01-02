import Foundation

extension JetBrainsAIQuotaReader {
    static func readFresherLogUpdate(
        ideDirectoryName: String,
        xmlModifiedAt: Date,
        logRoots: [URL]
    ) -> LogQuotaUpdate? {
        let fileManager = FileManager.default
        var newestUpdate: LogQuotaUpdate?

        for root in logRoots {
            let logURL = root
                .appending(component: ideDirectoryName, directoryHint: .isDirectory)
                .appending(component: "idea.log")
            let logPath = logURL.path(percentEncoded: false)
            guard fileManager.isReadableFile(atPath: logPath),
                  let tail = readBoundedTail(at: logURL, maxBytes: maxLogTailBytes),
                  let update = parseLogTail(tail, newerThan: xmlModifiedAt) else { continue }
            if let existing = newestUpdate {
                if update.timestamp > existing.timestamp {
                    newestUpdate = update
                }
            } else {
                newestUpdate = update
            }
        }
        return newestUpdate
    }

    static func readBoundedTail(at url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd() else { return nil }
        let limit = UInt64(max(0, maxBytes))
        let offset = fileSize > limit ? fileSize - limit : 0
        do {
            try handle.seek(toOffset: offset)
            let data = try handle.readToEnd() ?? Data()
            var start = data.startIndex
            if offset > 0 {
                while start < data.endIndex, (data[start] & 0xC0) == 0x80 {
                    start = data.index(after: start)
                }
            }
            return String(bytes: data[start...], encoding: .utf8)
        } catch {
            return nil
        }
    }

    static func parseLogTail(_ content: String, newerThan baseline: Date) -> LogQuotaUpdate? {
        var latest: LogQuotaUpdate?
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard line.localizedCaseInsensitiveContains("quota"),
                  let timestamp = parseLogTimestamp(from: line),
                  timestamp > baseline,
                  let update = parseLogQuotaFields(from: line, timestamp: timestamp) else { continue }
            if let existing = latest {
                if update.timestamp >= existing.timestamp {
                    latest = update
                }
            } else {
                latest = update
            }
        }
        return latest
    }

    private static func parseLogTimestamp(from line: String) -> Date? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 19 else { return nil }
        let prefix = String(trimmed.prefix(19))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: prefix)
    }

    private static func parseLogQuotaFields(from line: String, timestamp: Date) -> LogQuotaUpdate? {
        let current = extractNumber(matching: #"(?:current|used)\s*[=:]\s*([0-9]+(?:\.[0-9]+)?)"#, in: line)
        let maximum = extractNumber(matching: #"(?:maximum|max|limit)\s*[=:]\s*([0-9]+(?:\.[0-9]+)?)"#, in: line)
        let topUp = extractNumber(
            matching: #"(?:topUp|top_up|available|extraCredits)\s*[=:]\s*([0-9]+(?:\.[0-9]+)?)"#,
            in: line
        )
        guard current != nil || maximum != nil || topUp != nil else { return nil }
        return LogQuotaUpdate(
            timestamp: timestamp,
            current: current,
            maximum: maximum,
            topUpCredits: topUp,
            refillDate: nil
        )
    }

    private static func extractNumber(matching pattern: String, in text: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else { return nil }
        let raw = String(text[captureRange])
        guard let value = Double(raw), value.isFinite else { return nil }
        return value
    }

    static func buildProviderQuota(from state: ParsedQuotaState) -> ProviderQuota {
        let remainingLabel = "\(formatCredit(state.remaining)) / \(formatCredit(state.maximum)) credits left"
        var metrics = [
            QuotaMetricItem(
                label: DirectAPIMetricLabel.monthly.rawValue,
                remainingPercent: state.remainingPercent,
                remainingLabel: remainingLabel,
                resetsAt: state.refillDate,
                windowDuration: monthlyWindowDuration
            )
        ]
        if let topUp = state.topUpCredits, topUp > 0 {
            metrics.append(QuotaMetricItem(
                label: DirectAPIMetricLabel.topUp.rawValue,
                remainingPercent: nil,
                remainingLabel: "\(formatCredit(topUp)) credits",
                resetsAt: nil
            ))
        }
        let plan = formatPlanName(state.planType)
        return ProviderQuota(
            provider: "JetBrains AI",
            canonicalKey: "jetbrains-ai",
            plan: plan,
            sessionRemainingPercent: state.remainingPercent,
            sessionResetsAt: state.refillDate,
            sessionWindowDuration: monthlyWindowDuration,
            weeklyRemainingPercent: nil,
            weeklyResetsAt: nil,
            metrics: metrics
        )
    }

    static func buildSummary(from state: ParsedQuotaState) -> String {
        if let topUp = state.topUpCredits, topUp > 0 {
            return "Monthly & Top-up credits"
        }
        return "Monthly credits"
    }

    static func formatIDEDisplayName(_ directoryName: String) -> String {
        let knownPrefixes: [(prefix: String, label: String)] = [
            ("IntelliJIdea", "IntelliJ IDEA"),
            ("IdeaIC", "IntelliJ IDEA CE"),
            ("PyCharmCE", "PyCharm CE"),
            ("PyCharm", "PyCharm"),
            ("WebStorm", "WebStorm"),
            ("Rider", "Rider"),
            ("GoLand", "GoLand"),
            ("CLion", "CLion"),
            ("PhpStorm", "PhpStorm"),
            ("RubyMine", "RubyMine"),
            ("DataGrip", "DataGrip"),
            ("AndroidStudio", "Android Studio")
        ]
        for entry in knownPrefixes where directoryName.hasPrefix(entry.prefix) {
            let suffix = directoryName.dropFirst(entry.prefix.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return suffix.isEmpty ? entry.label : "\(entry.label) \(suffix)"
        }
        return directoryName
    }

    private static func formatPlanName(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "Pro" }
        switch raw.lowercased() {
        case "pro", "ai_pro": return "Pro"
        case "ultimate", "ai_ultimate": return "Ultimate"
        case "enterprise", "ai_enterprise": return "Enterprise"
        case "free", "trial": return raw.prefix(1).uppercased() + raw.dropFirst().lowercased()
        default: return raw
        }
    }

    static func parseJSONObject(from raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json
    }

    static func parseDouble(_ raw: Any?) -> Double? {
        if let num = raw as? NSNumber {
            let val = num.doubleValue
            return val.isFinite ? val : nil
        }
        if let str = raw as? String,
           let val = Double(str.trimmingCharacters(in: .whitespacesAndNewlines)),
           val.isFinite
        {
            return val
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
}
