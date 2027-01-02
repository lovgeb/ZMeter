import Foundation

/// Reads JetBrains AI Assistant quotas from local IDE `options/AIAssistantQuotaManager2.xml`
/// files and bounded `idea.log` tails across JetBrains IDEs and Android Studio with zero auth.
public enum JetBrainsAIQuotaReader {
    public enum ReadResult: Equatable, Sendable {
        case quota(ProviderQuota, LocalIDEQuotaMetadata)
        case missing(LocalIDEQuotaMetadata)
        case unreadable(LocalIDEQuotaMetadata)

        public var metadata: LocalIDEQuotaMetadata {
            switch self {
            case let .quota(_, meta), let .missing(meta), let .unreadable(meta):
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

    public static let maxXMLBytes = 1024 * 1024
    public static let maxLogTailBytes = 256 * 1024
    static let monthlyWindowDuration: TimeInterval = 30 * 86_400

    public static var defaultConfigRoots: [URL] {
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support")
        return [
            appSupport.appending(component: "JetBrains", directoryHint: .isDirectory),
            appSupport.appending(component: "Google", directoryHint: .isDirectory)
        ]
    }

    public static var defaultLogRoots: [URL] {
        let logs = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs")
        return [
            logs.appending(component: "JetBrains", directoryHint: .isDirectory),
            logs.appending(component: "Google", directoryHint: .isDirectory)
        ]
    }

    /// Scans all installed JetBrains IDE and Android Studio configuration directories,
    /// selects the most recently updated `AIAssistantQuotaManager2.xml`, and merges fresher
    /// quota updates from `idea.log` when available.
    public static func readQuota(
        configRoots: [URL] = defaultConfigRoots,
        logRoots: [URL] = defaultLogRoots,
        now: Date = Date()
    ) -> ReadResult {
        let candidates = discoverQuotaFiles(in: configRoots)
        guard !candidates.isEmpty else {
            return .missing(LocalIDEQuotaMetadata(
                providerKey: "jetbrains-ai",
                sourcePath: nil,
                lastReadAt: now,
                state: .missing
            ))
        }

        var lastError: String?
        var lastPath: String?
        for candidate in candidates {
            lastPath = candidate.xmlURL.path(percentEncoded: false)
            do {
                var parsed = try parseQuotaXML(at: candidate.xmlURL)
                if let logUpdate = readFresherLogUpdate(
                    ideDirectoryName: candidate.ideDirectoryName,
                    xmlModifiedAt: candidate.modifiedAt,
                    logRoots: logRoots
                ) {
                    parsed = parsed.applying(logUpdate)
                }
                let quota = buildProviderQuota(from: parsed)
                let metadata = LocalIDEQuotaMetadata(
                    providerKey: "jetbrains-ai",
                    sourcePath: candidate.xmlURL.path(percentEncoded: false),
                    detectedIDE: formatIDEDisplayName(candidate.ideDirectoryName),
                    lastReadAt: now,
                    summary: buildSummary(from: parsed),
                    state: .healthy
                )
                return .quota(quota, metadata)
            } catch {
                lastError = ZMeterLogger.redact(error.localizedDescription)
            }
        }

        return .unreadable(LocalIDEQuotaMetadata(
            providerKey: "jetbrains-ai",
            sourcePath: lastPath,
            lastReadAt: now,
            state: .unreadable(lastError ?? "Malformed AIAssistantQuotaManager2.xml")
        ))
    }

    struct QuotaFileCandidate {
        let ideDirectoryName: String
        let xmlURL: URL
        let modifiedAt: Date
    }

    static func discoverQuotaFiles(in configRoots: [URL]) -> [QuotaFileCandidate] {
        let fileManager = FileManager.default
        var candidates: [QuotaFileCandidate] = []

        for root in configRoots {
            let rootName = root.lastPathComponent
            let requiresAndroidPrefix = rootName.caseInsensitiveCompare("Google") == .orderedSame
            guard let children = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for dir in children {
                let dirName = dir.lastPathComponent
                if requiresAndroidPrefix, !dirName.hasPrefix("AndroidStudio") {
                    continue
                }
                let xmlURL = dir
                    .appending(component: "options", directoryHint: .isDirectory)
                    .appending(component: "AIAssistantQuotaManager2.xml")
                let xmlPath = xmlURL.path(percentEncoded: false)
                guard fileManager.isReadableFile(atPath: xmlPath),
                      let attrs = try? fileManager.attributesOfItem(atPath: xmlPath),
                      let modifiedAt = attrs[.modificationDate] as? Date else { continue }
                candidates.append(QuotaFileCandidate(
                    ideDirectoryName: dirName,
                    xmlURL: xmlURL,
                    modifiedAt: modifiedAt
                ))
            }
        }

        return candidates.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.xmlURL.path(percentEncoded: false) < rhs.xmlURL.path(percentEncoded: false)
        }
    }

    struct ParsedQuotaState {
        var planType: String?
        var maximum: Double
        var current: Double
        var topUpCredits: Double?
        var refillDate: Date?

        var remaining: Double {
            max(0, maximum - current)
        }

        var remainingPercent: Double? {
            guard maximum > 0 else { return nil }
            return SafeNumerics.clampedPercent((remaining / maximum) * 100.0)
        }

        func applying(_ update: LogQuotaUpdate) -> ParsedQuotaState {
            var copy = self
            if let maximum = update.maximum, maximum > 0 {
                copy.maximum = maximum
            }
            if let current = update.current {
                copy.current = max(0, current)
            }
            if let topUp = update.topUpCredits {
                copy.topUpCredits = max(0, topUp)
            }
            if let refillDate = update.refillDate {
                copy.refillDate = refillDate
            }
            return copy
        }
    }

    struct LogQuotaUpdate {
        let timestamp: Date
        let current: Double?
        let maximum: Double?
        let topUpCredits: Double?
        let refillDate: Date?
    }

    enum ReaderError: Error {
        case fileTooLarge
        case unreadableXML
        case missingQuotaInfo
    }

    static func parseQuotaXML(at url: URL) throws -> ParsedQuotaState {
        let path = url.path(percentEncoded: false)
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > maxXMLBytes {
            throw ReaderError.fileTooLarge
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maxXMLBytes else { throw ReaderError.fileTooLarge }
        return try parseQuotaXMLData(data)
    }

    static func parseQuotaXMLData(_ data: Data) throws -> ParsedQuotaState {
        let delegate = QuotaXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw ReaderError.unreadableXML
        }
        guard let quotaInfoRaw = delegate.options["quotaInfo"],
              let quotaJSON = parseJSONObject(from: quotaInfoRaw) else {
            throw ReaderError.missingQuotaInfo
        }
        guard let maximum = parseDouble(quotaJSON["maximum"]), maximum > 0 else {
            throw ReaderError.missingQuotaInfo
        }
        let current = parseCurrentUsage(from: quotaJSON, maximum: maximum)
        let planType = (quotaJSON["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let topUp = parseTopUpCredits(from: quotaJSON)

        var refillDate = QuotaParser.parseDate(quotaJSON["until"] as? String)
        if let nextRefillRaw = delegate.options["nextRefill"],
           let refillJSON = parseJSONObject(from: nextRefillRaw),
           let parsedNext = QuotaParser.parseDate(refillJSON["next"] as? String)
        {
            refillDate = parsedNext
        }

        return ParsedQuotaState(
            planType: planType,
            maximum: maximum,
            current: current,
            topUpCredits: topUp,
            refillDate: refillDate
        )
    }

    private static func parseCurrentUsage(from json: [String: Any], maximum: Double) -> Double {
        if let current = parseDouble(json["current"]) {
            return max(0, current)
        }
        if let remaining = parseDouble(json["remaining"]) {
            return max(0, maximum - remaining)
        }
        return 0
    }

    private static func parseTopUpCredits(from json: [String: Any]) -> Double? {
        if let tariff = json["tariffQuota"] as? [String: Any],
           let available = parseDouble(tariff["available"]),
           available > 0
        {
            return available
        }
        for key in ["topUpCredits", "topUp", "extraCredits", "top_up_credits"] {
            if let value = parseDouble(json[key]), value > 0 {
                return value
            }
        }
        return nil
    }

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
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }

    static func parseLogTail(_ content: String, newerThan baseline: Date) -> LogQuotaUpdate? {
        var latest: LogQuotaUpdate?
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard line.localizedCaseInsensitiveContains("quota") else { continue }
            guard let timestamp = parseLogTimestamp(from: line), timestamp > baseline else { continue }
            guard let update = parseLogQuotaFields(from: line, timestamp: timestamp) else { continue }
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

    private static func buildProviderQuota(from state: ParsedQuotaState) -> ProviderQuota {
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

    private static func buildSummary(from state: ParsedQuotaState) -> String {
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

    private static func parseJSONObject(from raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json
    }

    private static func parseDouble(_ raw: Any?) -> Double? {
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

private final class QuotaXMLParserDelegate: NSObject, XMLParserDelegate {
    var options: [String: String] = [:]

    func parser(
        _: XMLParser,
        didStartElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName == "option",
              let name = attributeDict["name"],
              let value = attributeDict["value"] else { return }
        options[name] = value
    }
}
