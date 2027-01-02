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
    static let monthlyWindowDuration: TimeInterval = 30 * 86400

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
            guard POSIXFileSecurity.statVerifiedDirectory(
                path: root.path(percentEncoded: false),
                followSymlinks: false
            ) != nil else { continue }
            let rootName = root.lastPathComponent
            let requiresAndroidPrefix = rootName.caseInsensitiveCompare("Google") == .orderedSame
            guard let children = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for dir in children {
                let dirName = dir.lastPathComponent
                if requiresAndroidPrefix, !dirName.hasPrefix("AndroidStudio") {
                    continue
                }
                guard POSIXFileSecurity.statVerifiedDirectory(
                    path: dir.path(percentEncoded: false),
                    followSymlinks: false
                ) != nil else { continue }
                let optionsDir = dir.appending(component: "options", directoryHint: .isDirectory)
                guard POSIXFileSecurity.statVerifiedDirectory(
                    path: optionsDir.path(percentEncoded: false),
                    followSymlinks: false
                ) != nil else { continue }
                let xmlURL = optionsDir.appending(component: "AIAssistantQuotaManager2.xml")
                guard let metadata = BoundedFileReader.readMetadata(at: xmlURL, followSymlinks: false) else {
                    continue
                }
                let modifiedAt = Date(
                    timeIntervalSince1970: Double(metadata.mtimeSeconds)
                        + Double(metadata.mtimeNanoseconds) / 1_000_000_000
                )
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
        guard let data = BoundedFileReader.readData(
            at: url,
            maxBytes: maxXMLBytes,
            followSymlinks: false
        ) else {
            throw ReaderError.unreadableXML
        }
        return try parseQuotaXMLData(data)
    }

    static func parseQuotaXMLData(_ data: Data) throws -> ParsedQuotaState {
        let delegate = QuotaXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw ReaderError.unreadableXML
        }
        let quotaJSON = delegate.options["quotaInfo"].flatMap(parseJSONObject(from:))
        guard let quotaJSON, let maximum = parseDouble(quotaJSON["maximum"]), maximum > 0 else {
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
        if let topUp = json["topUpQuota"] as? [String: Any],
           let available = parseDouble(topUp["available"]),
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
