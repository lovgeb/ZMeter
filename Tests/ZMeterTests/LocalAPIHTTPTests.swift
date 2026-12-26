import Foundation
import XCTest
@testable import ZMeterCore

final class LocalAPIHTTPTests: XCTestCase {
    func testQuotaDisplaySettingsLocalAPIDefaultsAndPersistence() throws {
        let defaults = QuotaDisplaySettings.default
        XCTAssertFalse(defaults.localAPIEnabled)
        XCTAssertEqual(defaults.localAPIPort, QuotaDisplaySettings.defaultLocalAPIPort)
        XCTAssertEqual(defaults.localAPIPort, 19849)

        let legacyJSON = Data("{\"alertsEnabled\":true}".utf8)
        let decodedLegacy = try JSONDecoder().decode(QuotaDisplaySettings.self, from: legacyJSON)
        XCTAssertFalse(decodedLegacy.localAPIEnabled)
        XCTAssertEqual(decodedLegacy.localAPIPort, 19849)

        var configured = QuotaDisplaySettings.default
        configured.setLocalAPIEnabled(true)
        configured.setLocalAPIPort(20480)
        let encoded = try JSONEncoder().encode(configured)
        let roundTripped = try JSONDecoder().decode(QuotaDisplaySettings.self, from: encoded)
        XCTAssertTrue(roundTripped.localAPIEnabled)
        XCTAssertEqual(roundTripped.localAPIPort, 20480)
        XCTAssertEqual(roundTripped.sanitized.localAPIPort, 20480)
    }

    func testLocalAPIPortSanitizationAndParsing() {
        XCTAssertEqual(QuotaDisplaySettings.sanitizeLocalAPIPort(80), 19849)
        XCTAssertEqual(QuotaDisplaySettings.sanitizeLocalAPIPort(0), 19849)
        XCTAssertEqual(QuotaDisplaySettings.sanitizeLocalAPIPort(70000), 19849)
        XCTAssertEqual(QuotaDisplaySettings.sanitizeLocalAPIPort(1024), 1024)
        XCTAssertEqual(QuotaDisplaySettings.sanitizeLocalAPIPort(65535), 65535)

        XCTAssertEqual(QuotaDisplaySettings.parseLocalAPIPort(" 19849 "), 19849)
        XCTAssertEqual(QuotaDisplaySettings.parseLocalAPIPort("8080"), 8080)
        XCTAssertNil(QuotaDisplaySettings.parseLocalAPIPort(""))
        XCTAssertNil(QuotaDisplaySettings.parseLocalAPIPort("80"))
        XCTAssertNil(QuotaDisplaySettings.parseLocalAPIPort("65536"))
        XCTAssertNil(QuotaDisplaySettings.parseLocalAPIPort("19849a"))
        XCTAssertNil(QuotaDisplaySettings.parseLocalAPIPort("-19849"))
    }

    func testHTTPParserIncrementalGETWithQueryItems() {
        let part1 = Data("GET /v1/quota?provider=claude HTTP/1.1\r\nHost: 127.0.0.1:19849\r\n".utf8)
        XCTAssertEqual(LocalHTTPParser.parseIncremental(part1), .incomplete)

        var full = part1
        full.append(Data("User-Agent: curl/8.0\r\n\r\n".utf8))
        let state = LocalHTTPParser.parseIncremental(full)
        guard case let .complete(request) = state else {
            return XCTFail("Expected complete HTTP request, got \(state)")
        }
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.routePath, "/v1/quota")
        XCTAssertEqual(request.queryItems["provider"], "claude")
        XCTAssertEqual(request.header("Host"), "127.0.0.1:19849")
        XCTAssertTrue(request.body.isEmpty)
    }

    func testHTTPParserIncrementalPOSTAndSizeLimits() {
        let body = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}".utf8)
        let header = Data(
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:19849\r\nContent-Length: \(body.count)\r\n\r\n".utf8
        )
        var partial = header
        partial.append(body.prefix(10))
        XCTAssertEqual(LocalHTTPParser.parseIncremental(partial), .incomplete)

        var complete = header
        complete.append(body)
        guard case let .complete(request) = LocalHTTPParser.parseIncremental(complete) else {
            return XCTFail("Expected complete POST request")
        }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.body, body)

        let oversizedHeader = Data(
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:19849\r\nContent-Length: 70000\r\n\r\n".utf8
        )
        guard case let .failed(tooLarge) = LocalHTTPParser.parseIncremental(oversizedHeader) else {
            return XCTFail("Expected 413 Payload Too Large")
        }
        XCTAssertEqual(tooLarge.statusCode, 413)

        let chunked = Data(
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:19849\r\nTransfer-Encoding: chunked\r\n\r\n".utf8
        )
        guard case let .failed(notImplemented) = LocalHTTPParser.parseIncremental(chunked) else {
            return XCTFail("Expected 501 Not Implemented for Transfer-Encoding")
        }
        XCTAssertEqual(notImplemented.statusCode, 501)
    }

    func testHostAndOriginValidationRejectsDNSRebinding() {
        XCTAssertTrue(LocalHTTPHostValidator.isAllowedHost("127.0.0.1", expectedPort: 19849))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedHost("127.0.0.1", expectedPort: 19849, requirePort: true))
        XCTAssertTrue(LocalHTTPHostValidator.isAllowedHost("127.0.0.1:19849", expectedPort: 19849, requirePort: true))
        XCTAssertTrue(LocalHTTPHostValidator.isAllowedHost("127.0.0.1:19849", expectedPort: 19849))
        XCTAssertTrue(LocalHTTPHostValidator.isAllowedHost("localhost:19849", expectedPort: 19849))
        XCTAssertTrue(LocalHTTPHostValidator.isAllowedHost("[::1]:19849", expectedPort: 19849))

        XCTAssertFalse(LocalHTTPHostValidator.isAllowedHost(nil, expectedPort: 19849))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedHost("", expectedPort: 19849))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedHost("127.0.0.1:9999", expectedPort: 19849))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedHost("evil.example:19849", expectedPort: 19849))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedHost("127.0.0.1.evil.example:19849", expectedPort: 19849))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedHost("0.0.0.0:19849", expectedPort: 19849))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedHost("192.168.1.5:19849", expectedPort: 19849))

        XCTAssertTrue(LocalHTTPHostValidator.isAllowedOrigin(nil))
        XCTAssertTrue(LocalHTTPHostValidator.isAllowedOrigin("http://127.0.0.1:19849"))
        XCTAssertTrue(LocalHTTPHostValidator.isAllowedOrigin("http://localhost:3000"))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedOrigin(""))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedOrigin("http://user:pass@127.0.0.1:19849"))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedOrigin("http://127.0.0.1:19849/path"))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedOrigin("https://evil.example"))
        XCTAssertFalse(LocalHTTPHostValidator.isAllowedOrigin("null"))
    }

    func testParserRejectsOverflowContentLengthAndDuplicateHostHeaders() {
        let overflowRaw = Data(
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:19849\r\nContent-Length: 9223372036854775807\r\n\r\n".utf8
        )
        if case let .failed(response) = LocalHTTPParser.parseIncremental(overflowRaw) {
            XCTAssertEqual(response.statusCode, 413)
        } else {
            XCTFail("Expected 413 for overflowing Content-Length")
        }

        let dupHostRaw = Data(
            "GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1:19849\r\nHost: evil.example\r\n\r\n".utf8
        )
        if case let .failed(response) = LocalHTTPParser.parseIncremental(dupHostRaw) {
            XCTAssertEqual(response.statusCode, 400)
        } else {
            XCTFail("Expected 400 for duplicate Host headers")
        }

        let dupContentTypeRaw = Data(
            [
                "POST /hook HTTP/1.1",
                "Host: 127.0.0.1:19848",
                "Content-Type: text/plain",
                "Content-Type: application/json",
                "Content-Length: 2",
                "",
                "{}"
            ].joined(separator: "\r\n").utf8
        )
        if case let .failed(response) = LocalHTTPParser.parseIncremental(dupContentTypeRaw) {
            XCTAssertEqual(response.statusCode, 400)
        } else {
            XCTFail("Expected 400 for duplicate Content-Type headers")
        }
    }

    func testPortFileLifecycleAndSnippets() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-portfile-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let portFile = tempDir.appending(component: "api-port", directoryHint: .notDirectory)

        XCTAssertNil(LocalAPIPortFile.read(from: portFile))
        try LocalAPIPortFile.write(port: 19850, to: portFile)
        XCTAssertEqual(LocalAPIPortFile.read(from: portFile), 19850)

        LocalAPIPortFile.remove(at: portFile)
        XCTAssertNil(LocalAPIPortFile.read(from: portFile))

        XCTAssertEqual(
            LocalAPISnippets.httpCurlSnippet(port: 19850),
            "curl -s http://127.0.0.1:19850/v1/quota | jq ."
        )
        let mcpSnippet = LocalAPISnippets.mcpConfigJSON(port: 19850)
        XCTAssertTrue(mcpSnippet.contains("\"url\": \"http://127.0.0.1:19850/mcp\""))
        XCTAssertTrue(mcpSnippet.contains("\"type\": \"http\""))
    }
}
