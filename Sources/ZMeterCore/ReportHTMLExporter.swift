import Foundation

/// Hourly token and message telemetry for a single local calendar day (`YYYY-MM-DD`) and hour (`0...23`).
public struct ReportHTMLHourlyPoint: Codable, Equatable, Sendable {
    public let date: String
    public let hour: Int
    public let tokens: Int
    public let messages: Int

    public init(date: String, hour: Int, tokens: Int, messages: Int = 0) {
        self.date = date
        self.hour = hour
        self.tokens = tokens
        self.messages = messages
    }

    /// Parses `HourlyJSON.Entry` items (e.g. `"2026-10-14 14:00"` or `"2026-10-14T14:00:00Z"`)
    /// into deduplicated hourly points.
    public static func fromHourlyEntries(_ entries: [HourlyJSON.Entry]) -> [ReportHTMLHourlyPoint] {
        var seen = Set<String>()
        var points: [ReportHTMLHourlyPoint] = []
        for entry in entries where entry.tokens > 0 {
            let dedupKey = "\(entry.hour)|\(entry.clients.sorted().joined(separator: ","))|\(entry.tokens)"
            guard seen.insert(dedupKey).inserted, let parsed = parseDateAndHour(entry.hour) else { continue }
            points.append(ReportHTMLHourlyPoint(
                date: parsed.date,
                hour: parsed.hour,
                tokens: entry.tokens,
                messages: entry.messageCount ?? 0
            ))
        }
        return points
    }

    private static func parseDateAndHour(_ raw: String) -> (date: String, hour: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 13 else { return nil }
        let datePart = String(trimmed.prefix(10))
        let sepIndex = trimmed.index(trimmed.startIndex, offsetBy: 10)
        let sep = trimmed[sepIndex]
        guard sep == " " || sep == "T" else { return nil }
        let hourStart = trimmed.index(after: sepIndex)
        let hourEnd = trimmed.index(hourStart, offsetBy: 2)
        guard let hour = Int(trimmed[hourStart ..< hourEnd]), (0 ... 23).contains(hour) else {
            return nil
        }
        return (date: datePart, hour: hour)
    }
}

/// Configuration for `ReportHTMLExporter.generateHTML(for:options:)`.
public struct ReportHTMLOptions: Sendable {
    public var previousReportKey: String?
    public var comparison: SamePointComparison?
    public var dailyContributions: [NormalizedDay]
    public var hourlyPoints: [ReportHTMLHourlyPoint]
    public var generatedAt: Date
    public var calendar: Calendar
    public var chinese: Bool

    public init(
        previousReportKey: String? = nil,
        comparison: SamePointComparison? = nil,
        dailyContributions: [NormalizedDay] = [],
        hourlyPoints: [ReportHTMLHourlyPoint] = [],
        generatedAt: Date = Date(),
        calendar: Calendar = .current,
        chinese: Bool = prefersChinese
    ) {
        self.previousReportKey = previousReportKey
        self.comparison = comparison
        self.dailyContributions = dailyContributions
        self.hourlyPoints = hourlyPoints
        self.generatedAt = generatedAt
        self.calendar = calendar
        self.chinese = chinese
    }
}

/// Generates a 100% self-contained, offline interactive UTF-8 HTML report
/// with inline CSS, inline SVG charts, embedded vanilla JavaScript, Light/Dark
/// theming, and a readable `<noscript>` fallback.
public enum ReportHTMLExporter {
    static let paletteHex: [String] = [
        "#2563eb", "#006c49", "#bc4800", "#7c3aed",
        "#0891b2", "#d97706", "#db2777", "#4f46e5"
    ]

    public static func generateHTML(
        for report: some ReportData,
        options: ReportHTMLOptions = ReportHTMLOptions()
    ) -> String {
        let payload = buildPayload(for: report, options: options)
        let jsonText = encodePayloadJSON(payload)
        return renderDocument(report: report, payload: payload, escapedJSON: jsonText)
    }

    public static func generateData(
        for report: some ReportData,
        options: ReportHTMLOptions = ReportHTMLOptions()
    ) throws -> Data {
        let html = generateHTML(for: report, options: options)
        guard let data = html.data(using: .utf8) else {
            throw ReportExportError.htmlEncodingFailed
        }
        return data
    }

    /// Strictly escapes HTML special characters so user-controlled strings cannot inject markup.
    public static func escapeHTML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for char in text {
            switch char {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(char)
            }
        }
        return out
    }

    /// Escapes a serialized JSON string for safe embedding inside a `<script>` element.
    public static func escapeScriptJSON(_ json: String) -> String {
        json
            .replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "&", with: "\\u0026")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    // MARK: - Internal Payload Types

    struct HTMLPayload: Encodable {
        let lang: String
        let eyebrow: String
        let title: String
        let key: String
        let isWeekly: Bool
        let generatedLabel: String
        let totalTokens: Int
        let totalMessages: Int
        let activeDays: Int
        let cacheRead: Int
        let cacheReadPercent: Int?
        let deltaBadge: String?
        let deltaPositive: Bool
        let deltaNeutral: Bool
        let topAgentName: String?
        let topAgentShare: Int?
        let topModelName: String?
        let peakDayLabel: String?
        let peakDayTokens: Int
        let palette: [String]
        let agentNames: [String: String]
        let days: [HTMLDayItem]
        let agents: [HTMLAgentRow]
        let models: [HTMLModelRow]
        let labels: HTMLLabels
    }

    struct HTMLDayItem: Encodable {
        let date: String
        let shortLabel: String
        let longLabel: String
        let tokens: Int
        let messages: Int
        let upcoming: Bool
        let byAgent: [HTMLSeriesValue]
        let byModel: [HTMLSeriesValue]
        let hourly: [Int]?
    }

    struct HTMLSeriesValue: Encodable {
        let id: String
        let label: String
        let tokens: Int
    }

    struct HTMLAgentRow: Encodable {
        let id: String
        let name: String
        let tokens: Int
        let messages: Int?
        let activeDays: Int
        let share: Double
        let color: String
    }

    struct HTMLModelRow: Encodable {
        let model: String
        let tokens: Int
        let cacheRead: Int
        let share: Double
        let color: String
    }

    struct HTMLLabels: Encodable {
        let offline: String
        let tokens: String
        let messages: String
        let byAgent: String
        let byModel: String
        let dailyTokensByAgent: String
        let dailyTokensByModel: String
        let dailyMessagesByAgent: String
        let dailyMessagesByModel: String
        let clickBarHint: String
        let drillDownSuffix: String
        let hourlyActivity: String
        let peakPrefix: String
        let noData: String
        let agentDetail: String
        let modelDetail: String
        let agentCol: String
        let modelCol: String
        let shareCol: String
        let activeDaysCol: String
        let cacheReadCol: String
        let totalSuffix: String
        let activeSuffix: String
        let toggleTheme: String
        let totalTokens: String
        let topAgent: String
        let topModel: String
        let peakDay: String
        let cacheSavings: String
        let cacheReadSuffix: String
        let noscriptNotice: String
    }
}
