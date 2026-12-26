import Foundation
import XCTest
@testable import ZMeterCore

private actor MockProviderStatusTransport: ProviderStatusTransport {
    struct Call: Sendable {
        let url: URL?
        let ifNoneMatch: String?
        let timeoutInterval: TimeInterval
    }

    private var queued: [String: [Result<ProviderStatusHTTPResponse, Error>]]
    private(set) var calls: [Call] = []

    init(queued: [String: [Result<ProviderStatusHTTPResponse, Error>]]) {
        self.queued = queued
    }

    func fetch(_ request: URLRequest) async throws -> ProviderStatusHTTPResponse {
        calls.append(Call(
            url: request.url,
            ifNoneMatch: request.value(forHTTPHeaderField: "If-None-Match"),
            timeoutInterval: request.timeoutInterval
        ))
        let urlString = request.url?.absoluteString ?? ""
        guard var list = queued[urlString], !list.isEmpty else {
            throw URLError(.notConnectedToInternet)
        }
        let next = list.removeFirst()
        queued[urlString] = list
        return try next.get()
    }
}

final class ProviderStatusParserTests: XCTestCase {
    private let anchorDate = Date(timeIntervalSince1970: 1_767_268_800) // 2026-01-01T12:00:00Z

    func testCanonicalEndpointsCoverRequiredProviders() {
        XCTAssertEqual(ProviderStatusEndpoint.endpoint(for: "anthropic")?.providerKey, "claude")
        XCTAssertEqual(ProviderStatusEndpoint.endpoint(for: "claude")?.providerKey, "claude")
        XCTAssertEqual(ProviderStatusEndpoint.endpoint(for: "openai-codex")?.providerKey, "codex")
        XCTAssertEqual(ProviderStatusEndpoint.endpoint(for: "github-copilot")?.providerKey, "copilot")
        XCTAssertEqual(ProviderStatusEndpoint.endpoint(for: "cursor")?.providerKey, "cursor")
        XCTAssertEqual(ProviderStatusEndpoint.endpoint(for: "google-antigravity")?.providerKey, "google-one")
        XCTAssertNil(ProviderStatusEndpoint.endpoint(for: "z.ai"))
    }

    private struct StatuspageCase {
        let indicator: String
        let expected: ProviderServiceSeverity
        let description: String
    }

    private struct GoogleCase {
        let impact: String
        let severity: String
        let expected: ProviderServiceSeverity
    }

    func testStatuspageParserAllSeverities() throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let cases: [StatuspageCase] = [
            StatuspageCase(indicator: "none", expected: .operational, description: "All Systems Operational"),
            StatuspageCase(indicator: "minor", expected: .degraded, description: "Minor Service Outage"),
            StatuspageCase(indicator: "major", expected: .partialOutage, description: "Partial System Outage"),
            StatuspageCase(indicator: "critical", expected: .majorOutage, description: "Major Service Outage"),
            StatuspageCase(indicator: "maintenance", expected: .maintenance, description: "Scheduled Maintenance")
        ]

        for entry in cases {
            let json = """
            {
              "page": {
                "id": "page-1",
                "url": "https://status.claude.com",
                "updated_at": "2026-01-01T11:55:00Z"
              },
              "status": {
                "indicator": "\(entry.indicator)",
                "description": "\(entry.description)"
              }
            }
            """
            let parsed = try ProviderStatusParser.parseStatuspage(
                data: Data(json.utf8),
                endpoint: endpoint,
                checkedAt: anchorDate
            )
            XCTAssertEqual(parsed.providerKey, "claude")
            XCTAssertEqual(parsed.severity, entry.expected)
            XCTAssertEqual(parsed.summary, entry.description)
            XCTAssertEqual(parsed.checkedAt, anchorDate)
            XCTAssertEqual(parsed.statusPageURL.absoluteString, "https://status.claude.com")
            XCTAssertEqual(parsed.isIncident, entry.expected != .operational)
            if entry.expected == .operational {
                XCTAssertNil(parsed.incidentID)
            } else {
                XCTAssertNotNil(parsed.incidentID)
            }
        }
    }

    func testStatuspageParserRejectsMalformedPayloads() throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "codex"))
        let malformed = [
            "not json",
            "{}",
            #"{"status":{"indicator":"unknown_level","description":"Oops"}}"#,
            #"{"status":{"description":"Missing indicator"}}"#
        ]
        for payload in malformed {
            XCTAssertThrowsError(try ProviderStatusParser.parseStatuspage(
                data: Data(payload.utf8),
                endpoint: endpoint,
                checkedAt: anchorDate
            ))
        }
    }

    func testGoogleWorkspaceParserOperationalWhenResolvedOrUnrelated() throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "google-one"))
        let resolvedOrUnrelated = """
        [
          {
            "id": "resolved-1",
            "external_desc": "Gemini latency resolved",
            "end": "2026-01-01T11:00:00Z",
            "status_impact": "SERVICE_DISRUPTION",
            "severity": "medium",
            "affected_products": [{"title": "Gemini"}]
          },
          {
            "id": "gmail-1",
            "external_desc": "Gmail outage",
            "status_impact": "SERVICE_OUTAGE",
            "severity": "high",
            "affected_products": [{"title": "Gmail"}]
          }
        ]
        """
        let operational = try ProviderStatusParser.parseGoogleWorkspace(
            data: Data(resolvedOrUnrelated.utf8),
            endpoint: endpoint,
            checkedAt: anchorDate
        )
        XCTAssertEqual(operational.severity, .operational)
        XCTAssertNil(operational.incidentID)
    }

    func testGoogleWorkspaceParserSeverities() throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "google-one"))
        let cases: [GoogleCase] = [
            GoogleCase(impact: "SERVICE_DISRUPTION", severity: "low", expected: .degraded),
            GoogleCase(impact: "SERVICE_OUTAGE", severity: "medium", expected: .partialOutage),
            GoogleCase(impact: "SERVICE_OUTAGE", severity: "high", expected: .majorOutage),
            GoogleCase(impact: "SERVICE_MAINTENANCE", severity: "low", expected: .maintenance)
        ]
        for entry in cases {
            let json = """
            [
              {
                "id": "inc-\(entry.impact)-\(entry.severity)",
                "external_desc": "Gemini \(entry.impact)",
                "status_impact": "\(entry.impact)",
                "severity": "\(entry.severity)",
                "affected_products": [{"title": "Gemini"}],
                "uri": "incidents/inc-123"
              }
            ]
            """
            let parsed = try ProviderStatusParser.parseGoogleWorkspace(
                data: Data(json.utf8),
                endpoint: endpoint,
                checkedAt: anchorDate
            )
            XCTAssertEqual(parsed.providerKey, "google-one")
            XCTAssertEqual(parsed.severity, entry.expected)
            XCTAssertEqual(parsed.incidentID, "inc-\(entry.impact)-\(entry.severity)")
            XCTAssertEqual(
                parsed.statusPageURL.absoluteString,
                "https://www.google.com/appsstatus/dashboard/incidents/inc-123"
            )
        }
    }

    func testGoogleWorkspaceParserRejectsMalformedPayload() throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "google-one"))
        XCTAssertThrowsError(try ProviderStatusParser.parseGoogleWorkspace(
            data: Data(#"{"not":"an array"}"#.utf8),
            endpoint: endpoint,
            checkedAt: anchorDate
        ))
    }

    func testServiceETag304AndOfflineResilience() async throws {
        let claudeEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let codexEndpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "codex"))
        let degradedBody = Data(#"{"status":{"indicator":"minor","description":"Elevated error rates"}}"#.utf8)

        let transport = MockProviderStatusTransport(queued: [
            claudeEndpoint.feedURL.absoluteString: [
                .success(ProviderStatusHTTPResponse(statusCode: 200, etag: "\"v1\"", body: degradedBody)),
                .success(ProviderStatusHTTPResponse(statusCode: 304, etag: "\"v1\"", body: Data()))
            ],
            codexEndpoint.feedURL.absoluteString: [
                .failure(URLError(.timedOut))
            ]
        ])

        let service = ProviderStatusService(transport: transport, requestTimeout: 10) { self.anchorDate }
        let first = await service.pollStatuses(for: ["anthropic", "codex", "z.ai"])
        XCTAssertEqual(first["claude"]?.severity, .degraded)
        XCTAssertEqual(first["claude"]?.summary, "Elevated error rates")
        XCTAssertNil(first["codex"])
        XCTAssertNil(first["z.ai"])

        let second = await service.pollStatuses(for: ["claude"])
        XCTAssertEqual(second["claude"]?.severity, .degraded)
        XCTAssertEqual(second["claude"]?.summary, "Elevated error rates")

        let recordedCalls = await transport.calls
        let claudeCalls = recordedCalls.filter { $0.url == claudeEndpoint.feedURL }
        XCTAssertEqual(claudeCalls.count, 2)
        XCTAssertNil(claudeCalls[0].ifNoneMatch)
        XCTAssertEqual(claudeCalls[1].ifNoneMatch, "\"v1\"")
        XCTAssertEqual(claudeCalls[0].timeoutInterval, 10)
    }

    func testQuotaDisplaySettingsBackwardCompatibleDecoding() throws {
        let legacyJSON = Data(#"{"statusBarStyle":"rings","alertsEnabled":true}"#.utf8)
        let decoded = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertTrue(decoded.providerStatusChecksEnabled)

        var disabled = decoded
        disabled.setProviderStatusChecksEnabled(false)
        let roundTrip = try JSONDecoder().decode(
            QuotaDisplaySettings.self,
            from: JSONEncoder().encode(disabled)
        )
        XCTAssertFalse(roundTrip.providerStatusChecksEnabled)
        XCTAssertFalse(roundTrip.sanitized.providerStatusChecksEnabled)
    }
}

extension ProviderStatusParserTests {
    func testStatuspageParserEnforcesHostAllowlistAndRejectsUserinfo() throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "claude"))
        let untrustedURLs = [
            "https://evil.example/status",
            "https://status.claude.com.evil.example/status",
            "http://status.claude.com/incidents/1",
            "https://user:pass@status.claude.com/incidents/1",
            "https://@status.claude.com/incidents/1",
            "https://status.claude.com@evil.example/incidents/1",
            "https://status.claude.com:8443/incidents/1"
        ]

        for rawURL in untrustedURLs {
            let json = """
            {
              "page": { "id": "page-1", "url": "\(rawURL)", "updated_at": "2026-01-01T11:55:00Z" },
              "status": { "indicator": "minor", "description": "Degraded" }
            }
            """
            let parsed = try ProviderStatusParser.parseStatuspage(
                data: Data(json.utf8),
                endpoint: endpoint,
                checkedAt: anchorDate
            )
            XCTAssertEqual(parsed.statusPageURL, endpoint.statusPageURL, "Expected fallback for \(rawURL)")
        }

        let upperHostJSON = """
        {
          "page": { "id": "page-1", "url": "https://STATUS.CLAUDE.COM/incidents/42" },
          "status": { "indicator": "minor", "description": "Degraded" }
        }
        """
        let upperParsed = try ProviderStatusParser.parseStatuspage(
            data: Data(upperHostJSON.utf8),
            endpoint: endpoint,
            checkedAt: anchorDate
        )
        XCTAssertEqual(upperParsed.statusPageURL.absoluteString, "https://STATUS.CLAUDE.COM/incidents/42")
    }

    func testGoogleWorkspaceParserEnforcesHostAllowlistAndRejectsProtocolRelativeURIs() throws {
        let endpoint = try XCTUnwrap(ProviderStatusEndpoint.endpoint(for: "google-one"))
        let untrustedURIs = [
            "https://evil.example/incident",
            "//untrusted.example/incident",
            "///untrusted.example/incident",
            "http://www.google.com/appsstatus/dashboard/incidents/inc-1",
            "https://user:pass@www.google.com/appsstatus/dashboard/incidents/inc-1",
            "javascript:alert(1)"
        ]

        for rawURI in untrustedURIs {
            let json = """
            [
              {
                "id": "inc-untrusted",
                "external_desc": "Gemini outage",
                "status_impact": "SERVICE_OUTAGE",
                "severity": "high",
                "affected_products": [{"title": "Gemini"}],
                "uri": "\(rawURI)"
              }
            ]
            """
            let parsed = try ProviderStatusParser.parseGoogleWorkspace(
                data: Data(json.utf8),
                endpoint: endpoint,
                checkedAt: anchorDate
            )
            XCTAssertEqual(parsed.statusPageURL, endpoint.statusPageURL, "Expected fallback for \(rawURI)")
        }

        let upperHostJSON = """
        [
          {
            "id": "inc-valid",
            "external_desc": "Gemini disruption",
            "status_impact": "SERVICE_DISRUPTION",
            "severity": "low",
            "affected_products": [{"title": "Gemini"}],
            "uri": "https://WWW.GOOGLE.COM/appsstatus/dashboard/incidents/inc-99"
          }
        ]
        """
        let validParsed = try ProviderStatusParser.parseGoogleWorkspace(
            data: Data(upperHostJSON.utf8),
            endpoint: endpoint,
            checkedAt: anchorDate
        )
        XCTAssertEqual(
            validParsed.statusPageURL.absoluteString,
            "https://WWW.GOOGLE.COM/appsstatus/dashboard/incidents/inc-99"
        )
    }
}
