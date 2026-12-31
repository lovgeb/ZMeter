import CryptoKit
import Foundation
import SQLite3
import XCTest
@testable import ZMeterCore

extension ScannerWarmPathTests {
    struct ProjectFixture {
        let claudeRoot: URL
        let coldDir: URL
        let coldFile: URL
        let hotDir: URL
        let hotFile: URL
        let hotTime: Date
        let cacheDir: URL
    }

    struct SessionIndexFixture {
        let claudeRoot: URL
        let hotDir: URL
        let hotFile: URL
        let hotTime: Date
        let t3DB: URL
        let cacheDir: URL
    }

    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "zmeter-warm-path-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func makeProjectFixture() throws -> ProjectFixture {
        let root = try makeTempDir()
        let claudeRoot = root.appending(component: "claude", directoryHint: .isDirectory)
        let coldDir = claudeRoot.appending(component: "cold-project", directoryHint: .isDirectory)
        let hotDir = claudeRoot.appending(component: "hot-project", directoryHint: .isDirectory)
        let cacheDir = root.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let coldTime = anchor.addingTimeInterval(-48 * 3600)
        let hotTime = anchor.addingTimeInterval(-120)
        let coldFile = coldDir.appending(component: "cold.jsonl")
        let hotFile = hotDir.appending(component: "hot.jsonl")

        try writeText(
            makeProjectClaudeLine(timestamp: "2026-12-26T10:00:00Z", cwd: "/Users/secret/src/cold", input: 1000),
            to: coldFile,
            mtime: coldTime
        )
        try setMtime(coldTime, for: coldDir)
        try writeText(
            makeProjectClaudeLine(timestamp: "2026-12-28T09:58:00Z", cwd: "/Users/secret/src/hot", input: 500),
            to: hotFile,
            mtime: hotTime
        )
        try setMtime(hotTime, for: hotDir)
        try setMtime(hotTime, for: claudeRoot)

        return ProjectFixture(
            claudeRoot: claudeRoot,
            coldDir: coldDir,
            coldFile: coldFile,
            hotDir: hotDir,
            hotFile: hotFile,
            hotTime: hotTime,
            cacheDir: cacheDir
        )
    }

    func makeSessionIndexFixture() throws -> SessionIndexFixture {
        let root = try makeTempDir()
        let claudeRoot = root.appending(component: "claude", directoryHint: .isDirectory)
        let coldDir = claudeRoot.appending(component: "cold-session", directoryHint: .isDirectory)
        let hotDir = claudeRoot.appending(component: "hot-session", directoryHint: .isDirectory)
        let cacheDir = root.appending(component: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let coldTime = anchor.addingTimeInterval(-48 * 3600)
        let hotTime = anchor.addingTimeInterval(-120)
        let coldFile = coldDir.appending(component: "cold.jsonl")
        let hotFile = hotDir.appending(component: "hot.jsonl")

        try writeText(
            makeIndexedClaudeLine(timestamp: "2026-12-26T10:00:00Z", input: 1000, output: 200),
            to: coldFile,
            mtime: coldTime
        )
        try setMtime(coldTime, for: coldDir)
        try writeText(
            makeIndexedClaudeLine(timestamp: "2026-12-28T09:58:00Z", input: 500, output: 100),
            to: hotFile,
            mtime: hotTime
        )
        try setMtime(hotTime, for: hotDir)
        try setMtime(hotTime, for: claudeRoot)

        let t3DB = root.appending(component: "t3-warm.sqlite")
        try createMinimalT3DB(at: t3DB)

        return SessionIndexFixture(
            claudeRoot: claudeRoot,
            hotDir: hotDir,
            hotFile: hotFile,
            hotTime: hotTime,
            t3DB: t3DB,
            cacheDir: cacheDir
        )
    }

    func makeManyColdSubdirectoriesFixture(in root: URL, coldCount: Int) throws -> URL {
        let claudeRoot = root.appending(component: "claude", directoryHint: .isDirectory)
        let coldTime = anchor.addingTimeInterval(-72 * 3600)
        let hotTime = anchor.addingTimeInterval(-120)

        for idx in 0 ..< coldCount {
            let dir = claudeRoot.appending(component: "cold-\(idx)", directoryHint: .isDirectory)
            let file = dir.appending(component: "session-\(idx).jsonl")
            try writeText(
                makeProjectClaudeLine(
                    timestamp: "2026-12-25T10:00:00Z",
                    cwd: "/Users/dev/project-\(idx)",
                    input: 100 + idx
                ),
                to: file,
                mtime: coldTime
            )
            try setMtime(coldTime, for: dir)
        }

        let hotDir = claudeRoot.appending(component: "hot-active", directoryHint: .isDirectory)
        let hotFile = hotDir.appending(component: "active.jsonl")
        try writeText(
            makeProjectClaudeLine(timestamp: "2026-12-28T09:58:00Z", cwd: "/Users/dev/active", input: 500),
            to: hotFile,
            mtime: hotTime
        )
        try setMtime(hotTime, for: hotDir)
        try setMtime(hotTime, for: claudeRoot)
        return claudeRoot
    }

    func makeProjectScanner(claudeRoot: URL, cacheDir: URL?) -> ProjectSessionScanner {
        ProjectSessionScanner(
            claudeRoots: [claudeRoot],
            ompRoots: [],
            codexRoots: [],
            cacheName: cacheDir == nil ? nil : "warm-project-sessions.json",
            cacheDir: cacheDir ?? ReaderDiskCache.cacheDir,
            coldThrottleInterval: 0,
            coldReconciliationInterval: 3600
        )
    }

    func assertZeroPIICache(in cacheDir: URL, forbidden: [String]) throws {
        let persistedFiles = try FileManager.default
            .contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        XCTAssertFalse(persistedFiles.isEmpty)
        let cacheText = try persistedFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        for needle in forbidden {
            XCTAssertFalse(cacheText.contains(needle), "Persisted cache leaked forbidden token: \(needle)")
        }
    }

    func makeProjectClaudeLine(timestamp: String, cwd: String, input: Int) -> String {
        "{\"timestamp\":\"\(timestamp)\",\"cwd\":\"\(cwd)\","
            + "\"message\":{\"model\":\"claude-sonnet-4-6\","
            + "\"usage\":{\"input_tokens\":\(input),\"output_tokens\":100}}}\n"
    }

    func makeIndexedClaudeLine(timestamp: String, input: Int, output: Int) -> String {
        "{\"timestamp\":\"\(timestamp)\",\"message\":{\"role\":\"assistant\","
            + "\"model\":\"claude-sonnet-4-5\",\"usage\":{\"input_tokens\":\(input),"
            + "\"output_tokens\":\(output)}},\"costUSD\":0.10}\n"
    }

    func writeText(_ text: String, to fileURL: URL, mtime: Date) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: fileURL)
        try setMtime(mtime, for: fileURL)
    }

    func appendText(_ text: String, to fileURL: URL, mtime: Date) throws {
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        try setMtime(mtime, for: fileURL)
    }

    func setMtime(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    func referenceSHA256Hex(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { byte in
            let hex = String(byte, radix: 16, uppercase: false)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
    }

    func createMinimalT3DB(at url: URL) throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &database), SQLITE_OK)
        defer { sqlite3_close(database) }

        let sql = """
        CREATE TABLE orchestration_v2_projection_provider_sessions (
            provider_session_id TEXT PRIMARY KEY,
            provider TEXT,
            updated_at TEXT,
            payload_json TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_threads (
            provider_thread_id TEXT PRIMARY KEY,
            provider_session_id TEXT,
            provider TEXT
        );
        CREATE TABLE orchestration_v2_projection_provider_turns (
            turn_id TEXT PRIMARY KEY,
            provider_thread_id TEXT,
            started_at TEXT,
            completed_at TEXT,
            payload_json TEXT
        );
        INSERT INTO orchestration_v2_projection_provider_sessions VALUES (
            'sess-warm', 'antigravity', '2026-12-28T09:50:00Z', '{"model":"gemini-2.5-pro"}'
        );
        INSERT INTO orchestration_v2_projection_provider_threads VALUES (
            'thread-warm', 'sess-warm', 'antigravity'
        );
        INSERT INTO orchestration_v2_projection_provider_turns VALUES (
            'turn-1', 'thread-warm', '2026-12-28T09:50:00Z', '2026-12-28T09:51:00Z',
            '{"turnTokenUsage":{"inputTokens":1000,"outputTokens":200}}'
        );
        """
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
    }
}
