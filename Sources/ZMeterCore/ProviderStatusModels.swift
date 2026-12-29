import Foundation

/// Upstream service health severity reported by a provider's official status feed.
public enum ProviderServiceSeverity: String, Codable, Equatable, Hashable, Comparable, Sendable {
    case operational
    case maintenance
    case degraded
    case partialOutage = "partial_outage"
    case majorOutage = "major_outage"

    public var rank: Int {
        switch self {
        case .operational: 0
        case .maintenance: 1
        case .degraded: 2
        case .partialOutage: 3
        case .majorOutage: 4
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rank < rhs.rank
    }

    public var isIncident: Bool {
        self != .operational
    }

    public func label(chinese: Bool = prefersChinese) -> String {
        switch self {
        case .operational:
            L("Operational", chinese: chinese)
        case .maintenance:
            L("Maintenance", chinese: chinese)
        case .degraded:
            L("Degraded", chinese: chinese)
        case .partialOutage:
            L("Partial outage", chinese: chinese)
        case .majorOutage:
            L("Major outage", chinese: chinese)
        }
    }
}

/// Snapshot of an upstream provider's service status, kept strictly separate from local CLI `QuotaHealthState`.
public struct ProviderServiceStatus: Codable, Equatable, Identifiable, Sendable {
    public var id: String { providerKey }
    public let providerKey: String
    public let severity: ProviderServiceSeverity
    public let incidentID: String?
    public let summary: String
    public let checkedAt: Date
    public let statusPageURL: URL

    public init(
        providerKey: String,
        severity: ProviderServiceSeverity,
        incidentID: String? = nil,
        summary: String,
        checkedAt: Date,
        statusPageURL: URL
    ) {
        self.providerKey = QuotaParser.canonicalKey(for: providerKey)
        self.severity = severity
        self.incidentID = incidentID
        self.summary = summary
        self.checkedAt = checkedAt
        self.statusPageURL = statusPageURL
    }

    public var isIncident: Bool {
        severity.isIncident
    }

    public var providerName: String {
        QuotaParser.displayName(forProvider: providerKey)
    }

    public var trimmedSummary: String {
        summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Compares semantic status fields while ignoring `checkedAt`.
    public func isSemanticallyEqual(to other: ProviderServiceStatus) -> Bool {
        providerKey == other.providerKey && severity == other.severity && incidentID == other.incidentID
            && summary == other.summary && statusPageURL == other.statusPageURL
    }

    public enum IncidentFormatStyle: Sendable {
        case tooltip, accessibility
    }

    public static func sortedIncidents(
        from statuses: [String: ProviderServiceStatus],
        allowedProviderKeys: Set<String>? = nil
    ) -> [ProviderServiceStatus] {
        statuses.values
            .filter { $0.isIncident && (allowedProviderKeys?.contains($0.providerKey) ?? true) }
            .sorted { lhs, rhs in
                if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
                return lhs.providerName < rhs.providerName
            }
    }

    public func formattedIncident(
        style: IncidentFormatStyle,
        chinese: Bool = prefersChinese
    ) -> String {
        let sev = severity.label(chinese: chinese)
        let trimmed = trimmedSummary
        switch style {
        case .tooltip:
            return trimmed.isEmpty
                ? "◆ \(providerName) · \(sev)"
                : "◆ \(providerName) · \(sev) — \(trimmed)"
        case .accessibility:
            guard !trimmed.isEmpty else { return "\(providerName) \(sev)" }
            return chinese
                ? "\(providerName) \(sev)：\(trimmed)"
                : "\(providerName) \(sev): \(trimmed)"
        }
    }
}

/// Tracks a user-dismissed incident banner so it automatically re-appears on escalation or a new incident ID.
public struct DismissedProviderIncident: Codable, Equatable, Sendable {
    public let severity: ProviderServiceSeverity
    public let incidentID: String?

    public init(severity: ProviderServiceSeverity, incidentID: String?) {
        self.severity = severity
        self.incidentID = incidentID
    }

    public func shouldAutoClear(for status: ProviderServiceStatus) -> Bool {
        guard status.isIncident else { return true }
        if status.severity > severity { return true }
        if status.incidentID != incidentID { return true }
        return false
    }
}

public enum ProviderStatusParseError: Error, Equatable, Sendable {
    case invalidPayload
}

private struct StatuspagePage: Decodable {
    let id: String?
    let url: String?
    let updatedAt: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case url
        case updatedAt = "updated_at"
    }
}

private struct StatuspageStatus: Decodable {
    let indicator: String?
    let description: String?
}

private struct StatuspageEnvelope: Decodable {
    let page: StatuspagePage?
    let status: StatuspageStatus?
}

private struct GoogleAffectedProduct: Decodable {
    let title: String?
    let id: String?
}

private struct GoogleIncidentUpdate: Decodable {
    let status: String?
    let text: String?
    let when: String?
}

private struct GoogleWorkspaceIncident: Decodable {
    let id: String?
    let externalDesc: String?
    let begin: String?
    let end: String?
    let modified: String?
    let statusImpact: String?
    let severity: String?
    let affectedProducts: [GoogleAffectedProduct]?
    let mostRecentUpdate: GoogleIncidentUpdate?
    let uri: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case externalDesc = "external_desc"
        case begin
        case end
        case modified
        case statusImpact = "status_impact"
        case severity
        case affectedProducts = "affected_products"
        case mostRecentUpdate = "most_recent_update"
        case uri
    }
}

/// Pure parsers for Statuspage.io `api/v2/status.json` and Google Workspace `incidents.json`.
public enum ProviderStatusParser {
    public static func parse(
        data: Data,
        endpoint: ProviderStatusEndpoint,
        checkedAt: Date = Date()
    ) throws -> ProviderServiceStatus {
        switch endpoint.feedKind {
        case .statuspageV2:
            try parseStatuspage(data: data, endpoint: endpoint, checkedAt: checkedAt)
        case .googleWorkspaceIncidents:
            try parseGoogleWorkspace(data: data, endpoint: endpoint, checkedAt: checkedAt)
        }
    }

    public static func parseStatuspage(
        data: Data,
        endpoint: ProviderStatusEndpoint,
        checkedAt: Date = Date()
    ) throws -> ProviderServiceStatus {
        let envelope: StatuspageEnvelope
        do {
            envelope = try JSONDecoder().decode(StatuspageEnvelope.self, from: data)
        } catch {
            throw ProviderStatusParseError.invalidPayload
        }
        guard let status = envelope.status else { throw ProviderStatusParseError.invalidPayload }
        let rawIndicator = status.indicator?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard let severity = mapStatuspageIndicator(rawIndicator) else {
            throw ProviderStatusParseError.invalidPayload
        }

        let rawDescription = status.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let summary = rawDescription.isEmpty ? severity.label(chinese: false) : rawDescription
        let resolvedURL = resolvedHTTPSURL(from: envelope.page?.url, endpoint: endpoint) ?? endpoint.statusPageURL
        let incidentID: String? = severity.isIncident
            ? statuspageIncidentID(page: envelope.page, indicator: rawIndicator, summary: summary)
            : nil

        return ProviderServiceStatus(
            providerKey: endpoint.providerKey,
            severity: severity,
            incidentID: incidentID,
            summary: summary,
            checkedAt: checkedAt,
            statusPageURL: resolvedURL
        )
    }

    public static func parseGoogleWorkspace(
        data: Data,
        endpoint: ProviderStatusEndpoint,
        checkedAt: Date = Date()
    ) throws -> ProviderServiceStatus {
        let incidents: [GoogleWorkspaceIncident]
        do {
            incidents = try JSONDecoder().decode([GoogleWorkspaceIncident].self, from: data)
        } catch {
            throw ProviderStatusParseError.invalidPayload
        }

        let active = incidents.compactMap { incident -> (GoogleWorkspaceIncident, ProviderServiceSeverity)? in
            guard isActiveGoogleIncident(incident), matchesGoogleAIProduct(incident) else { return nil }
            let severity = mapGoogleSeverity(incident)
            guard severity.isIncident else { return nil }
            return (incident, severity)
        }

        guard let top = active.max(by: compareGoogleIncidents) else {
            return ProviderServiceStatus(
                providerKey: endpoint.providerKey,
                severity: .operational,
                incidentID: nil,
                summary: ProviderServiceSeverity.operational.label(chinese: false),
                checkedAt: checkedAt,
                statusPageURL: endpoint.statusPageURL
            )
        }

        let incident = top.0
        let severity = top.1
        let desc = incident.externalDesc?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let updateText = incident.mostRecentUpdate?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let summary = !desc.isEmpty ? desc : (!updateText.isEmpty ? updateText : severity.label(chinese: false))
        let incidentID = nonEmpty(incident.id) ?? summary
        let pageURL = resolvedGoogleIncidentURL(uri: incident.uri, endpoint: endpoint)

        return ProviderServiceStatus(
            providerKey: endpoint.providerKey,
            severity: severity,
            incidentID: incidentID,
            summary: summary,
            checkedAt: checkedAt,
            statusPageURL: pageURL
        )
    }

    private static func mapStatuspageIndicator(_ indicator: String) -> ProviderServiceSeverity? {
        switch indicator {
        case "none": .operational
        case "minor": .degraded
        case "major": .partialOutage
        case "critical": .majorOutage
        case "maintenance": .maintenance
        default: nil
        }
    }

    private static func statuspageIncidentID(
        page: StatuspagePage?,
        indicator: String,
        summary: String
    ) -> String {
        let updated = nonEmpty(page?.updatedAt) ?? ""
        let pageID = nonEmpty(page?.id) ?? ""
        return [pageID, indicator, updated, summary].filter { !$0.isEmpty }.joined(separator: "|")
    }

    private static func isActiveGoogleIncident(_ incident: GoogleWorkspaceIncident) -> Bool {
        if let end = incident.end?.trimmingCharacters(in: .whitespacesAndNewlines), !end.isEmpty {
            return false
        }
        let updateStatus = incident.mostRecentUpdate?.status?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        return updateStatus != "AVAILABLE"
    }

    private static func matchesGoogleAIProduct(_ incident: GoogleWorkspaceIncident) -> Bool {
        let keywords = ["gemini", "google one", "google ai", "ai studio", "antigravity"]
        let productTitles = (incident.affectedProducts ?? []).compactMap(\.title).map { $0.lowercased() }
        if !productTitles.isEmpty {
            return productTitles.contains { title in keywords.contains { title.contains($0) } }
        }
        let desc = (incident.externalDesc ?? "").lowercased()
        return keywords.contains { desc.contains($0) }
    }

    private static func mapGoogleSeverity(_ incident: GoogleWorkspaceIncident) -> ProviderServiceSeverity {
        let statusToken = (incident.mostRecentUpdate?.status ?? incident.statusImpact ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let severityToken = (incident.severity ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        switch statusToken {
        case "SERVICE_OUTAGE":
            return severityToken == "high" ? .majorOutage : .partialOutage
        case "SERVICE_DISRUPTION":
            return severityToken == "high" ? .partialOutage : .degraded
        case "SERVICE_MAINTENANCE":
            return .maintenance
        case "SERVICE_INFORMATION":
            return .degraded
        default:
            switch severityToken {
            case "high": return .majorOutage
            case "medium": return .partialOutage
            default: return .degraded
            }
        }
    }

    private static func compareGoogleIncidents(
        lhs: (GoogleWorkspaceIncident, ProviderServiceSeverity),
        rhs: (GoogleWorkspaceIncident, ProviderServiceSeverity)
    ) -> Bool {
        if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
        let lhsStamp = lhs.0.modified ?? lhs.0.begin ?? ""
        let rhsStamp = rhs.0.modified ?? rhs.0.begin ?? ""
        return lhsStamp < rhsStamp
    }

    private static func resolvedHTTPSURL(from raw: String?, endpoint: ProviderStatusEndpoint) -> URL? {
        guard let raw = nonEmpty(raw),
              let url = URL(string: raw),
              endpoint.isAllowedStatusPageURL(url) else { return nil }
        return url
    }

    private static func resolvedGoogleIncidentURL(uri: String?, endpoint: ProviderStatusEndpoint) -> URL {
        let base = endpoint.statusPageURL
        guard let uri = nonEmpty(uri) else { return base }
        if uri.hasPrefix("//") { return base }
        if let direct = resolvedHTTPSURL(from: uri, endpoint: endpoint) { return direct }
        let trimmed = uri.hasPrefix("/") ? String(uri.dropFirst()) : uri
        guard let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL,
              endpoint.isAllowedStatusPageURL(resolved) else { return base }
        return resolved
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
