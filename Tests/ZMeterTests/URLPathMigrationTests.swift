import Foundation
import XCTest
@testable import ZMeterCore
import ZMeterShared

final class URLPathMigrationTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(component: "ZMeterURLPathMigrationTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testZMeterLoggerRedactNormalizesTrailingSlashHomePath() throws {
        let trailingHome = URL(filePath: "/Users/alice", directoryHint: .isDirectory)
            .path(percentEncoded: false)
        XCTAssertEqual(
            ZMeterLogger.redact("/Users/alice/foo", homePath: trailingHome),
            "~/foo"
        )
        XCTAssertEqual(
            ZMeterLogger.redact("/Users/alice/foo", homePath: "/Users/alice/"),
            "~/foo"
        )

        let dir = try makeTempDir()
        let logURL = dir.appending(component: "trailing-home.log")
        let logger = ZMeterLogger(logURL: logURL, homePath: "/Users/alice/")
        logger.info("Opened /Users/alice/foo", category: "diagnostics")
        let content = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertTrue(content.contains("~/foo"))
        XCTAssertFalse(content.contains("/Users/alice"))
    }

    func testWidgetSnapshotStoreAtomicWriteHandlesPathsWithSpaces() throws {
        let dir = try makeTempDir()
            .appending(component: "folder with spaces", directoryHint: .isDirectory)
        let fileURL = dir.appending(component: "widget snapshot.json", directoryHint: .notDirectory)
        let store = WidgetSnapshotStore(fileURL: fileURL)

        let snapshot = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1_760_000_000),
            tokenTotals: WidgetTokenTotals(todayTokens: 4200, weekTokens: 12000),
            quotas: [],
            displaySettings: .default
        )
        XCTAssertTrue(store.save(snapshot))
        XCTAssertEqual(store.load(), snapshot)
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))
        XCTAssertEqual(entries, ["widget snapshot.json"])
    }

    func testCLIInstallerHandlesPathsWithSpaces() throws {
        let dir = try makeTempDir()
        let source = dir.appending(path: "My App/Contents/Helpers/zmeter")
        try FileManager.default.createDirectory(
            at: source.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: source)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: source.path(percentEncoded: false)
        )

        let primaryDir = dir.appending(component: "bin dir", directoryHint: .isDirectory)
        let fallbackDir = dir.appending(component: "fallback dir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: primaryDir, withIntermediateDirectories: true)

        let result = try CLIInstaller.install(
            sourceURL: source,
            primaryDir: primaryDir,
            fallbackDir: fallbackDir
        )
        XCTAssertFalse(result.usedFallbackDirectory)
        XCTAssertEqual(
            result.destinationPath,
            primaryDir.appending(component: "zmeter", directoryHint: .notDirectory).path(percentEncoded: false)
        )
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: result.destinationPath),
            source.standardizedFileURL.path(percentEncoded: false)
        )
    }
}
